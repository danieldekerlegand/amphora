package dev.amphora

import dev.amphora.core.ContentSource
import dev.amphora.core.SeekableSource
import dev.amphora.core.SourcePreparation
import dev.amphora.core.SourceResolver
import dev.amphora.core.UploadStateMachine
import dev.amphora.governor.SpaceAllocator
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.*
import dev.amphora.transport.TusTransport
import kotlinx.coroutines.runBlocking
import android.content.ContextWrapper
import java.io.ByteArrayInputStream
import java.io.InputStream
import dev.amphora.transport.RangeRequestBody
import okhttp3.MediaType.Companion.toMediaType
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import java.io.File
import java.nio.file.Files

/**
 * Why the vectors are not loaded by a relative path.
 *
 * `Tests/Conformance/vectors.json` is the ONE file both ports read, and its whole job is to stop
 * the Swift and Kotlin state machines drifting apart. Reaching it as a repo-root-relative path
 * made the runner's working directory a hidden precondition: Gradle runs unit tests from
 * `android/`, where that path does not resolve, and the previous fix was to move the runner's
 * working directory instead of anchoring the lookup. `android/build.gradle.kts` now injects
 * `amphora.repoRoot`; if that is ever absent the search walks up from the working directory
 * until it finds the fixture. `ios/Tests/AmphoraTests/ConformanceTests.swift` anchors the same
 * way (from `#filePath`), against the same single file — a second copy of the fixture would
 * reintroduce exactly the drift the vectors exist to catch.
 */
internal object ConformanceVectors {
    const val RELATIVE_PATH = "Tests/Conformance/vectors.json"

    /** Locate the fixture without consulting — or trusting — the caller's working directory. */
    fun file(): File {
        val searched = mutableListOf<File>()

        System.getProperty("amphora.repoRoot")?.takeIf { it.isNotBlank() }?.let { root ->
            val candidate = File(root, RELATIVE_PATH)
            searched += candidate
            if (candidate.isFile) return candidate
        }

        var directory: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (directory != null) {
            val candidate = File(directory, RELATIVE_PATH)
            searched += candidate
            if (candidate.isFile) return candidate
            directory = directory.parentFile
        }

        throw AssertionError(
            "conformance vectors not found. Looked for $RELATIVE_PATH under the amphora.repoRoot " +
                "system property and every ancestor of ${System.getProperty("user.dir")}:\n" +
                searched.joinToString("\n") { "  - $it" },
        )
    }

    /**
     * Read and shape-check the fixture. Every failure is a legible assertion, never a silent
     * pass: an absent or half-written fixture reporting green is the failure mode these vectors
     * exist to rule out.
     */
    fun load(): JSONObject {
        val file = file()
        val text = try {
            file.readText()
        } catch (error: Exception) {
            throw AssertionError("conformance vectors at $file could not be read: $error", error)
        }
        val root = try {
            JSONObject(text)
        } catch (error: Exception) {
            throw AssertionError("conformance vectors at $file are malformed: $error", error)
        }
        assertTrue(root.has("schemaVersion"), "conformance vectors at $file: missing schemaVersion")
        val entries = root.optJSONArray("vectors")
            ?: throw AssertionError("conformance vectors at $file: missing array `vectors`")
        assertTrue(
            entries.length() > 0,
            "conformance vectors at $file: zero vectors is a failure, not a pass",
        )
        return root
    }
}

