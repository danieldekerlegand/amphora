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
            live = unfinished.map { it.id }.filter(::hasLiveWork).toSet()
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
            // Read again: recovery is slow, and the host may have paused or canceled this one since.
            val current = dao.get(job.id) ?: continue
            if (current.isTerminal) continue
            try {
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
        retryPendingTerminations()

        return ReconcileReport(adopted, recovered, expired, failed, orphanedFiles)
    }

    private suspend fun recoverOne(job: UploadJob): Recovery {
        engine.dispatch(job.id, UploadEvent.ProcessStart)   // → RECOVERING

        // a. Is the source still there and unchanged?
        if (!engine.sourceIsIntact(job)) {
            engine.dispatch(job.id, UploadEvent.SourceMissing); return Recovery.FAILED
        }
        // b. Never created remotely — nothing to resume, start clean.
        if (job.uploadUrl == null) {
            engine.dispatch(job.id, UploadEvent.Retry); return Recovery.RESUMABLE
        }
        // c. Server-side lifetime elapsed.
        if (job.uploadExpiresAt != null && job.uploadExpiresAt < now()) {
            engine.dispatch(job.id, UploadEvent.Gone); return Recovery.EXPIRED
        }
        // d. Ask the only authority there is.
        return try {
            val head = transport.head(job.uploadUrl)
            when {
                head.offset < job.serverOffset -> {            // I7: never resume downward
                    engine.dispatch(job.id, UploadEvent.OffsetDiverged(head.offset)); Recovery.EXPIRED
                }
                else -> {
                    engine.dispatch(job.id, UploadEvent.OffsetAdvanced(head.offset))
                    // The offset is the acknowledgement. FINALIZING starts no worker that could repeat it.
                    if (head.offset >= job.sizeBytes) engine.dispatch(job.id, UploadEvent.ServerAck)
                    Recovery.RESUMABLE
                }
            }
        } catch (gone: UploadGone) {
            engine.dispatch(job.id, UploadEvent.Gone); Recovery.EXPIRED
        } catch (offline: IOException) {
            // An offline launch must still list and cancel jobs; only *resuming* needs network.
            engine.dispatch(job.id, UploadEvent.Blocked(BlockReason.NETWORK_UNAVAILABLE))
            Recovery.DEFERRED
        } catch (stopped: CancellationException) {
            throw stopped
        } catch (refused: Exception) {
            // The network works and the server said no, so blaming the network would wait for nothing.
            engine.dispatch(job.id, UploadEvent.TransportError(transport.classify(refused), refused.message))
            Recovery.DEFERRED
        }
    }

    /** Cancelations whose DELETE never landed, because the device was offline at the time. */
    private suspend fun retryPendingTerminations() {
        for (job in dao.pendingTerminations()) {
            val url = job.uploadUrl ?: continue
            // False is the server refusing, and the remote is still there to be asked about next time.
            val gone = runCatching { transport.terminate(url) }.getOrDefault(false)
            if (gone) dao.update(job.copy(remoteTerminated = true, updatedAt = now()))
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

    private companion object { const val TAG = "Amphora" }
}

data class ReconcileReport(
    val adopted: Int,
    val recovered: Int,
    val expired: Int,
    val failed: Int,
    val orphanedFilesRemoved: Int,
)
