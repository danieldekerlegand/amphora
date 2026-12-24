package dev.amphora.core

import dev.amphora.governor.StorageGovernor
import dev.amphora.governor.StorageReservationDenied
import dev.amphora.model.UploadEvent
import dev.amphora.model.UploadJob
import dev.amphora.transport.TusTransport
import java.io.File
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/**
 * The engine's preparation step, extracted whole so something can drive it.
 *
 * Nominally this is [DefaultUploadEngine]'s business, and it was — a private `prepare()` reachable
 * only through a `DefaultUploadEngine` that cannot be constructed on the JVM at all (it wants a
 * `WorkManager` and a concrete `TusTransport`). The consequence is written down in
 * `Tests/Conformance/vectors.json`: the staging decision is the one step with no test of any
 * kind on either port, and Swift's went missing entirely — `SourceResolver.stageIfRequired` had
 * zero callers while forty conformance vectors reported green.
 *
 * So the decision lives here, with its two effects passed in, and the shared `sourceStaging` rows
 * drive **this** function. The anchor matters: the defect was a missing CALLER, so a row that
 * called `stageIfRequired` directly would have been green against the bug.
 *
 * Nothing here is policy. `SourceResolved` and `SpaceDenied` are the machine's own events; this
 * only decides which one the source justifies, in the order the machine requires — the copy
 * before the remote exists, because a reservation refused after `create` has already orphaned a
 * server resource.
 */
object SourcePreparation {

    /**
     * Stage if the source demands it, announce the source, then create the remote.
     *
     * @param dispatch every event goes through the machine; this never writes a row itself.
     * @param stillWanted asked once the source is announced. The host may have paused or canceled the
     *   job while it was being copied, in which case the announcement was ignored and a remote
     *   created now would belong to a job that never recorded its staged copy.
     * @param create the remote-creation call, supplied by the engine so a row can observe whether
     *   it happened at all. A refused reservation must never reach it.
     * @return `true` when the remote was created. `false` means the job was blocked and the
     *   caller has nothing further to do this slice.
     */
    suspend fun prepare(
        job: UploadJob,
        sources: SourceResolver,
        storage: StorageGovernor,
        dispatch: suspend (UploadEvent) -> Unit,
        stillWanted: suspend () -> Boolean = { true },
        create: suspend (UploadJob) -> TusTransport.CreateResult,
    ): Boolean {
        // A null here means "seekable — stream it", which is the cheap path and the common one.
        // It used to mean something else: any `content://` job that came back null was dispatched
        // straight to SpaceDenied, so a provider that streams with zero copies — the whole point
        // of the decision ladder — was blocked as if the device were full. Run 34677029934 caught
        // it; `stage-02-seekable-source-not-staged` is the row. A genuine refusal is the typed
        // exception below and nothing else.
        val staged: File? = try {
            sources.stageIfRequired(job, storage)
        } catch (denied: StorageReservationDenied) {
            // The provider cannot be streamed and the OS refused the real reservation. Typed as
            // SpaceDenied so the machine blocks instead of creating remotely.
            dispatch(UploadEvent.SpaceDenied(denied.requestedBytes))
            return false
        }

        // A provider's stated size can be wrong. The copy is what will be sent, so it is what is measured.
        val sizeBytes = staged?.length() ?: job.sizeBytes
        dispatch(UploadEvent.SourceResolved(sizeBytes, job.fingerprint, staged?.path))
        if (!withContext(NonCancellable) { stillWanted() }) return false

        // Once the request is out, only its answer says what the server made. A worker stopped here
        // waits for it (bounded by the HTTP timeouts) rather than abandon a remote nobody can name.
        currentCoroutineContext().ensureActive()
        withContext(NonCancellable) {
            val created = create(job.copy(sizeBytes = sizeBytes))
            dispatch(UploadEvent.RemoteCreated(created.uploadUrl, created.expiresAt))
        }
        return true
    }
}