class ConformanceVectorsTest {
    private companion object {
        /**
         * The fixture's shape is asserted, never discovered.
         *
         * A test runner that discovers zero tests is a failure, not a pass, and the same holds
         * for a vector suite: a truncated or half-written `vectors.json` must go red rather than
         * quietly report a full run over a fraction of the rows. These three numbers are the
         * independent witness — they live in the test, not in the fixture, so a fixture rewritten
         * by a generator cannot rewrite its own expectations along with it. Adding a vector is
         * meant to require touching both ports; that friction is the point.
         */
        const val NOW = 10L

        /** Every effect the machine can emit. `ReserveSpace` is declared but no transition produces it. */
        val EMITTED_EFFECTS = setOf(
            "ACQUIRE_LEASE", "RELEASE_LEASE", "RELEASE_RESERVATION", "DELETE_STAGED_FILE", "HEAD_BEFORE_RESUME",
            "TERMINATE_REMOTE", "START_TRANSFER", "CANCEL_TRANSFER", "SCHEDULE_RETRY", "EMIT",
        )

        val GIVEN_KEYS = setOf(
            "state", "sizeBytes", "uploadUrl", "stagedPath", "blockReason", "pauseReason", "serverOffset",
            "attemptCount", "maxAttempts", "nextAttemptAt", "remoteTerminated", "errorClass",
        )

        val EVENT_KEYS = mapOf(
            "SourceResolved" to setOf("sizeBytes", "fingerprint", "stagedPath"),
            "SpaceDenied" to setOf("needed"),
            "RemoteCreated" to setOf("uploadUrl", "expiresAt"),
            "OffsetAdvanced" to setOf("serverOffset"),
            "OffsetDiverged" to setOf("serverOffset"),
            "TransportError" to setOf("errorClass", "detail"),
            "Blocked" to setOf("blockReason"),
            "Gone" to setOf("status"),
        )

        const val EXPECTED_SCHEMA_VERSION = 3
        const val EXPECTED_VECTOR_COUNT = 67

        /**
         * `Enqueue` is the one event that creates a job rather than reducing one, so it has no
         * `reduce()` call to exercise and is counted instead of run. Asserting the count of these
         * closes the hole that a bare `continue` leaves: without it, a fixture whose rows had all
         * degenerated to `Enqueue` would skip all forty, reduce nothing, and still pass.
         */
        const val EXPECTED_UNREDUCED_COUNT = 1

        /**
         * The I6 rows: "no chunk temp file outlives a transport attempt". Counted for the same
         * reason as the transition rows — a section trimmed to one row must fail as "expected 3,
         * got 1" rather than pass as a full I6 run.
         */
        const val EXPECTED_I6_VECTOR_COUNT = 3

        /**
         * The `sourceStaging` rows: the decision ladder of persistence-and-recovery.md §3, run
         * through the engine's own preparation step. Counted here for the same reason as the
         * rest — a section trimmed to one row must fail as "expected 3, got 1" rather than pass
         * as a full staging run.
         */
        const val EXPECTED_STAGING_VECTOR_COUNT = 3
    }

    @Test
    fun sharedVectorsMatchAndroidPort() {
        val root = ConformanceVectors.load()
        assertEquals(EXPECTED_SCHEMA_VERSION, root.getInt("schemaVersion"), "vectors schemaVersion")
        val entries = root.getJSONArray("vectors")
        // Assert the count BEFORE reducing anything. A fixture truncated to eighteen rows should
        // fail as "expected 40 vectors, got 18", not as whichever unrelated assertion those
        // eighteen happen to trip over first.
        assertEquals(
            EXPECTED_VECTOR_COUNT,
            entries.length(),
            "vector count in ${ConformanceVectors.file()}",
        )

        var reduced = 0
        var unreduced = 0
        val seen = mutableSetOf<String>()
        for (index in 0 until entries.length()) {
            val vector = entries.getJSONObject(index)
            val eventJson = vector.getJSONObject("event")
            if (eventJson.getString("type") == "Enqueue") {
                unreduced++
                continue
            }
            reduced++
            val id = vector.getString("id")
            val given = job(id, vector.getJSONObject("given"))
            val transition = UploadStateMachine.reduce(given, event(eventJson), NOW)
            val expect = vector.getJSONObject("expect")
            assertTrue(expect.has("state") && expect.has("effects"), "$id must state both `state` and `effects`")
            for (key in expect.keys()) assertExpectation(id, key, expect, given, transition)
            seen += expect.getJSONArray("effects").map { it.substringBefore(':') }
        }

        assertEquals(
            EXPECTED_UNREDUCED_COUNT,
            unreduced,
            "vectors skipped as non-reducing (Enqueue) — a growing count means rows stopped being exercised",
        )
        assertEquals(
            EXPECTED_VECTOR_COUNT - EXPECTED_UNREDUCED_COUNT,
            reduced,
            "vectors actually put through UploadStateMachine.reduce — 'ran 0 vectors' is a failure, not a pass",
        )
        assertEquals(EMITTED_EFFECTS, seen, "effects covered by at least one row")
    }

