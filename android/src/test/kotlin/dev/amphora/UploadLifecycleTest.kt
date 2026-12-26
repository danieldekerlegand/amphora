package dev.amphora

import org.junit.Assert.assertNull
import android.content.Intent
import android.os.Looper
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkInfo
import androidx.work.NetworkType
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.workDataOf
import androidx.work.impl.utils.futures.SettableFuture
import android.app.ForegroundServiceStartNotAllowedException
import dev.amphora.model.BlockReason
import androidx.work.testing.WorkManagerTestInitHelper
import dev.amphora.core.EventEmitter
import dev.amphora.governor.NetworkPolicy
import dev.amphora.model.ErrorClass
import dev.amphora.model.SourceKind
import dev.amphora.model.UploadEvent
import dev.amphora.model.UploadJob
import dev.amphora.model.UploadState
import dev.amphora.work.SliceOutcome
import dev.amphora.work.UploadWorker
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import dev.amphora.store.StrayRemote
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.launch
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.assertSame
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadows.ShadowConnectivityManager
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
        goOnline(context)
    }

    @After
    fun tearDown() {
        AmphoraGraph.reset()
        AmphoraUploader.setTokenProvider { null }
        server.close()
    }

    /** A worker may have built the graph before the host's `Application` got to say anything. */
    @Test
    fun everyRequestCarriesTheHostsToken() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        server.token = "Bearer second"
        val answers = ArrayDeque(listOf("Bearer first"))
        AmphoraUploader.setTokenProvider { answers.removeFirstOrNull() ?: "Bearer second" }

        // The first creation is refused, and the retry asks the provider again.
        val job = runWorkersUntil(uploader.enqueue(request())) { it.state.isTerminal }

        assertEquals("${job.errorDetail}", UploadState.COMPLETED, job.state)
        assertEquals(listOf("POST", "POST", "HEAD", "PATCH"), server.requests.toList())
        uploader.cancel(uploader.enqueue(request()))
    }

    /** A disk that was full at launch may have room by now, and the process can live for days. */
    @Test
    fun aLaunchThatFailedIsTriedAgainByTheNextToAsk() = runBlocking {
        val rename = { from: String, to: String ->
            AmphoraGraph.of(context).database.openHelper.writableDatabase.execSQL("ALTER TABLE $from RENAME TO $to")
        }
        AmphoraUploader.get(context).ready()
        val id = AmphoraUploader.get(context).enqueue(request())
        rename("upload_job", "hidden")
        AmphoraGraph.reset()

        val uploader = AmphoraUploader.get(context)
        assertTrue(withTimeout(5_000) { runCatching { uploader.ready() } }.isFailure)
        rename("hidden", "upload_job")
        withTimeout(5_000) { uploader.ready() }

        assertNotNull(uploader.job(id))
        uploader.cancel(id)
    }

    /** Nobody waits for them, so a server that takes its time over each must not hold up the launch. */
    @Test
    fun remotesLeftBehindAreDeletedOnceTheLaunchIsDone() = runBlocking {
        AmphoraGraph.of(context).dao.addStrays(listOf(StrayRemote(server.endpoint + "old")))
        AmphoraGraph.reset()
        val launched = CountDownLatch(1)
        server.onRequest = { launched.await(10, TimeUnit.SECONDS) }

        withTimeout(5_000) { AmphoraUploader.get(context).ready() }
        launched.countDown()

        val dao = AmphoraGraph.of(context).dao
        withTimeoutOrNull(5_000) { while (dao.strayRemotes().isNotEmpty()) delay(20) }
        assertEquals(emptyList<String>(), dao.strayRemotes())
        assertEquals(listOf("DELETE"), server.requests.toList())
    }

    /** A refresh that fails says nothing about the upload. */
    @Test
    fun aTokenProviderThatFailsIsAskedAgain() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val failures = ArrayDeque<suspend () -> String?>(listOf(
            { withTimeout(1) { awaitCancellation() } }, { error("refresh answered 503") }))
        AmphoraUploader.setTokenProvider { failures.removeFirstOrNull()?.invoke() }

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state.isTerminal }

        assertEquals("${job.errorDetail}", UploadState.COMPLETED, job.state)
        assertEquals(listOf("POST", "HEAD", "PATCH"), server.requests.toList())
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
        assertEquals(3, server.requests.count { it == "PATCH" })
    }

    @Test
    fun aFailedCreationIsRetriedAndItsUploadIsKept() = runBlocking {
        server.failCreatesWith += 503
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.COMPLETED }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
        assertEquals("one refused, one created", 2, server.requests.count { it == "POST" })
    }

    @Test
    fun aServerThatNeverAcceptsBytesExhaustsTheRetryBudget() = runBlocking {
        server.alwaysFailPatchesWith = 503
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.FAILED }

        assertEquals(UploadState.FAILED, job.state)
        assertEquals(12, server.requests.count { it == "PATCH" })
    }

    /** state-machine.md §3: a failure that moved the offset is not spent from the budget. */
    @Test
    fun anUploadThatAdvancesOnEveryAttemptIsNeverGivenUp() = runBlocking {
        server.acceptAtMost = 10_000
        server.dropAnswers = { it % 2 == 0 }
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.COMPLETED }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
        assertEquals("15 of them failed, more than the budget allows without progress", 30, server.requests.count { it == "PATCH" })
    }

    /** The other way to accept nothing: answer success, and leave the offset where it was. */
    @Test
    fun aServerThatAcknowledgesNoBytesExhaustsTheRetryBudget() = runBlocking {
        server.acceptAtMost = 0
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.FAILED }

        assertEquals(UploadState.FAILED, job.state)
        assertEquals(12, server.requests.count { it == "PATCH" })
    }

    @Test
    fun aSourceDeletedBetweenAttemptsFailsTheUpload() = runBlocking {
        server.failPatchesWith += 503
        server.onRequest = { if (it == "PATCH") source().delete() }
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state == UploadState.FAILED }

        assertEquals(UploadState.FAILED, job.state)
        assertEquals(ErrorClass.SOURCE_GONE, job.errorClass)
    }

    /** Before the remote exists, a missing source must not cost the server one. */
    @Test
    fun aSourceDeletedBeforeTheFirstSliceSendsNothing() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        source().delete()

        val job = runWorkersUntil(id) { it.state == UploadState.FAILED }

        assertEquals(ErrorClass.SOURCE_GONE, job.errorClass)
        assertEquals(emptyList<String>(), server.requests.toList())
    }

    @Test
    fun aFingerprintSuppliedByTheHostIsAccepted() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val id = uploader.enqueue(request().copy(fingerprint = "etag-from-the-host"))

        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state.isTerminal }.state)
    }

    /** We cannot recompute the host's fingerprint, but a different size is a different file. */
    @Test
    fun aHostFingerprintDoesNotHideAChangedSize() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request().copy(fingerprint = "etag-from-the-host"))
        source().appendBytes(byteArrayOf(1))

        assertEquals(ErrorClass.SOURCE_GONE, runWorkersUntil(id) { it.state.isTerminal }.errorClass)
    }

    /** A registry written by a newer version of the library cannot be opened. */
    @Test
    fun readyReportsARegistryItCannotRead() = runBlocking {
        val file = context.getDatabasePath("amphora.db").apply { parentFile!!.mkdirs() }
        SQLiteDatabase.openOrCreateDatabase(file.path, null).use { it.version = 99 }

        val outcome = withTimeoutOrNull(10_000) { runCatching { AmphoraUploader.get(context).ready() } }

        assertTrue("ready() never returned", outcome != null)
        assertTrue("$outcome", outcome!!.exceptionOrNull() is IllegalStateException)
    }

    /** A server that is slow to delete what it has must not keep the host from hearing that the job is over. */
    @Test
    fun aCanceledUploadIsHeardOfBeforeItsRemoteIsDeleted() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val heard = CopyOnWriteArrayList<UploadState>()
        AmphoraUploader.addListener(context, object : EventEmitter {
            override fun stateChanged(job: UploadJob) { heard += job.state }
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
        })
        server.failPatchesWith += 503
        val id = uploader.enqueue(request())
        runWorkersUntil(id) { it.state == UploadState.RETRY_WAIT }
        val told = CountDownLatch(1)
        server.onRequest = { if (it == "DELETE") told.await(5, TimeUnit.SECONDS) }

        val canceling = launch(Dispatchers.IO) { uploader.cancel(id) }
        val inTime = withTimeoutOrNull(4_000) { while (UploadState.CANCELED !in heard) delay(5) } != null
        told.countDown()
        canceling.join()

        assertTrue("$heard", inTime)
    }

    @Test
    fun progressDoesNotPileUpBehindASlowListener() = runBlocking {
        val graph = AmphoraGraph.of(context)
        val first = CountDownLatch(1)
        val heard = CopyOnWriteArrayList<Long>()
        AmphoraUploader.addListener(context, object : EventEmitter {
            override fun stateChanged(job: UploadJob) = Unit
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) {
                heard += bytesTransferred
                first.await(5, TimeUnit.SECONDS)
            }
        })
        graph.emitter.progress("a", 1, 100)
        withTimeoutOrNull(5_000) { while (heard.isEmpty()) delay(5) }
        for (bytes in 2L..50L) { graph.emitter.progress("a", bytes, 100); graph.emitter.flush("a") }
        first.countDown()
        withTimeoutOrNull(5_000) { while (50L !in heard) delay(5) }

        assertEquals(listOf(1L, 50L), heard.toList())
    }

    /** The next run of a job starts from nothing, and must not be told of before the last one has ended. */
    @Test
    fun progressStaysBetweenTheStatesItCameBetween() = runBlocking {
        val graph = AmphoraGraph.of(context)
        val go = CountDownLatch(1)
        val heard = CopyOnWriteArrayList<String>()
        AmphoraUploader.addListener(context, object : EventEmitter {
            override fun stateChanged(job: UploadJob) {
                heard += job.state.name
                go.await(5, TimeUnit.SECONDS)
            }
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) { heard += "$bytesTransferred" }
        })
        val job = UploadJob(id = "a", sourceKind = SourceKind.FILE, sourceUri = "file:///a", sizeBytes = 100, contentType = "t",
            fingerprint = "f", endpoint = "e", createdAt = 1, updatedAt = 1)
        graph.emitter.stateChanged(job.copy(state = UploadState.UPLOADING))
        withTimeoutOrNull(5_000) { while (heard.isEmpty()) delay(5) }
        for (bytes in listOf(80L, 90L)) { graph.emitter.progress("a", bytes, 100); graph.emitter.flush("a") }
        graph.emitter.stateChanged(job.copy(state = UploadState.FAILED))
        graph.emitter.stateChanged(job)
        graph.emitter.progress("a", 40, 100)
        go.countDown()
        withTimeoutOrNull(5_000) { while ("40" !in heard) delay(5) }

        assertEquals(listOf("UPLOADING", "90", "FAILED", "PENDING", "40"), heard.toList())
    }

    /** What a listener does is its own affair: it may wait for a command, and it may be broken. */
    @Test
    fun aListenerThatWaitsOrThrowsHoldsUpNothing() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val heard = CopyOnWriteArrayList<UploadState>()
        AmphoraUploader.addListener(context, object : EventEmitter {
            override fun stateChanged(job: UploadJob) {
                if (job.state == UploadState.PREPARING) runBlocking { uploader.pause(job.id) }
                error("broken")
            }
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
        })
        AmphoraUploader.addListener(context, object : EventEmitter {
            override fun stateChanged(job: UploadJob) { heard += job.state }
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
        })

        uploader.enqueue(request())

        withTimeoutOrNull(5_000) { while (UploadState.PAUSED !in heard) delay(5) }
        assertEquals(listOf(UploadState.PENDING, UploadState.PREPARING, UploadState.PAUSED), heard.toList())
    }

    /** Blocking stops the very worker that reports it, and the host has to hear about it all the same. */
    @Test
    fun aBlockRaisedInsideAWorkerReachesTheHost() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val heard = CopyOnWriteArrayList<UploadState>()
        AmphoraGraph.of(context).listeners += object : EventEmitter {
            override fun stateChanged(job: UploadJob) { heard += job.state }
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
            override fun flush(jobId: String) = Unit
        }
        val id = uploader.enqueue(request())
        goOffline(context)

        assertEquals(UploadState.BLOCKED, runWorkersUntil(id) { it.state == UploadState.BLOCKED }.state)

        withTimeoutOrNull(5_000) { while (UploadState.BLOCKED !in heard) delay(5) }
        assertEquals(UploadState.BLOCKED, heard.last())
    }

    /** Android 12 and later refuse one to an app in the background, which is where uploads mostly run. */
    @Test
    fun anUploadRefusedItsForegroundServiceGoesOnWithoutOne() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag(id)).result.get()

        assertEquals("asked for one", 1, runWorkerRefusedForeground(id))

        assertEquals(UploadState.COMPLETED, uploader.job(id)!!.state)
        assertArrayEquals(content, server.bytes)
    }

    @Test
    fun aWorkerThatFindsTheGateShutShowsNoNotification() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        goOffline(context)
        repeat(2) {
            WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag(id)).result.get()
            assertEquals("look ${it + 1}", 0, runWorkerRefusedForeground(id))
            assertEquals(BlockReason.NETWORK_UNAVAILABLE, uploader.job(id)!!.blockReason)
            assertTrue("look ${it + 1}", UploadWorker.isQueued(context, id))
        }
    }

    /** Killed between the last byte's answer and the acknowledgement, and run again without a network. */
    @Test
    fun aFinalizingJobWhoseGateIsShutIsStillWatched() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        runWorkersUntil(id) { it.state == UploadState.COMPLETED }
        val dao = AmphoraGraph.of(context).dao
        dao.update(dao.get(id)!!.copy(state = UploadState.FINALIZING, completedAt = null))
        goOffline(context)

        runWorkerRefusedForeground(id)

        assertEquals(UploadState.BLOCKED, uploader.job(id)!!.state)
        assertTrue(UploadWorker.isQueued(context, id))
        networkReturns(context)
        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state == UploadState.COMPLETED }.state)
    }

    /** Returns how often the worker asked for a foreground service. */
    private suspend fun runWorkerRefusedForeground(id: String): Int {
        val asked = AtomicInteger()
        TestListenableWorkerBuilder<UploadWorker>(context)
            .setInputData(workDataOf(UploadWorker.KEY_JOB_ID to id))
            .setForegroundUpdater { _, _, _ ->
                asked.incrementAndGet()
                SettableFuture.create<Void>().apply {
                    setException(ForegroundServiceStartNotAllowedException("in the background"))
                }
            }.build().doWork()
        return asked.get()
    }

    @Test
    fun aBlockedJobResumesAsSoonAsTheNetworkReturns() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        goOffline(context)
        runWorkersUntil(id) { it.state == UploadState.BLOCKED }

        networkReturns(context)

        // No worker is let past its delay here, so only the change itself can have moved the job.
        withTimeoutOrNull(5_000) { while (uploader.job(id)!!.state == UploadState.BLOCKED) delay(5) }
        assertNotEquals(UploadState.BLOCKED, uploader.job(id)!!.state)
        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state == UploadState.COMPLETED }.state)
    }

    @Test
    fun theServerIsToldTheKindOfFile() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val request = request().copy(contentType = "video/mp4")
        for (one in listOf(request, request.copy(metadata = mapOf("filetype" to "a/b")))) {
            runWorkersUntil(uploader.enqueue(one)) { it.state == UploadState.COMPLETED }
        }
        assertEquals(listOf("filetype dmlkZW8vbXA0", "filetype YS9i"), server.metadata.toList())
    }

    /** Neither complete nor lost: the server is wrong about something, and is asked again. */
    @Test
    fun anOffsetThatCannotBeIsNotBelieved() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val wrong = listOf<FakeTusServer.(Long?) -> Unit>(
            { claimOnPatch = it }, { claimOnPatch = it }, { claimOnHead = it }, { claimOnHead = it })
        for ((claim, offset) in wrong zip listOf(content.size + 1L, -1L, -1L, content.size + 1L)) {
            claim(server, offset)
            val id = uploader.enqueue(request())
            val doubted = runWorkersUntil(id) { it.attemptCount > 0 || it.state.isTerminal || it.state == UploadState.EXPIRED }
            assertEquals("$offset", ErrorClass.PROTOCOL to UploadState.RETRY_WAIT, doubted.errorClass to doubted.state)
            claim(server, null)
            assertEquals("$offset", UploadState.COMPLETED, runWorkersUntil(id) { it.state.isTerminal }.state)
        }
        assertEquals(0, server.requests.count { it == "DELETE" })
    }

    /** The clock was set back after the wait began. */
    @Test
    fun aRetryLongerAwayThanAnyBackoffIsNotWaitedFor() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag(id)).result.get()
        val dao = AmphoraGraph.of(context).dao
        dao.update(dao.get(id)!!.copy(state = UploadState.RETRY_WAIT, nextAttemptAt = System.currentTimeMillis() + 86_400_000))

        runWorkerRefusedForeground(id)

        assertEquals(UploadState.COMPLETED, uploader.job(id)!!.state)
    }

    /** Android 11 does, now and then, and has been seen to for a worker. */
    @Test
    @Config(shadows = [RefusingConnectivity::class])
    fun aSystemThatWillNotSayWhatNetworkThereIsStopsNothing() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        shadowOf(connectivity).networkCallbacks.toList().forEach { it.onCapabilitiesChanged(connectivity.activeNetwork!!, online()) }
        RefusingConnectivity.refuses = true
        try {
            runWorkerRefusedForeground(id)
        } finally {
            RefusingConnectivity.refuses = false
        }
        assertEquals(UploadState.COMPLETED, uploader.job(id)!!.state)
    }

    /** Data Saver and Doze take the network from one app, and tell it no other way. */
    @Test
    fun aJobResumesWhenTheSystemStopsBlockingTheApp() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val active = connectivity.activeNetwork!!
        val info = connectivity.activeNetworkInfo
        shadowOf(connectivity).setActiveNetworkInfo(null)
        runWorkersUntil(id) { it.state == UploadState.BLOCKED }

        shadowOf(connectivity).setActiveNetworkInfo(info)
        shadowOf(connectivity).networkCallbacks.toList().forEach { it.onBlockedStatusChanged(active, false) }

        withTimeoutOrNull(5_000) { while (uploader.job(id)!!.state == UploadState.BLOCKED) delay(5) }
        assertNotEquals(UploadState.BLOCKED, uploader.job(id)!!.state)
        uploader.cancel(id)
    }

    /** Blocking a job cancels its worker, and here that is the one that has to take the second look. */
    @Test
    fun aGateThatOpensAsItsWorkerBlocksTheJobIsNoticed() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val info = connectivity.activeNetworkInfo
        val id = uploader.enqueue(request())
        shadowOf(connectivity).setActiveNetworkInfo(null)
        val states = CopyOnWriteArrayList<UploadState>()
        AmphoraGraph.of(context).tap = object : EventEmitter {
            override fun stateChanged(job: UploadJob) {
                states += job.state
                if (job.state == UploadState.BLOCKED) shadowOf(connectivity).setActiveNetworkInfo(info)
            }
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
        }
        runWorkersUntil(id) { UploadState.BLOCKED in states }
        withTimeoutOrNull(5_000) { while (uploader.job(id)!!.state == UploadState.BLOCKED) delay(5) }

        assertNotEquals("$states", UploadState.BLOCKED, uploader.job(id)!!.state)
        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state.isTerminal }.state)
    }

    /** Otherwise the job looks again only every quarter of an hour. */
    @Test
    fun aJobWaitingForSpaceGoesOnWhenTheSystemHasSome() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        val graph = AmphoraGraph.of(context)
        WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag(id)).result.get()
        graph.engine.dispatch(id, UploadEvent.SpaceDenied(1))
        assertEquals(BlockReason.STORAGE_LOW, uploader.job(id)!!.blockReason)

        @Suppress("DEPRECATION") context.sendBroadcast(Intent(Intent.ACTION_DEVICE_STORAGE_OK))
        shadowOf(Looper.getMainLooper()).idle()

        withTimeoutOrNull(5_000) { while (uploader.job(id)!!.state == UploadState.BLOCKED) delay(5) }
        assertNotEquals(UploadState.BLOCKED, uploader.job(id)!!.state)
        uploader.cancel(id)
    }

    /** The network here counts as mobile data. */
    @Test
    fun anUploadAllowedMobileDataStopsWaitingForWifi() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val queued = { id: String -> WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get().single { !it.state.isFinished } }
        val request = request().copy(networkPolicy = NetworkPolicy.UNMETERED_ONLY)
        val id = uploader.enqueue(request)
        val other = uploader.enqueue(request.copy(requiresCharging = true))
        val before = queued(other)
        runWorkersUntil(id) { it.state == UploadState.BLOCKED }
        assertEquals(BlockReason.NETWORK_DISALLOWED, uploader.job(id)!!.blockReason)

        uploader.allowMobileData(id)
        uploader.allowMobileData(other)

        assertEquals("looks at once", 0, queued(id).initialDelayMillis)
        assertEquals(NetworkType.CONNECTED, queued(id).constraints.requiredNetworkType)
        assertEquals("keeps its place", before.id, queued(other).id)
        assertEquals(NetworkType.CONNECTED, queued(other).constraints.requiredNetworkType)
        assertTrue("and the rest of its policy", queued(other).constraints.requiresCharging())
        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state == UploadState.COMPLETED }.state)
    }

    @Test
    fun removingAJobLeavesNothingOfItButACompletedUpload() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        val dao = AmphoraGraph.of(context).dao
        uploader.ready()
        // This server gives every upload the same URL, as one does that names it after its file.
        server.failDeletesWith = 503
        val canceled = uploader.enqueue(request())
        server.acceptAtMost = 100_000
        runWorkersUntil(canceled) { it.serverOffset > 0 }
        uploader.remove(canceled)
        assertNotNull("not over", uploader.job(canceled))
        uploader.cancel(canceled)
        server.acceptAtMost = Int.MAX_VALUE
        val completed = uploader.enqueue(request())
        runWorkersUntil(completed) { it.state == UploadState.COMPLETED }
        server.failDeletesWith = null
        server.requests.clear()

        uploader.remove(completed)
        uploader.remove(canceled)

        assertEquals(emptyList<UploadJob>(), uploader.jobs().first())
        assertEquals("the completed upload is not deleted", emptyList<String>(), server.requests.toList())
        assertEquals(emptyList<String>(), dao.strayRemotes())
    }

    /** Whatever kept the end of the job from deleting its copy, nobody would know of it afterwards. */
    @Test
    fun anExpiredJobCanBeRemoved() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        val dao = AmphoraGraph.of(context).dao
        uploader.ready()
        val id = uploader.enqueue(request())
        dao.update(dao.get(id)!!.copy(state = UploadState.EXPIRED, uploadUrl = server.endpoint + "one", remoteTerminated = false))
        uploader.remove(id)
        assertNull(uploader.job(id))
        assertEquals(listOf("DELETE"), server.requests.toList())
    }

    @Test
    fun removingAJobTakesItsCopyAlong() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        uploader.cancel(id)
        val copy = File(context.filesDir, "amphora/staging/$id.part").apply { parentFile!!.mkdirs(); writeText("x") }
        uploader.remove(id)
        assertFalse(copy.exists())
    }

    /** The row was what said that the file is wanted. Another job with its URL can end at any time after that. */
    @Test
    fun aCompletedUploadOutlivesItsRow() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        val dao = AmphoraGraph.of(context).dao
        uploader.ready()
        val forget = listOf<suspend (String) -> Unit>({ uploader.remove(it) }, { dao.pruneCompleted(Long.MAX_VALUE) })
        for (way in forget) {
            // A URL is remembered for good, and here there is only one.
            AmphoraGraph.of(context).database.openHelper.writableDatabase.execSQL("DELETE FROM kept_remote")
            server.acceptAtMost = 100_000
            val paused = uploader.enqueue(request())
            runWorkersUntil(paused) { it.serverOffset > 0 }
            uploader.pause(paused)
            server.acceptAtMost = Int.MAX_VALUE
            val completed = uploader.enqueue(request())
            assertEquals(UploadState.COMPLETED, runWorkersUntil(completed) { it.state.isTerminal }.state)

            way(completed)
            assertNull(uploader.job(completed))
            uploader.cancel(paused)
            uploader.remove(paused)

            assertEquals(0, server.requests.count { it == "DELETE" })
            assertArrayEquals(content, server.bytes)
        }
    }

    /** A slice reads the job once, and what it queues at its end has to know what was decided since. */
    @Test
    fun mobileDataAllowedDuringASliceIsAllowedForTheNext() = runBlocking {
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val wifi = online().also { shadowOf(it).addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) }
        shadowOf(connectivity).setNetworkCapabilities(connectivity.activeNetwork, wifi)
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        server.acceptAtMost = 100_000
        val id = uploader.enqueue(request().copy(networkPolicy = NetworkPolicy.UNMETERED_ONLY))
        server.onRequest = { if (it == "PATCH") runBlocking { uploader.allowMobileData(id) } }

        runWorkersUntil(id) { it.serverOffset > 0 }

        val work = { WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get() }
        withTimeoutOrNull(5_000) { while (work().none { it.state == WorkInfo.State.ENQUEUED }) delay(5) }
        assertEquals(NetworkType.CONNECTED, work().single { !it.state.isFinished }.constraints.requiredNetworkType)
        uploader.cancel(id)
    }

    /** It would fail at every attempt, long after whoever chose the name has gone. */
    @Test
    fun aMetadataKeyThatCannotBeSentIsRefusedAtOnce() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        for (key in listOf("file name", "a,b", "")) {
            assertTrue(key, runCatching { uploader.enqueue(request().copy(metadata = mapOf(key to "x"))) }.exceptionOrNull() is IllegalArgumentException)
        }
        assertEquals(emptyList<UploadJob>(), uploader.jobs().first())
    }

    @Test
    fun whatARemovedJobLeavesOnTheServerIsDeleted() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        val graph = AmphoraGraph.of(context)
        uploader.ready()
        server.alwaysFailPatchesWith = 400
        val failed = uploader.enqueue(request())
        runWorkersUntil(failed) { it.state == UploadState.FAILED }
        server.failDeletesWith = 503

        uploader.remove(failed)

        assertEquals("asked again at the next launch", listOf(server.endpoint + "one"), graph.dao.strayRemotes())
        graph.dao.forgetStray(server.endpoint + "one")
        graph.engine.dispatch(failed, UploadEvent.RemoteCreated(server.endpoint + "late", null))
        assertEquals("and one the server was still making", listOf(server.endpoint + "late"), graph.dao.strayRemotes())
    }

    /** Once the server has every byte the source has done its work, and losing it must not lose the upload. */
    @Test
    fun aSourceDeletedAfterTheLastByteLandsDoesNotFailTheUpload() = runBlocking {
        server.onRequest = { if (it == "PATCH") source().delete() }
        server.dropAnswers = { true }
        val uploader = AmphoraUploader.get(context)
        uploader.ready()

        val job = runWorkersUntil(uploader.enqueue(request())) { it.state.isTerminal }

        assertEquals(UploadState.COMPLETED, job.state)
        assertArrayEquals(content, server.bytes)
    }

    /** A slice whose request never lands a byte is a failed attempt, however it ended. */
    @Test
    fun deadlinesThatLandNoBytesSpendTheRetryBudget() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        val engine = AmphoraGraph.of(context).engine

        repeat(12) {
            skipBackoff(uploader.job(id)!!)
            engine.runSlice(id, "test", byteCeiling = Long.MAX_VALUE, deadline = 0)
        }

        assertEquals(UploadState.FAILED, uploader.job(id)!!.state)
    }

    /** The foreground-service budget running out mid-request, which is what Android 15 does to a slice. */
    @Test
    fun aSliceCutShortByItsDeadlineAsksToContinue() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        server.onRequest = { method ->
            // The first HEAD opens the slice; by the second, part of the aborted PATCH has landed.
            if (method == "HEAD" && server.requests.count { it == "HEAD" } == 2) {
                server.storeUnanswered(content.copyOf(100_000))
            }
        }

        val outcome = AmphoraGraph.of(context).engine.runSlice(id, "test", byteCeiling = Long.MAX_VALUE, deadline = 0)

        assertEquals(SliceOutcome.CONTINUE, outcome)
        assertEquals(UploadState.UPLOADING, uploader.job(id)!!.state)
        assertEquals(100_000, uploader.job(id)!!.serverOffset)
    }

    @Test
    fun aJobLeasedByADeadProcessIsStillTransferred() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        val id = uploader.enqueue(request())
        val dao = AmphoraGraph.of(context).dao
        dao.write(dao.get(id)!!.copy(ownerToken = "a-process-that-died", leaseExpiresAt = Long.MAX_VALUE))

        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state == UploadState.COMPLETED }.state)
    }

    /** A cold start: the host enqueues at once, while the launch reconciler is still reading. */
    @Test
    fun jobsEnqueuedBeforeReadyAreNotMistakenForOrphans() = runBlocking {
        val uploader = AmphoraUploader.get(context)

        val ids = List(15) { uploader.enqueue(request()) }
        uploader.ready()

        val states = ids.map { uploader.job(it)!!.state }
        assertEquals(List(15) { UploadState.PREPARING }, states)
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
        assertEquals("one remote per attempt", 2, server.requests.count { it == "POST" })
        assertEquals("the old one is gone before the next is asked for",
            listOf("POST", "DELETE", "POST"), server.requests.filter { it == "POST" || it == "DELETE" })
    }

    /**
     * FAILED is visible in the registry before the worker that caused it has returned, so a host that
     * reacts at once finds the old work still RUNNING. The retry has to queue behind it, not vanish.
     */
    @Test
    fun aRetryIssuedWhileTheFailedWorkerIsStillFinishingIsNotLost() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        server.failPatchesWith += 400
        var unfinished = 0
        // Flushed from inside the worker, which cannot return until this does.
        AmphoraGraph.of(context).tap = object : EventEmitter {
            override fun stateChanged(job: UploadJob) = Unit
            override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
            override fun flush(jobId: String) = runBlocking {
                if (uploader.job(jobId)!!.state != UploadState.FAILED) return@runBlocking
                uploader.retry(jobId)
                unfinished = WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(jobId)).get()
                    .count { !it.state.isFinished }
            }
        }
        val id = uploader.enqueue(request())

        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state == UploadState.COMPLETED }.state)
        assertEquals("the failed worker and the retry", 2, unfinished)
    }

    /** A worker that comes back for the lease can arrive in the middle of a backoff. */
    @Test
    fun aWorkerThatArrivesEarlyDoesNotCutTheBackoffShort() = runBlocking {
        val uploader = AmphoraUploader.get(context)
        uploader.ready()
        server.failPatchesWith += 503
        val id = uploader.enqueue(request())
        runWorkersUntil(id) { it.state == UploadState.RETRY_WAIT }
        val before = server.requests.toList()

        val engine = AmphoraGraph.of(context).engine
        // The backoff was skipped over to get here; put the whole of it ahead again.
        val dao = AmphoraGraph.of(context).dao
        val now = AmphoraGraph.of(context).clock.now()
        dao.update(dao.get(id)!!.copy(nextAttemptAt = now + 60_000))
        fun queued() = WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get()
            .count { it.state == WorkInfo.State.ENQUEUED || it.state == WorkInfo.State.BLOCKED }
        // The row says RETRY_WAIT a moment before the retry is queued.
        withTimeoutOrNull(5_000) {
            while (WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get().any { it.state == WorkInfo.State.RUNNING } || queued() == 0) delay(5)
        }
        engine.runSlice(id, "early", Long.MAX_VALUE, Long.MAX_VALUE)
        assertEquals("the retry already queued is enough", 1, queued())

        // The retry itself, early because the clock was set back: nothing is queued behind it.
        WorkManager.getInstance(context).cancelUniqueWork(UploadWorker.tag(id)).result.get()
        engine.runSlice(id, "early", Long.MAX_VALUE, Long.MAX_VALUE)
        assertEquals("somebody has to come back", 1, queued())

        assertEquals(before, server.requests.toList())
        assertEquals(UploadState.RETRY_WAIT, uploader.job(id)!!.state)
        assertEquals(UploadState.COMPLETED, runWorkersUntil(id) { it.state == UploadState.COMPLETED }.state)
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

        UploadWorker.enqueue(context, uploader.job(id)!!)
        runWorkersUntil(id, untilIdle = true) { false }

        assertEquals(UploadState.PAUSED, uploader.job(id)!!.state)
        assertEquals(before, server.requests.toList())
    }

    @Test
    fun workersShareTheHostsGraph() {
        assertSame(AmphoraGraph.of(context), AmphoraGraph.of(context))
        assertSame(AmphoraGraph.of(context).uploader, AmphoraUploader.get(context))
    }

    private fun source() = File(context.filesDir, "source.bin")

    private fun request(): UploadRequest {
        source().writeBytes(content)
        return UploadRequest("file://${source().path}", server.endpoint, "application/octet-stream")
    }

    /** Plays the OS: whatever work is waiting has its constraints and delay satisfied. */
    private suspend fun runWorkersUntil(
        id: String, untilIdle: Boolean = false, done: (UploadJob) -> Boolean,
    ): UploadJob {
        val dao = AmphoraGraph.of(context).dao
        val driver = WorkManagerTestInitHelper.getTestDriver(context)!!
        withTimeoutOrNull(10_000) {
            while (!done(dao.get(id)!!)) {
                skipBackoff(dao.get(id)!!)
                val work = WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get()
                if (untilIdle && work.all { it.state.isFinished }) break
                work.filter { it.state == WorkInfo.State.ENQUEUED }
                    .forEach {
                        try {
                            driver.setAllConstraintsMet(it.id)
                            driver.setInitialDelayMet(it.id)
                        } catch (replaced: RuntimeException) {
                            // By a resume, since the line above listed it. An OS has nothing to start then either.
                            val now = WorkManager.getInstance(context).getWorkInfoById(it.id).get()
                            if (now?.state == WorkInfo.State.ENQUEUED) throw replaced
                        }
                    }
                delay(20)
            }
        }
        return dao.get(id)!!
    }

    private fun skipBackoff(job: UploadJob) {
        val clock = AmphoraGraph.of(context).clock
        job.nextAttemptAt?.let { clock.ahead += (it - clock.now()).coerceAtLeast(0) }
    }
}

