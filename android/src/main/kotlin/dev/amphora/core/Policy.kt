package dev.amphora.core

import dev.amphora.UploadRequest
import dev.amphora.governor.NetworkPolicy
import dev.amphora.model.UploadJob
import org.json.JSONObject

/**
 * Per-job policy, stored as JSON on the row rather than as columns.
 *
 * Deliberate: policy grows (bandwidth caps, time windows, per-tenant rules) and a JSON blob adds
 * fields without a migration, whereas `uploadUrl` and `serverOffset` are queried by the reconciler
 * and must stay real columns.
 */
data class JobPolicy(
    val network: NetworkPolicy = NetworkPolicy.ANY,
    val requiresCharging: Boolean = false,
    val maxAttempts: Int = 12,
    /** The fingerprint came from the host, so ours cannot be compared with it. */
    val hostFingerprint: Boolean = false,
    /** What the source said its size was. The row's own size becomes what will really be sent. */
    val statedSize: Long? = null,
)

fun encodePolicy(request: UploadRequest, statedSize: Long): String = JSONObject().apply {
    put("network", request.networkPolicy.name)
    put("requiresCharging", request.requiresCharging)
    put("maxAttempts", request.maxAttempts)
    put("hostFingerprint", request.fingerprint != null)
    put("statedSize", statedSize)
}.toString()

/** The same policy, on any network. The rest of it stays, fields this version does not know included. */
fun onAnyNetwork(policyJson: String): String =
    runCatching { JSONObject(policyJson) }.getOrDefault(JSONObject()).put("network", NetworkPolicy.ANY.name).toString()

fun decodePolicy(job: UploadJob): JobPolicy = runCatching {
    val o = JSONObject(job.policyJson)
    JobPolicy(
        network = NetworkPolicy.valueOf(o.optString("network", NetworkPolicy.ANY.name)),
        requiresCharging = o.optBoolean("requiresCharging", false),
        maxAttempts = o.optInt("maxAttempts", 12),
        hostFingerprint = o.optBoolean("hostFingerprint", false),
        statedSize = if (o.has("statedSize")) o.getLong("statedSize") else null,
    )
}.getOrDefault(JobPolicy())   // a malformed blob must not strand a job; defaults are safe

fun encodeMetadata(metadata: Map<String, String>): String =
    JSONObject(metadata as Map<*, *>).toString()

fun decodeMetadata(json: String): Map<String, String> = runCatching {
    val o = JSONObject(json)
    o.keys().asSequence().associateWith { o.getString(it) }
}.getOrDefault(emptyMap())