    /** An unknown key fails: a fixture may not state something this port quietly ignores. */
    private fun assertExpectation(id: String, key: String, expect: JSONObject, given: UploadJob, transition: Transition) {
        val job = transition.job
        val nullableString = if (expect.isNull(key)) null else expect.get(key).toString()
        val message = "$id: $key"
        when (key) {
            "state" -> assertEquals(nullableString, job.state.name, message)
            "effects" -> assertEquals(expect.getJSONArray(key).map { it }, transition.effects.map { describe(it, job) }, message)
            "serverOffset" -> assertEquals(expect.getLong(key), job.serverOffset, message)
            "bytesTransferred" -> assertEquals(expect.getLong(key), job.bytesTransferred, message)
            "attemptCount" -> assertEquals(expect.getInt(key), job.attemptCount, message)
            "sizeBytes" -> assertEquals(expect.getLong(key), job.sizeBytes, message)
            "fingerprint" -> assertEquals(nullableString, job.fingerprint, message)
            "uploadUrl" -> assertEquals(nullableString, job.uploadUrl, message)
            "stagedPath" -> assertEquals(nullableString, job.stagedPath, message)
            "uploadExpiresAt" -> assertEquals(expect.getLong(key), job.uploadExpiresAt, message)
            "blockReason" -> assertEquals(nullableString, job.blockReason?.name, message)
            "pauseReason" -> assertEquals(nullableString, job.pauseReason?.name, message)
            "errorClass" -> assertEquals(nullableString, job.errorClass?.name, message)
            "remoteTerminated" -> assertEquals(expect.getBoolean(key), job.remoteTerminated, message)
            "noOp" -> assertEquals(expect.getBoolean(key), job == given && transition.effects.isEmpty(), message)
            "terminateRemote" ->
                assertEquals(expect.getBoolean(key), transition.effects.any { it is Effect.TerminateRemote }, message)
            "requiredEffects" -> {
                val effects = transition.effects.map { describe(it, job) }
                expect.getJSONArray(key).map { it }.forEach { assertTrue(it in effects, "$message $it") }
            }
            else -> throw AssertionError("$id: expect key `$key` is not asserted by this port")
        }
    }

    /** The fixture's name for an effect. A job id that is not the vector's own is part of the name, so it fails. */
    private fun describe(effect: Effect, job: UploadJob): String = when (effect) {
        is Effect.AcquireLease -> "ACQUIRE_LEASE"
        is Effect.ReleaseLease -> "RELEASE_LEASE"
        is Effect.ReserveSpace -> "RESERVE_SPACE:${effect.bytes}"
        is Effect.ReleaseReservation -> "RELEASE_RESERVATION"
        is Effect.DeleteStagedFile -> "DELETE_STAGED_FILE:${effect.path}"
        is Effect.HeadBeforeResume -> "HEAD_BEFORE_RESUME"
        is Effect.TerminateRemote -> "TERMINATE_REMOTE:${effect.uploadUrl}"
        is Effect.EnqueueWorker -> "START_TRANSFER" + foreign(effect.jobId, job)
        is Effect.CancelWorker -> "CANCEL_TRANSFER" + foreign(effect.jobId, job)
        is Effect.ScheduleRetry -> {
            assertEquals(job.nextAttemptAt, effect.atEpochMillis, "the scheduled retry and the stored deadline")
            "SCHEDULE_RETRY:+${effect.atEpochMillis - NOW}"
        }
        is Effect.Emit -> "EMIT:${effect.state}" + foreign(effect.jobId, job)
    }

    private fun foreign(jobId: String, job: UploadJob) = if (jobId == job.id) "" else "@$jobId"

    private fun <T> JSONArray.map(transform: (String) -> T): List<T> = (0 until length()).map { transform(getString(it)) }

