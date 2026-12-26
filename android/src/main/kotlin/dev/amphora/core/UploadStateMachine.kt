package dev.amphora.core

import dev.amphora.model.*
import kotlin.math.min
import kotlin.math.pow

/**
 * The transition function. Pure: no IO, no clock reads beyond the injected `now`, no coroutines.
 *
 * Everything the platform layers disagree about — when to resume on a metered network, whether a
 * 409 is fatal — is decided here exactly once, so Swift and Kotlin cannot drift. The Swift port
 * is a line-by-line mirror of this file and both run the same conformance vectors.
 *
 * See docs/reference/state-machine.md §2.
 */
object UploadStateMachine {

    const val MAX_BACKOFF_MS = 300_000L
    private const val LEASE_DURATION_MS = 120_000L

    /** A new process changes nothing for these: they wait for the user or a gate, or are being recovered. */
    private val WAITING =
        setOf(UploadState.PAUSED, UploadState.BLOCKED, UploadState.EXPIRED, UploadState.RECOVERING)

    /** Never touches the lease. Only its holder knows when the holder has stopped (I8). */
    fun reduce(job: UploadJob, event: UploadEvent, now: Long): Transition {
        // Cancel and ProcessStart are legal from every non-terminal state, so handle them first
        // rather than repeating them in each branch.
        when (event) {
            is UploadEvent.Cancel -> if (!job.isTerminal) return cancel(job, now)
            is UploadEvent.ProcessStart -> if (!job.isTerminal && job.state !in WAITING) {
                return t(job.copy(state = UploadState.RECOVERING, updatedAt = now))
            }
            is UploadEvent.RemoteCreated -> if (job.state != UploadState.CREATING) return lateRemote(job, event, now)
            else -> Unit
        }

        return when (job.state) {
            UploadState.PENDING -> when (event) {
                is UploadEvent.Schedule -> t(
                    job.copy(state = UploadState.PREPARING, updatedAt = now,
                             leaseExpiresAt = now + LEASE_DURATION_MS),
                    Effect.AcquireLease, Effect.EnqueueWorker(job.id), emit(job.id, UploadState.PREPARING),
                )
                // A restarted job waits here for its worker, which may be a long time without a network.
                is UploadEvent.Blocked -> block(job, event.reason, now)
                is UploadEvent.Pause -> pause(job, now)
                else -> noop(job)
            }

            UploadState.PREPARING -> when (event) {
                is UploadEvent.SourceResolved -> t(resolved(job, event, now), emit(job.id, UploadState.CREATING))
                is UploadEvent.SourceMissing -> fail(job, ErrorClass.SOURCE_GONE, "source no longer readable", now)
                is UploadEvent.SpaceDenied -> block(job, BlockReason.STORAGE_LOW, now)
                is UploadEvent.TransportError -> classify(job, event, now)
                is UploadEvent.Blocked -> block(job, event.reason, now)
                is UploadEvent.Pause -> pause(job, now)
                else -> noop(job)
            }

            // I2: uploadUrl is persisted here, before a single byte is sent. Violating this
            // orphans a server resource that can never be resumed *or* deleted.
            UploadState.CREATING -> when (event) {
                // Prepared again after a process death. The copy may have been remade, at another size.
                is UploadEvent.SourceResolved -> t(resolved(job, event, now))
                is UploadEvent.SpaceDenied -> block(job, BlockReason.STORAGE_LOW, now)
                is UploadEvent.RemoteCreated -> t(
                    job.copy(
                        state = UploadState.UPLOADING,
                        uploadUrl = event.uploadUrl,
                        uploadExpiresAt = event.expiresAt,
                        remoteTerminated = false,
                        attemptCount = 0,
                        updatedAt = now,
                    ),
                    emit(job.id, UploadState.UPLOADING),
                )
                is UploadEvent.SourceMissing -> fail(job, ErrorClass.SOURCE_GONE, "source no longer readable", now)
                is UploadEvent.TransportError -> classify(job, event, now)
                is UploadEvent.Blocked -> block(job, event.reason, now)
                is UploadEvent.Pause -> pause(job, now)
                else -> noop(job)
            }

            UploadState.UPLOADING -> when (event) {
                // Only ever written from an acked response. I7: never accept a lower offset.
                is UploadEvent.OffsetAdvanced ->
                    if (event.serverOffset < job.serverOffset) diverged(job, now)
                    else t(job.copy(
                        serverOffset = event.serverOffset,
                        bytesTransferred = event.serverOffset,
                        serverOffsetAt = now,
                        attemptCount = attemptsAfter(job, event.serverOffset),
                        updatedAt = now,
                    ))
                is UploadEvent.TransportComplete ->
                    // The server took the request, so an earlier refusal no longer stands.
                    t(job.copy(state = UploadState.FINALIZING, errorClass = null, errorDetail = null, updatedAt = now),
                      emit(job.id, UploadState.FINALIZING))
                is UploadEvent.OffsetDiverged -> diverged(job, now)
                is UploadEvent.Gone -> expire(job, now)
                is UploadEvent.SourceMissing -> fail(job, ErrorClass.SOURCE_GONE, "source no longer readable", now)
                is UploadEvent.TransportError -> classify(job, event, now)
                is UploadEvent.Blocked -> block(job, event.reason, now)
                is UploadEvent.Pause -> pause(job, now)
                else -> noop(job)
            }

            UploadState.FINALIZING -> when (event) {
                is UploadEvent.ServerAck -> t(
                    job.copy(
                        state = UploadState.COMPLETED,
                        bytesTransferred = job.sizeBytes,
                        serverOffset = job.sizeBytes,
                        completedAt = now,
                        updatedAt = now,
                        remoteTerminated = true,
                    ),
                    Effect.ReleaseReservation, Effect.ReleaseLease,
                    *job.stagedPath?.let { arrayOf<Effect>(Effect.DeleteStagedFile(it)) }.orEmpty(),
                    emit(job.id, UploadState.COMPLETED),
                )
                is UploadEvent.TransportError -> classify(job, event, now)
                is UploadEvent.Gone -> expire(job, now)
                // Only the question whether everything arrived is left, and it cannot be asked now.
                is UploadEvent.Blocked -> block(job, event.reason, now)
                else -> noop(job)
            }

            // All three resume through HEAD, never from a cached local offset (I1).
            UploadState.PAUSED -> when (event) {
                is UploadEvent.Resume -> resume(job, now)
                else -> noop(job)
            }
            UploadState.BLOCKED -> when (event) {
                is UploadEvent.GateCleared -> resume(job, now)
                is UploadEvent.Resume -> resume(job, now)
                is UploadEvent.Pause -> pause(job, now)
                is UploadEvent.Blocked -> t(job.copy(blockReason = event.reason, updatedAt = now))
                else -> noop(job)
            }
            UploadState.RETRY_WAIT -> when (event) {
                is UploadEvent.AttemptsExhausted -> fail(job, ErrorClass.TRANSIENT, null, now)
                is UploadEvent.DeadlineReached -> resume(job, now)
                is UploadEvent.Pause -> pause(job, now)
                is UploadEvent.Blocked -> block(job, event.reason, now)
                else -> noop(job)
            }

            // The reconciler drives this one; it feeds results back as ordinary events.
            UploadState.RECOVERING -> when (event) {
                // Killed before its remote existed, so there is nothing to HEAD and nothing to lose.
                is UploadEvent.Retry -> if (job.uploadUrl == null) restart(job, now, copy = job.stagedPath) else noop(job)
                is UploadEvent.SourceMissing -> fail(job, ErrorClass.SOURCE_GONE, "source no longer readable", now)
                is UploadEvent.OffsetAdvanced ->
                    if (event.serverOffset < job.serverOffset) diverged(job, now)
                    else if (event.serverOffset >= job.sizeBytes)
                        t(job.copy(state = UploadState.FINALIZING, serverOffset = event.serverOffset,
                                   serverOffsetAt = now, attemptCount = attemptsAfter(job, event.serverOffset),
                                   updatedAt = now), emit(job.id, UploadState.FINALIZING))
                    else t(job.copy(state = UploadState.UPLOADING, serverOffset = event.serverOffset,
                                    bytesTransferred = event.serverOffset, serverOffsetAt = now,
                                    attemptCount = attemptsAfter(job, event.serverOffset), updatedAt = now),
                           Effect.EnqueueWorker(job.id), emit(job.id, UploadState.UPLOADING))
                is UploadEvent.OffsetDiverged -> diverged(job, now)
                is UploadEvent.Gone -> expire(job, now)
                is UploadEvent.Blocked -> block(job, event.reason, now)
                is UploadEvent.Pause -> pause(job, now)
                is UploadEvent.TransportError -> classify(job, event, now)
                else -> noop(job)
            }

            UploadState.EXPIRED, UploadState.FAILED -> when (event) {
                is UploadEvent.Retry -> restart(job, now)
                else -> noop(job)
            }

            UploadState.COMPLETED, UploadState.CANCELED -> noop(job) // I4: absorbing
        }
    }

