package dev.amphora.reactnative

import dev.amphora.Conditions
import dev.amphora.core.ReconcileReport
import dev.amphora.governor.NetworkPolicy
import dev.amphora.governor.NetworkStatus
import dev.amphora.model.BlockReason
import dev.amphora.model.SourceKind
import dev.amphora.model.UploadJob
import dev.amphora.model.UploadState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class WireTest {
    private val required = mapOf("sourceUri" to "file:///a", "endpoint" to "https://host/files/", "contentType" to "video/mp4")

    @Test
    fun aRequestNeedsOnlyThreeThings() {
        val request = uploadRequest(required)
        assertEquals("file:///a", request.sourceUri)
        assertEquals("https://host/files/", request.endpoint)
        assertEquals("video/mp4", request.contentType)
        assertEquals(NetworkPolicy.ANY, request.networkPolicy)
        assertEquals(12, request.maxAttempts)
    }

    @Test
    fun everythingElseIsCarriedOver() {
        val request = uploadRequest(
            required + mapOf(
                "metadata" to mapOf("filename" to "a.mp4"), "groupId" to "g", "networkPolicy" to "UNMETERED_ONLY",
                "requiresCharging" to true, "maxAttempts" to 3.0, "priority" to 2.0, "fingerprint" to "f",
            ),
        )
        assertEquals(mapOf("filename" to "a.mp4"), request.metadata)
        assertEquals("g", request.groupId)
        assertEquals(NetworkPolicy.UNMETERED_ONLY, request.networkPolicy)
        assertEquals(true, request.requiresCharging)
        assertEquals(3, request.maxAttempts)
        assertEquals(2, request.priority)
        assertEquals("f", request.fingerprint)
    }

    @Test
    fun aWrongRequestSaysWhatIsWrong() {
        for ((change, message) in listOf(
            ("sourceUri" to null) to "sourceUri must be a string",
            ("endpoint" to 4.0) to "endpoint must be a string",
            ("networkPolicy" to "WIFI") to "networkPolicy must be one of ANY, UNMETERED_ONLY",
            ("metadata" to mapOf("n" to 1.0)) to "metadata.n must be a string",
        )) {
            val error = assertThrows(IllegalArgumentException::class.java) { uploadRequest(required + change) }
            assertEquals(message, error.message)
        }
    }

    /** src/types.ts is what a host reads, so its field names are the ones that count. */
    @Test
    fun aJobHasTheFieldsTypeScriptPromises() {
        val job = UploadJob(
            id = "j", sourceKind = SourceKind.FILE, sourceUri = "file:///a", sizeBytes = 5_000_000_000, contentType = "t",
            fingerprint = "f", endpoint = "e", state = UploadState.BLOCKED, blockReason = BlockReason.NETWORK_DISALLOWED,
            metadataJson = """{"filename":"a.mp4"}""", bytesTransferred = 7, createdAt = 1, updatedAt = 2,
        ).toJs()

        assertEquals(fieldsOf("UploadJob"), job.keys)
        assertEquals("BLOCKED", job["state"])
        assertEquals("NETWORK_DISALLOWED", job["blockReason"])
        assertEquals(mapOf("filename" to "a.mp4"), job["metadata"])
        assertEquals(5_000_000_000.0, job["sizeBytes"])
        assertEquals(null, job["completedAt"])
    }

    @Test
    fun aReportHasTheFieldsTypeScriptPromises() {
        val report = ReconcileReport(1, 2, 3, 4, 5).toJs()
        assertEquals(fieldsOf("ReadyReport"), report.keys)
        assertEquals(listOf(1.0, 2.0, 3.0, 4.0, 5.0), report.values.toList())
    }

    @Test
    fun conditionsAreTheOnesTypeScriptPromises() {
        val conditions = Conditions(NetworkStatus.METERED, 7).toJs()
        assertEquals(fieldsOf("Conditions"), conditions.keys)
        assertEquals(7.0, conditions["freeBytes"])
        val names = File("../src/types.ts").readText().substringAfter("  network: ").substringBefore(";")
        for (status in NetworkStatus.entries) assertTrue("$status", "'${status.name}'" in names)
    }

    private fun fieldsOf(type: String): Set<String> {
        val body = File("../src/types.ts").readText().substringAfter("export interface $type {").substringBefore("\n}")
        return Regex("""^  (\w+)\??:""", RegexOption.MULTILINE).findAll(body).map { it.groupValues[1] }.toSet()
    }
}