    /**
     * I6 is the design claim with the largest consequence and, until these rows, no check at all.
     * It is stated in README.md, in state-machine.md §4 and in this port's own [TusTransport] doc
     * comment; a port that quietly stages "just the remainder" satisfies every transition vector in
     * the fixture while taking peak extra storage from about zero to the size of the file, and
     * reintroduces the class of bug — the OS reclaiming a cache file mid-transfer — the whole
     * design exists to retire.
     *
     * The rows are shared with Swift; the observation is necessarily port-specific. Here it is what
     * [RangeRequestBody] streams to its sink: the bytes come straight out of the source file at the
     * resume offset, and nothing is written to disk. `ConformanceTests.swift` makes the equivalent
     * observation of what `NativeResumableTransport` hands the background session.
     */
    @Test
    fun sharedI6VectorsHoldForTheAndroidTransport() {
        val root = ConformanceVectors.load()
        val section = root.optJSONObject("transportInvariants")
            ?: throw AssertionError(
                "conformance vectors at ${ConformanceVectors.file()}: missing `transportInvariants` — " +
                    "dropping that section would silently drop the only check on the no-chunk-temp-files commitment",
            )
        val rows = section.optJSONArray("i6NoChunkTempFiles")
            ?: throw AssertionError(
                "conformance vectors at ${ConformanceVectors.file()}: missing `transportInvariants.i6NoChunkTempFiles`",
            )
        assertEquals(EXPECTED_I6_VECTOR_COUNT, rows.length(), "I6 vector count in ${ConformanceVectors.file()}")

        var checked = 0
        for (index in 0 until rows.length()) {
            runI6Vector(rows.getJSONObject(index))
            checked++
        }
        assertEquals(
            EXPECTED_I6_VECTOR_COUNT,
            checked,
            "I6 vectors actually executed — 'ran 0 vectors' is a failure, not a pass",
        )
    }

    private fun runI6Vector(row: JSONObject) {
        val id = row.getString("id")
        val sizeBytes = row.getLong("sizeBytes")
        val resumeFrom = row.getLong("resumeFrom")
        val expect = row.getJSONObject("expect")
        requireOnly(id, expect, setOf("filesCreatedInWorkDir", "bytesFromSource", "stagesRemainder"))

        val scratch = Files.createTempDirectory("amphora-i6").toFile()
        // Point the JVM's temp directory at the scratch directory for the duration of the attempt.
        // A remainder file is written either beside the source or "somewhere temporary"; this makes
        // both land where the inventory below is looking.
        val previousTmp = System.getProperty("java.io.tmpdir")
        try {
            System.setProperty("java.io.tmpdir", scratch.absolutePath)

            val source = File(scratch, "source.bin")
            source.writeBytes(ByteArray(sizeBytes.toInt()) { (it % 251).toByte() })
            val expectedBytes = expect.getLong("bytesFromSource")

            val before = inventory(scratch)
            val streamed = Buffer()
            SeekableSource.fromFile(source).use { seekable ->
                val body = RangeRequestBody(
                    source = seekable,
                    offset = resumeFrom,
                    length = sizeBytes - resumeFrom,
                    contentType = "application/offset+octet-stream".toMediaType(),
                    deadlineMillis = Long.MAX_VALUE,
                    now = { 0L },
                    onProgress = {},
                )
                assertEquals(expectedBytes, body.contentLength(), "$id: declared Content-Length")
                body.writeTo(streamed)
                assertEquals(expectedBytes, body.bytesWritten, "$id: bytes read out of the source")
            }

            val created = inventory(scratch) - before
            assertEquals(
                expect.getInt("filesCreatedInWorkDir"),
                created.size,
                "$id: I6 violated — ${created.size} file(s) materialised during the attempt ($created). " +
                    "Byte ranges stream from the source; nothing is written to disk.",
            )
            assertTrue(
                !expect.getBoolean("stagesRemainder"),
                "$id: this fixture row expects a staged remainder, which no port here implements",
            )
            assertEquals(expectedBytes, streamed.size, "$id: bytes handed to the sink")
            // The bytes must be the source's own, at the resume offset — a body that streams the
            // right COUNT of the wrong bytes is a corrupt upload, not a passing vector.
            assertTrue(
                streamed.readByteArray().contentEquals(source.readBytes().copyOfRange(resumeFrom.toInt(), sizeBytes.toInt())),
                "$id: the streamed window is not source[$resumeFrom, $sizeBytes)",
            )
            assertEquals(sizeBytes, source.length(), "$id: the transport must not rewrite or truncate the source")
        } finally {
            System.setProperty("java.io.tmpdir", previousTmp)
            scratch.deleteRecursively()
        }
    }

