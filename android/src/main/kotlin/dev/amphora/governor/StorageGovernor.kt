package dev.amphora.governor

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.storage.StorageManager
import androidx.annotation.RequiresApi
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.receiveAsFlow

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

    private val signal = Channel<Unit>(Channel.CONFLATED)

    /**
     * The device was low on space and no longer is. For one listener. It is only a hint: the system says so about its
     * own threshold, and nothing at all when an upload that needs much more could now have it. So blocked jobs also poll.
     */
    val freed: Flow<Unit> = signal.receiveAsFlow()

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { signal.trySend(Unit) }
    }

    /** Only while the process lives. Since Android 8 a manifest cannot ask for this one. */
    fun start() {
        @Suppress("DEPRECATION") // no replacement tells an app that is not the one that was refused
        context.registerReceiver(receiver, IntentFilter(Intent.ACTION_DEVICE_STORAGE_OK))
    }

    fun stop() = context.unregisterReceiver(receiver)

    /**
     * Reserve space for a staged copy. Allocation failure is typed so the caller cannot
     * accidentally continue with an unreserved copy. The first [earlier] bytes, which [takeUnfinished] found, are kept
     * then for when there is room.
     */
    @RequiresApi(Build.VERSION_CODES.O)
    fun reserve(jobId: String, bytes: Long, earlier: Long = 0): Reservation {
        // Application-private storage, not the cache dir: cache is exactly what gets reclaimed.
        partFile(jobId).delete() // it is being made again, and would take the space twice
        val target = copyingFile(jobId)
        return try {
            RandomAccessFile(target, "rw").use { raf ->
                // Do not replace this with getAllocatableBytes(): that only observes space and
                // does not protect the staged upload from cache eviction.
                allocator.allocate(raf.fd, bytes)
            }
            Reservation(jobId, target, bytes, System.currentTimeMillis())
        } catch (error: Exception) {
            if (earlier > 0) runCatching {
                RandomAccessFile(target, "rw").use { it.setLength(earlier) }
                target.renameTo(halfFile(jobId))
            }
            target.delete()
            throw StorageReservationDenied(jobId, bytes, error)
        }
    }

    /**
     * The copy is whole and on disk. Only now does it get the name that a row may give: the row of a copy that is
     * made again names it already, and a copy in progress has its full length from the start.
     */
    fun finish(reservation: Reservation): File {
        val whole = partFile(reservation.jobId)
        if (!reservation.file.renameTo(whole)) throw IOException("cannot rename ${reservation.file}")
        return whole
    }

    fun release(reservation: Reservation) {
        reservation.file.delete()
    }

    /** Release a reservation after the job row has been persisted or on a failed staging copy. */
    fun releaseFor(jobId: String): Boolean = 
        listOf(partFile(jobId), copyingFile(jobId), halfFile(jobId)).count { it.delete() } > 0

    /**
     * Keep a copy that was interrupted, once it is as long as what was copied and on disk. The other name says so:
     * a copy in progress tells nobody how much of its length is real.
     */
    fun keepUnfinished(reservation: Reservation) {
        if (!reservation.file.renameTo(halfFile(reservation.jobId))) reservation.file.delete()
    }

    /** A whole copy that no row names yet, and whose job was stopped just then. The next worker starts from it. */
    fun setAside(jobId: String) { partFile(jobId).renameTo(halfFile(jobId)) }

    /** Make what [keepUnfinished] kept the start of the next copy. Returns its length, 0 if there is none. */
    fun takeUnfinished(jobId: String): Long {
        val copying = copyingFile(jobId)
        return if (halfFile(jobId).renameTo(copying)) copying.length() else 0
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
    private fun copyingFile(jobId: String) = File(stagingDir(), "$jobId.copying")
    private fun halfFile(jobId: String) = File(stagingDir(), "$jobId.half")

    data class Reservation(val jobId: String, val file: File, val bytes: Long, val acquiredAt: Long)
}

class StorageReservationDenied(
    val jobId: String,
    val requestedBytes: Long,
    cause: Throwable,
) : java.io.IOException("storage reservation denied for $jobId ($requestedBytes bytes)", cause)