    // ---- helpers -------------------------------------------------------------

    private fun resolved(job: UploadJob, event: UploadEvent.SourceResolved, now: Long) = job.copy(
        state = UploadState.CREATING,
        sizeBytes = event.sizeBytes,
        fingerprint = event.fingerprint,
        stagedPath = event.stagedPath,
        sourceKind = if (event.stagedPath != null) SourceKind.STAGED_COPY else job.sourceKind,
        updatedAt = now,
    )

    /**
     * The budget counts consecutive failures without progress: any byte the server newly holds
     * clears it. Without this rule a large upload on flaky Wi-Fi exhausts its attempts while making
     * steady forward progress — the most common way a technically-correct uploader fails a real user.
     *
     * Judged by the offset itself, never by when it was last read. Every slice starts by re-reading an
     * offset that has not moved, so a timestamp cannot tell headway from a server that accepts nothing.
     */
    private fun attemptsAfter(job: UploadJob, serverOffset: Long): Int =
        if (serverOffset > job.serverOffset) 0 else job.attemptCount

    private fun classify(job: UploadJob, e: UploadEvent.TransportError, now: Long): Transition = when (e.errorClass) {
        ErrorClass.FATAL, ErrorClass.PROTOCOL_VERSION -> fail(job, e.errorClass, e.detail, now)
        // Once more, in case the host has refreshed its credentials meanwhile. A transient failure before
        // this one says nothing about them, so it does not use that chance up.
        ErrorClass.AUTH -> if (job.attemptCount == 0 || job.errorClass != ErrorClass.AUTH) retryWait(job, now, e) else fail(job, ErrorClass.AUTH, e.detail, now)
        ErrorClass.LOCAL -> block(job, BlockReason.STORAGE_LOW, now)
        else -> retryWait(job, now, e)
    }

