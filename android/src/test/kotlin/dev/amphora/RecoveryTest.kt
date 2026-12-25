package dev.amphora

import android.content.Context
import android.net.ConnectivityManager
import androidx.room.Room
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import dev.amphora.core.DefaultUploadEngine
import dev.amphora.core.EventEmitter
import dev.amphora.core.ReconcileReport
import dev.amphora.core.Reconciler
import dev.amphora.core.SourceResolver
import dev.amphora.governor.NetworkGovernor
import dev.amphora.governor.NetworkStatus
import dev.amphora.governor.SpaceAllocator
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.*
import dev.amphora.store.UploadDao
import dev.amphora.store.UploadDatabase
import dev.amphora.transport.HttpFailure
import dev.amphora.transport.TusTransport
import dev.amphora.work.UploadWorker
import java.io.File
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowNetwork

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
    private lateinit var storage: StorageGovernor
    private lateinit var transport: TusTransport
    private lateinit var network: NetworkGovernor
    private var token: suspend () -> String? = { null }
    private val server = FakeTusServer()
    private val content = ByteArray(300_000) { (it % 251).toByte() }

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        goOnline(context)
        database = Room.inMemoryDatabaseBuilder(context, UploadDatabase::class.java).allowMainThreadQueries().build()
        storage = StorageGovernor(context, SpaceAllocator { _, _ -> })
        transport = TusTransport(OkHttpClient(), tokenProvider = { token() })
        network = NetworkGovernor(context).also { it.start() }
        engine = DefaultUploadEngine(
            context, database.uploads(), transport, storage, network,
            SourceResolver(context), Silent,
        )
        reconciler = reconcilerOver(database.uploads())
    }

    private fun reconcilerOver(dao: UploadDao) = Reconciler(
        context, dao, transport, engine, storage,
            isOnline = { network.current() != NetworkStatus.UNAVAILABLE }, onRegistryRead = engine::openForCommands)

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

    /** The original may be gone. The copy is whole, or the row would not name it. */
    @Test
    fun aJobKilledAfterItsCopyWasMadeUploadsThatCopy() = runBlocking {
        insert("job", UploadState.RETRY_WAIT, uploadUrl = null)
        val copy = storage.finish(storage.reserve("job", content.size.toLong())).apply { writeBytes(content) }
        val dao = database.uploads()
        dao.update(dao.get("job")!!.copy(sourceKind = SourceKind.STAGED_COPY, sourceUri = "content://gone/1", stagedPath = copy.path))

        assertEquals(1, reconcile().recovered)
        assertEquals(SourceKind.STAGED_COPY, dao.get("job")!!.sourceKind)
        slice()

        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
        assertFalse(copy.exists())
    }

    /** The pause's row and the resume's are written in order; the pause's effects may still come last. */
    @Test
    fun aPausesCancelSparesTheWorkerOfALaterResume() = runBlocking {
        insert("job", UploadState.PAUSED)
        reconcile()
        val paused = database.uploads().get("job")!!
        engine.resume("job")
        assertEquals(1, queued())

        engine.runEffect(Effect.CancelWorker("job"), paused)
        assertEquals("the resume's worker", 1, queued())

        engine.pause("job")
        assertEquals(0, queued())
    }

    /** The worker is all that is left once the process has died, and it must be there for every gate. */
    @Test
    fun aBlockedJobKeepsAWorkerThatWatchesItsGate() = runBlocking {
        for (reason in BlockReason.entries) {
            val id = reason.name
            insert(id, UploadState.UPLOADING)
            engine.dispatch(id, UploadEvent.Blocked(reason))
            assertEquals(id, 1, queued(id))
            assertTrue("$id waits a while", delayOf(id) > 0)
        }
        val id = BlockReason.NETWORK_UNAVAILABLE.name
        goOffline(context)
        slice(id)
        assertEquals("still shut", UploadState.BLOCKED to 1, state(id) to queued(id))

        networkReturns(context)
        slice(id)
        assertEquals(UploadState.COMPLETED, state(id))
    }

    /** The process died between writing the row and queuing the worker. */
    @Test
    fun aLaunchThatFindsTheGateShutSuppliesAMissingWorker() = runBlocking {
        insert("job", UploadState.BLOCKED)
        database.uploads().let { it.update(it.get("job")!!.copy(blockReason = BlockReason.STORAGE_LOW)) }
        goOffline(context)
        reconcile()
        assertEquals(UploadState.BLOCKED to 1, state() to queued())
    }

    /** The worker's effects run after its row is written, and a pause and a resume can fit in between. */
    @Test
    fun aLateRetryDoesNotReplaceTheWorkerOfAResumedJob() = runBlocking {
        insert("job", UploadState.UPLOADING)
        engine.dispatch("job", UploadEvent.Pause)
        engine.dispatch("job", UploadEvent.Resume)
        val at = System.currentTimeMillis() + 256_000
        engine.runEffect(Effect.ScheduleRetry(at), database.uploads().get("job")!!)
        assertEquals(0L, delayOf("job"))
    }

    /** The job failed again since, and waits for another time. */
    @Test
    fun aLateRetryDoesNotReplaceTheWorkerOfANewerOne() = runBlocking {
        insert("job", UploadState.UPLOADING)
        engine.dispatch("job", UploadEvent.TransportError(ErrorClass.TRANSIENT, null))
        val worker = work("job").single().id
        val job = database.uploads().get("job")!!
        assertEquals(UploadState.RETRY_WAIT, job.state)

        engine.runEffect(Effect.ScheduleRetry(job.nextAttemptAt!! - 1), job)

        assertEquals(worker, work("job").single().id)
    }

    /** One of its workers looked too early; the other is right. */
    @Test
    fun aRetryLookedAtTooEarlyKeepsItsWorker() = runBlocking {
        insert("job", UploadState.UPLOADING)
        engine.dispatch("job", UploadEvent.TransportError(ErrorClass.TRANSIENT, null))
        val worker = work("job").single().id

        slice()

        assertEquals(UploadState.RETRY_WAIT to worker, state() to work("job").single().id)
    }

    @Test
    fun onlyABlockedJobWithoutAWorkerIsGivenOneToWatchItsGate() = runBlocking {
        insert("job", UploadState.UPLOADING)
        engine.keepWatchingGate("job")
        assertEquals("not blocked", 0, queued())

        engine.dispatch("job", UploadEvent.Blocked(BlockReason.STORAGE_LOW))
        val worker = work("job").single().id
        assertEquals("the system may never say that there is space", 15 * 60 * 1000L, delayOf("job"))
        engine.keepWatchingGate("job")
        assertEquals("has one", worker, work("job").single().id)
    }

    @Test
    fun aWorkerThatFindsTheGateShutLeavesAnother() = runBlocking {
        insert("job", UploadState.BLOCKED)
        goOffline(context)
        slice()
        assertEquals(1, queued())
    }

    /** By hand, at launch, or because the network came back: none of them waits out the gate's worker. */
    @Test
    fun aResumedJobDoesNotWaitForTheWorkerThatWatchedItsGate() = runBlocking {
        insert("job", UploadState.UPLOADING)
        engine.dispatch("job", UploadEvent.Blocked(BlockReason.STORAGE_LOW))

        reconcile()

        assertEquals(UploadState.UPLOADING, state())
        assertEquals(1, queued())
        assertEquals(0L, delayOf("job"))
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

    /** A server that is wrong is not a server that has the file. */
    @Test
    fun aLaunchDoesNotBelieveAnOffsetPastTheEnd() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.claimOnHead = content.size + 1L

        reconcile()

        val job = database.uploads().get("job")!!
        assertEquals(ErrorClass.PROTOCOL to UploadState.RETRY_WAIT, job.errorClass to job.state)
    }

    /** Another upload was given the same URL while the host was still fetching the token for this one's DELETE. */
    @Test
    fun aRemoteTakenOverWhileItsDeleteWaitsForATokenIsLeft() = runBlocking {
        insert("job", UploadState.PAUSED)
        reconcile()
        token = { if (database.uploads().get("other") == null) insert("other", UploadState.COMPLETED); null }

        engine.cancel("job")

        assertNotNull(database.uploads().get("other"))
        assertEquals(0, server.requests.count { it == "DELETE" })
        assertTrue(database.uploads().get("job")!!.remoteTerminated)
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
        goOffline(context)

        reconcile()

        val job = database.uploads().get("job")!!
        assertEquals(UploadState.BLOCKED, job.state)
        assertEquals(BlockReason.NETWORK_UNAVAILABLE, job.blockReason)
    }

    /** The host's pause lands after the row was read and before recovery claims the job. */
    @Test
    fun aPauseThatBeatsRecoveryStands() = runBlocking {
        insert("job", UploadState.UPLOADING)
        val real = database.uploads()
        var reads = 0
        reconcilerOver(object : UploadDao by real {
            // The one read recovery does of a single job is its re-read; the pause follows on its heels.
            override suspend fun get(id: String) = real.get(id).also { if (++reads == 1) engine.pause("job") }
        }).reconcile()

        assertEquals(UploadState.PAUSED, state())
        assertEquals("nothing asked of the server", emptyList<String>(), server.requests.toList())
    }

    @Test
    fun theGateLooksAtTheNetworkInUseAndNotAtTheLastReport() = runBlocking {
        insert("job", UploadState.UPLOADING)
        val callbacks = shadowOf(context.getSystemService(ConnectivityManager::class.java)).networkCallbacks
        // Late, or about another network than the one in use.
        callbacks.forEach { it.onLost(ShadowNetwork.newInstance(99)) }
        assertFalse(engine.isGateShut("job"))

        goOffline(context)
        callbacks.forEach { it.onCapabilitiesChanged(ShadowNetwork.newInstance(99), online()) }
        assertTrue(engine.isGateShut("job"))
    }

    /** With a network, waiting for one would be waiting for a change that never comes. */
    @Test
    fun aServerThatCannotBeReachedOnlineIsRetried() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.close()

        reconcile()

        assertEquals(UploadState.RETRY_WAIT, state())
    }

    @Test
    fun aSourceDeletedAfterItsLastByteLandedStillCompletes() = runBlocking {
        insert("job", UploadState.UPLOADING)
        server.storeUnanswered(content)
        assertTrue(File(context.filesDir, "source.bin").delete())

        reconcile()

        assertEquals(UploadState.COMPLETED, state())
    }

    @Test
    fun aSourceDeletedWithBytesStillOwedFails() = runBlocking {
        insert("job", UploadState.UPLOADING)
        assertTrue(File(context.filesDir, "source.bin").delete())

        assertEquals(1, reconcile().failed)

        assertEquals(ErrorClass.SOURCE_GONE, database.uploads().get("job")!!.errorClass)
    }

    @Test
    fun oneUnreadableJobDoesNotStopTheOthers() = runBlocking {
        insert("broken", UploadState.UPLOADING)
        insert("job", UploadState.UPLOADING)

        val real = database.uploads()
        val dao = object : UploadDao by real {
            override suspend fun get(id: String) = if (id == "broken") error("unreadable row") else real.get(id)
        }

        assertEquals(1, reconcilerOver(dao).reconcile().recovered)

        assertEquals(1, queued())
    }

    /** Resumed after the reconciler listed what was running, so it is on no list and has a live worker. */
    @Test
    fun aJobResumedWhileOthersAreRecoveredKeepsItsWorker() = runBlocking {
        insert("slow", UploadState.UPLOADING)
        insert("job", UploadState.PAUSED)
        var asked = false
        server.onRequest = {
            if (!asked) {
                asked = true
                runBlocking {
                    engine.resume("job")
                    val now = System.currentTimeMillis()
                    database.uploads().tryAcquireLease("job", "p", "p:1", expiresAt = now + 60_000, now = now)
                }
            }
        }

        reconcile()

        val job = database.uploads().get("job")!!
        assertEquals(UploadState.UPLOADING to "p:1", job.state to job.ownerToken)
        assertEquals("one HEAD, for the other job", 1, server.requests.count { it == "HEAD" })
    }

    /** A resume writes the row first and queues the worker second, and recovery can land in between. */
    @Test
    fun aJobBeingResumedIsLeftAloneBeforeItsWorkerIsQueued() = runBlocking {
        insert("slow", UploadState.UPLOADING)
        insert("job", UploadState.PAUSED)
        server.onRequest = {
            runBlocking { database.uploads().get("job")!!.let { database.uploads().update(it.copy(state = UploadState.UPLOADING)) } }
        }

        reconcile()

        assertEquals("one HEAD, for the other job", 1, server.requests.count { it == "HEAD" })
    }

    /** The same, for a job that ends in the state it was listed in. */
    @Test
    fun aJobPausedAndResumedWhileOthersAreRecoveredKeepsItsWorker() = runBlocking {
        insert("first", UploadState.UPLOADING)
        insert("second", UploadState.UPLOADING)
        var other: String? = null
        server.onRequest = {
            if (other == null) runBlocking {
                other = listOf("first", "second").single { id -> state(id) == UploadState.UPLOADING }
                engine.pause(other!!)
                engine.resume(other!!)
            }
        }

        reconcile()

        assertEquals(1, server.requests.count { it == "HEAD" })
    }

    /** Its own remote is still there, so it must not be marked as gone. */
    @Test
    fun aStrayRemoteIsDeletedWithoutForgettingTheJobsOwn() = runBlocking {
        insert("job", UploadState.UPLOADING)

        engine.dispatch("job", UploadEvent.RemoteCreated(server.endpoint + "two", null))

        assertEquals(listOf("DELETE"), server.requests.toList())
        val job = database.uploads().get("job")!!
        assertEquals(server.endpoint + "one", job.uploadUrl)
        assertFalse(job.remoteTerminated)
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

    /** The row names the next upload by then, so nothing else would remember the old one. */
    @Test
    fun aRetriedUploadsRemoteIsDeletedNextLaunchIfItCouldNotBeAtOnce() = runBlocking {
        insert("job", UploadState.FAILED)
        reconcile()     // commands wait for it
        server.failDeletesWith = 503
        engine.retry("job")
        assertEquals(null, database.uploads().get("job")!!.uploadUrl)
        assertEquals(listOf(server.endpoint + "one"), database.uploads().strayRemotes())

        server.failDeletesWith = null
        reconcile()
        reconcile()

        assertEquals(emptyList<String>(), database.uploads().strayRemotes())
        assertEquals("refused, then done, then not asked for again", 2, server.requests.count { it == "DELETE" })
    }

    @Test
    fun aRemoteTheRetryWasGivenAgainIsNotDeleted() = runBlocking {
        insert("job", UploadState.FAILED)
        reconcile()
        server.failDeletesWith = 503
        engine.retry("job")
        server.failDeletesWith = null

        slice()     // the server names an upload after its file, so this one has the old URL
        reconcile()

        assertEquals(UploadState.COMPLETED, state())
        assertEquals(server.endpoint + "one", database.uploads().get("job")!!.uploadUrl)
        assertEquals("only the retry's own", 1, server.requests.count { it == "DELETE" })
    }

    /** Canceled with no network, then the same file picked again. */
    @Test
    fun aCanceledUploadsRemoteIsNotDeletedOnceAnotherUploadHasIt() = runBlocking {
        insert("job", UploadState.CANCELED)
        insert("again", UploadState.PREPARING, uploadUrl = null)
        slice("again")
        assertEquals(UploadState.COMPLETED, state("again"))

        reconcile()

        assertEquals(0, server.requests.count { it == "DELETE" })
        assertTrue("nothing is left to ask for", database.uploads().get("job")!!.remoteTerminated)
    }

    /** The failed job will never use its remote again, so it must not keep the canceled one's alive. */
    @Test
    fun aCanceledUploadsRemoteIsDeletedThoughAFailedOneNamesIt() = runBlocking {
        insert("failed", UploadState.FAILED)
        insert("job", UploadState.PAUSED)
        reconcile()

        engine.cancel("job")

        assertEquals(listOf("DELETE"), server.requests.toList())
    }

    /** It answered the HEAD, so it exists, and the row is about to forget it. */
    @Test
    fun anUploadTheServerLostBytesOfExpiresAndIsDeleted() = runBlocking {
        insert("job", UploadState.UPLOADING, serverOffset = 500)

        assertEquals(1, reconciler.reconcile().expired)
        assertEquals(UploadState.EXPIRED, state())
        assertEquals(listOf(server.endpoint + "one"), database.uploads().strayRemotes())
        assertEquals("the launch does not wait for it", listOf("HEAD"), server.requests.toList())

        reconciler.deleteRemotes()
        assertEquals(listOf("HEAD", "DELETE"), server.requests.toList())
        assertEquals(emptyList<String>(), database.uploads().strayRemotes())
    }

    /** One slow token refresh must not cost the other jobs their recovery. */
    @Test
    fun aTokenProviderThatTimesOutDoesNotEndTheLaunch() = runBlocking {
        insert("first", UploadState.UPLOADING)
        insert("second", UploadState.UPLOADING)
        token = { token = { null }; withTimeout(1) { awaitCancellation() } }

        reconcile()

        assertEquals(1, server.requests.count { it == "HEAD" })
        assertEquals(emptyList<String>(), listOf("first", "second").filter { state(it) == UploadState.RECOVERING })
    }

    /** tusd holds an upload's lock briefly after cutting a PATCH off. */
    @Test
    fun aLockedUploadIsWorthAnotherAttempt() =
        assertSame(ErrorClass.TRANSIENT, TusTransport(OkHttpClient()).classify(HttpFailure(423, "HEAD failed")))

    private suspend fun reconcile(): ReconcileReport = reconciler.reconcile().also { reconciler.deleteRemotes() }
    private suspend fun slice(id: String = "job") = engine.runSlice(id, "test", Long.MAX_VALUE, Long.MAX_VALUE)
    private suspend fun state(id: String = "job") = database.uploads().get(id)!!.state
    private fun work(id: String) =
        WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(id)).get().filter { !it.state.isFinished }
    private fun queued(id: String = "job") = work(id).size
    private fun delayOf(id: String) = work(id).single().initialDelayMillis

    private suspend fun insert(
        id: String, state: UploadState, uploadUrl: String? = server.endpoint + "one", serverOffset: Long = 0,
    ) {
        val source = File(context.filesDir, "source.bin")
        if (!source.exists()) source.writeBytes(content)
        val uri = source.toURI().toString()
        database.uploads().insert(
            UploadJob(
                id = id, sourceKind = SourceKind.FILE, sourceUri = uri, sizeBytes = content.size.toLong(),
                contentType = "application/octet-stream", fingerprint = SourceResolver(context).probe(uri).fingerprint,
                endpoint = server.endpoint, uploadUrl = uploadUrl, state = state, serverOffset = serverOffset,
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
