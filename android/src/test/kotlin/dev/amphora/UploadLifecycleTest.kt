package dev.amphora

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import dev.amphora.model.UploadJob
import dev.amphora.model.UploadState
import dev.amphora.work.UploadWorker
import java.io.File
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowNetworkCapabilities

/**
 * An upload driven the way a host drives it: through [AmphoraUploader], with WorkManager running
 * [UploadWorker] and nothing standing in for the engine, the registry or the graph.
 *
 * The conformance vectors check each transition alone. What they cannot see is whether one
 * transition's effects are enough to cause the next, and that is where the Android port was broken.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class UploadLifecycleTest {

    private lateinit var context: Context
    private val server = FakeTusServer()
    private val content = ByteArray(300_000) { (it % 251).toByte() }

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val online = ShadowNetworkCapabilities.newInstance()
        shadowOf(online).addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        shadowOf(connectivity).setNetworkCapabilities(connectivity.activeNetwork, online)
    }

    @After
    fun tearDown() {
        AmphoraGraph.reset()
        server.close()
    }

    @Test
    fun enqueuedUploadRunsToCompletion() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val id = uploader.enqueue(request())
        val job = runWorkersUntil(id) { it.state == UploadState.COMPLETED }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
        assertEquals(listOf("POST", "HEAD", "PATCH"), server.requests.toList())
    }

    @Test
    fun anUnfinishedSliceIsContinuedByASuccessor() = runBlocking {
        server.acceptAtMost = 100_000
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.COMPLETED }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
        assertEquals(3, server.requests.count { it == "PATCH" })
    }

    @Test
    fun aRetriedUploadLeavesRetryWaitAndCompletes() = runBlocking {
        server.failPatchesWith += listOf(503, 503)
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.COMPLETED }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
        assertEquals("each failure costs exactly one attempt", 3, server.requests.count { it == "PATCH" })
    }

    @Test
    fun retryingAFailedUploadStartsItAgain() = runBlocking {
        server.failPatchesWith += 400
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        assertEquals(UploadState.FAILED, runWorkersUntil(id) { it.state == UploadState.FAILED }.state)

        uploader.retry(id)
        val job = runWorkersUntil(id) { it.state == UploadState.COMPLETED }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
        assertEquals("one remote per attempt, none orphaned", 2, server.requests.count { it == "POST" })
    }

    @Test
    fun aStrayWorkerDoesNotMoveAPausedJob() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        server.failPatchesWith += 503
        runWorkersUntil(id) { it.state == UploadState.RETRY_WAIT }
        uploader.pause(id)
        val before = server.requests.toList()

        UploadWorker.enqueueNext(context, uploader.job(id)!!)
        runWorkersUntil(id, untilIdle = true) { false }

        assertEquals(UploadState.PAUSED, uploader.job(id)!!.state)
        assertEquals(before, server.requests.toList())
    }

    @Test
    fun workersShareTheHostsGraph() {
        assertSame(AmphoraGraph.of(context), AmphoraGraph.of(context))
        assertSame(AmphoraGraph.of(context).uploader, AmphoraUploader.get(context))
    }

    private fun request(): UploadRequest {
        val source = File(context.filesDir, "source.bin").apply { writeBytes(content) }
        return UploadRequest("file://${source.path}", server.endpoint, "application/octet-stream")
    }

    /** Plays the OS: whatever work is waiting has its constraints and delay satisfied. */
    private suspend fun runWorkersUntil(
        id: String, untilIdle: Boolean = false, done: (UploadJob) -> Boolean,
    ): UploadJob {
        val dao = AmphoraGraph.of(context).dao
        val driver = WorkManagerTestInitHelper.getTestDriver(context)!!
        withTimeoutOrNull(10_000) {
            while (!done(dao.get(id)!!)) {
                val work = WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get()
                if (untilIdle && work.all { it.state.isFinished }) break
                work.filter { it.state == WorkInfo.State.ENQUEUED }
                    .forEach {
                        driver.setAllConstraintsMet(it.id)
                        driver.setInitialDelayMet(it.id)
                    }
                delay(20)
            }
        }
        return dao.get(id)!!
    }
}
