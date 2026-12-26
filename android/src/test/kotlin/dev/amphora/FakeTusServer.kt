package dev.amphora

import java.io.ByteArrayOutputStream
import java.util.concurrent.CopyOnWriteArrayList
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest

/**
 * One tus 1.0 upload, in memory. It exists to put the engine's *scheduling* under test; whether the
 * wire format is right is TusdIntegrationTest's question, asked of a real tusd.
 */
class FakeTusServer : AutoCloseable {
    private val web = MockWebServer()
    private val stored = ByteArrayOutputStream()

    /** `Upload-Length` of each creation. */
    val createdSizes = CopyOnWriteArrayList<Long>()

    /** Method names in arrival order. */
    val requests = CopyOnWriteArrayList<String>()

    /** What every request must carry as `Authorization`, if anything. */
    @Volatile var token: String? = null

    /** Statuses to answer instead of handling, one per PATCH, in order. */
    val failPatchesWith = ArrayDeque<Int>()

    /** The same, one per POST. */
    val failCreatesWith = ArrayDeque<Int>()

    /** Answer every HEAD, or every DELETE, with this, for as long as it is set. */
    @Volatile var failHeadsWith: Int? = null
    @Volatile var failDeletesWith: Int? = null

    /** Answer every PATCH with this, for as long as it is set. */
    @Volatile var alwaysFailPatchesWith: Int? = null

    /** Accept only this many bytes of each PATCH, as a server does when the request body is cut short. */
    @Volatile var acceptAtMost = Int.MAX_VALUE

    /** Runs on the server's thread before each request is handled; what it sees is what was true when it arrived. */
    @Volatile var onRequest: (method: String) -> Unit = {}

    /** Whether to store the nth PATCH and then answer 503: a connection lost once the bytes landed. */
    @Volatile var dropAnswers: (nth: Int) -> Boolean = { false }

    /** What to say it holds in place of the truth, for as long as it is set. */
    @Volatile var claimOnHead: Long? = null
    @Volatile var claimOnPatch: Long? = null

    /** `Upload-Metadata` of each creation. */
    val metadata = CopyOnWriteArrayList<String>()

    val bytes: ByteArray get() = synchronized(stored) { stored.toByteArray() }
    val endpoint: String get() = web.url("/files/").toString()

    init {
        web.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                requests += request.method!!
                onRequest(request.method!!)
                if (token != null && request.getHeader("Authorization") != token) return MockResponse().setResponseCode(401)
                return synchronized(stored) { handle(request) }.setHeader("Tus-Resumable", "1.0.0")
            }
        }
        web.start()
    }

    private fun handle(request: RecordedRequest): MockResponse = when (request.method) {
        "POST" -> failCreatesWith.removeFirstOrNull()?.let { MockResponse().setResponseCode(it) } ?: run {
            request.getHeader("Upload-Metadata")?.let { metadata += it }
            request.getHeader("Upload-Length")?.let { createdSizes += it.toLong() }
            stored.reset()
            MockResponse().setResponseCode(201).setHeader("Location", "/files/one")
        }
        "HEAD" -> failHeadsWith?.let { MockResponse().setResponseCode(it) } ?: MockResponse().setResponseCode(200).setHeader("Upload-Offset", claimOnHead ?: stored.size())
        "PATCH" -> {
            val failure = failPatchesWith.removeFirstOrNull() ?: alwaysFailPatchesWith
            when {
                failure != null -> MockResponse().setResponseCode(failure)
                request.getHeader("Upload-Offset") != stored.size().toString() ->
                    MockResponse().setResponseCode(409)
                else -> {
                    stored.write(request.body.readByteArray().let { it.copyOf(minOf(it.size, acceptAtMost)) })
                    if (dropAnswers(requests.count { it == "PATCH" })) {
                        MockResponse().setResponseCode(503)
                    } else {
                        MockResponse().setResponseCode(204).setHeader("Upload-Offset", claimOnPatch ?: stored.size())
                    }
                }
            }
        }
        else -> MockResponse().setResponseCode(failDeletesWith ?: 204)
    }

    /** Bytes that reached storage although the PATCH carrying them was never answered. */
    fun storeUnanswered(bytes: ByteArray) = synchronized(stored) { stored.write(bytes) }

    fun reset() = synchronized(stored) { stored.reset(); requests.clear(); createdSizes.clear() }

    override fun close() = web.shutdown()
}
