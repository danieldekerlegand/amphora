package dev.amphora.governor

import android.content.Context
import android.os.Build
import android.os.storage.StorageManager
import androidx.annotation.RequiresApi
import java.io.File
import java.io.RandomAccessFile

/**
 * The component no existing upload library has.
 *
 * Android is the platform that can actually *reserve* space rather than merely observe it:
 * `getAllocatableBytes()` reports what the system would free for us, and
 * `allocateBytes(FileDescriptor, Long)` holds it against cache eviction. That is what stops the
 * OS reclaiming a staged upload out from under a suspended app.
 *
 * See docs/reference/platform-constraints.md §2.
 */
fun interface SpaceAllocator {
    fun allocate(fd: java.io.FileDescriptor, bytes: Long)
}

class StorageGovernor(
    private val context: Context,
    allocator: SpaceAllocator? = null,
) {

    private val allocator = allocator ?: SpaceAllocator { fd, bytes -> storageManager.allocateBytes(fd, bytes) }

    private val storageManager get() = context.getSystemService(StorageManager::class.java)

    /**
     * Reserve space for a staged copy. Allocation failure is typed so the caller cannot
     * accidentally continue with an unreserved copy.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    fun reserve(jobId: String, bytes: Long): Reservation {
        // Application-private storage, not the cache dir: cache is exactly what gets reclaimed.
        val target = partFile(jobId)
        return try {
            RandomAccessFile(target, "rw").use { raf ->
                // Do not replace this with getAllocatableBytes(): that only observes space and
                // does not protect the staged upload from cache eviction.
                allocator.allocate(raf.fd, bytes)
            }
            Reservation(jobId, target, bytes, System.currentTimeMillis())
        } catch (error: Exception) {
            target.delete()
            throw StorageReservationDenied(jobId, bytes, error)
        }
    }

    fun release(reservation: Reservation) {
        reservation.file.delete()
    }

    /** Release a reservation after the job row has been persisted or on a failed staging copy. */
    fun releaseFor(jobId: String) {
        partFile(jobId).delete()
    }

    fun deleteStaged(path: String) {
        File(path).delete()
    }

    /** Staged copies live here. Excluded from backup via the manifest's backup rules. */
    /** What the system would make room for, caches of other apps included. Slow: not for the main thread. */
    fun availableBytes(): Long = storageManager.getAllocatableBytes(storageManager.getUuidForPath(context.filesDir))

    fun stagingDir(): File = File(context.filesDir, "amphora/staging").apply { mkdirs() }

    fun stagedFiles(): List<File> = stagingDir().listFiles().orEmpty().toList()

    /**
     * Reclaim those of [files] that belong to no job in [unfinishedJobIds]. Crash-path cleanup for
     * state-machine I5; called by the reconciler, which is the only component that knows which rows
     * are live.
     *
     * Ownership is read from the file's name, not from the row's `stagedPath`: that is written only
     * once a copy is complete, and a worker may be in the middle of one.
     */
    fun collectOrphans(files: List<File>, unfinishedJobIds: List<String>): Int {
        val owned = unfinishedJobIds.mapTo(HashSet()) { partFile(it).name }
        return files.filter { it.name !in owned }.count { it.delete() }
    }

    private fun partFile(jobId: String) = File(stagingDir(), "$jobId.part")

    data class Reservation(val jobId: String, val file: File, val bytes: Long, val acquiredAt: Long)
}

class StorageReservationDenied(
    val jobId: String,
    val requestedBytes: Long,
    cause: Throwable,
) : java.io.IOException("storage reservation denied for $jobId ($requestedBytes bytes)", cause)
