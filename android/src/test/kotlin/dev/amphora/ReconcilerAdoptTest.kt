package dev.amphora

import android.content.Context
import androidx.room.Room
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import dev.amphora.core.DefaultUploadEngine
import dev.amphora.core.EventEmitter
import dev.amphora.core.ReconcileReport
import dev.amphora.core.Reconciler
import dev.amphora.core.SourceResolver
import dev.amphora.core.UploadEngine
import dev.amphora.governor.NetworkGovernor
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
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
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

    private fun queue(job: UploadJob, delayMillis: Long = 0) =
        runBlocking { UploadWorker.enqueue(context, job, delayMillis) }

    @Test
    fun adoptsLiveWorkAndRecoversTheRest() {
        val live = insert("live", UploadState.UPLOADING)
        insert("orphan", UploadState.UPLOADING)
        queue(live)

        val report = reconcile()

        assertEquals(1, report.adopted)
        assertEquals(1, report.recovered)
        assertEquals("only the orphan may be driven", setOf("orphan"), engine.dispatched.map { it.first }.toSet())
    }

    @Test
    fun adoptsAJobWaitingOutItsBackoff() {
        val waiting = insert("waiting", UploadState.RETRY_WAIT)
        queue(waiting, 60_000)

        assertEquals(1, reconcile().adopted)
        assertEquals(emptyList<Pair<String, UploadEvent>>(), engine.dispatched)
    }

    /** No worker acts on a job in RECOVERING, so queued work is no reason to leave it there. */
    @Test
    fun recoversAJobTheLastLaunchDiedRecovering() {
        queue(insert("half-recovered", UploadState.RECOVERING))

        val report = reconcile()

        assertEquals(0 to 1, report.adopted to report.recovered)
    }

    @Test
    fun doesNotAdoptCanceledWork() {
        val canceled = insert("canceled-work", UploadState.UPLOADING)
        queue(canceled)
        WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag("canceled-work")).result.get()

        val report = reconcile()

        assertEquals(0, report.adopted)
        assertEquals(1, report.recovered)
    }

    /** The cold-start race, held open: the row must not exist while the reconciler could misread it. */
    @Test
    fun enqueueWaitsForTheReconcilersWorkingSet() = runBlocking {
        val storage = StorageGovernor(context, SpaceAllocator { _, _ -> })
        val real = DefaultUploadEngine(
            context, database.uploads(), TusTransport(OkHttpClient()), storage, NetworkGovernor(context),
            SourceResolver(context), SilentEmitter,
        )
        val source = java.io.File(context.filesDir, "source.bin").apply { writeText("x") }
        val id = async(Dispatchers.IO) { real.enqueue(UploadRequest(source.toURI().toString(), "http://127.0.0.1/", "a/b")) }

        delay(200)
        assertEquals(emptyList<UploadJob>(), database.uploads().unfinished())

        real.openForCommands()
        assertEquals(id.await(), database.uploads().unfinished().single().id)
    }

    @Test
    fun retryWaitsForTheReconcilersWorkingSet() = runBlocking {
        insert("failed", UploadState.FAILED)
        val storage = StorageGovernor(context, SpaceAllocator { _, _ -> })
        val real = DefaultUploadEngine(
            context, database.uploads(), TusTransport(OkHttpClient()), storage, NetworkGovernor(context),
            SourceResolver(context), SilentEmitter,
        )
        val retry = async(Dispatchers.IO) { real.retry("failed") }

        delay(200)
        assertEquals(UploadState.FAILED, database.uploads().get("failed")!!.state)

        real.openForCommands()
        retry.await()
        assertEquals(UploadState.PENDING, database.uploads().get("failed")!!.state)
    }

    private object SilentEmitter : EventEmitter {
        override fun stateChanged(job: UploadJob) = Unit
        override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
        override fun flush(jobId: String) = Unit
    }

    private fun insert(id: String, state: UploadState) = runBlocking {
        UploadJob(
            id = id, sourceKind = SourceKind.FILE, sourceUri = "file:///source.bin", sizeBytes = 10,
            contentType = "application/octet-stream", fingerprint = "f",
            endpoint = "http://127.0.0.1/files/", state = state, createdAt = 0, updatedAt = 0,
        ).also { database.uploads().insert(it) }
    }

    private fun reconcile(): ReconcileReport = runBlocking {
        Reconciler(
            context = context,
            dao = database.uploads(),
            transport = TusTransport(OkHttpClient()),   // never reached: no job here has an uploadUrl
            engine = engine,
            storage = StorageGovernor(context, SpaceAllocator { _, _ -> }),
            isOnline = { true },
        ).reconcile()
    }

    private inner class RecordingEngine : UploadEngine {
        override suspend fun releaseIfOver(jobId: String) = false
        val dispatched = mutableListOf<Pair<String, UploadEvent>>()

        override suspend fun dispatch(jobId: String, event: UploadEvent) {
            dispatched += jobId to event
            // Recovery goes no further with a job this event did not claim.
            if (event is UploadEvent.ProcessStart) database.uploads().let { it.update(it.get(jobId)!!.copy(state = UploadState.RECOVERING)) }
        }
        override suspend fun sourceIsIntact(job: UploadJob) = true
        override suspend fun reevaluateGates(job: UploadJob) = Unit
        override suspend fun awaitReady(): ReconcileReport = error("not used by the reconciler")
        override suspend fun enqueue(request: UploadRequest): String = error("not used by the reconciler")
        override suspend fun pause(id: String) = error("not used by the reconciler")
        override suspend fun resume(id: String) = error("not used by the reconciler")
        override suspend fun cancel(id: String) = error("not used by the reconciler")
        override suspend fun retry(id: String) = error("not used by the reconciler")
        override suspend fun allowMobileData(id: String) = error("not used by the reconciler")
        override suspend fun remove(id: String) = error("not used by the reconciler")
        override suspend fun flushOffset(jobId: String) = error("not used by the reconciler")
        override suspend fun runSlice(
            jobId: String, runnerToken: String, byteCeiling: Long, deadline: Long,
        ): SliceOutcome = error("not used by the reconciler")
    }
}
