package dev.amphora

import android.content.Context
import android.os.SystemClock
import androidx.annotation.VisibleForTesting
import androidx.room.Room
import dev.amphora.core.CoalescingEmitter
import dev.amphora.core.DefaultUploadEngine
import dev.amphora.core.EventEmitter
import dev.amphora.core.Reconciler
import dev.amphora.core.SourceResolver
import dev.amphora.governor.NetworkGovernor
import dev.amphora.governor.NetworkStatus
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.UploadJob
import dev.amphora.store.UploadDao
import dev.amphora.store.UploadDatabase
import dev.amphora.transport.TusTransport
import dev.amphora.work.UploadNotifications
import android.util.Log
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.atomic.AtomicReference

/**
 * The process-wide object graph shared by the public API and WorkManager workers.
 *
 * # Concurrency model
 *
 * Five kinds of caller run at once: the host, on any thread, the main one included; workers, on
 * `Dispatchers.Default`, of which one per job holds the lease and any other waits a moment for it, then
 * leaves; OkHttp's threads, which write the request and report its progress; [scope], which calls the
 * listeners, recovers jobs at launch, and then both deletes remotes left behind and watches the network
 * and the disk;
 * and the system, which calls the network callback on a thread of its own.
 *
 * What each job's state rests on, in this order:
 *
 * 1. **The row in Room is the only state.** Nothing that decides about a job is kept in memory between two
 *    events, because the process can end between them.
 * 2. **One mutex in the engine covers reading the row, reducing the event and writing the row**, for all jobs.
 *    Effects run after it is released, since some take as long as the network does, and a later event may
 *    overtake them. `CancelWorker`, `ScheduleRetry` and
 *    `ReleaseReservation` therefore take it again and look at the row first.
 *    `EnqueueWorker` does not: a worker too many finds a job that is not its to move, and stops. A transition
 *    and its effects are not cancelable, so a caller that goes away leaves no half of one.
 *    Four writes go past the mutex. Inserting a job, before which there is none to move. The lease, in
 *    statements of its own, which `UploadDao.update` reads again so as not to undo them. `remoteTerminated` at
 *    launch, for a canceled job, which no event moves. And striking a deleted remote off the list, then too.
 * 3. **A lease in the row, taken by one SQL statement, admits one worker per job** (I8). It is renewed until
 *    the worker is really out, which can be later than when it was canceled. The mutex does not do this: it is
 *    never held while bytes move.
 * 4. **Commands that need a worker wait until the reconciler has read which jobs were left over**, so it
 *    cannot take a new one for an orphan. It reads each row again before recovering it. When it runs again because
 *    a launch failed, commands are open, and that second look and the lease are what keeps the two apart.
 *
 * Shared mutable state outside the database:
 *
 * | State | Written by | Protected by |
 * |---|---|---|
 * | `instance` | first caller | `@Volatile`, and written under the companion's monitor |
 * | `tokenProvider` | host | `@Volatile` |
 * | `listeners` | host | `CopyOnWriteArraySet` |
 * | `registryRead` in the engine | [scope] | `CompletableDeferred` |
 * | `readySignal`, `launchAgain` in the engine | [scope]; whoever asks after a failed launch | a monitor of their own |
 * | `sent` in the engine | OkHttp's threads; whoever moves the job | `ConcurrentHashMap`; only a hint, so the last one wins |
 * | `last` in `NetworkGovernor` | network callback; whoever asks | `@Volatile`; only for when the system will not say |
 * | what `CoalescingEmitter` holds back | OkHttp's threads, workers, any dispatcher of an event | its own monitor |
 * | `events` | whoever the emitter runs for | `Channel`, read by one coroutine of [scope] |
 * | `untold` | whoever the emitter runs for | the emitter's monitor; what is inside is atomic |
 * | `bytesWritten` in a request body | OkHttp's thread | `@Volatile`, one writer |
 * | staged files, named after their job | the job's worker; whoever ends the job; recovery | see below |
 *
 * Only a worker with the lease writes a staged file. Deleting one needs no lease. Whoever ends a job deletes its
 * file under the mutex, if the job is still over, and recovery does the same with every file it finds.
 * (`DeleteStagedFile` does without, because a completed or canceled job never starts again.) A worker still
 * writing finds the job ended when it is done, and deletes again.
 *
 * Listeners are called by that one coroutine, one event at a time, and never with a lock held. States are put
 * in the channel under the engine's mutex, so they arrive in the order in which the job had them.
 */
class AmphoraGraph private constructor(context: Context) {
    private val appContext = context.applicationContext
    val clock = Clock()
    val database: UploadDatabase = Room.databaseBuilder(
        appContext, UploadDatabase::class.java, "amphora.db",
    ).build()
    val dao: UploadDao = database.uploads()
    val notifications = UploadNotifications(appContext)

