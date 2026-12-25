package dev.amphora.reactnative

import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableMap
import dev.amphora.AmphoraUploader
import dev.amphora.core.EventEmitter
import dev.amphora.model.UploadJob
import dev.amphora.model.UploadState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Commands in, events out. Uploads go on in WorkManager whether or not this object, or any JavaScript,
 * exists.
 */
class AmphoraModule(private val context: ReactApplicationContext) : NativeAmphoraSpec(context) {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val uploader get() = AmphoraUploader.get(context)

    private val events = object : EventEmitter {
        override fun stateChanged(job: UploadJob) {
            send(mapOf("type" to "stateChanged", "job" to job.toJs()))
            when (job.state) {
                UploadState.COMPLETED -> send(mapOf("type" to "completed", "job" to job.toJs()))
                UploadState.FAILED -> send(mapOf("type" to "failed", "job" to job.toJs()))
                else -> Unit
            }
        }

        override fun progress(jobId: String, bytesTransferred: Long, total: Long) = send(
            mapOf(
                "type" to "progress", "id" to jobId,
                "bytesTransferred" to bytesTransferred.toDouble(), "sizeBytes" to total.toDouble(),
            ),
        )
    }

    override fun initialize() {
        super.initialize()
        AmphoraUploader.addListener(context, events)
        scope.launch {
            // A host that cares about a failed launch hears of it from its own ready().
            val report = runCatching { uploader.ready() }.getOrNull() ?: return@launch
            send(mapOf("type" to "ready", "report" to report.toJs()))
        }
    }

    /** JavaScript was reloaded, or the app's React surface is gone. The uploads are not. */
    override fun invalidate() {
        AmphoraUploader.removeListener(context, events)
        scope.cancel()
        super.invalidate()
    }

    override fun ready(promise: Promise) = answer(promise) { Arguments.makeNativeMap(uploader.ready().toJs()) }

    override fun enqueue(request: ReadableMap, promise: Promise) = answer(promise) {
        uploader.enqueue(uploadRequest(request.toHashMap()))
    }

    override fun pause(id: String, promise: Promise) = command(promise) { uploader.pause(id) }
    override fun resume(id: String, promise: Promise) = command(promise) { uploader.resume(id) }
    override fun cancel(id: String, promise: Promise) = command(promise) { uploader.cancel(id) }
    override fun retry(id: String, promise: Promise) = command(promise) { uploader.retry(id) }
    override fun allowMobileData(id: String, promise: Promise) = command(promise) { uploader.allowMobileData(id) }
    override fun remove(id: String, promise: Promise) = command(promise) { uploader.remove(id) }

    override fun getJob(id: String, promise: Promise) = answer(promise) {
        uploader.job(id)?.let { Arguments.makeNativeMap(it.toJs()) }
    }

    override fun getJobs(promise: Promise) = answer(promise) {
        Arguments.makeNativeArray(uploader.jobs().first().map { it.toJs() })
    }

    override fun getConditions(promise: Promise) = answer(promise) { Arguments.makeNativeMap(uploader.conditions().toJs()) }

    // NativeEventEmitter calls these. There is nothing to start: the listener costs nothing unheard.
    override fun addListener(eventName: String) = Unit
    override fun removeListeners(count: Double) = Unit

    override fun getName() = NAME

    private fun send(event: Map<String, Any?>) {
        if (context.hasActiveReactInstance()) context.emitDeviceEvent(EVENT, Arguments.makeNativeMap(event))
    }

    private fun command(promise: Promise, run: suspend () -> Unit) = answer(promise) { run(); null }

    private fun answer(promise: Promise, run: suspend () -> Any?) {
        scope.launch {
            try {
                promise.resolve(run())
            } catch (stopped: CancellationException) {
                throw stopped
            } catch (error: Exception) {
                promise.reject(if (error is IllegalArgumentException) "E_REQUEST" else "E_AMPHORA", error.message, error)
            }
        }
    }

    companion object {
        const val NAME = "Amphora"
        private const val EVENT = "amphora"
    }
}
