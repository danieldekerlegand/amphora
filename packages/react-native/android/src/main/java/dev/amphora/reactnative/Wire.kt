package dev.amphora.reactnative

import dev.amphora.Conditions
import dev.amphora.UploadRequest
import dev.amphora.core.ReconcileReport
import dev.amphora.core.decodeMetadata
import dev.amphora.governor.NetworkPolicy
import dev.amphora.model.UploadJob

// The shapes in src/types.ts. JavaScript has one kind of number, hence the doubles.

internal fun UploadJob.toJs(): Map<String, Any?> = mapOf(
    "id" to id,
    "groupId" to groupId,
    "sourceUri" to sourceUri,
    "sourceKind" to sourceKind.name,
    "sizeBytes" to sizeBytes.toDouble(),
    "contentType" to contentType,
    "endpoint" to endpoint,
    "metadata" to decodeMetadata(metadataJson),
    "state" to state.name,
    "blockReason" to blockReason?.name,
    "errorClass" to errorClass?.name,
    "errorDetail" to errorDetail,
    "bytesTransferred" to bytesTransferred.toDouble(),
    "serverOffset" to serverOffset.toDouble(),
    "attemptCount" to attemptCount.toDouble(),
    "nextAttemptAt" to nextAttemptAt?.toDouble(),
    "createdAt" to createdAt.toDouble(),
    "updatedAt" to updatedAt.toDouble(),
    "completedAt" to completedAt?.toDouble(),
)

internal fun Conditions.toJs(): Map<String, Any?> = mapOf("network" to network.name, "freeBytes" to freeBytes.toDouble())

internal fun ReconcileReport.toJs(): Map<String, Any?> = mapOf(
    "adopted" to adopted.toDouble(),
    "recovered" to recovered.toDouble(),
    "expired" to expired.toDouble(),
    "failed" to failed.toDouble(),
    "orphanedFilesRemoved" to orphanedFilesRemoved.toDouble(),
)

/** TypeScript checks these for a host that uses it. For one that does not, this is the first to look. */
internal fun uploadRequest(from: Map<String, Any?>): UploadRequest {
    fun required(key: String) = from[key] as? String ?: throw IllegalArgumentException("$key must be a string")
    val metadata = (from["metadata"] as? Map<*, *>).orEmpty().entries.associate { (key, value) ->
        "$key" to (value as? String ?: throw IllegalArgumentException("metadata.$key must be a string"))
    }
    val policy = from["networkPolicy"] as? String
    val defaults = UploadRequest(required("sourceUri"), required("endpoint"), required("contentType"))
    return defaults.copy(
        metadata = metadata,
        groupId = from["groupId"] as? String,
        networkPolicy = if (policy == null) defaults.networkPolicy else NetworkPolicy.entries.find { it.name == policy }
            ?: throw IllegalArgumentException("networkPolicy must be one of ${NetworkPolicy.entries.joinToString()}"),
        requiresCharging = from["requiresCharging"] as? Boolean ?: defaults.requiresCharging,
        maxAttempts = (from["maxAttempts"] as? Number)?.toInt() ?: defaults.maxAttempts,
        fingerprint = from["fingerprint"] as? String,
    )
}
