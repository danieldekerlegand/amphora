package dev.amphora.work

import android.app.ForegroundServiceStartNotAllowedException
import android.content.Context
import android.os.Build
import androidx.work.*
import dev.amphora.AmphoraGraph
import dev.amphora.model.*
import dev.amphora.core.decodePolicy
import dev.amphora.governor.NetworkPolicy
import kotlinx.coroutines.NonCancellable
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
    private val runnerToken = UUID.randomUUID().toString()

    override suspend fun doWork(): Result {
        val deps = AmphoraGraph.of(applicationContext)
        val job = deps.dao.get(jobId) ?: return Result.failure()

        // I8: lose the race rather than double-PATCH. A resurrected worker from a previous
        // process can still be holding a live lease.
        val acquired = deps.dao.tryAcquireLease(
            id = jobId, token = runnerToken,
            expiresAt = deps.clock.now() + LEASE_MS, now = deps.clock.now(),
        )
        if (acquired == 0) return Result.success()

        return try {
            setForeground(deps.notifications.foregroundInfo(job))
            deps.engine.runSlice(
                jobId = jobId,
                runnerToken = runnerToken,
                byteCeiling = SLICE_BYTE_CEILING,
                deadline = deps.clock.now() + SLICE_DURATION_MS,
            ).also { if (it == SliceOutcome.CONTINUE) enqueueNext(applicationContext, job) }.toWorkResult()
        } catch (e: IllegalStateException) {
            // Caught by its superclass: the specific type exists only from API 31, and naming it in
            // a catch clause is not safe on the API 26-30 devices this library supports.
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
                e !is ForegroundServiceStartNotAllowedException
            ) throw e
            // Android 15: the 6h/24h dataSync budget is spent. Not an error — the job blocks and
            // resumes when the budget refreshes or the user next foregrounds the app.
            deps.engine.dispatch(jobId, UploadEvent.Blocked(BlockReason.FGS_QUOTA_EXHAUSTED))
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

    private fun SliceOutcome.toWorkResult(): Result = when (this) {
        SliceOutcome.DONE, SliceOutcome.CONTINUE -> Result.success()
        SliceOutcome.TERMINAL -> Result.failure()
    }

    companion object {
        const val KEY_JOB_ID = "jobId"
        private const val LEASE_MS = 120_000L
        private const val SLICE_BYTE_CEILING = 2L * 1024 * 1024 * 1024
        private const val SLICE_DURATION_MS = 8L * 60 * 1000

        fun tag(jobId: String) = "amphora-job:$jobId"

        /** Start work for a job unless it already has some. KEEP makes re-enqueueing idempotent. */
        fun enqueue(context: Context, job: UploadJob) =
            enqueue(context, job, ExistingWorkPolicy.KEEP)

        /**
         * Queue the next slice behind the one that is running. APPEND, so it starts only after this
         * worker has finished and given up its lease; REPLACE would cancel the caller mid-flight.
         */
        fun enqueueNext(context: Context, job: UploadJob, delayMillis: Long = 0) =
            enqueue(context, job, ExistingWorkPolicy.APPEND_OR_REPLACE, delayMillis)

        /**
         * Constraints are advisory scheduling hints, not the policy. The state machine still
         * decides whether to transfer — WorkManager just avoids waking us pointlessly.
         */
        private fun enqueue(
            context: Context, job: UploadJob, existing: ExistingWorkPolicy, delayMillis: Long = 0,
        ) {
            val policy = decodePolicy(job)
            val work = OneTimeWorkRequestBuilder<UploadWorker>()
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
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(tag(job.id), existing, work)
        }
    }
}

/**
 * What a slice left behind. Retry backoff is not here on purpose: the state machine schedules it
 * through [dev.amphora.model.Effect.ScheduleRetry], and WorkManager's own `Result.retry()` would be
 * a second, uncoordinated clock.
 */
enum class SliceOutcome {
    /** Nothing more for this worker: finished, blocked, or waiting on an effect already scheduled. */
    DONE,

    /** The upload is still in flight and wants another slice now. */
    CONTINUE,

    TERMINAL,
}
