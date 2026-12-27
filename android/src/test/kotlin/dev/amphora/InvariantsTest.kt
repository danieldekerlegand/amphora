package dev.amphora

import org.robolectric.Shadows.shadowOf
import android.net.ConnectivityManager
import android.content.Context
import androidx.room.Room
import androidx.work.ListenableWorker
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import androidx.work.workDataOf
import dev.amphora.core.CoalescingEmitter
import dev.amphora.core.ContentSource
import dev.amphora.core.DefaultUploadEngine
import dev.amphora.core.EventEmitter
import dev.amphora.core.Reconciler
import dev.amphora.core.SeekableSource
import dev.amphora.core.SourceResolver
import dev.amphora.governor.NetworkGovernor
import dev.amphora.governor.SpaceAllocator
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.*
import dev.amphora.store.UploadDao
import dev.amphora.store.UploadDatabase
import dev.amphora.transport.TusTransport
import dev.amphora.work.UploadWorker
import java.nio.ByteBuffer
import java.io.FileOutputStream
import kotlinx.coroutines.CoroutineScope
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.Job
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.yield
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * The invariants of state-machine.md §4 that `reduce` alone cannot show: they are about what was
 * already durable when a request reached the server, what was still on disk, and who else was running.
 *
 * `vectors.json` owns I1, I4, I6 and I7. This suite owns I2, I3, I5, I8 and I9 for this port.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class InvariantsTest {

    private lateinit var context: Context
    private lateinit var database: UploadDatabase
    private lateinit var storage: StorageGovernor
    private lateinit var engine: DefaultUploadEngine
    private val server = FakeTusServer()
    private val content = ByteArray(300_000) { (it % 251).toByte() }
    private val events = CopyOnWriteArrayList<String>()

    private var openSeekable: (String) -> SeekableSource =
        { throw SourceResolver.NonSeekableSourceException(it, IOException("ESPIPE")) }
    private var openStream: () -> InputStream = { ByteArrayInputStream(content) }

    private var onFlush: () -> Unit = {}
    private var statedSize = content.size.toLong()

    private val recorder = object : EventEmitter {
        override fun stateChanged(job: UploadJob) { events += job.state.name }
        override fun progress(jobId: String, bytesTransferred: Long, total: Long) {
            events += "$bytesTransferred"
            onProgress(bytesTransferred)
        }
        override fun flush(jobId: String) { events += "flush" }
    }
    private var onProgress: (Long) -> Unit = {}

    /** A provider that, unless a test says otherwise, hands out a stream and refuses to seek, so the engine has to stage a copy. */
    private val provider = object : ContentSource {
        override fun openSeekable(uri: String): SeekableSource = this@InvariantsTest.openSeekable(uri)
        override fun openStream(uri: String): InputStream = this@InvariantsTest.openStream()
        override fun describe(uri: String) = ContentSource.Description(statedSize, uri)
    }

    @Before
    fun setUp() {
        context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        goOnline(context)
        database = Room.inMemoryDatabaseBuilder(context, UploadDatabase::class.java).allowMainThreadQueries().build()
        storage = StorageGovernor(context, SpaceAllocator { _, _ -> })
        engine = engineOver(database.uploads())
    }

    private fun engineOver(dao: UploadDao) = DefaultUploadEngine(
        context, dao, TusTransport(OkHttpClient()), storage,
        NetworkGovernor(context).also { it.start() }, SourceResolver(context, provider, flush = { onFlush() }), recorder,
    ).also { it.openForCommands() }

    @After
    fun tearDown() {
        server.onRequest = {}
        UploadWorker.leaseRenewalMs = 30_000
        AmphoraGraph.reset()
        database.close()
        server.close()
    }

    /** `row-01-enqueue` is the one vector `reduce` cannot run, because the job does not exist yet. */
    @Test
    fun row01EnqueueInsertsAPendingJob() = runBlocking {
        engine.enqueue(UploadRequest(sourceFile().toURI().toString(), server.endpoint, "a/b"))

        val rows = ConformanceVectors.load().getJSONArray("vectors")
        val row = (0 until rows.length()).map(rows::getJSONObject).single { it.getString("id") == "row-01-enqueue" }
        assertEquals(row.getJSONObject("expect").getString("state"), events.first())
        assertEquals("the row states nothing else", 1, row.getJSONObject("expect").length())
    }

    @Test
    fun i2AndI3TheUploadUrlIsDurableBeforeAnyByteMoves() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val seen = CopyOnWriteArrayList<Pair<String, UploadJob?>>()
        server.onRequest = { method -> seen += method to runBlocking { database.uploads().get("job") } }

        slice()

        assertEquals(listOf("POST", "HEAD", "PATCH"), seen.map { it.first })
        assertEquals("no remote before it is created", null, seen[0].second!!.uploadUrl)
        for ((method, row) in seen.drop(1)) {
            assertEquals("$method arrived before its URL was stored", server.endpoint + "one", row!!.uploadUrl)
            assertFalse("$method: a stored remote must be marked for cleanup", row.remoteTerminated)
        }
    }

    @Test
    fun i5TheStagedCopyIsHeldUntilTheUploadIsDone() = runBlocking {
        insertStaged()
        val held = CopyOnWriteArrayList<Pair<String, Long>>()
        server.onRequest = { method -> held += method to staged().sumOf(File::length) }

        slice()

        val size = content.size.toLong()
        assertEquals(listOf("POST" to size, "HEAD" to size, "PATCH" to size), held.toList())
        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
        assertEquals("released on completion", emptyList<File>(), staged())
    }

    @Test
    fun i5TheStagedCopyIsReleasedOnFailureAndCancellation() = runBlocking {
        insertStaged()
        server.failCreatesWith += 413
        slice()
        assertEquals(UploadState.FAILED, state())
        assertEquals("released on failure", emptyList<File>(), staged())

        insertStaged("canceled")
        server.failPatchesWith += 503
        slice("canceled")
        assertEquals("held while waiting to retry", 1, staged().size)
        engine.cancel("canceled")
        assertEquals("released on cancellation", emptyList<File>(), staged())
    }

    /** The copy has no path in the row until it is complete, and cleanup runs while workers do. */
    @Test
    fun i5LaunchCleanupSparesACopyInProgressAndTakesTheRest() = runBlocking {
        insertStaged()
        val leftover = File(storage.stagingDir(), "gone.part").apply { writeText("x") }
        openStream = {
            val report = runBlocking {
                Reconciler(context, database.uploads(), TusTransport(OkHttpClient()), engine, storage, { true }).reconcile()
            }
            assertEquals(1, report.orphanedFilesRemoved)
            ByteArrayInputStream(content)
        }
        UploadWorker.enqueue(context, database.uploads().get("job")!!)

        slice()

        assertFalse("a file no job owns is reclaimed", leftover.exists())
        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
    }

    @Test
    fun i5LaunchCleanupSparesACopyBegunWhileItWasReading() = runBlocking {
        val real = database.uploads()
        var reads = 0
        // A job that appears after the launch has read which ones there are must not lose its file.
        val dao = object : UploadDao by real {
            override suspend fun unfinished() = real.unfinished().also {
                if (++reads == 1) { insertStaged("late"); storage.reserve("late", 1) }
            }
        }

        Reconciler(context, dao, TusTransport(OkHttpClient()), engine, storage, { true }).reconcile()

        assertEquals(1, reads)
        assertEquals(listOf("late.copying"), staged().map(File::getName))
    }

    /** A copy that outlived its worker would hold the lease with nobody left to finish the job. */
    @Test
    fun aStoppedWorkerStopsCopying() = runBlocking {
        insertStaged()
        var reads = 0
        val running = async(Dispatchers.IO, start = CoroutineStart.LAZY) { slice() }
        openStream = {
            object : InputStream() {
                override fun read() = error("read in bulk")
                override fun read(into: ByteArray, at: Int, length: Int): Int {
                    if (++reads == 1) running.cancel()
                    return if (reads > 1_000) -1 else 1
                }
            }
        }

        running.join()

        assertEquals("reads after the stop", 1, reads)
        assertEquals("stopping is not a failure", UploadState.PREPARING, state())
        assertEquals("a half-made copy does not pass for a whole one", listOf("job.half"), staged().map { it.name })
        engine.cancel("job")
        assertEquals("and goes with its job", emptyList<File>(), staged())
    }

    /** Without a foreground service Android stops a worker after ten minutes, and the next has no more than that. */
    @Test
    fun aStoppedCopyIsContinuedByTheNextWorker() = runBlocking {
        insertStaged()
        val half = content.size / 2
        val flushed = mutableListOf<Pair<String, Long>>()
        onFlush = { flushed += staged().single().run { name to length() } }
        sliceStoppedAfter(content, half)
        assertArrayEquals(content.copyOf(half), staged().single().readBytes())
        assertEquals("on disk before its name says that it is real", listOf("job.copying" to half.toLong()), flushed)

        sliceStoppedAfter(content, 10)
        assertArrayEquals("no worker loses what another copied", content.copyOf(half), staged().single().readBytes())

        openStream = { ByteArrayInputStream(content) }
        slice()

        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
        assertEquals(emptyList<File>(), staged())
    }

    /** An edit that keeps the size, which a provider need not report, or a power cut that left zeros. */
    @Test
    fun aCopyIsNeverMadeOfTwoVersionsOfItsSource() = runBlocking {
        insertStaged()
        val edited = content.copyOf().also { it[content.size / 4] = (it[content.size / 4] + 1).toByte() }
        sliceStoppedAfter(content, content.size / 2)

        sliceStoppedAfter(edited, content.size / 3)
        assertArrayEquals("nothing of the old one is kept past the edit", edited.copyOf(content.size / 3), staged().single().readBytes())
        openStream = { ByteArrayInputStream(edited) }
        slice()

        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(edited, server.bytes)
    }

    /** A cloud provider can take seconds to open a file, and nothing interrupts it. */
    @Test
    fun aCopyWhoseJobEndsAsItOpensLeavesNothing() = runBlocking {
        for (removed in listOf(false, true)) {
            val id = "job $removed"
            insert(id, SourceKind.CONTENT_URI, "content://test/$id")
            val running = async(Dispatchers.IO, start = CoroutineStart.LAZY) { engine.runSlice(id, "test:1", Long.MAX_VALUE, Long.MAX_VALUE) }
            openStream = {
                runBlocking { engine.cancel(id); if (removed) engine.remove(id) }
                running.cancel()
                ByteArrayInputStream(content)
            }
            running.join()
            assertEquals("removed: $removed", emptyList<File>(), staged())
        }
    }

    /** A stopped worker has seconds, which are not enough to write out gigabytes. */
    @Test
    fun aLongCopyIsFlushedOnTheWay() = runBlocking {
        insertStaged()
        val usual = SourceResolver.flushEvery
        var flushes = 0
        onFlush = { flushes++ }
        openStream = {
            object : ByteArrayInputStream(content) {
                override fun read(into: ByteArray, at: Int, length: Int): Int = super.read(into, at, minOf(length, content.size / 10))
            }
        }
        try {
            SourceResolver.flushEvery = content.size / 4L
            slice()
        } finally {
            SourceResolver.flushEvery = usual
        }
        assertEquals(UploadState.COMPLETED, state())
        assertEquals("three times on the way, and at the end", 4, flushes)
    }

    @Test
    fun aFullDiskCostsNoCopiedBytes() = runBlocking {
        var full = false
        storage = StorageGovernor(context, SpaceAllocator { fd, bytes ->
            if (full) { FileOutputStream(fd).channel.write(ByteBuffer.allocate(1), bytes); throw IOException("ENOSPC") }
        })
        engine = engineOver(database.uploads())
        insertStaged()
        val half = content.size / 2
        sliceStoppedAfter(content, half)
        full = true
        openStream = { ByteArrayInputStream(content) }
        slice()
        assertEquals(UploadState.BLOCKED, state())
        assertArrayEquals(content.copyOf(half), staged().single { it.name == "job.half" }.readBytes())
        full = false
        slice()
        assertEquals(UploadState.COMPLETED to 0, state() to staged().size)
        assertArrayEquals(content, server.bytes)
    }

    @Test
    fun aSourceThatBreaksOffAfterItsJobEndedLeavesNothing() = runBlocking {
        insertStaged()
        openStream = {
            runBlocking { engine.cancel("job") }
            object : ByteArrayInputStream(content.copyOf(1_000)) {
                override fun read(into: ByteArray, at: Int, length: Int): Int =
                    super.read(into, at, length).also { if (it < 0) throw IOException("offline") }
            }
        }
        slice()
        assertEquals(UploadState.CANCELED to 0, state() to staged().size)
    }

    @Test
    fun aFullDiskKeepsNothingOfAJobThatEnded() = runBlocking {
        var full = false
        var worker: Job? = null
        storage = StorageGovernor(context, SpaceAllocator { _, _ ->
            if (full) { runBlocking { engine.cancel("job") }; worker!!.cancel(); throw IOException("ENOSPC") }
        })
        engine = engineOver(database.uploads())
        insertStaged()
        sliceStoppedAfter(content, content.size / 2)
        full = true
        openStream = { ByteArrayInputStream(content) }
        worker = launch(start = CoroutineStart.LAZY) { slice() }
        worker.join()
        assertEquals(UploadState.CANCELED to 0, state() to staged().size)
    }

    /** The row of a copy that got lost names it already. Killed while making it again, a full-length file must not be it. */
    @Test
    fun aCopyBeingMadeAgainIsNotTakenForTheWholeOne() = runBlocking {
        for (kept in listOf(null, 1_000)) {
            val id = "job $kept"
            insertStaged(id)
            val named = storage.stagingDir().resolve("$id.part")
            if (kept != null) named.writeBytes(content.copyOf(kept))
            val dao = database.uploads()
            dao.update(dao.get(id)!!.copy(state = UploadState.CREATING, sourceKind = SourceKind.STAGED_COPY, stagedPath = named.path))
            openStream = {
                object : ByteArrayInputStream(content) {
                    override fun read(into: ByteArray, at: Int, length: Int): Int {
                        assertFalse("half made, under the name of the whole one", named.exists())
                        return super.read(into, at, 100_000)
                    }
                }
            }
            server.reset()
            slice(id)
            assertEquals(UploadState.COMPLETED, state(id))
            assertArrayEquals(content, server.bytes)
        }
    }

    @Test
    fun aSourceThatBreaksOffLosesNoCopiedBytes() = runBlocking {
        insertStaged()
        val half = content.size / 2
        openStream = {
            object : ByteArrayInputStream(content.copyOf(half)) {
                override fun read(into: ByteArray, at: Int, length: Int): Int =
                    super.read(into, at, length).also { if (it < 0) throw IOException("offline") }
            }
        }
        slice()
        assertEquals(UploadState.RETRY_WAIT, state())
        assertArrayEquals(content.copyOf(half), staged().single().readBytes())
        engine.retry("job")
        openStream = { throw IOException("offline") }
        slice()
        assertArrayEquals("nor one that does not open", content.copyOf(half), staged().single().readBytes())
    }

    @Test
    fun aHalfCopyOfASourceThatNeedsNoneAnyMoreIsDeleted() = runBlocking {
        insertStaged()
        sliceStoppedAfter(content, content.size / 2)
        openSeekable = { SeekableSource.fromFile(sourceFile()) }
        var left = -1
        server.onRequest = { if (it == "POST") left = staged().size }
        slice()
        assertEquals(UploadState.COMPLETED to 0, state() to left)
    }

    /** Where the file system cannot reserve space, Android sets the file's length instead, also to a smaller one. */
    @Test
    fun aHalfCopyLongerThanTheProviderSaidIsNotCutShort() = runBlocking {
        storage = StorageGovernor(context, SpaceAllocator { fd, bytes -> FileOutputStream(fd).channel.let { if (it.size() > bytes) it.truncate(bytes) } })
        engine = engineOver(database.uploads())
        insertStaged()
        database.uploads().let { it.update(it.get("job")!!.copy(sizeBytes = 1_000)) }
        sliceStoppedAfter(content, content.size / 2)
        sliceStoppedAfter(content, 10)
        assertArrayEquals(content.copyOf(content.size / 2), staged().single().readBytes())
    }

    /** The system gives the file its full length when it reserves the space. */
    @Test
    fun aCopyIsAsLongAsWhatWasCopied() = runBlocking {
        storage = StorageGovernor(context, SpaceAllocator { fd, bytes ->
            FileOutputStream(fd).channel.write(ByteBuffer.allocate(1), bytes + 9)
        })
        engine = engineOver(database.uploads())
        insertStaged()
        openStream = { ByteArrayInputStream(content) }
        slice()
        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
    }

    private suspend fun CoroutineScope.sliceStoppedAfter(source: ByteArray, bytes: Int) {
        val running = async(Dispatchers.IO, start = CoroutineStart.LAZY) { slice() }
        openStream = {
            object : ByteArrayInputStream(source) {
                override fun read(into: ByteArray, at: Int, length: Int): Int = super.read(into, at, bytes).also { running.cancel() }
            }
        }
        running.join()
    }

    /**
     * A provider's read() cannot be interrupted, so a paused worker may be stuck in one for as long as
     * a cloud download takes. The resumed job's worker must wait for it: both copy to the same file.
     */
    @Test
    fun i8AResumedJobWaitsForThePausedCopyToStop() = runBlocking {
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        var streams = 0
        val reading = CountDownLatch(1)
        val release = CountDownLatch(1)
        openStream = {
            if (++streams > 1) ByteArrayInputStream(content) else object : ByteArrayInputStream(content) {
                override fun read(into: ByteArray, at: Int, length: Int): Int {
                    reading.countDown(); release.await(10, TimeUnit.SECONDS)
                    return super.read(into, at, length)
                }
            }
        }
        graph.dao.insert(job("job", SourceKind.CONTENT_URI, "content://test/job"))
        val real = engineOver(graph.dao)
        val first = async(Dispatchers.IO) { leased(graph) { real.runSlice("job", it, Long.MAX_VALUE, Long.MAX_VALUE) } }
        assertTrue(reading.await(10, TimeUnit.SECONDS))

        real.pause("job")
        first.cancel()
        real.resume("job")

        assertEquals("the stuck copy still owns the job", 0,
            graph.dao.tryAcquireLease("job", "test", "test:2", Long.MAX_VALUE, 1))
        release.countDown()
        first.join()
        leased(graph, "test:2") { real.runSlice("job", it, Long.MAX_VALUE, Long.MAX_VALUE) }
        assertEquals(UploadState.COMPLETED, graph.dao.get("job")!!.state)
        assertArrayEquals(content, server.bytes)
    }

    /** What UploadWorker does around a slice; the real one builds its own engine, without [provider]. */
    private suspend fun leased(graph: AmphoraGraph, token: String = "test:1", run: suspend (String) -> Unit) {
        assertEquals(1, graph.dao.tryAcquireLease("job", "test", token, Long.MAX_VALUE, 1))
        try { run(token) } finally { withContext(NonCancellable) { graph.dao.releaseLease("job", token) } }
    }

    /** The worker is not stopped at once, and the server's answer to HEAD can arrive after the pause. */
    @Test
    fun aWorkerWhoseJobWasPausedDuringHeadSendsNoBytes() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        server.onRequest = { if (it == "HEAD") runBlocking { engine.pause("job") } }

        slice()

        assertEquals(listOf("POST", "HEAD"), server.requests.toList())
        assertEquals(UploadState.PAUSED, state())
    }

    /** The row hears of the bytes when they stop. Before that a host is told, too. */
    @Test
    fun aPausedUploadSaysHowFarItGot() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        var shown = 0L
        server.onRequest = {
            if (it == "PATCH") runBlocking {
                shown = engine.withProgress(database.uploads().get("job")!!).bytesTransferred
                engine.pause("job")
            }
        }

        slice()

        val job = database.uploads().get("job")!!
        assertEquals(UploadState.PAUSED, job.state)
        assertTrue("$shown", shown > 0)
        assertEquals(shown, job.bytesTransferred)
        assertEquals("the server has not said so", 0L, job.serverOffset)
        val again = job.copy(state = UploadState.UPLOADING, bytesTransferred = 0)
        assertEquals("the next attempt starts with its own", 0L, engine.withProgress(again).bytesTransferred)
    }

    /** Its worker sends on for a moment, and here to the end. */
    @Test
    fun nothingIsHeardOfAPausedUploadThatItsRowDoesNotSay() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        var paused: UploadJob? = null
        onProgress = { if (paused == null) runBlocking { engine.pause("job"); paused = database.uploads().get("job") } }

        slice()

        val heard = events.mapNotNull { it.toLongOrNull() }
        assertTrue("$heard", paused!!.bytesTransferred in 1 until content.size)
        assertEquals("$heard", paused!!.bytesTransferred, heard.max())
        assertEquals(paused!!.bytesTransferred, database.uploads().get("job")!!.bytesTransferred)
    }

    @Test
    fun aPauseThatCannotBeStoredSilencesNothing() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val real = database.uploads()
        engine = engineOver(object : UploadDao by real {
            override suspend fun transition(job: UploadJob, strays: List<String>) {
                if (job.state == UploadState.PAUSED) throw IOException("ENOSPC")
                real.transition(job, strays)
            }
        })
        var refused = 0
        onProgress = { if (refused == 0) { refused++; assertTrue(runBlocking { runCatching { engine.pause("job") } }.isFailure) } }

        slice()

        assertEquals(1, refused)
        assertEquals("$events", listOf("262144", "300000"), events.filter { it.toLongOrNull() != null })
        assertEquals(UploadState.COMPLETED, state())
    }

    /** A stopped worker is out of the way in milliseconds; its successor should not sit out a recheck. */
    @Test
    fun i8AWorkerWaitsForAHolderThatIsJustLeaving() = runBlocking {
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        val process = UploadWorker.PROCESS
        graph.dao.insert(job("job", SourceKind.FILE, sourceFile().toURI().toString())
            .copy(ownerToken = "$process:old", leaseExpiresAt = Long.MAX_VALUE))
        val leaving = launch(Dispatchers.IO) { delay(300); graph.dao.releaseLease("job", "$process:old") }

        worker().doWork()

        leaving.join()
        assertEquals(UploadState.COMPLETED, graph.dao.get("job")!!.state)
    }

    /** The row being written was read earlier, so it may carry a lease that has since changed hands. */
    @Test
    fun i8WritingARowDoesNotUndoTheLease() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val dao = database.uploads()
        val stale = dao.get("job")!!
        dao.tryAcquireLease("job", "test", "test:1", 99, 1)

        dao.update(stale.copy(attemptCount = 3))

        val row = dao.get("job")!!
        assertEquals(Triple(3, "test:1", 99L), Triple(row.attemptCount, row.ownerToken, row.leaseExpiresAt))
    }

    @Test
    fun aRemoteCreatedWhileTheUserCancelsIsDeleted() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val running = async(Dispatchers.IO, start = CoroutineStart.LAZY) { slice() }
        server.onRequest = { if (it == "POST") { runBlocking { engine.cancel("job") }; running.cancel() } }

        running.join()

        assertEquals(listOf("POST", "DELETE"), server.requests.toList())
        assertEquals(UploadState.CANCELED, state())
        assertTrue(database.uploads().get("job")!!.remoteTerminated)
    }

    @Test
    fun aRemoteCreatedWhileTheUserPausesIsKept() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val running = async(Dispatchers.IO, start = CoroutineStart.LAZY) { slice() }
        server.onRequest = { if (it == "POST") { runBlocking { engine.pause("job") }; running.cancel() } }
        running.join()
        server.onRequest = {}
        assertEquals(UploadState.PAUSED, state())

        engine.resume("job")
        slice()

        assertEquals(UploadState.COMPLETED, state())
        assertEquals("one remote, used", listOf("POST", "HEAD", "PATCH"), server.requests.toList())
    }

    /** The worker is not stopped at once. Until it is, it must not send bytes for a job on hold. */
    @Test
    fun aWorkerWhoseJobWasPausedDuringCreationSendsNoBytes() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        server.onRequest = { if (it == "POST") runBlocking { engine.pause("job") } }

        slice()

        assertEquals(listOf("POST"), server.requests.toList())
        assertEquals(UploadState.PAUSED, state())
    }

    /** The pause makes the engine ignore the copy it has just finished, so nothing may be built on that copy. */
    @Test
    fun aPauseAsTheCopyEndsCreatesNoRemote() = runBlocking {
        insertStaged()
        openStream = {
            object : ByteArrayInputStream(content) {
                override fun read(into: ByteArray, at: Int, length: Int): Int =
                    super.read(into, at, length).also { if (it < 0) runBlocking { engine.pause("job") } }
            }
        }

        slice()
        assertEquals(UploadState.PAUSED, state())
        assertEquals("no remote for a paused job", emptyList<String>(), server.requests.toList())
        assertArrayEquals("what was copied is kept", content, staged().single { it.name == "job.half" }.readBytes())

        openStream = { ByteArrayInputStream(content) }
        engine.resume("job")
        slice()
        assertEquals(UploadState.COMPLETED, state())
    }

    /** A provider's `SIZE` column is a claim. Announcing it would leave the upload short of, or past, its end. */
    @Test
    fun aCopyOfAnotherSizeThanStatedIsUploadedWhole() = runBlocking {
        for (stated in listOf(content.size + 5L, content.size - 5L)) for (fingerprint in listOf(null, "host")) {
            statedSize = stated
            server.reset()
            val id = engine.enqueue(UploadRequest("content://test/$stated$fingerprint", server.endpoint, "a/b", fingerprint = fingerprint))
            server.failPatchesWith += 400
            slice(id)
            assertEquals(UploadState.FAILED, state(id))

            engine.retry(id)
            slice(id)

            assertEquals("$stated, $fingerprint", UploadState.COMPLETED, state(id))
            assertEquals(content.size.toLong(), database.uploads().get(id)!!.sizeBytes)
            assertEquals(List(2) { content.size.toLong() }, server.createdSizes.toList())
            assertArrayEquals(content, server.bytes)
        }
    }

    @Test
    fun aSourceThatHoldsMoreThanStatedIsUploadedWhole() = runBlocking {
        statedSize = content.size - 5L
        openSeekable = { SeekableSource.fromFile(sourceFile()) }
        val id = engine.enqueue(UploadRequest("content://test/a", server.endpoint, "a/b"))

        slice(id)

        assertEquals(UploadState.COMPLETED, state(id))
        assertEquals(content.size.toLong(), database.uploads().get(id)!!.sizeBytes)
        assertArrayEquals(content, server.bytes)
    }

    @Test
    fun aSourceThatHoldsLessThanStatedIsNotComplete() = runBlocking {
        statedSize = content.size + 5L
        openSeekable = { SeekableSource.fromFile(sourceFile()) }
        val id = engine.enqueue(UploadRequest("content://test/a", server.endpoint, "a/b", maxAttempts = 1))

        slice(id)

        assertEquals(UploadState.FAILED, state(id))
    }

    @Test
    fun aProviderThatLearnsTheRealSizeIsNotAnEdit() = runBlocking {
        for (fingerprint in listOf(null, "host")) {
            statedSize = content.size + 5L
            val id = engine.enqueue(UploadRequest("content://test/$fingerprint", server.endpoint, "a/b", fingerprint = fingerprint))
            server.failPatchesWith += 400
            slice(id)
            assertEquals(UploadState.FAILED, state(id))
            statedSize = content.size.toLong()
            engine.retry(id)
            slice(id)
            assertEquals("$fingerprint", UploadState.COMPLETED, state(id))

            server.failPatchesWith += 400
            val edited = engine.enqueue(UploadRequest("content://test/$fingerprint", server.endpoint, "a/b", fingerprint = fingerprint))
            slice(edited)
            statedSize = 7
            engine.retry(edited)
            slice(edited)
            assertEquals("a size nobody has seen is an edit", ErrorClass.SOURCE_GONE, database.uploads().get(edited)!!.errorClass)
        }
    }

    @Test
    fun aPipeThatEndsBeforeItsFirstByteIsAFailedAttempt() = runBlocking {
        insertStaged()
        openStream = { ByteArrayInputStream(ByteArray(0)) }
        slice()
        assertEquals(UploadState.RETRY_WAIT, state())
        assertEquals(emptyList<String>(), server.requests.toList())
    }

    /** A power cut leaves an unflushed copy at full length and empty, which nothing could tell from a good one. */
    @Test
    fun aCopyIsOnDiskBeforeTheRowNamesIt() = runBlocking {
        insertStaged()
        val seen = CopyOnWriteArrayList<Pair<Long, String?>>()
        onFlush = { runBlocking { seen += staged().single().length() to database.uploads().get("job")!!.stagedPath } }
        slice()
        assertEquals(listOf(content.size.toLong() to null), seen.toList())
        assertEquals(UploadState.COMPLETED, state())
    }

    @Test
    fun aHostsMaxAttemptsReachesTheMachine() = runBlocking {
        val id = engine.enqueue(UploadRequest(sourceFile().toURI().toString(), server.endpoint, "a/b", maxAttempts = 1))
        server.failPatchesWith += 503
        slice(id)
        assertEquals(UploadState.FAILED, state(id))
    }

    /** Killed while creating, and its copy remade at another size: the row and the remote must agree on it. */
    @Test
    fun aCopyRemadeWhileCreatingIsMeasuredAgain() = runBlocking {
        insertStaged()
        val dao = database.uploads()
        dao.update(dao.get("job")!!.copy(state = UploadState.CREATING, sizeBytes = content.size - 7L,
            sourceKind = SourceKind.STAGED_COPY, stagedPath = storage.stagingDir().resolve("job.part").path))
        statedSize = content.size - 7L
        dao.update(dao.get("job")!!.copy(fingerprint = SourceResolver(context, provider).probe("content://test/job").fingerprint))
        slice()
        assertEquals(UploadState.COMPLETED, state())
        assertEquals(listOf(content.size.toLong()), server.createdSizes.toList())
    }

    @Test
    fun aJobRefusedRoomForItsCopyWhileCreatingIsBlocked() = runBlocking {
        storage = StorageGovernor(context, SpaceAllocator { _, _ -> throw IOException("ENOSPC") })
        engine = engineOver(database.uploads())
        insertStaged()
        database.uploads().let { it.update(it.get("job")!!.copy(state = UploadState.CREATING)) }
        slice()
        assertEquals(UploadState.BLOCKED, state())
    }

    @Test
    fun aCopyThatIsMadeNeedsNoMoreRoom() = runBlocking {
        insertStaged()
        server.failPatchesWith += 503
        slice()
        assertEquals(UploadState.RETRY_WAIT, state())
        storage = StorageGovernor(context, SpaceAllocator { _, _ -> throw IOException("ENOSPC") })
        engine = engineOver(database.uploads())
        engine.dispatch("job", UploadEvent.DeadlineReached)
        slice()
        assertEquals(UploadState.COMPLETED, state())
    }

    /** Cut short, by a power cut say, or gone. The original can still stand in until the remote exists. */
    @Test
    fun aDamagedCopyIsMadeAgainOrNotUsed() = runBlocking {
        for (left in listOf(1_000L, null)) for (created in listOf(false, true)) {
            val id = "$left$created"
            insertStaged(id)
            val copy = storage.finish(storage.reserve(id, 1))
            if (left == null) copy.delete() else copy.writeBytes(content.copyOf(left.toInt()))
            val dao = database.uploads()
            dao.update(dao.get(id)!!.copy(
                sourceKind = SourceKind.STAGED_COPY, stagedPath = copy.path,
                state = if (created) UploadState.UPLOADING else UploadState.PREPARING,
                uploadUrl = if (created) server.endpoint + "one" else null,
            ))
            server.reset()
            slice(id)
            assertEquals(id, if (created) UploadState.FAILED else UploadState.COMPLETED, state(id))
            if (!created) assertArrayEquals(content, server.bytes)
        }
    }

    @Test
    fun aWorkerStoppedWhileAskingForTheOffsetRecordsNoFailure() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val running = async(Dispatchers.IO, start = CoroutineStart.LAZY) { slice() }
        server.onRequest = { if (it == "HEAD") running.cancel() }

        running.join()

        val job = database.uploads().get("job")!!
        assertEquals(UploadState.UPLOADING to 0, job.state to job.attemptCount)
    }

    /** Whoever watches the network has nobody to wake before the row says BLOCKED. */
    @Test
    fun aGateThatOpensAsTheJobIsBlockedIsNoticed() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val real = database.uploads()
        val connectivity = context.getSystemService(ConnectivityManager::class.java)
        val info = connectivity.activeNetworkInfo
        shadowOf(connectivity).setActiveNetworkInfo(null)
        val engine = engineOver(object : UploadDao by real {
            override suspend fun transition(job: UploadJob, strays: List<String>) {
                if (job.state == UploadState.BLOCKED) shadowOf(connectivity).setActiveNetworkInfo(info)
                real.transition(job, strays)
            }
        })

        engine.runSlice("job", "test:1", Long.MAX_VALUE, Long.MAX_VALUE)

        assertTrue("$events", "BLOCKED" in events)
        assertEquals(UploadState.PREPARING, state())
    }

    /** The host resumes and pauses again at once. What it hears last must be what is so. */
    @Test
    fun theHostHearsTheNewestStateLast() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        engine.pause("job")
        events.clear()
        val real = database.uploads()
        val reading = CompletableDeferred<Unit>()
        val engine = engineOver(object : UploadDao by real {
            override suspend fun get(id: String): UploadJob? {
                val row = real.get(id)
                // The first look after the resume is the one for the host. The pause gets ahead of it here.
                if (row?.state != UploadState.PAUSED && reading.complete(Unit)) delay(300)
                return row
            }
        })

        val resuming = launch(Dispatchers.IO) { engine.resume("job") }
        reading.await()
        engine.pause("job")
        resuming.join()

        assertEquals("PAUSED", events.last())
    }

    /** The row can be seen, and the job canceled, before `enqueue` has said that there is one. */
    @Test
    fun aJobCanceledWhileItIsEnqueuedIsLastHeardOfAsCanceled() = runBlocking {
        val real = database.uploads()
        lateinit var engine: DefaultUploadEngine
        engine = engineOver(object : UploadDao by real {
            override suspend fun insert(job: UploadJob) { real.insert(job); engine.cancel(job.id) }
        })

        engine.enqueue(UploadRequest(sourceFile().toURI().toString(), server.endpoint, "a/b"))

        assertEquals("CANCELED", events.last())
    }

    /** The app died between recording a failure and deleting the copy. The retry's copy has the same name. */
    @Test
    fun onlyAJobThatIsOverLosesItsCopy() = runBlocking {
        insertStaged()
        val dao = database.uploads()
        storage.reserve("job", 1)
        assertEquals(false, engine.releaseIfOver("job"))
        dao.update(dao.get("job")!!.copy(state = UploadState.FAILED))
        assertEquals(true, engine.releaseIfOver("job"))
        storage.reserve("nobody", 1)
        assertEquals(true, engine.releaseIfOver("nobody"))
    }

    @Test
    fun aJobCanceledWhileItsCopyIsRemadeLeavesNone() = runBlocking {
        insertStaged()
        val dao = database.uploads()
        val copy = storage.finish(storage.reserve("job", 1)).apply { writeBytes(byteArrayOf(1)) }
        dao.update(dao.get("job")!!.copy(state = UploadState.PREPARING, sourceKind = SourceKind.STAGED_COPY, stagedPath = copy.path))
        openStream = { runBlocking { engine.cancel("job") }; ByteArrayInputStream(content) }

        slice()

        assertEquals(UploadState.CANCELED, state())
        assertEquals(emptyList<File>(), staged())
    }

    @Test
    fun anEffectThatFailsDoesNotKeepTheHostFromHearing() = runBlocking {
        insert("job", SourceKind.FILE, sourceFile().toURI().toString())
        val real = database.uploads()
        var reads = 0
        val engine = engineOver(object : UploadDao by real {
            // The second is for the worker to cancel.
            override suspend fun get(id: String): UploadJob? = if (++reads == 2) throw IOException("disk") else real.get(id)
        })

        assertTrue(runCatching { engine.pause("job") }.exceptionOrNull() is IOException)
        assertEquals(listOf("PAUSED"), events.toList())
    }

    /** The host's scope ends just as the row lands, before anything has been queued for it. */
    @Test
    fun anEnqueueWhoseCallerGoesAwayStillStarts() = runBlocking {
        lateinit var caller: kotlinx.coroutines.Job
        val real = database.uploads()
        val engine = engineOver(object : UploadDao by real {
            override suspend fun insert(job: UploadJob) { real.insert(job); caller.cancel(); yield() }
        })
        caller = launch(Dispatchers.IO, start = CoroutineStart.LAZY) {
            engine.enqueue(UploadRequest(sourceFile().toURI().toString(), server.endpoint, "a/b"))
        }
        caller.join()

        val job = database.uploads().unfinished().single()
        assertEquals(UploadState.PREPARING, job.state)
        assertEquals(1, WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag(job.id)).get().size)
    }

    @Test
    fun aMissingSourceIsRefusedAtEnqueue() = runBlocking {
        val outcome = runCatching { engine.enqueue(UploadRequest("file:///nope/missing.bin", server.endpoint, "a/b")) }

        assertTrue("$outcome", outcome.exceptionOrNull() is FileNotFoundException)
        assertEquals(emptyList<UploadJob>(), database.uploads().unfinished())
    }

    /** A source that cannot be opened is a failed attempt. Left as an exception it strands the job. */
    @Test
    fun aSourceThatWillNotOpenIsRecordedAsAFailedAttempt() = runBlocking {
        val file = sourceFile()
        var opens = 0
        // Seekable when the engine decides whether to stage, refused when it comes to read.
        openSeekable = { if (opens++ == 0) SeekableSource.fromFile(file) else throw IOException("EACCES") }
        insertStaged()

        slice()

        assertEquals(UploadState.RETRY_WAIT, state())
    }

    /** Releasing the copy must not cost the user the upload: the original source is still there. */
    @Test
    fun aFailedStagedUploadCanBeRetried() = runBlocking {
        insertStaged()
        server.failCreatesWith += 413
        slice()
        assertEquals(UploadState.FAILED, state())

        engine.retry("job")
        slice()

        assertEquals(UploadState.COMPLETED, state())
        assertArrayEquals(content, server.bytes)
    }

    @Test
    fun i8ASecondWorkerDoesNotTouchAJobThatIsBeingTransferred() = runBlocking {
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        graph.dao.insert(job("job", SourceKind.FILE, sourceFile().toURI().toString()))
        val patching = CountDownLatch(1)
        val finish = CountDownLatch(1)
        server.onRequest = { if (it == "PATCH") { patching.countDown(); finish.await(10, TimeUnit.SECONDS) } }

        val first = async(Dispatchers.IO) { worker().doWork() }
        assertTrue("the first worker never reached PATCH", patching.await(10, TimeUnit.SECONDS))
        val before = server.requests.toList()

        assertEquals(ListenableWorker.Result.success(), worker().doWork())
        assertEquals("the second worker sent something", before, server.requests.toList())
        // The holder may be a stopped worker that will queue nothing, so the loser has to come back.
        val queued = WorkManager.getInstance(context).getWorkInfosByTag(UploadWorker.tag("job")).get()
        assertEquals(listOf(WorkInfo.State.ENQUEUED), queued.map { it.state })

        finish.countDown()
        first.await()
        assertEquals(UploadState.COMPLETED, graph.dao.get("job")!!.state)
        assertArrayEquals(content, server.bytes)
    }

    /**
     * The invariant where a host meets it: the graph's own listener, fed by a real worker. Robolectric's
     * clock stands still, so everything after the first event of a slice falls inside one interval.
     */
    @Test
    fun i9TheGraphDeliversCoalescedProgressAndFlushesEverySlice() = runBlocking {
        val large = ByteArray(1_500_000)
        val source = sourceFile().apply { writeBytes(large) }
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        graph.listeners += recorder
        graph.dao.insert(job("job", SourceKind.FILE, source.toURI().toString()).copy(sizeBytes = 1_500_000))
        server.acceptAtMost = 1_000_000

        worker().doWork()
        withTimeoutOrNull(5_000) { while ("flush" !in events) delay(5) }

        assertEquals("the last buffer is delivered although no state change follows it",
            listOf("PREPARING", "CREATING", "UPLOADING", "262144", "1500000", "flush"), events.toList())
    }

    @Test
    fun i8ALongSliceKeepsItsLeaseAlive() = runBlocking {
        UploadWorker.leaseRenewalMs = 20
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        graph.dao.insert(job("job", SourceKind.FILE, sourceFile().toURI().toString()))
        val patching = CountDownLatch(1)
        val finish = CountDownLatch(1)
        server.onRequest = { if (it == "PATCH") { patching.countDown(); finish.await(10, TimeUnit.SECONDS) } }
        val running = async(Dispatchers.IO) { worker().doWork() }
        assertTrue(patching.await(10, TimeUnit.SECONDS))

        val first = graph.dao.get("job")!!.leaseExpiresAt!!
        val renewed = withTimeoutOrNull(5_000) {
            while (graph.dao.get("job")!!.leaseExpiresAt!! <= first) delay(5)
        }

        finish.countDown()
        running.await()
        assertTrue("the lease was never extended", renewed != null)
    }

    /** Stopped, but still waiting for the server to say what it created. The job is not free yet. */
    @Test
    fun i8AStoppedWorkerKeepsItsLeaseAliveUntilItIsDone() = runBlocking {
        UploadWorker.leaseRenewalMs = 20
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        graph.dao.insert(job("job", SourceKind.FILE, sourceFile().toURI().toString()))
        val creating = CountDownLatch(1)
        val finish = CountDownLatch(1)
        server.onRequest = { if (it == "POST") { creating.countDown(); finish.await(10, TimeUnit.SECONDS) } }
        val running = async(Dispatchers.IO) { worker().doWork() }
        assertTrue(creating.await(10, TimeUnit.SECONDS))

        running.cancel()
        val atStop = graph.dao.get("job")!!.leaseExpiresAt!!
        val renewed = withTimeoutOrNull(5_000) {
            while (graph.dao.get("job")!!.leaseExpiresAt!! <= atStop + 40) delay(5)
        }

        finish.countDown()
        running.join()
        assertTrue("the lease was left to lapse", renewed != null)
        assertEquals(null, graph.dao.get("job")!!.ownerToken)
    }

    /** A full disk, say. Thrown out of the renewal it would reach no handler but the app's own crash. */
    @Test
    fun i8ARenewalThatFailsDoesNotCrashTheApp() = runBlocking {
        UploadWorker.leaseRenewalMs = 5
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        graph.dao.insert(job("job", SourceKind.FILE, sourceFile().toURI().toString()))
        graph.database.openHelper.writableDatabase.execSQL("""
            CREATE TRIGGER full BEFORE UPDATE OF leaseExpiresAt ON upload_job
            WHEN OLD.ownerToken = NEW.ownerToken AND OLD.leaseExpiresAt != NEW.leaseExpiresAt
            BEGIN SELECT RAISE(ABORT, 'disk full'); END""")
        server.onRequest = { if (it == "PATCH") Thread.sleep(200) }
        val crashes = CopyOnWriteArrayList<Throwable>()
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { _, error -> crashes += error }

        try { worker().doWork() } finally { Thread.setDefaultUncaughtExceptionHandler(previous) }

        assertEquals(emptyList<Throwable>(), crashes.toList())
        assertEquals(UploadState.COMPLETED, graph.dao.get("job")!!.state)
    }

    @Test
    fun aStoppedWorkerGivesUpItsLease() = runBlocking {
        val graph = AmphoraGraph.of(context)
        graph.uploader.ready()
        graph.dao.insert(job("job", SourceKind.FILE, sourceFile().toURI().toString()))
        val patching = CountDownLatch(1)
        val finish = CountDownLatch(1)
        server.onRequest = { if (it == "PATCH") { patching.countDown(); finish.await(10, TimeUnit.SECONDS) } }
        val running = async(Dispatchers.IO) { worker().doWork() }
        assertTrue(patching.await(10, TimeUnit.SECONDS))
        assertTrue("it holds a lease while it runs", graph.dao.get("job")!!.ownerToken != null)

        running.cancel()
        finish.countDown()
        running.join()

        val job = graph.dao.get("job")!!
        assertEquals(null, job.ownerToken)
        assertEquals("being stopped is not a failure of the upload", UploadState.UPLOADING to null, job.state to job.errorClass)
    }

    @Test
    fun i9ProgressIsHeldToOnePerSecondPerJobPlusAFlush() {
        var clock = 0L
        val emitter = CoalescingEmitter(recorder, now = { clock })

        for (step in 0..25) {
            clock = step * 100L
            emitter.progress("job", step.toLong(), 100)
        }
        assertEquals(listOf("0", "10", "20"), events.toList())

        emitter.flush("job")
        assertEquals("the flush delivers the newest value held", listOf("0", "10", "20", "25", "flush"), events.toList())
        emitter.flush("job")
        assertEquals("and only once", listOf("25", "flush", "flush"), events.takeLast(3))

        emitter.progress("other", 7, 100)
        assertEquals("jobs do not throttle each other", "7", events.last())
    }

    @Test
    fun i9StateChangesAreImmediateAndFollowTheBytesTheyEnd() {
        val emitter = CoalescingEmitter(recorder, now = { 0L })
        emitter.progress("job", 1, 100)
        emitter.progress("job", 100, 100)
        emitter.stateChanged(job("job", SourceKind.FILE, sourceFile().toURI().toString()).copy(state = UploadState.FINALIZING))

        assertEquals(listOf("1", "100", "FINALIZING"), events.toList())
    }

    private suspend fun slice(id: String = "job") = engine.runSlice(id, "test", Long.MAX_VALUE, Long.MAX_VALUE)
    private suspend fun state(id: String = "job") = database.uploads().get(id)!!.state
    private fun staged() = storage.stagingDir().listFiles().orEmpty().toList()

    private suspend fun insertStaged(id: String = "job") = insert(id, SourceKind.CONTENT_URI, "content://test/$id")
    private suspend fun insert(id: String, kind: SourceKind, uri: String) = database.uploads().insert(job(id, kind, uri))

    private fun job(id: String, kind: SourceKind, uri: String) = UploadJob(
        id = id, sourceKind = kind, sourceUri = uri, sizeBytes = content.size.toLong(),
        contentType = "application/octet-stream", fingerprint = SourceResolver(context, provider).probe(uri).fingerprint, endpoint = server.endpoint,
        createdAt = 1, updatedAt = 1,
    )

    private fun sourceFile() = File(context.filesDir, "source.bin").apply { writeBytes(content) }

    private fun worker() = TestListenableWorkerBuilder<UploadWorker>(context)
        .setInputData(workDataOf(UploadWorker.KEY_JOB_ID to "job")).build()
}
