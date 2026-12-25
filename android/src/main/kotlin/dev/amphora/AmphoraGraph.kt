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
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient

/** The process-wide object graph shared by the public API and WorkManager workers. */
class AmphoraGraph private constructor(context: Context) {
    private val appContext = context.applicationContext
    val clock = Clock()
    val database: UploadDatabase = Room.databaseBuilder(
        appContext, UploadDatabase::class.java, "amphora.db",
    ).build()
    val dao: UploadDao = database.uploads()
    val notifications = UploadNotifications(appContext)

    private val network = NetworkGovernor(appContext).also { it.start() }
    private val storage = StorageGovernor(appContext)
    private val transport = TusTransport(OkHttpClient(), tokenProvider = { tokenProvider() })
    private val sources = SourceResolver(appContext)
    /** Who hears about uploads. Null until a host surface, such as the React Native module, sets one. */
    @Volatile internal var listener: EventEmitter? = null

    // Elapsed time, not the wall clock: a device whose clock is set back must not go quiet until it catches up.
    private val emitter = CoalescingEmitter(object : EventEmitter {
        override fun stateChanged(job: UploadJob) { listener?.stateChanged(job) }
        override fun progress(jobId: String, bytesTransferred: Long, total: Long) {
            listener?.progress(jobId, bytesTransferred, total)
        }
        override fun flush(jobId: String) { listener?.flush(jobId) }
    }, SystemClock::elapsedRealtime)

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
        isOnline = { network.status.value != NetworkStatus.UNAVAILABLE },
        now = clock::now,
        onRegistryRead = engine::openForCommands,
    )
    val uploader = AmphoraUploader(appContext, dao, engine, reconciler)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    init {
        scope.launch {
            try {
                engine.completeReady(reconciler.reconcile())
            } catch (error: Exception) {
                engine.failReady(error)
            }
            launch {
                try {
                    reconciler.deleteRemotes()
                } catch (stopped: CancellationException) {
                    throw stopped
                } catch (error: Exception) {
                    Log.w("Amphora", "could not delete remotes left on the server", error)
                }
            }
            network.status.collect {
                try {
                    engine.networkChanged()
                } catch (stopped: CancellationException) {
                    throw stopped
                } catch (error: Exception) {
                    Log.w("Amphora", "could not resume jobs waiting for a network", error)
                }
            }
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
            instance?.run { scope.cancel(); network.stop(); database.close() }
            instance = null
        }
    }
}
