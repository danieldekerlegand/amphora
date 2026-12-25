package dev.amphora.core

import android.content.Context
import android.util.Log
import androidx.work.WorkManager
import dev.amphora.model.*
import dev.amphora.store.UploadDao
import dev.amphora.transport.TusTransport
import dev.amphora.work.UploadWorker
import dev.amphora.transport.UploadGone
import java.io.IOException
import kotlinx.coroutines.CancellationException

/**
 * The join between the two registries.
 *
 * Our Room database says what *should* be happening. WorkManager's own database — which survives
 * process death and reboot — says what *is*. Reconciliation is the intersection, and it is the
 * whole answer to "the user closed the app, reopened it, and expects to find their upload".
 *
 * Runs once per process start, before the host app is told the module is ready.
 * See docs/reference/persistence-and-recovery.md §5.
 */
class Reconciler(
    private val context: Context,
    private val dao: UploadDao,
    private val transport: TusTransport,
    private val engine: UploadEngine,
    private val storage: dev.amphora.governor.StorageGovernor,
    /** Whether the device has a network at all, which is what tells "offline" from "server down". */
    private val isOnline: () -> Boolean,
    private val now: () -> Long = System::currentTimeMillis,
    /** Called once the working set is fixed, on every path, so no command can wait forever. */
    private val onRegistryRead: () -> Unit = {},
) {

    suspend fun reconcile(): ReconcileReport {
        var adopted = 0; var recovered = 0; var expired = 0; var failed = 0

        // 1–2. Working set, and free leases held by processes that no longer exist.
        val unfinished: List<UploadJob>
        val live: Set<String>
        try {
            dao.breakStaleLeases(now())
            unfinished = dao.unfinished()

            // 3. What is genuinely still running?
            // Except for a job a previous launch died recovering: a worker finds nothing to do in
            // RECOVERING, so whatever is queued for it cannot be what finishes it. A blocked job's worker
            // is only waiting to look at the gate, which can be done now.
            live = unfinished.filter { it.state !in NOT_ADOPTED && hasLiveWork(it.id) }
                .map { it.id }.toSet()
        } finally {
            onRegistryRead()
        }

        for (job in unfinished) {
            if (job.id in live) {
                // ADOPT. Do not restart: a running worker plus a fresh one is two writers on one
                // upload URL, which corrupts silently. The lease would catch it, but not racing
                // in the first place is cheaper.
                adopted++
                continue
            }
            try {
                // Read again: recovery is slow, and commands are open. A job the host has moved since is
                // no longer a leftover of the dead process, and may have a worker mid-PATCH that
                // recovering it would take the lease from.
                val current = dao.get(job.id) ?: continue
                if (current.state != job.state) continue
                if (current.state !in NOT_ADOPTED && hasLiveWork(job.id)) continue
                when (current.state) {
                    // Both wait for the user: PAUSED for resume(), EXPIRED for retry().
                    UploadState.PAUSED, UploadState.EXPIRED -> Unit
                    UploadState.BLOCKED -> engine.reevaluateGates(current)
                    else -> when (recoverOne(current)) {
                        Recovery.EXPIRED -> expired++
                        Recovery.FAILED -> failed++
                        Recovery.RESUMABLE -> recovered++
                        Recovery.DEFERRED -> Unit
                    }
                }
            } catch (stopped: CancellationException) {
                throw stopped
            } catch (error: Exception) {
                // One unreadable job must not cost every other one its recovery.
                Log.w(TAG, "could not recover ${job.id}", error)
            }
        }

        // 5. Crash-path cleanup (state-machine I5).
        // Files first, rows second: a job's row always exists before its file does, so a file listed
        // here whose job is not in the later read really has no owner.
        val files = storage.stagedFiles()
        val orphanedFiles = storage.collectOrphans(files, dao.unfinished().map { it.id })

        return ReconcileReport(adopted, recovered, expired, failed, orphanedFiles)
    }

    private suspend fun recoverOne(job: UploadJob): Recovery {
        engine.dispatch(job.id, UploadEvent.ProcessStart)   // → RECOVERING
        // The host got in first, between the read above and this event. Its command stands.
        if (dao.get(job.id)?.state != UploadState.RECOVERING) return Recovery.DEFERRED

        // a. Never created remotely — nothing to resume, start clean if the source is still there.
        if (job.uploadUrl == null) {
            if (!engine.sourceIsIntact(job)) return sourceMissing(job)
            engine.dispatch(job.id, UploadEvent.Retry); return Recovery.RESUMABLE
        }
        // b. Server-side lifetime elapsed.
        if (job.uploadExpiresAt != null && job.uploadExpiresAt < now()) {
            engine.dispatch(job.id, UploadEvent.Gone); return Recovery.EXPIRED
        }
        // c. Ask the only authority there is.
        return try {
            val head = transport.head(job.uploadUrl)
            when {
                head.offset < job.serverOffset -> {            // I7: never resume downward
                    engine.dispatch(job.id, UploadEvent.OffsetDiverged(head.offset)); Recovery.EXPIRED
                }
                head.offset >= job.sizeBytes -> {
                    // The offset is the acknowledgement. FINALIZING starts no worker that could repeat it.
                    engine.dispatch(job.id, UploadEvent.OffsetAdvanced(head.offset))
                    engine.dispatch(job.id, UploadEvent.ServerAck)
                    Recovery.RESUMABLE
                }
                // d. Asked only while bytes are owed: a source deleted after its last byte landed has
                // done its work, and failing the upload then would lose a complete file.
                !engine.sourceIsIntact(job) -> sourceMissing(job)
                else -> { engine.dispatch(job.id, UploadEvent.OffsetAdvanced(head.offset)); Recovery.RESUMABLE }
            }
        } catch (gone: UploadGone) {
            engine.dispatch(job.id, UploadEvent.Gone); Recovery.EXPIRED
        } catch (stopped: CancellationException) {
            throw stopped
        } catch (error: Exception) {
            // An offline launch must still list and cancel jobs; only *resuming* needs network. But with
            // a network, blaming it would wait for a change that is not coming: retry like any failure.
            engine.dispatch(
                job.id,
                if (error is IOException && !isOnline()) UploadEvent.Blocked(BlockReason.NETWORK_UNAVAILABLE)
                else UploadEvent.TransportError(transport.classify(error), error.message),
            )
            Recovery.DEFERRED
        }
    }

    private suspend fun sourceMissing(job: UploadJob): Recovery {
        engine.dispatch(job.id, UploadEvent.SourceMissing); return Recovery.FAILED
    }

    /**
     * Remotes whose DELETE never landed, because the device was offline at the time. Not part of
     * [reconcile]: no job waits for these, and a server that refuses them would hold up every launch.
     */
    suspend fun deleteRemotes() {
        for (job in dao.pendingTerminations()) {
            val url = job.uploadUrl ?: continue
            // False is the server refusing, and the remote is still there to be asked about next time.
            val gone = runCatching { transport.terminate(url) }.getOrDefault(false)
            if (gone) dao.update(job.copy(remoteTerminated = true, updatedAt = now()))
        }
        for (url in dao.strayRemotes()) {
            // An earlier one was slow, and a retry has been given this URL again meanwhile.
            if (url !in dao.strayRemotes()) continue
            if (runCatching { transport.terminate(url) }.getOrDefault(false)) dao.forgetStray(url)
        }
    }

    /**
     * Asks by [UploadWorker.tag], the one spelling every work request is written with. WorkManager
     * matches tags by exact equality and has no prefix query, so there is no way to ask for "all of
     * ours" and filter; the question has to be put once per job.
     */
    private fun hasLiveWork(jobId: String): Boolean =
        WorkManager.getInstance(context)
            .getWorkInfosByTag(UploadWorker.tag(jobId)).get()
            .any { !it.state.isFinished }

    private enum class Recovery { RESUMABLE, EXPIRED, FAILED, DEFERRED }

    private companion object {
        const val TAG = "Amphora"
        val NOT_ADOPTED = setOf(UploadState.RECOVERING, UploadState.BLOCKED)
    }
}

data class ReconcileReport(
    val adopted: Int,
    val recovered: Int,
    val expired: Int,
    val failed: Int,
    val orphanedFilesRemoved: Int,
)
