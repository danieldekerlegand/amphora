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
import dev.amphora.governor.NetworkGovernor
import dev.amphora.governor.SpaceAllocator
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.*
import dev.amphora.store.UploadDatabase
import dev.amphora.transport.HttpFailure
import dev.amphora.transport.TusTransport
import dev.amphora.work.UploadWorker
import java.io.File
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * What a launch finds after the previous process died, run through the real reconciler, engine and
 * state machine. persistence-and-recovery.md §5 is the algorithm; each test is one of its branches.
 *
 * [ReconcilerAdoptTest] uses a recording engine to ask what the reconciler *sends*. That cannot show
 * whether the machine accepts it, and for step 4b it did not.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class RecoveryTest {

    private lateinit var context: Context
    private lateinit var database: UploadDatabase
    private lateinit var engine: DefaultUploadEngine
    private lateinit var reconciler: Reconciler
    private val server = FakeTusServer()
    private val content = ByteArray(300_000) { (it % 251).toByte() }

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        goOnline(context)
        database = Room.inMemoryDatabaseBuilder(context, UploadDatabase::class.java).allowMainThreadQueries().build()
        val storage = StorageGovernor(context, SpaceAllocator { _, _ -> })
        val transport = TusTransport(OkHttpClient())
        engine = DefaultUploadEngine(
            context, database.uploads(), transport, storage, NetworkGovernor(context).also { it.start() },
            SourceResolver(context), Silent,
        )
        reconciler = Reconciler(context, database.uploads(), transport, engine, storage, onRegistryRead = engine::openForCommands)
    }

    @After
    fun tearDown() {
        database.close()
        server.close()
    }

    /** Step 4b. */
    @Test
    fun aJobKilledBeforeItsRemoteExistedStartsAgain() = runBlocking {
        insert("job", UploadState.CREATING, uploadUrl = null)

        assertEquals(1, reconcile().recovered)

        assertEquals(UploadState.PENDING, state())
        assertEquals("with a worker to run it", 1, queued())
        slice()
        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
    }

    /** Step 4d. */
    @Test
    fun aJobWithBytesLeftToSendContinues() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.storeUnanswered(content.copyOf(100_000))

        assertEquals(1, reconcile().recovered)

        assertEquals(UploadState.UPLOADING, state())
        assertEquals(1, queued())
        slice()
        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
    }

    @Test
    fun aJobWhoseLastByteHadLandedIsCompleted() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.storeUnanswered(content)

        reconcile()

        assertEquals(UploadState.COMPLETED, state())
    }

    @Test
    fun aRemoteTheServerForgotIsExpiredNotBlamedOnTheNetwork() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.failHeadsWith = 404

        assertEquals(1, reconcile().expired)
        assertEquals(UploadState.EXPIRED, state())
    }

    @Test
    fun aServerErrorAtLaunchIsRetried() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.failHeadsWith = 503

        reconcile()

        assertEquals(UploadState.RETRY_WAIT, state())
        assertEquals(1, queued())
    }

    @Test
    fun anOfflineLaunchBlocksTheJobAndKeepsIt() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.close()

        reconcile()

        val job = database.uploads().get("job")!!
        assertEquals(UploadState.BLOCKED, job.state)
        assertEquals(BlockReason.NETWORK_UNAVAILABLE, job.blockReason)
    }

    /** Recovering it would put it where `retry()` is ignored. */
    @Test
    fun anExpiredJobWaitsForTheUser() = runBlocking {
        insert("job", UploadState.EXPIRED, uploadUrl = null)

        reconcile()
        assertEquals(UploadState.EXPIRED, state())

        engine.retry("job")
        assertEquals(UploadState.PENDING, state())
    }

    @Test
    fun aJobPausedWhileOthersAreRecoveredStaysPaused() = runBlocking {
        insert("first", UploadState.UPLOADING)
        insert("second", UploadState.UPLOADING)
        // Whichever is asked about first, the user pauses the other meanwhile.
        var paused: String? = null
        server.onRequest = {
            if (paused == null) runBlocking {
                paused = listOf("first", "second").single { id -> state(id) == UploadState.UPLOADING }
                engine.pause(paused!!)
            }
        }

        reconcile()

        assertEquals(UploadState.PAUSED, state(paused!!))
    }

    @Test
    fun aDeleteTheServerRefusesIsAskedAgainNextLaunch() = runBlocking {
        insert("job", UploadState.CANCELED)
        server.failDeletesWith = 500
        reconcile()
        assertFalse(database.uploads().get("job")!!.remoteTerminated)

        server.failDeletesWith = null
        reconcile()
        assertTrue(database.uploads().get("job")!!.remoteTerminated)
    }

    @Test
    fun aRecoveryThatFailsIsReportedNotAwaitedForever() = runBlocking {
        val broken = IllegalStateException("registry unreadable")
        engine.failReady(broken)

        val seen = runCatching { engine.awaitReady() }.exceptionOrNull()
        assertTrue("$seen", seen === broken || seen?.cause === broken)
    }

    /** tusd holds an upload's lock briefly after cutting a PATCH off. */
    @Test
    fun aLockedUploadIsWorthAnotherAttempt() =
        assertSame(ErrorClass.TRANSIENT, TusTransport(OkHttpClient()).classify(HttpFailure(423, "HEAD failed")))

    private suspend fun reconcile(): ReconcileReport = reconciler.reconcile()
    private suspend fun slice() = engine.runSlice("job", "test", Long.MAX_VALUE, Long.MAX_VALUE)
    private suspend fun state(id: String = "job") = database.uploads().get(id)!!.state
    private fun queued() = WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag("job")).get()
        .count { !it.state.isFinished }

    private suspend fun insert(id: String, state: UploadState, uploadUrl: String? = server.endpoint + "one") {
        val source = File(context.filesDir, "source.bin")
        if (!source.exists()) source.writeBytes(content)
        val uri = source.toURI().toString()
        database.uploads().insert(
            UploadJob(
                id = id, sourceKind = SourceKind.FILE, sourceUri = uri, sizeBytes = content.size.toLong(),
                contentType = "application/octet-stream", fingerprint = SourceResolver(context).probe(uri).fingerprint,
                endpoint = server.endpoint, uploadUrl = uploadUrl, state = state,
                remoteTerminated = uploadUrl == null, createdAt = 1, updatedAt = 1,
            ),
        )
    }

    private object Silent : EventEmitter {
        override fun stateChanged(job: UploadJob) = Unit
        override fun progress(jobId: String, bytesTransferred: Long, total: Long) = Unit
        override fun flush(jobId: String) = Unit
    }
}