    private fun retryWait(job: UploadJob, now: Long, e: UploadEvent.TransportError): Transition {
        val attempts = job.attemptCount + 1
        if (attempts >= decodePolicy(job).maxAttempts) return fail(job, e.errorClass, e.detail, now)
        val backoff = min(2.0.pow(attempts.coerceAtMost(8)).toLong() * 1_000L, MAX_BACKOFF_MS)
        val at = now + backoff
        // A refusal stands until something moves. Overwritten by a 503 in between, a second refusal would
        // look like a first one every time.
        val refused = job.attemptCount > 0 && job.errorClass == ErrorClass.AUTH
        return t(
            job.copy(state = UploadState.RETRY_WAIT, attemptCount = attempts, nextAttemptAt = at,
                     errorClass = if (refused) ErrorClass.AUTH else e.errorClass, errorDetail = e.detail, updatedAt = now),
            Effect.ScheduleRetry(at), emit(job.id, UploadState.RETRY_WAIT),
        )
    }

    /**
     * [copy]: the staged copy, if there still is one. Entering FAILED or EXPIRED released it, so those go
     * back to the original source. A killed process left it, and only a whole copy is ever recorded; the
     * original may be gone by now.
     */
    private fun restart(job: UploadJob, now: Long, copy: String? = null) = t(
        job.copy(state = UploadState.PENDING, uploadUrl = null, uploadExpiresAt = null,
                 stagedPath = copy,
                 sourceKind = if (copy == null && job.sourceKind == SourceKind.STAGED_COPY) SourceKind.CONTENT_URI
                              else job.sourceKind,
                 serverOffset = 0, bytesTransferred = 0, attemptCount = 0,
                 errorClass = null, errorDetail = null, blockReason = null, updatedAt = now),
        // The old remote is given up, and this is the last anyone sees of its URL. Deleted before the next
        // is asked for, in case the server names an upload after its file.
        *job.uploadUrl?.let {
            arrayOf(emit(job.id, UploadState.PENDING), Effect.TerminateRemote(it), Effect.EnqueueWorker(job.id))
        } ?: arrayOf(Effect.EnqueueWorker(job.id), emit(job.id, UploadState.PENDING)),
    )