    private fun requireOnly(id: String, expect: JSONObject, known: Set<String>) {
        for (key in expect.keys()) assertTrue(key in known, "$id: expect key `$key` is not asserted by this port")
    }

    /** Every path under [directory], relative to it, so the diff names what appeared. */
    private fun inventory(directory: File): Set<String> =
        directory.walkTopDown()
            .filter { it != directory }
            .map { it.relativeTo(directory).path }
            .toSet()


    // MARK: - the staging rows -----------------------------------------------------------------

    /**
     * The decision ladder — the one step in an upload's life that no transition vector reaches.
     *
     * `vectors` is a pure-function suite over `reduce`, so "does this source need copying, and
     * what happens when the copy is refused" was checked by nothing on either port. Swift's
     * answer had simply gone missing: `SourceResolver.stageIfRequired` had zero callers while
     * forty vectors reported green, and every `ph://` job reached the transport as a file URL
     * whose path was the literal string `ph://...`.
     *
     * These rows drive [SourcePreparation.prepare] — the function [dev.amphora.core.DefaultUploadEngine]
     * itself calls — and not `stageIfRequired`. The defect was a missing caller, so a row aimed at
     * the callee would have passed against it.
     *
     * Every row runs even when an earlier one fails: a red staging suite should say which of the
     * three properties broke, not only the first.
     */
    @Test
    fun sharedStagingVectorsHoldForTheAndroidPreparationStep() {
        val root = ConformanceVectors.load()
        val section = root.optJSONObject("sourceStaging")
            ?: throw AssertionError(
                "conformance vectors at ${ConformanceVectors.file()}: missing `sourceStaging` — " +
                    "dropping that section would silently drop the only check on the staging decision",
            )
        val rows = section.optJSONArray("rows")
            ?: throw AssertionError(
                "conformance vectors at ${ConformanceVectors.file()}: missing `sourceStaging.rows`",
            )
        assertEquals(EXPECTED_STAGING_VECTOR_COUNT, rows.length(), "staging vector count in ${ConformanceVectors.file()}")

        val failures = mutableListOf<String>()
        var checked = 0
        for (index in 0 until rows.length()) {
            val row = rows.getJSONObject(index)
            checked++
            // Every row's own assertions already name it, so the id is not prefixed again here.
            runCatching { runStagingVector(row) }.onFailure { failures += "${it.message}" }
        }
        assertEquals(
            EXPECTED_STAGING_VECTOR_COUNT,
            checked,
            "staging vectors actually executed — 'ran 0 vectors' is a failure, not a pass",
        )
        if (failures.isNotEmpty()) throw AssertionError(failures.joinToString("\n"))
    }