    private val network = NetworkGovernor(appContext).also { it.start() }
    private val storage = StorageGovernor(appContext).also { it.start() }
    private val transport = TusTransport(OkHttpClient(), tokenProvider = { tokenProvider() })
    private val sources = SourceResolver(appContext)
    /** Who hears about uploads: a host, the React Native module, or both. */
    internal val listeners = CopyOnWriteArraySet<EventEmitter>()

    private val events = Channel<() -> Unit>(Channel.UNLIMITED)
    /**
     * For each job, the progress in [events] with no state behind it, or null inside once it was told. Newer
     * progress takes its place, so that a slow listener does not pile it up.
     */
    private val untold = HashMap<String, AtomicReference<Pair<Long, Long>?>>()

    /** Hears of each state and flush at once, on the thread that caused it. */
    @VisibleForTesting @Volatile internal var tap: EventEmitter? = null

    // Elapsed time, not the wall clock: a device whose clock is set back must not go quiet until it catches up.
    internal val emitter = CoalescingEmitter(object : EventEmitter {
        override fun stateChanged(job: UploadJob) {
            untold.remove(job.id)
            pass { it.stateChanged(job) }
        }

        override fun flush(jobId: String) = pass { it.flush(jobId) }
        override fun progress(jobId: String, bytesTransferred: Long, total: Long) {
            val newest = bytesTransferred to total
            if (untold[jobId]?.getAndUpdate { waiting -> if (waiting == null) null else newest } != null) return
            val slot = AtomicReference<Pair<Long, Long>?>(newest)
            untold[jobId] = slot
            events.trySend {
                val (bytes, size) = checkNotNull(slot.getAndSet(null))
                tellAll { it.progress(jobId, bytes, size) }
            }
        }

        private fun pass(event: (EventEmitter) -> Unit) {
            tap?.let(event)
            events.trySend { tellAll(event) }
        }
    }, SystemClock::elapsedRealtime)

    private fun tellAll(event: (EventEmitter) -> Unit) = listeners.forEach {
        try {
            event(it)
        } catch (error: Exception) {
            Log.e("Amphora", "a listener failed", error)
        }
    }

    val engine = DefaultUploadEngine(
        context = appContext,
        dao = dao,
        transport = transport,
        storage = storage,
        network = network,
        sources = sources,
        emitter = emitter,
        now = clock::now,
    )
    private val reconciler = Reconciler(
        context = appContext,
        dao = dao,
        transport = transport,
        engine = engine,
        storage = storage,
        isOnline = { network.current() != NetworkStatus.UNAVAILABLE },
        now = clock::now,
        onRegistryRead = engine::openForCommands,
    )
    val uploader = AmphoraUploader(appContext, dao, engine, reconciler, network, storage)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    init {
        // The one place listeners are called from. They hold nothing up but each other, whatever they do.
        scope.launch { for (event in events) event() }
        scope.launch {
            reconcile()
            launch {
                try {
                    reconciler.deleteRemotes()
                } catch (stopped: CancellationException) {
                    throw stopped
                } catch (error: Exception) {
                    Log.w("Amphora", "could not delete remotes left on the server", error)
                }
            }
            merge(network.changes.map { suspend { engine.networkChanged() } }, storage.freed.map { suspend { engine.spaceFreed() } }).collect { look ->
                try {
                    look()
                } catch (stopped: CancellationException) {
                    throw stopped
                } catch (error: Exception) {
                    Log.w("Amphora", "could not resume jobs waiting for a network or for space", error)
                }
            }
        }
    }

    private suspend fun reconcile() {
        try {
            engine.completeReady(reconciler.reconcile())
        } catch (error: Exception) {
            engine.failReady(error) { scope.launch { reconcile() } }
        }
    }

    class Clock {
        /** How far tests have moved time on, so that a backoff need not be sat through. */
        @VisibleForTesting @Volatile internal var ahead = 0L
        fun now(): Long = System.currentTimeMillis() + ahead
    }

    companion object {
        @Volatile private var instance: AmphoraGraph? = null

        /** Outside the instance: a worker may have built that before the host had its say. */
        @Volatile internal var tokenProvider: suspend () -> String? = { null }

        /**
         * One per process, shared by the host and every worker. A graph per caller would mean a
         * second reconciler racing the first, and an engine mutex that serialises nothing.
         */
        fun of(context: Context): AmphoraGraph =
            instance ?: synchronized(this) { instance ?: AmphoraGraph(context).also { instance = it } }

        @VisibleForTesting
        internal fun reset() = synchronized(this) {
            instance?.run {
                scope.cancel()
                network.stop()
                storage.stop()
                // Room deadlocks when it is closed while another thread still opens it, so that has to be over. One that
                // cannot be opened is a test's doing.
                runCatching { database.openHelper.writableDatabase }
                database.close()
            }
            instance = null
        }
    }
}
