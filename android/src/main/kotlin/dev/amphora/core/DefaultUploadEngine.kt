package dev.amphora.core

import android.content.Context
import android.util.Log
import androidx.work.WorkManager
import dev.amphora.UploadRequest
import dev.amphora.governor.NetworkGovernor
import dev.amphora.governor.NetworkStatus
import dev.amphora.governor.StorageGovernor
import androidx.annotation.VisibleForTesting
import dev.amphora.model.*
import dev.amphora.store.StrayRemote
import dev.amphora.store.UploadDao
import dev.amphora.transport.*
import dev.amphora.work.SliceOutcome
import dev.amphora.work.UploadWorker
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Applies [UploadStateMachine] transitions and performs the effects they declare.
 *
 * The split is the point: the machine decides, the engine acts. Nothing here may contain policy —
 * if a decision appears in this file that is not in the machine, the two platforms have begun to
 * drift and the conformance vectors will not catch it.
 */
class DefaultUploadEngine(
    private val context: Context,
    private val dao: UploadDao,
    private val transport: TusTransport,
    private val storage: StorageGovernor,
    private val network: NetworkGovernor,
    private val sources: SourceResolver,
    /** Called with the lock held, so it must only take note and return. */
    private val emitter: EventEmitter,
    private val now: () -> Long = System::currentTimeMillis,
) : UploadEngine {

    /** Both are read and written under [launch]'s own monitor. */
    private var readySignal = CompletableDeferred<ReconcileReport>()
    private var launchAgain: (() -> Unit)? = null
    private val launch = Any()

    /** How far the bytes got, of each job that is `UPLOADING`. One that is not has no entry, and what its worker still
     *  writes until it is stopped counts for nobody. */
    private val sent = ConcurrentHashMap<String, Long>()

    /** Serialises reduce→persist. Without it two concurrent events read the same row and the
     *  second write silently discards the first transition. */
    private val mutex = Mutex()

    override suspend fun awaitReady(): ReconcileReport {
        val (again, signal) = synchronized(launch) { (launchAgain to readySignal).also { launchAgain = null } }
        again?.invoke()
        return signal.await()
    }

    private val registryRead = CompletableDeferred<Unit>()

    /**
     * The reconciler has its working set. Until then a command that makes a job startable would put a
     * row with no worker in front of it, which is exactly what it takes for an orphan. This opens long
     * before [awaitReady]: it follows two local reads, not the network round trips recovery makes.
     */
    fun openForCommands() { registryRead.complete(Unit) }

    fun completeReady(report: ReconcileReport) { synchronized(launch) { readySignal }.complete(report) }

    /** Whoever waits hears what went wrong. The next to ask has it tried again: a disk may have been full. */
    fun failReady(error: Throwable, again: () -> Unit) {
        val failed = synchronized(launch) {
            readySignal.also { readySignal = CompletableDeferred(); launchAgain = again }
        }
        failed.completeExceptionally(error)
    }

    private val isLaunching get() = synchronized(launch) { !readySignal.isCompleted && launchAgain == null }

    /** The row learns of the bytes only when they stop. */
    override fun withProgress(job: UploadJob): UploadJob = withProgress(job, sent[job.id])

    private fun withProgress(job: UploadJob, at: Long?): UploadJob {
        return if (at == null || job.state != UploadState.UPLOADING) job else job.copy(bytesTransferred = minOf(at, job.sizeBytes))
    }

    // ---- commands ------------------------------------------------------------

    override suspend fun enqueue(request: UploadRequest): String {
        for (key in request.metadata.keys) {
            require(key.isNotEmpty() && ' ' !in key && ',' !in key) { "a metadata key cannot be sent: \"$key\"" }
        }
        val probe = sources.probe(request.sourceUri)
        val job = UploadJob(
            sourceKind = probe.kind,
            sourceUri = request.sourceUri,
            sizeBytes = probe.sizeBytes,
            contentType = request.contentType,
            fingerprint = request.fingerprint ?: probe.fingerprint,
            endpoint = request.endpoint,
            metadataJson = encodeMetadata(request.metadata),
            groupId = request.groupId,
            policyJson = encodePolicy(request, probe.sizeBytes),
            createdAt = now(),
            updatedAt = now(),
        )
        // Durable before we return the id, so a crash on the very next line still leaves a job the
        // reconciler can find.
        registryRead.await()
        // All or nothing: a caller whose scope ends between these would leave a row nobody runs.
        withContext(NonCancellable) {
            dao.insert(job)
            tell(job.id)
            dispatch(job.id, UploadEvent.Schedule)
        }
        return job.id
    }

    override suspend fun pause(id: String) = dispatch(id, UploadEvent.Pause)
    override suspend fun resume(id: String) { registryRead.await(); dispatch(id, UploadEvent.Resume) }
    override suspend fun cancel(id: String) = dispatch(id, UploadEvent.Cancel)
    override suspend fun retry(id: String) { registryRead.await(); dispatch(id, UploadEvent.Retry) }

    override suspend fun allowMobileData(id: String) = withContext(NonCancellable) {
        registryRead.await()
        mutex.withLock {
            val current = dao.get(id) ?: return@withContext
            val job = current.copy(policyJson = onAnyNetwork(current.policyJson), updatedAt = now())
            dao.update(job)
            UploadWorker.policyChanged(context, job)
        }
    }

    override suspend fun remove(id: String) = withContext(NonCancellable) {
        registryRead.await()
        val stray = mutex.withLock {
            val job = dao.get(id)?.takeIf { it.state.isTerminal || it.state == UploadState.EXPIRED } ?: return@withContext
            val completed = job.uploadUrl.takeIf { job.state == UploadState.COMPLETED }
            // What one that did not complete left on the server is nobody's.
            job.uploadUrl.takeIf { completed == null && !job.remoteTerminated }.also { dao.remove(id, it, completed) }
        }
        releaseIfOver(id)
        if (stray != null) deleteStray(stray)
    }

    private suspend fun deleteStray(uploadUrl: String) {
        if (transport.deleteUnlessNamed(dao, uploadUrl)) dao.forgetStray(uploadUrl)
    }

    // ---- the reduce loop -----------------------------------------------------

    override suspend fun dispatch(jobId: String, event: UploadEvent) = apply(jobId, event, fromWorker = false)

    /**
     * [fromWorker]: the job's worker is the caller, so an effect asking for one is already satisfied.
     *
     * Not cancellable, because a transition and its effects are one act. The caller may be a host scope
     * that is ending, or the very worker that a `CancelWorker` effect stops halfway through the list.
     */
    private suspend fun apply(jobId: String, event: UploadEvent, fromWorker: Boolean) = withContext(NonCancellable) {
        val effects: List<Effect>
        val next: UploadJob

        mutex.withLock {
            val current = dao.get(jobId)
            if (current == null) {
                // Canceled and removed while the server was making it: this is the only word of it.
                if (event is UploadEvent.RemoteCreated) dao.addStrays(listOf(StrayRemote(event.uploadUrl)))
                return@withContext
            }
            // With where the bytes got to, for the row to say when they stop. A hint, as the row's own number is (I1).
            val soFar = sent.remove(jobId)
            val shown = withProgress(current, soFar)
            val transition = UploadStateMachine.reduce(shown, event, now())
            next = transition.job
            if (next.state == UploadState.UPLOADING) sent[jobId] = next.bytesTransferred
            effects = transition.effects

            val strays = effects.filterIsInstance<Effect.TerminateRemote>().map { it.uploadUrl } - setOfNotNull(next.uploadUrl)
            if (next != current || strays.isNotEmpty()) {
                try {
                    dao.transition(next, strays)
                } catch (e: Exception) {
                    // The job is then as it was, and one that goes on is heard on.
                    if (soFar != null) sent[jobId] = soFar else sent.remove(jobId)
                    throw e
                }
            } else if (effects.isEmpty()) {
                // Logged, never thrown. A machine that crashes on a surprising event is a machine
                // that loses uploads in the field.
                Log.d(TAG, "no-op: ${current.state} + ${event::class.simpleName}")
                return@withContext
            }
        }

        // The row has moved, so one effect that fails must not keep the others, or the host, from their part.
        var failure: Exception? = null
        for (effect in effects) {
            if (effect is Effect.EnqueueWorker && fromWorker) continue
            try {
                runEffect(effect, next)
            } catch (error: Exception) {
                val first = failure
                if (first == null) failure = error else first.addSuppressed(error)
            }
        }
        if (failure != null) throw failure
    }

    @VisibleForTesting
    internal suspend fun runEffect(effect: Effect, job: UploadJob) {
        when (effect) {
            is Effect.AcquireLease, is Effect.ReleaseLease -> Unit  // owned by the worker's lifecycle

            is Effect.EnqueueWorker -> enqueueWorker(job.id)

            // Under the lock, and only if the job is still stopped: a resume may have moved it on since,
            // and the worker canceled here would be the one it queued.
            is Effect.CancelWorker -> mutex.withLock {
                val current = dao.get(job.id)
                if (current?.state in STOPPED) {
                    WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag(job.id))
                }
                if (current?.state == UploadState.BLOCKED) UploadWorker.enqueueGateCheck(context, current)
            }

            // As above: a resume since then has queued its own worker, which this one would replace.
            is Effect.ScheduleRetry -> mutex.withLock {
                val current = dao.get(job.id)
                if (current?.state == UploadState.RETRY_WAIT && current.nextAttemptAt == effect.atEpochMillis) {
                    UploadWorker.enqueue(context, current, effect.atEpochMillis - now())
                }
            }

            is Effect.ReserveSpace -> Unit                          // performed inline in prepare()
            // Likewise: a retry may have begun, and its copy has the same name.
            is Effect.ReleaseReservation -> releaseIfOver(job.id)
            is Effect.DeleteStagedFile -> storage.deleteStaged(effect.path)

            is Effect.TerminateRemote -> {
                // Offline, or refused, a later launch asks again: for the row's own remote because it keeps
                // remoteTerminated=false, for any other because the transition listed it as a stray.
                // Nothing follows an expired job's, so the launch does not wait for it either.
                if (job.state == UploadState.EXPIRED && isLaunching) return
                val ok = transport.deleteUnlessNamed(dao, effect.uploadUrl)
                if (ok) mutex.withLock {
                    dao.forgetStray(effect.uploadUrl)
                    // The remote just deleted is not always the row's own; see `lateRemote`.
                    dao.get(job.id)?.takeIf { it.uploadUrl == effect.uploadUrl }
                        ?.let { dao.update(it.copy(remoteTerminated = true, updatedAt = now())) }
                }
            }

            is Effect.HeadBeforeResume -> Unit                      // performed at slice start
            is Effect.Emit -> tell(job.id)
        }
    }

    /** Under the lock, with the row as it is now: its policy decides what the worker waits for, and may have changed. */
    suspend fun enqueueWorker(jobId: String, delayMillis: Long = 0) = mutex.withLock {
        dao.get(jobId)?.let { UploadWorker.enqueue(context, it, delayMillis) }
    }

    override suspend fun releaseIfOver(jobId: String): Boolean = mutex.withLock {
        val state = dao.get(jobId)?.state
        (state == null || state.isTerminal || state == UploadState.EXPIRED) && storage.releaseFor(jobId)
    }

    /**
     * The host hears where the job stands now. Read and handed over under the lock, or of two events here at
     * once the one that read the row first could reach the host last, and leave it with a state that is over.
     */
    private suspend fun tell(jobId: String) = mutex.withLock { dao.get(jobId)?.let(emitter::stateChanged) }

    // ---- the transfer slice --------------------------------------------------

    /**
     * One bounded unit of work, called only by [UploadWorker]. Every step feeds its result back
     * through [dispatch] rather than mutating state directly, so the machine stays the sole author
     * of every transition.
     */
    override suspend fun runSlice(
        jobId: String, runnerToken: String, byteCeiling: Long, deadline: Long,
    ): SliceOutcome {
        var job = dao.get(jobId) ?: return SliceOutcome.DONE

        // A worker running is itself an event in the two states that wait for one. The machine has to
        // hear it first: PENDING and RETRY_WAIT ignore every event the transfer below produces.
        when (job.state) {
            UploadState.PENDING -> apply(jobId, UploadEvent.Schedule, fromWorker = true)
            UploadState.RETRY_WAIT -> {
                // A worker that came back for the lease can be here before the backoff is over. The retry
                // is normally queued behind it. It is not when this *is* the retry, and the device's
                // clock went back; a wait longer than any backoff is that too, and is not honoured.
                val early = (job.nextAttemptAt ?: 0) - now()
                if (early in 1..UploadStateMachine.MAX_BACKOFF_MS) {
                    if (!UploadWorker.isQueued(context, jobId)) enqueueWorker(jobId, early)
                    return SliceOutcome.DONE
                }
                apply(jobId, UploadEvent.DeadlineReached, fromWorker = true)
            }
            UploadState.BLOCKED -> {
                if (checkGates(job) != null) { keepWatchingGate(jobId); return SliceOutcome.DONE }
                apply(jobId, UploadEvent.GateCleared, fromWorker = true)
            }
            UploadState.PREPARING, UploadState.CREATING, UploadState.UPLOADING, UploadState.FINALIZING -> Unit
            // Paused, finished or being recovered while this worker was queued. Not ours to move.
            else -> return SliceOutcome.DONE
        }
        job = dao.get(jobId) ?: return SliceOutcome.DONE

        // Gates first — cheaper to discover here than after opening the file.
        checkGates(job)?.let {
            // Blocking the job cancels its worker, which is this one, and that must not keep it from the second look.
            withContext(NonCancellable) {
                dispatch(jobId, UploadEvent.Blocked(it))
                // It may have opened before the row said that anyone was waiting for it.
                if (!isGateShut(jobId)) dispatch(jobId, UploadEvent.GateCleared)
            }
            return SliceOutcome.DONE
        }

        // Create on first run. I2: the URL is persisted by the transition before any byte moves.
        if (job.uploadUrl == null) {
            if (!sourceIsIntact(job)) {
                dispatch(jobId, UploadEvent.SourceMissing); return SliceOutcome.DONE
            }
            val prepared = try {
                prepare(job)
            } catch (stopped: CancellationException) {
                // It keeps a half made copy for the next worker, and there is none if the job ended meanwhile.
                withContext(NonCancellable) { releaseIfOver(jobId) }
                throw stopped
            } catch (error: Exception) {
                // StorageReservationDenied no longer arrives here: SourcePreparation maps it to
                // SpaceDenied itself and returns null, which lands on the same DONE below.
                // It moved so a conformance row can observe the event rather than the exception.
                // A source that broke off left its half, and the job may have ended meanwhile.
                withContext(NonCancellable) { releaseIfOver(jobId) }
                dispatch(jobId, UploadEvent.TransportError(transport.classify(error), error.message))
                return SliceOutcome.DONE
            }
            if (prepared == null) {
                // A refused reservation puts the half back as well. Canceling the job stops its worker too, which is this one.
                withContext(NonCancellable) { releaseIfOver(jobId) }
                return SliceOutcome.DONE
            }
            // Paused, blocked or canceled while the server was answering.
            if (prepared.state != UploadState.UPLOADING) return SliceOutcome.DONE
            job = prepared
        }

        val uploadUrl = job.uploadUrl ?: return SliceOutcome.DONE

        // I1: the server's offset, never our remembered one.
        val offset = try {
            transport.head(uploadUrl).offset.also { if (it > job.sizeBytes) throw UnexpectedOffset(it) }
        } catch (e: UploadGone) {
            dispatch(jobId, UploadEvent.Gone); return SliceOutcome.DONE
        } catch (stopped: CancellationException) {
            throw stopped
        } catch (e: Exception) {
            dispatch(jobId, UploadEvent.TransportError(transport.classify(e), e.message))
            return SliceOutcome.DONE
        }
        if (offset < job.serverOffset) {
            dispatch(jobId, UploadEvent.OffsetDiverged(offset)); return SliceOutcome.DONE
        }
        dispatch(jobId, UploadEvent.OffsetAdvanced(offset))
        if (offset >= job.sizeBytes) return finalize(jobId)

        // Asked only while bytes are still owed. A source that vanished after its last byte landed
        // has done its work, and failing the upload then would lose a complete file.
        if (!sourceIsIntact(job)) {
            dispatch(jobId, UploadEvent.SourceMissing); return SliceOutcome.DONE
        }
        // Paused or canceled while the server was answering, and this worker not yet told.
        if (dao.get(jobId)?.state != UploadState.UPLOADING) return SliceOutcome.DONE

        return try {
            sources.open(job).use { file ->
                val result = transport.patch(
                    uploadUrl = uploadUrl,
                    source = file,
                    offset = offset,
                    totalSize = job.sizeBytes,
                    maxBytes = byteCeiling,
                    deadlineMillis = deadline,
                    onProgress = { bytes ->
                        // Noted before it is told, so that nobody hears of more than the row says once it has stopped.
                        if (sent.computeIfPresent(jobId) { _, _ -> bytes } != null) emitter.progress(jobId, bytes, job.sizeBytes)
                    },
                )
                dispatch(jobId, UploadEvent.OffsetAdvanced(result.ackedOffset))
                when {
                    result.complete -> finalize(jobId)
                    result.ackedOffset > offset -> SliceOutcome.CONTINUE
                    else -> {
                        // Accepted the request and none of the bytes. Continuing would spin.
                        dispatch(jobId, UploadEvent.TransportError(ErrorClass.PROTOCOL, "PATCH acknowledged no bytes"))
                        SliceOutcome.DONE
                    }
                }
            }
        } catch (e: SliceDeadlineReached) {
            continueIfAdvanced(jobId, uploadUrl, offset)
        } catch (e: UploadGone) {
            dispatch(jobId, UploadEvent.Gone); SliceOutcome.DONE
        } catch (e: OffsetConflict) {
            // Never guess. Re-HEAD next slice and resume from whatever the server says.
            dispatch(jobId, UploadEvent.TransportError(ErrorClass.PROTOCOL, "offset conflict"))
            SliceOutcome.DONE
        } catch (stopped: CancellationException) {
            // Not a failure of the upload. The registry already says where it stands.
            throw stopped
        } catch (e: Exception) {
            dispatch(jobId, UploadEvent.TransportError(transport.classify(e), e.message))
            SliceOutcome.DONE
        }
    }

    /**
     * The slice's time ran out. That is expected, provided the aborted request landed something: a
     * successor carries on from there. If it landed nothing, the next slice would resend the same
     * window and be cut off again, so it counts as a failed attempt.
     */
    private suspend fun continueIfAdvanced(jobId: String, uploadUrl: String, before: Long): SliceOutcome {
        // Unanswered: the successor opens with the same question, and handles every way it can fail.
        val after = runCatching { transport.head(uploadUrl).offset }.getOrNull()
        currentCoroutineContext().ensureActive()
        if (after == null) return SliceOutcome.CONTINUE
        if (after <= before) {
            dispatch(jobId, UploadEvent.TransportError(ErrorClass.TRANSIENT, "slice ended with no bytes accepted"))
            return SliceOutcome.DONE
        }
        dispatch(jobId, UploadEvent.OffsetAdvanced(after))
        return SliceOutcome.CONTINUE
    }

    /** The decision itself lives in [SourcePreparation] — the only unit a JVM test can drive. */
    private suspend fun prepare(job: UploadJob): UploadJob? {
        val created = SourcePreparation.prepare(
            job = job,
            sources = sources,
            storage = storage,
            dispatch = { event -> dispatch(job.id, event) },
            stillWanted = {
                val row = dao.get(job.id)
                // Nobody recorded a copy the row does not name, so nobody else would delete it.
                if (!releaseIfOver(job.id) && row?.state != UploadState.CREATING && row?.stagedPath == null) storage.setAside(job.id)
                row?.state == UploadState.CREATING
            },
            create = { 
                // The name tusd and other tus servers know it by. A host that says otherwise is heard.
                transport.create(it.endpoint, it.sizeBytes, mapOf("filetype" to it.contentType) + decodeMetadata(it.metadataJson))
             },
        )
        return if (created) dao.get(job.id) else null
    }

    private suspend fun finalize(jobId: String): SliceOutcome {
        dispatch(jobId, UploadEvent.TransportComplete)
        dispatch(jobId, UploadEvent.ServerAck)
        return SliceOutcome.DONE
    }

    // ---- gates ---------------------------------------------------------------

    private fun checkGates(job: UploadJob): BlockReason? {
        val status = network.current()
        if (!decodePolicy(job).network.permits(status)) {
            return if (status == NetworkStatus.UNAVAILABLE)
                BlockReason.NETWORK_UNAVAILABLE else BlockReason.NETWORK_DISALLOWED
        }
        // Not storage. A copy that is made needs no more room, and one that is not is refused when it asks.
        return null
    }

    suspend fun isGateShut(jobId: String): Boolean = dao.get(jobId)?.let(::checkGates) != null

    /** For whoever found the gate still shut: its worker may have been the last, or never queued. */
    suspend fun keepWatchingGate(jobId: String) = mutex.withLock {
        val job = dao.get(jobId)
        if (job?.state == UploadState.BLOCKED && !UploadWorker.isQueued(context, jobId)) {
            UploadWorker.enqueueGateCheck(context, job)
        }
    }

    /** The network changed. Jobs waiting for one need not wait for their worker to look. */
    suspend fun networkChanged() = lookAt(NETWORK_GATES)

    /** The same for space. Whether it is enough shows when the copy asks for it. */
    suspend fun spaceFreed() = lookAt(setOf(BlockReason.STORAGE_LOW))

    private suspend fun lookAt(gates: Set<BlockReason>) {
        for (job in dao.unfinished()) if (job.state == UploadState.BLOCKED && job.blockReason in gates) reevaluateGates(job)
    }

    override suspend fun reevaluateGates(job: UploadJob) {
        if (checkGates(job) == null) dispatch(job.id, UploadEvent.GateCleared) else keepWatchingGate(job.id)
    }

    override suspend fun sourceIsIntact(job: UploadJob): Boolean = sources.isIntact(job)

    override suspend fun flushOffset(jobId: String) {
        emitter.flush(jobId)
    }

    private companion object {
        const val TAG = "Amphora"

        val NETWORK_GATES = setOf(BlockReason.NETWORK_UNAVAILABLE, BlockReason.NETWORK_DISALLOWED)

        /** The states whose transitions cancel the worker. */
        val STOPPED = setOf(UploadState.PAUSED, UploadState.BLOCKED, UploadState.CANCELED)
    }
}

/** Where host-facing events go. Implemented by the RN bridge and by native Android hosts. */
interface EventEmitter {
    fun stateChanged(job: UploadJob)
    fun progress(jobId: String, bytesTransferred: Long, total: Long)
    /** The job's worker is about to stop. Whatever was held back has been delivered. */
    fun flush(jobId: String) = Unit
}