    private fun runStagingVector(row: JSONObject) = runBlocking {
        val id = row.getString("id")
        val sizeBytes = row.getLong("sizeBytes")
        val seekable = row.getBoolean("sourceSeekable")
        val reservationGranted = row.getString("reservation") == "granted"
        val expect = row.getJSONObject("expect")
        requireOnly(
            id, expect,
            setOf(
                "remoteCreated", "event", "neededEqualsSizeBytes", "staged", "stagedBytesEqualSource",
                "stagedInReservationDirectory", "stagedBeforeRemoteCreated", "filesCreatedInStagingDirectory",
            ),
        )

        val files = Files.createTempDirectory("amphora-staging").toFile()
        try {
            val sourceBytes = ByteArray(sizeBytes.toInt()) { (it % 251).toByte() }
            val context = TestContext(files)
            val storage = StorageGovernor(
                context,
                SpaceAllocator { _, bytes ->
                    // A real refusal is the OS declining to hold the bytes against cache
                    // eviction, which StorageGovernor turns into StorageReservationDenied.
                    if (!reservationGranted) throw java.io.IOException("refused $bytes bytes")
                },
            )
            val sources = SourceResolver(context, FakeContentSource(files, sourceBytes, seekable))
            val job = UploadJob(
                id = id,
                // Android's unseekable source is a content provider; so is its seekable one. The
                // seam decides which, because the mockable android.jar cannot.
                sourceKind = SourceKind.CONTENT_URI,
                sourceUri = "content://dev.amphora.vector/$id",
                sizeBytes = sizeBytes,
                contentType = "application/octet-stream",
                fingerprint = "vector",
                endpoint = "https://example.test/uploads",
                createdAt = 1, updatedAt = 1,
            )

            // One log for both effects: "the copy happened BEFORE the remote was created" is not
            // assertable from two separate lists.
            val calls = mutableListOf<String>()
            val events = mutableListOf<UploadEvent>()
            val created = SourcePreparation.prepare(
                job = job,
                sources = sources,
                storage = storage,
                dispatch = { event ->
                    events += event
                    calls += event::class.simpleName ?: "?"
                },
                create = {
                    calls += "create"
                    TusTransport.CreateResult("https://example.test/uploads/1", null)
                },
            )

            assertEquals(expect.getBoolean("remoteCreated"), created, "$id: the remote was created")
            assertEquals(expect.getBoolean("remoteCreated"), calls.contains("create"), "$id: `create` reached the wire")

            val resolved = events.filterIsInstance<UploadEvent.SourceResolved>().firstOrNull()
            when (expect.getString("event")) {
                "SourceResolved" -> assertTrue(resolved != null, "$id: no SourceResolved was dispatched; events were $events")
                "SpaceDenied" -> {
                    val denied = events.filterIsInstance<UploadEvent.SpaceDenied>().firstOrNull()
                        ?: throw AssertionError("$id: no SpaceDenied was dispatched; events were $events")
                    if (expect.optBoolean("neededEqualsSizeBytes")) {
                        assertEquals(sizeBytes, denied.needed, "$id: SpaceDenied.needed")
                    }
                    assertTrue(resolved == null, "$id: a refused source still announced SourceResolved")
                }
                else -> throw AssertionError("$id: unknown expected event ${expect.getString("event")}")
            }

            if (expect.getBoolean("staged")) {
                val stagedPath = resolved?.stagedPath
                    ?: throw AssertionError("$id: SourceResolved carried no stagedPath — the source was not staged")
                val staged = File(stagedPath)
                assertEquals(
                    expect.getBoolean("stagedInReservationDirectory"),
                    staged.parentFile?.absolutePath == storage.stagingDir().absolutePath,
                    "$id: staged outside the reservation directory: $stagedPath",
                )
                if (expect.optBoolean("stagedBytesEqualSource")) {
                    assertTrue(staged.readBytes().contentEquals(sourceBytes), "$id: the staged bytes are not the source's")
                }
                if (expect.optBoolean("stagedBeforeRemoteCreated")) {
                    val announced = calls.indexOf("SourceResolved")
                    val createdAt = calls.indexOf("create")
                    assertTrue(
                        announced >= 0 && createdAt > announced,
                        "$id: the copy must precede `create` — a reservation refused afterwards has " +
                            "already orphaned a server resource. Calls were $calls",
                    )
                }
            } else {
                assertTrue(resolved?.stagedPath == null, "$id: a seekable source was copied to ${resolved?.stagedPath}")
            }

            // The staging directory is this row's own — created empty under a fresh temp root —
            // so what is in it at the end is exactly what the row created.
            assertEquals(
                expect.getInt("filesCreatedInStagingDirectory"),
                storage.stagingDir().listFiles().orEmpty().size,
                "$id: files left in the staging directory",
            )
        } finally {
            files.deleteRecursively()
        }
    }

    /**
     * A provider that is seekable or not, on demand. The real one answers through
     * `ContentResolver` and `Os.lseek`, neither of which exists in a JVM unit test — with
     * `isReturnDefaultValues` on, `Os.lseek` returns 0 for every descriptor, so the real path
     * would report every provider seekable and `stage-01` could never be presented.
     */
    private class FakeContentSource(
        directory: File,
        private val bytes: ByteArray,
        private val seekable: Boolean,
    ) : ContentSource {
        private val backing = File(directory, "provider.bin").apply { writeBytes(bytes) }

        override fun openSeekable(uri: String): SeekableSource {
            if (!seekable) throw SourceResolver.NonSeekableSourceException(uri, java.io.IOException("ESPIPE"))
            return SeekableSource.fromFile(backing)
        }

        override fun openStream(uri: String): InputStream = ByteArrayInputStream(bytes)

        override fun describe(uri: String) = ContentSource.Description(bytes.size.toLong(), uri)
    }