@Implements(ConnectivityManager::class)
class RefusingConnectivity : ShadowConnectivityManager() {
    @Implementation
    override fun getActiveNetwork(): Network? = if (refuses) throw SecurityException("package does not belong to uid") else super.getActiveNetwork()

    companion object { @Volatile var refuses = false }
}

private var networkInUse: NetworkInfo? = null

/** The network the device was using goes away, and there is no other. */
internal fun goOffline(context: Context) {
    val connectivity = context.getSystemService(ConnectivityManager::class.java)
    val active = connectivity.activeNetwork!!
    networkInUse = connectivity.activeNetworkInfo
    shadowOf(connectivity).setActiveNetworkInfo(null)
    shadowOf(connectivity).networkCallbacks.toList().forEach { it.onLost(active) }
}

internal fun networkReturns(context: Context) {
    val connectivity = context.getSystemService(ConnectivityManager::class.java)
    shadowOf(connectivity).setActiveNetworkInfo(networkInUse)
    goOnline(context)
    shadowOf(connectivity).networkCallbacks.toList().forEach { it.onCapabilitiesChanged(connectivity.activeNetwork!!, online()) }
}

/** Robolectric starts with an active network that has no capabilities, which the governor reads as offline. */
internal fun goOnline(context: Context) {
    val connectivity = context.getSystemService(ConnectivityManager::class.java)
    shadowOf(connectivity).setNetworkCapabilities(connectivity.activeNetwork, online())
}

internal fun online(): NetworkCapabilities = ShadowNetworkCapabilities.newInstance().also {
    shadowOf(it).addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
}
