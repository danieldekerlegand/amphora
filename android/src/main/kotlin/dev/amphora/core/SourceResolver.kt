package dev.amphora.core

import android.content.Context
import android.net.Uri
import android.os.ParcelFileDescriptor
import androidx.annotation.VisibleForTesting
import dev.amphora.governor.StorageGovernor
import dev.amphora.model.SourceKind
import dev.amphora.model.UploadJob
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileDescriptor
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.security.MessageDigest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Turns a caller-supplied URI into something seekable, copying only when it must.
 *
 * The decision ladder is the whole point (persistence-and-recovery.md §3): a real file, or a
 * content provider that supports seeking, costs **zero** extra storage. Only a non-seekable
 * provider stream forces a staged copy — and that is the single path where low storage can block
 * an upload.
 */
class SourceResolver(
    private val context: Context,
    private val content: ContentSource = AndroidContentSource(context),
    private val flush: (FileDescriptor) -> Unit = { it.sync() },
) {

    /** Throws when the source is missing or its size cannot be learned: a guess of 0 "uploads" nothing. */
    fun probe(uri: String): Probe {
        val parsed = Uri.parse(uri)
        return when (parsed.scheme) {
            null, "file" -> {
                val file = File(parsed.path!!)
                if (!file.isFile) throw FileNotFoundException("no such file: $uri")
                probe(uri, SourceKind.FILE, file.length(), file.lastModified())
            }
            else -> {
                val (size, name) = content.describe(uri)
                probe(uri, SourceKind.CONTENT_URI, size, name.hashCode().toLong())
            }
        }
    }

    private fun probe(uri: String, kind: SourceKind, size: Long, stamp: Long) =
        Probe(kind, size, fingerprint(uri, size, stamp), stamp)

    /** Cheap: (uri, size, mtime). Hashing 4 GB every launch costs minutes and battery for a check
     *  this already answers. See persistence-and-recovery.md §6. */
    private fun fingerprint(uri: String, size: Long, mtime: Long): String =
        MessageDigest.getInstance("SHA-256")
            .digest("$uri|$size|$mtime".toByteArray())
            .joinToString("") { "%02x".format(it) }
            .take(32)

    fun isIntact(job: UploadJob): Boolean = runCatching {
        if (stagedCopy(job) != null) return true
        // A damaged or lost copy can be made again, but not once the server holds bytes from it.
        if (job.stagedPath != null && job.uploadUrl != null) return false
        val probe = probe(job.sourceUri)
        val policy = decodePolicy(job)
        // A provider that misstated its size may since have learned the real one, which a copy told us.
        // One that learns it before the first slice looks edited, and that job has to be enqueued again.
        val stated = policy.statedSize ?: job.sizeBytes
        val corrected = probe.sizeBytes == job.sizeBytes
        // A host that supplied its own fingerprint answers for edits; ours still catches a new size.
        if (policy.hostFingerprint) probe.sizeBytes == stated || corrected
        else probe.fingerprint == job.fingerprint ||
            corrected && fingerprint(job.sourceUri, stated, probe.stamp) == job.fingerprint
    }.getOrDefault(false)

    /**
     * Open for byte-range reads. The provider decides whether the descriptor is seekable at
     * runtime; a seekable descriptor is streamed directly and is never copied to staging.
     */
    fun open(job: UploadJob): SeekableSource {
        job.stagedPath?.let { return SeekableSource.fromFile(File(it)) }
        // The row's own kind, not a re-parse of the URI. `probe` derived it from the scheme at
        // enqueue, so the two answers are the same one — and routing on it keeps `Uri.parse` and
        // every ContentResolver call on the far side of [ContentSource], which is what lets a JVM
        // test present a provider at all.
        if (job.sourceKind == SourceKind.FILE) {
            return SeekableSource.fromFile(File(Uri.parse(job.sourceUri).path!!))
        }
        return content.openSeekable(job.sourceUri)
    }

    /** The recorded copy, if it is all there. */
    private fun stagedCopy(job: UploadJob): File? =
        job.stagedPath?.let(::File)?.takeIf { it.isFile && it.length() == job.sizeBytes }

    /** What will be sent. [copy] is null for a source that is streamed as it is. */
    class Ready(val copy: File?, val sizeBytes: Long)

    /**
     * Makes a copy only when the source genuinely cannot be seeked, and measures what will be sent, since a
     * provider's stated size can be wrong. One that states less than its descriptor holds would be cut short
     * and called complete. One that states more is left to fail when its bytes run out.
     */
    suspend fun stageIfRequired(job: UploadJob, storage: StorageGovernor): Ready {
        stagedCopy(job)?.let { return Ready(it, it.length()) }
        if (job.sourceKind == SourceKind.FILE) return Ready(null, job.sizeBytes)

        try {
            val size = open(job.copy(stagedPath = null)).use { maxOf(job.sizeBytes, it.channel.size()) }
            storage.releaseFor(job.id) // a provider that has fetched the file by now may need no copy of it any more
            return Ready(null, size)
        } catch (_: NonSeekableSourceException) {
            val whole = content.openStream(job.sourceUri).use { stage(job, it, storage) }
            return Ready(whole, whole.length())
        }
    }

    private suspend fun stage(job: UploadJob, source: InputStream, storage: StorageGovernor): File {
        val earlier = storage.takeUnfinished(job.id)
        val reservation = storage.reserve(job.id, maxOf(job.sizeBytes, earlier), earlier)
        try {
            RandomAccessFile(reservation.file, "rw").use { target ->
                val copied = copy(source, target, earlier, reservation, storage)
                // What a pipe whose writer died looks like.
                if (copied == 0L && job.sizeBytes > 0) throw IOException("the source is empty: ${job.sourceUri}")
                target.setLength(copied)
                // Before its name says that it is whole. The reservation gave the file its full length at once, so
                // after a power cut a copy still in memory would be all there, and all zeros.
                flush(target.fd)
            }
            return storage.finish(reservation)
        } catch (error: Throwable) {
            storage.release(reservation) // unless copy() kept it under its other name
            throw error
        }
    }

    class NonSeekableSourceException(uri: String, cause: Throwable) :
        java.io.IOException("content provider is not seekable: $uri", cause)

    /**
     * Stops when the worker does. A copy that ran on would hold the job's lease with nobody to finish it. What it
     * has by then, or when the source breaks off, is kept for the next worker: Android may give each ten minutes, and a long copy that started over
     * every time would never be done. The first [earlier] bytes are there from such a worker. The source can only be
     * read from its start, so they are compared on the way, and copied again from where it is no longer the same.
     */
    private suspend fun copy(
        source: InputStream, target: RandomAccessFile, earlier: Long, reservation: StorageGovernor.Reservation, storage: StorageGovernor,
    ): Long {
        val buffer = ByteArray(256 * 1024)
        val there = ByteArray(buffer.size)
        var at = 0L
        var kept = earlier
        fun keep() {
            target.setLength(maxOf(at, kept))
            flush(target.fd)
            storage.keepUnfinished(reservation)
        }
        try {
            while (true) {
                currentCoroutineContext().ensureActive()
                val read = try { source.read(buffer) } catch (broken: IOException) { keep(); throw broken }
                if (read < 0) return at
                var known = (kept - at).coerceIn(0, read.toLong()).toInt()
                if (known > 0) {
                    target.seek(at)
                    target.readFully(there, 0, known)
                    if (ByteBuffer.wrap(there, 0, known) != ByteBuffer.wrap(buffer, 0, known)) { known = 0; kept = at }
                }
                if (known < read) {
                    target.seek(at + known)
                    target.write(buffer, known, read - known)
                }
                at += read
                // Now and then, so that little is left to do in the seconds a stopped worker has.
                if (at - kept >= flushEvery) { flush(target.fd); kept = at }
            }
        } catch (stopped: CancellationException) {
            keep()
            throw stopped
        }
    }

    companion object {
        @VisibleForTesting internal var flushEvery = 256L * 1024 * 1024
    }

    data class Probe(val kind: SourceKind, val sizeBytes: Long, val fingerprint: String, val stamp: Long)
}

/** A seekable source whose channel can serve byte ranges without creating a copy. */
class SeekableSource private constructor(
    private val input: FileInputStream,
    private val descriptor: ParcelFileDescriptor? = null,
) : AutoCloseable {
    val channel = input.channel

    override fun close() {
        runCatching { input.close() }
        descriptor?.close()
    }

    companion object {
        fun fromFile(file: File) = SeekableSource(FileInputStream(file))

        fun fromDescriptor(pfd: ParcelFileDescriptor): SeekableSource =
            SeekableSource(FileInputStream(pfd.fileDescriptor), pfd)
    }
}
