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
    fun releaseFor(jobId: String): Boolean = partFile(jobId).delete() or halfFile(jobId).delete()

    /**
     * Keep a copy whose worker was stopped, once it is as long as what was copied and on disk. The other name says
     * so: a copy in progress has its full length from the start, and tells nobody how much of that is real.
     */
    fun keepUnfinished(reservation: Reservation) {
        if (!reservation.file.renameTo(halfFile(reservation.jobId))) reservation.file.delete()
    }

    /** Make what [keepUnfinished] kept the start of the next copy. Returns its length, 0 if there is none. */
    fun takeUnfinished(jobId: String): Long {
        val part = partFile(jobId)
        return if (halfFile(jobId).renameTo(part)) part.length() else 0
    }

    fun deleteStaged(path: String) {
        File(path).delete()
    }

    /** What the system would make room for, caches of other apps included. Slow: not for the main thread. */
    fun availableBytes(): Long = storageManager.getAllocatableBytes(storageManager.getUuidForPath(context.filesDir))

    /** Staged copies live here. Excluded from backup via the manifest's backup rules. */
    fun stagingDir(): File = File(context.filesDir, "amphora/staging").apply { mkdirs() }

    fun stagedFiles(): List<File> = stagingDir().listFiles().orEmpty().toList()

    /**
     * Whose copies are there. Read from the files' names and not from the rows' `stagedPath`, which is written
     * only once a copy is complete.
     */
    fun stagedJobIds(): List<String> = stagedFiles().map { it.nameWithoutExtension }

    private fun partFile(jobId: String) = File(stagingDir(), "$jobId.part")
    private fun halfFile(jobId: String) = File(stagingDir(), "$jobId.half")

    data class Reservation(val jobId: String, val file: File, val bytes: Long, val acquiredAt: Long)
}

class StorageReservationDenied(
    val jobId: String,
    val requestedBytes: Long,
    cause: Throwable,
) : java.io.IOException("storage reservation denied for $jobId ($requestedBytes bytes)", cause)