    /** The same shape [StorageGovernorTest] uses: a real ContextWrapper with a real files dir. */
    private class TestContext(private val files: File) : ContextWrapper(null) {
        override fun getFilesDir(): File = files
    }

    private fun job(id: String, given: JSONObject): UploadJob {
        for (key in given.keys()) assertTrue(key in GIVEN_KEYS, "$id: given key `$key` is not read by this port")
        return UploadJob(
            id = "vector", sourceKind = SourceKind.FILE, sourceUri = "vector", sizeBytes = given.optLong("sizeBytes", 1000),
            contentType = "application/octet-stream", fingerprint = "vector", endpoint = "https://example.test",
            uploadUrl = given.optString("uploadUrl", null), stagedPath = given.optString("stagedPath", null),
            state = UploadState.valueOf(given.optString("state", "PENDING")),
            blockReason = given.optString("blockReason", null)?.let { BlockReason.valueOf(it) },
            pauseReason = given.optString("pauseReason", null)?.let { PauseReason.valueOf(it) },
            errorClass = given.optString("errorClass", null)?.let { ErrorClass.valueOf(it) },
            nextAttemptAt = if (given.has("nextAttemptAt")) given.getLong("nextAttemptAt") else null,
            serverOffset = given.optLong("serverOffset", 0), attemptCount = given.optInt("attemptCount", 0),
            policyJson = if (given.has("maxAttempts")) """{"maxAttempts":${given.getInt("maxAttempts")}}""" else "{}",
            remoteTerminated = given.optBoolean("remoteTerminated", true), createdAt = 1, updatedAt = 1,
        )
    }

    private fun event(value: JSONObject): UploadEvent {
        val type = value.getString("type")
        val known = setOf("type") + EVENT_KEYS[type].orEmpty()
        for (key in value.keys()) assertTrue(key in known, "event $type: key `$key` is not read by this port")
        // Both statuses mean the same event, so the number is checked rather than passed on.
        if (type == "Gone") assertTrue(value.getInt("status") in setOf(404, 410), "Gone is a 404 or a 410")
        return parse(type, value)
    }

    private fun parse(type: String, value: JSONObject): UploadEvent = when (type) {
        "Schedule" -> UploadEvent.Schedule
        "SourceResolved" -> UploadEvent.SourceResolved(value.getLong("sizeBytes"), value.getString("fingerprint"), value.optString("stagedPath", null))
        "SourceMissing" -> UploadEvent.SourceMissing
        "SpaceDenied" -> UploadEvent.SpaceDenied(value.getLong("needed"))
        "RemoteCreated" -> UploadEvent.RemoteCreated(value.getString("uploadUrl"), value.optLong("expiresAt").takeIf { value.has("expiresAt") && !value.isNull("expiresAt") })
        "OffsetAdvanced" -> UploadEvent.OffsetAdvanced(value.getLong("serverOffset"))
        "TransportComplete" -> UploadEvent.TransportComplete
        "ServerAck" -> UploadEvent.ServerAck
        "TransportError" -> UploadEvent.TransportError(ErrorClass.valueOf(value.getString("errorClass")), value.optString("detail", null))
        "Blocked" -> UploadEvent.Blocked(BlockReason.valueOf(value.getString("blockReason")))
        "Pause" -> UploadEvent.Pause
        "Gone" -> UploadEvent.Gone
        "OffsetDiverged" -> UploadEvent.OffsetDiverged(value.getLong("serverOffset"))
        "DeadlineReached" -> UploadEvent.DeadlineReached
        "AttemptsExhausted" -> UploadEvent.AttemptsExhausted
        "GateCleared" -> UploadEvent.GateCleared
        "Resume" -> UploadEvent.Resume
        "Retry" -> UploadEvent.Retry
        "Cancel" -> UploadEvent.Cancel
        "ProcessStart" -> UploadEvent.ProcessStart
        else -> error("unknown vector event")
    }
}
