package dev.amphora

import android.content.Context
import androidx.room.Room
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import dev.amphora.core.ReconcileReport
import dev.amphora.core.Reconciler
import dev.amphora.core.UploadEngine
import dev.amphora.governor.NetworkPolicy
import dev.amphora.governor.SpaceAllocator
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.SourceKind
import dev.amphora.model.UploadEvent
import dev.amphora.model.UploadJob
import dev.amphora.model.UploadState
import dev.amphora.store.UploadDatabase
import dev.amphora.transport.TusTransport
import dev.amphora.work.SliceOutcome
import dev.amphora.work.UploadWorker
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The adopt half of the launch reconciler, against a real WorkManager database.
 *
 * Every job here is enqueued through [UploadWorker]'s own entry points. The defect this guards was
 * the reconciler asking for a tag that nothing writes, so a test that wrote the tag itself would
 * have passed throughout.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class ReconcilerAdoptTest {

    private lateinit var context: Context
    private lateinit var database: UploadDatabase
    private val engine = RecordingEngine()

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        // Constraints are never met under the test driver, so enqueued work stays ENQUEUED.
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        database = Room.inMemoryDatabaseBuilder(context, UploadDatabase::class.java).build()
    }

    @After
    fun tearDown() = database.close()

    @Test
    fun adoptsLiveWorkAndRecoversTheRest() {
        insert("live", UploadState.UPLOADING)
        insert("orphan", UploadState.UPLOADING)
        UploadWorker.enqueue(context, "live", NetworkPolicy.ANY, requiresCharging = false)

        val report = reconcile()

        assertEquals(1, report.adopted)
        assertEquals(1, report.recovered)
        assertEquals("only the orphan may be driven", setOf("orphan"), engine.dispatched.map { it.first }.toSet())
    }

    @Test
    fun adoptsAJobWaitingOutItsBackoff() {
        insert("waiting", UploadState.RETRY_WAIT)
        UploadWorker.enqueueDelayed(context, "waiting", delayMillis = 60_000)

        assertEquals(1, reconcile().adopted)
        assertEquals(emptyList<Pair<String, UploadEvent>>(), engine.dispatched)
    }

    @Test
    fun doesNotAdoptCanceledWork() {
        insert("canceled-work", UploadState.UPLOADING)
        UploadWorker.enqueue(context, "canceled-work", NetworkPolicy.ANY, requiresCharging = false)
        WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag("canceled-work")).result.get()

        val report = reconcile()

        assertEquals(0, report.adopted)
        assertEquals(1, report.recovered)
    }

    private fun insert(id: String, state: UploadState) = runBlocking {
        database.uploads().insert(
            UploadJob(
                id = id, sourceKind = SourceKind.FILE, sourceUri = "file:///source.bin", sizeBytes = 10,
                contentType = "application/octet-stream", fingerprint = "f",
                endpoint = "http://127.0.0.1/files/", state = state, createdAt = 0, updatedAt = 0,
            )
        )
    }

    private fun reconcile(): ReconcileReport = runBlocking {
        Reconciler(
            context = context,
            dao = database.uploads(),
            transport = TusTransport(OkHttpClient()),   // never reached: no job here has an uploadUrl
            engine = engine,
            storage = StorageGovernor(context, SpaceAllocator { _, _ -> }),
        ).reconcile()
    }

    private class RecordingEngine : UploadEngine {
        val dispatched = mutableListOf<Pair<String, UploadEvent>>()

        override suspend fun dispatch(jobId: String, event: UploadEvent) { dispatched += jobId to event }
        override suspend fun sourceIsIntact(job: UploadJob) = true
        override suspend fun reevaluateGates(job: UploadJob) = Unit
        override suspend fun awaitReady(): ReconcileReport = error("not used by the reconciler")
        override suspend fun enqueue(request: UploadRequest): String = error("not used by the reconciler")
        override suspend fun pause(id: String) = error("not used by the reconciler")
        override suspend fun resume(id: String) = error("not used by the reconciler")
        override suspend fun cancel(id: String) = error("not used by the reconciler")
        override suspend fun retry(id: String) = error("not used by the reconciler")
        override suspend fun flushOffset(jobId: String) = error("not used by the reconciler")
        override suspend fun runSlice(
            jobId: String, runnerToken: String, byteCeiling: Long, deadline: Long,
        ): SliceOutcome = error("not used by the reconciler")
    }
}
