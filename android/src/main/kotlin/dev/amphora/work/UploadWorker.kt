package dev.amphora.work

import android.app.ForegroundServiceStartNotAllowedException
import android.content.Context
import android.os.Build
import android.util.Log
import androidx.annotation.VisibleForTesting
import androidx.work.*
import dev.amphora.AmphoraGraph
import dev.amphora.model.*
import dev.amphora.core.decodePolicy
import dev.amphora.governor.NetworkPolicy
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.UUID
import java.util.concurrent.TimeUnit

/**
 * One bounded slice of transfer work.
 *
 * Deliberately *not* "run until the upload finishes". Android 15 caps dataSync foreground
 * services at 6 hours per 24, and WorkManager expects executions on the order of ten minutes.
 * So each execution uploads until a byte or time ceiling, persists the acked offset, and
 * enqueues its successor. A 40 GB upload is a chain of short workers over a durable offset,
 * which is also exactly what makes it survivable across process death.
 *
 * See docs/reference/platform-constraints.md §2.
 */
class UploadWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {

    private val jobId: String get() = inputData.getString(KEY_JOB_ID)!!
    private val runnerToken = "$PROCESS:${UUID.randomUUID()}"

    override suspend fun doWork(): Result {
        val deps = AmphoraGraph.of(applicationContext)
        val job = deps.dao.get(jobId) ?: return Result.failure()

        // I8: lose the race rather than double-PATCH.
        suspend fun acquire() = deps.dao.tryAcquireLease(
            id = jobId, process = PROCESS, token = runnerToken,
            expiresAt = deps.clock.now() + LEASE_MS, now = deps.clock.now(),
        ) != 0
        // A pause and a resume in quick succession land here while the paused worker winds down, which
        // normally takes milliseconds.
        var acquired = acquire()
        for (wait in 1..LEASE_WAITS) {
            if (acquired) break
            delay(LEASE_WAIT_MS)
            acquired = acquire()
        }
        if (!acquired) {
            // Whoever holds it may be a stopped worker still winding down, which will queue nothing.
            // Come back; if the job finished meanwhile, that run finds nothing to do.
            deps.engine.enqueueWorker(jobId, LEASE_RECHECK_MS)
            return Result.success()
        }

        return coroutineScope {
            // Not canceled with the worker: a stopped one can sit in a provider's read(), and until it
            // is out of there nobody else may touch the job's staged copy.
            val renewal = launch(NonCancellable) {
                while (true) {
                    delay(leaseRenewalMs)
                    // Nobody above catches for this coroutine, so a full disk here would take the host
                    // app down. A missed renewal is made good by the next; a lease lasts several.
                    try {
                        deps.dao.renewLease(jobId, runnerToken, deps.clock.now() + LEASE_MS)
                    } catch (stopped: CancellationException) {
                        throw stopped
                    } catch (error: Exception) {
                        Log.w("Amphora", "could not renew the lease of $jobId", error)
                    }
                }
            }
            try { runLeased(deps, job) } finally { renewal.cancel() }
        }
    }

    private suspend fun runLeased(deps: AmphoraGraph, job: UploadJob): Result {
        return try {
            // Nothing to show the user while the gate is shut: the slice only looks at it.
            if (!deps.engine.isGateShut(jobId)) showProgress(deps, job)
            val outcome = deps.engine.runSlice(
                jobId = jobId,
                runnerToken = runnerToken,
                byteCeiling = SLICE_BYTE_CEILING,
                deadline = deps.clock.now() + SLICE_DURATION_MS,
            )
            if (outcome == SliceOutcome.CONTINUE) deps.engine.enqueueWorker(jobId)
            Result.success()
        } finally {
            // Android 15 stops the worker when the FGS budget expires mid-run, and there are
            // seconds — not minutes — to stop cleanly before a RemoteServiceException. This is
            // the stop hook: CoroutineWorker declares onStopped() final and expresses the stop
            // as cancellation of doWork's coroutine instead. NonCancellable is therefore load
            // bearing, not decoration — without it both suspending calls below return
            // immediately on the already-cancelled job, stranding the lease until it expires
            // and losing the last acked offset.
            withContext(NonCancellable) {
                deps.engine.flushOffset(jobId)
                deps.dao.releaseLease(jobId, runnerToken)
            }
        }
    }

