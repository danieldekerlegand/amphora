package dev.amphora

import dev.amphora.core.EventEmitter
import android.content.Context
import dev.amphora.core.ReconcileReport
import dev.amphora.core.Reconciler
import dev.amphora.core.UploadEngine
import dev.amphora.governor.NetworkGovernor
import dev.amphora.governor.NetworkPolicy
import dev.amphora.governor.NetworkStatus
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.UploadJob
import dev.amphora.store.UploadDao
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.withContext

/**
 * Public API. The React Native TurboModule and any native Android host both bind to this.
 *
 * The contract that matters: [ready] resolves only after reconciliation has run, so a caller
 * that awaits it and then calls [jobs] sees a registry already joined against WorkManager —
 * every surviving upload found, adopted or recovered, and every one of them cancelable.
 */
class AmphoraUploader internal constructor(
    private val context: Context,
    private val dao: UploadDao,
    private val engine: UploadEngine,
    private val reconciler: Reconciler,
    private val network: NetworkGovernor,
    private val storage: StorageGovernor,
) {

    /** Completes when the launch reconciler has finished. Idempotent. */
    suspend fun ready(): ReconcileReport = engine.awaitReady()

    // --- discovery ------------------------------------------------------------

    fun jobs(): Flow<List<UploadJob>> = dao.observeAll().map { jobs -> jobs.map(engine::withProgress) }

    suspend fun job(id: String): UploadJob? = dao.get(id)?.let(engine::withProgress)

    /** What the network and the disk allow right now, to show and not to act on: the engine looks for itself.
     *  Offline can also mean that Data Saver or Doze keeps this app alone from the network.
     *  Throws an `IOException` when the system cannot say how much is free. */
    suspend fun conditions(): Conditions =
        withContext(Dispatchers.IO) { Conditions(network.current(), storage.availableBytes()) }

    // --- commands -------------------------------------------------------------

    /** Returns the client-generated job id immediately; the row is durable before this returns. */
    suspend fun enqueue(request: UploadRequest): String = engine.enqueue(request)

    suspend fun pause(id: String) = engine.pause(id)

    suspend fun resume(id: String) = engine.resume(id)

    /** Works on a job this process has never seen running — the upload URL was persisted before
     *  the first byte, so the remote resource is always reclaimable. */
    suspend fun cancel(id: String) = engine.cancel(id)

    suspend fun retry(id: String) = engine.retry(id)

    /** From now on this upload may use mobile data too. One that waits for Wi-Fi goes on at once. */
    suspend fun allowMobileData(id: String) = engine.allowMobileData(id)

    /**
     * Take an upload that is over off [jobs]: completed, failed, expired or canceled. Any other stays. What a
     * completed one left on the server stays too; what the others left is deleted. No event follows.
     */
    suspend fun remove(id: String) = engine.remove(id)

    companion object {
        fun get(context: Context): AmphoraUploader = AmphoraGraph.of(context).uploader

        /**
         * [EventEmitter.stateChanged] tells where a job stands, in order, and the last one heard is where it is.
         * A state that was over at once may be left out, and one can come twice. [EventEmitter.progress] comes at
         * most once a second per job, and once more before a state change or the end of a slice if there is
         * something new. All run on a background thread, one at a time: taking long delays the events after it,
         * not the uploads.
         *
         * Nothing is kept for a listener that was not there, and what waits to be told is lost with the process.
         * So read [jobs] at every start, and do not wait for an event to learn that an upload is done.
         */
        fun addListener(context: Context, listener: EventEmitter) { AmphoraGraph.of(context).listeners += listener }

        fun removeListener(context: Context, listener: EventEmitter) { AmphoraGraph.of(context).listeners -= listener }

        /**
         * What every request carries as its whole `Authorization` header, asked for each time; null for
         * none. Call it from `Application.onCreate`: uploads also run in processes the system started for
         * them, where no activity ever does.
         *
         * Throwing, a timeout included, counts as a lost connection: the upload tries again later, and each time uses
         * up one of its `maxAttempts`. Null
         * sends the request without the header, and a server that refuses it twice fails the upload.
         */
        fun setTokenProvider(provider: suspend () -> String?) { AmphoraGraph.tokenProvider = provider }
    }
}

/** @property freeBytes what the system would make room for, not only what is empty now. */
data class Conditions(val network: NetworkStatus, val freeBytes: Long)

data class UploadRequest(
    val sourceUri: String,
    val endpoint: String,
    val contentType: String,
    val metadata: Map<String, String> = emptyMap(),
    val groupId: String? = null,
    val networkPolicy: NetworkPolicy = NetworkPolicy.ANY,
    val requiresCharging: Boolean = false,
    val maxAttempts: Int = 12,
    /** Override when the host app can supply something stronger than (uri, size, mtime). */
    val fingerprint: String? = null,
)