    /**
     * The server answered a creation after the job had moved on. The remote exists either way, and this
     * event is the only record of its URL, so it is kept where it can still be used and deleted where it
     * cannot (I2, §6).
     */
    private fun lateRemote(job: UploadJob, event: UploadEvent.RemoteCreated, now: Long): Transition {
        if (event.uploadUrl == job.uploadUrl) return noop(job)
        val adopted = job.copy(uploadUrl = event.uploadUrl, uploadExpiresAt = event.expiresAt,
                               remoteTerminated = false, updatedAt = now)
        return when {
            job.uploadUrl != null -> t(job, Effect.TerminateRemote(event.uploadUrl))
            job.state == UploadState.PAUSED || job.state == UploadState.BLOCKED -> t(adopted)
            job.state == UploadState.CANCELED -> t(adopted, Effect.TerminateRemote(event.uploadUrl))
            else -> t(job, Effect.TerminateRemote(event.uploadUrl))
        }
    }

    private fun resume(job: UploadJob, now: Long): Transition {
        val next = job.copy(pauseReason = null, blockReason = null, nextAttemptAt = null, updatedAt = now)
        // Stopped before the remote existed. There is no offset to HEAD, and UPLOADING would ignore
        // the RemoteCreated that is still to come, orphaning the resource it names (I2).
        if (job.uploadUrl == null) {
            return t(next.copy(state = UploadState.PREPARING),
                     Effect.EnqueueWorker(job.id), emit(job.id, UploadState.PREPARING))
        }
        return t(next.copy(state = UploadState.UPLOADING),
                 Effect.HeadBeforeResume, Effect.EnqueueWorker(job.id), emit(job.id, UploadState.UPLOADING))
    }

    private fun pause(job: UploadJob, now: Long) = t(
        job.copy(state = UploadState.PAUSED, pauseReason = PauseReason.USER, blockReason = null,
                 updatedAt = now),
        Effect.CancelWorker(job.id), Effect.ReleaseLease, emit(job.id, UploadState.PAUSED),
    )

    private fun block(job: UploadJob, reason: BlockReason, now: Long) = t(
        job.copy(state = UploadState.BLOCKED, blockReason = reason, updatedAt = now),
        Effect.CancelWorker(job.id), Effect.ReleaseLease, emit(job.id, UploadState.BLOCKED),
    )

    /** The server has just said how much it holds, so unlike one that is gone this remote is still there. */
    private fun diverged(job: UploadJob, now: Long): Transition {
        val (expired, effects) = expire(job, now)
        return Transition(expired, effects + listOfNotNull(job.uploadUrl?.let(Effect::TerminateRemote)))
    }

    private fun expire(job: UploadJob, now: Long) = t(
        job.copy(state = UploadState.EXPIRED, uploadUrl = null, serverOffset = 0, bytesTransferred = 0,
                 remoteTerminated = true, updatedAt = now),
        Effect.ReleaseReservation, Effect.ReleaseLease, emit(job.id, UploadState.EXPIRED),
    )

    private fun fail(job: UploadJob, cls: ErrorClass, detail: String?, now: Long) = t(
        job.copy(state = UploadState.FAILED, errorClass = cls, errorDetail = detail,
                 updatedAt = now),
        Effect.ReleaseReservation, Effect.ReleaseLease, emit(job.id, UploadState.FAILED),
    )

    private fun cancel(job: UploadJob, now: Long): Transition {
        // I2 pays off here: the URL was persisted before the first byte, so an orphaned job the
        // app has never seen running is still cancelable. Offline, this is retried on next launch.
        // Last: it takes as long as the network does, and the host should not wait to hear of the rest.
        val terminate = job.uploadUrl?.let { listOf(Effect.TerminateRemote(it)) }.orEmpty()
        val staged = job.stagedPath?.let { listOf(Effect.DeleteStagedFile(it)) }.orEmpty()
        return Transition(
            job.copy(state = UploadState.CANCELED, updatedAt = now,
                     remoteTerminated = job.uploadUrl == null),
            listOf(Effect.CancelWorker(job.id), Effect.ReleaseReservation, Effect.ReleaseLease) +
                staged + emit(job.id, UploadState.CANCELED) + terminate,
        )
    }

    private fun emit(id: String, s: UploadState) = Effect.Emit(id, s)
    private fun t(job: UploadJob, vararg effects: Effect) = Transition(job, effects.toList())

    /** Unexpected pairs are logged by the caller, never thrown. A machine that crashes on a
     *  surprising event is a machine that loses uploads in the field. */
    private fun noop(job: UploadJob) = Transition(job, emptyList())
}