    /**
     * Android refuses a foreground service to an app in the background (12 and later), and to one that has
     * spent its 6 hours of dataSync for the day (15). That is no reason to stop: a slice is shorter than the
     * ten minutes any worker may run, so it goes ahead as an ordinary one. Copying a source that cannot be
     * seeked has no such bound: one that takes longer is stopped, and the next worker copies the rest.
     */
    private suspend fun showProgress(deps: AmphoraGraph, job: UploadJob) {
        try {
            setForeground(deps.notifications.foregroundInfo(job))
        } catch (e: IllegalStateException) {
            // Caught by its superclass: the specific type exists only from API 31, and naming it in
            // a catch clause is not safe on the API 26-30 devices this library supports.
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                e !is ForegroundServiceStartNotAllowedException
            ) throw e
            Log.i("Amphora", "$jobId runs without a foreground service", e)
        }
    }

    companion object {
        const val KEY_JOB_ID = "jobId"

        /** Identifies this process among lease holders. See [dev.amphora.store.UploadDao.tryAcquireLease]. */
        @VisibleForTesting internal val PROCESS = UUID.randomUUID().toString()
        private const val LEASE_MS = 120_000L
        private const val LEASE_RECHECK_MS = 30_000L
        private const val LEASE_WAIT_MS = 100L
        private const val LEASE_WAITS = 20
        private const val NETWORK_RECHECK_MS = 30_000L
        private const val GATE_RECHECK_MS = 15L * 60 * 1000

        /** Several renewals per lease, so one slow write does not let it lapse mid-transfer (I8). */
        @VisibleForTesting internal var leaseRenewalMs = LEASE_MS / 4
        private const val SLICE_BYTE_CEILING = 2L * 1024 * 1024 * 1024
        private const val SLICE_DURATION_MS = 8L * 60 * 1000

        /** Whether a worker for the job is still to come, not counting one that is running. */
        suspend fun isQueued(context: Context, jobId: String): Boolean =
            workOf(context, jobId).any { it.state == WorkInfo.State.ENQUEUED || it.state == WorkInfo.State.BLOCKED }

        /**
         * WorkManager answers from its database, and the caller may be the host's main thread. Not
         * cancelable: a worker being stopped must still get its successor queued.
         */
        private suspend fun workOf(context: Context, jobId: String): List<WorkInfo> =
            withContext(NonCancellable + Dispatchers.IO) {
                WorkManager.getInstance(context).getWorkInfosByTag(tag(jobId)).get()
            }

        fun tag(jobId: String) = "amphora-job:$jobId"

        /**
         * A blocked job's worker, which comes back to see whether the gate has opened, also after the
         * process has died. A network gate is mostly WorkManager's to watch: the constraints hold the
         * worker until there is a network of the right kind. The delay only keeps the two from spinning
         * where they disagree about that. Nothing reliable reports the other gates opening, so they are polled.
         */
        suspend fun enqueueGateCheck(context: Context, job: UploadJob) = enqueue(
            context, job, when (job.blockReason) {
                BlockReason.NETWORK_UNAVAILABLE, BlockReason.NETWORK_DISALLOWED -> NETWORK_RECHECK_MS
                else -> GATE_RECHECK_MS
            },
        )

        /**
         * Workers queued before still carry the old constraints. One that waits at a shut gate is asked for
         * anew, to look at once. Any other keeps its place, and a running one is told for its next run.
         */
        suspend fun policyChanged(context: Context, job: UploadJob) {
            if (job.state == UploadState.BLOCKED) return enqueue(context, job)
            for (work in workOf(context, job.id)) {
                if (!work.state.isFinished) {
                    WorkManager.getInstance(context).updateWork(request(job, work.initialDelayMillis).setId(work.id).build())
                }
            }
        }

        /**
         * Queue one worker for a job, behind the one that is running if there is one, and in place of any
         * that is only waiting: a job resumed by hand must not sit out the delay of the worker that was
         * to retry it, or to look at its gate again. One case is left: a resume in the moment between a
         * worker queuing such a successor and returning goes behind it, and waits out its delay.
         *
         * APPEND, because the job's previous worker is often still RUNNING when the next is asked for:
         * a continued slice asks from inside it, and a host can call `retry()` as soon as FAILED is
         * written, before that worker has returned. KEEP would drop the request and strand the job;
         * REPLACE would then cancel the caller. Appended work also cannot start until the lease is free.
         *
         * Constraints are advisory scheduling hints, not the policy. The state machine still
         * decides whether to transfer — WorkManager just avoids waking us pointlessly.
         */
        suspend fun enqueue(context: Context, job: UploadJob, delayMillis: Long = 0) {
            val running = workOf(context, job.id).any { it.state == WorkInfo.State.RUNNING }
            WorkManager.getInstance(context).enqueueUniqueWork(
                tag(job.id), if (running) ExistingWorkPolicy.APPEND_OR_REPLACE else ExistingWorkPolicy.REPLACE,
                request(job, delayMillis).build(),
            )
        }

        private fun request(job: UploadJob, delayMillis: Long): OneTimeWorkRequest.Builder {
            val policy = decodePolicy(job)
            return OneTimeWorkRequestBuilder<UploadWorker>()
                .addTag(tag(job.id))
                .setInputData(workDataOf(KEY_JOB_ID to job.id))
                .setInitialDelay(delayMillis.coerceAtLeast(0L), TimeUnit.MILLISECONDS)
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(
                            if (policy.network == NetworkPolicy.UNMETERED_ONLY) NetworkType.UNMETERED
                            else NetworkType.CONNECTED
                        )
                        .setRequiresCharging(policy.requiresCharging)
                        .build()
                )
        }
    }
}

/**
 * Whether the upload wants another slice now. Failure and retry are not outcomes on purpose. The
 * registry records a failed upload; a failed *work request* would only take down whatever is queued
 * behind it. Backoff belongs to the state machine through [dev.amphora.model.Effect.ScheduleRetry],
 * and WorkManager's own `Result.retry()` would be a second, uncoordinated clock.
 */
enum class SliceOutcome { DONE, CONTINUE }
