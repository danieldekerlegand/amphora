package dev.amphora.store

import androidx.room.*
import dev.amphora.model.UploadJob
import kotlinx.coroutines.flow.Flow

@Dao
interface UploadDao {

    @Query("SELECT * FROM upload_job WHERE id = :id")
    suspend fun get(id: String): UploadJob?

    @Query("SELECT * FROM upload_job ORDER BY createdAt DESC")
    fun observeAll(): Flow<List<UploadJob>>

    /** The reconciler's working set: everything not durably finished. */
    @Query("SELECT * FROM upload_job WHERE state NOT IN ('COMPLETED','FAILED','CANCELED')")
    suspend fun unfinished(): List<UploadJob>

    /** Cancelations whose DELETE never reached the server. Retried opportunistically. */
    @Query("SELECT * FROM upload_job WHERE state = 'CANCELED' AND remoteTerminated = 0")
    suspend fun pendingTerminations(): List<UploadJob>

    /**
     * By a job that still has a use for it, or as a completed upload whose job is gone. A failed job has no use for
     * it: its retry starts over with another.
     */
    @Query("""
        SELECT EXISTS (SELECT 1 FROM upload_job WHERE uploadUrl = :uploadUrl AND state NOT IN ('CANCELED', 'FAILED'))
            OR EXISTS (SELECT 1 FROM kept_remote WHERE uploadUrl = :uploadUrl)
    """)
    suspend fun isNamed(uploadUrl: String): Boolean

    @Query("SELECT uploadUrl FROM stray_remote")
    suspend fun strayRemotes(): List<String>

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun addStrays(remotes: List<StrayRemote>)

    @Query("DELETE FROM stray_remote WHERE uploadUrl = :uploadUrl")
    suspend fun forgetStray(uploadUrl: String)

    /**
     * [update], and the remotes the row stops naming, both or neither. The one it names is no stray: a server
     * that names an upload after its file gives a retry the URL of the upload it replaced.
     */
    @Transaction
    suspend fun transition(job: UploadJob, strays: List<String>) {
        update(job)
        addStrays(strays.map(::StrayRemote))
        job.uploadUrl?.let { forgetStray(it) }
    }

    @Query("DELETE FROM upload_job WHERE id = :id")
    suspend fun delete(id: String)

    /** The row goes, and the remote it leaves behind is remembered, to be deleted or to be [KeptRemote]. */
    @Transaction
    suspend fun remove(id: String, stray: String?, completed: String?) {
        if (stray != null) addStrays(listOf(StrayRemote(stray)))
        if (completed != null) keep(KeptRemote(completed))
        delete(id)
    }

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun keep(remote: KeptRemote)

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insert(job: UploadJob)

    /**
     * Writes everything but the lease, which belongs to the queries below. The row being written was
     * read earlier, and a lease taken or released since would otherwise be undone.
     */
    @Transaction
    suspend fun update(job: UploadJob) {
        val current = get(job.id) ?: return
        write(job.copy(ownerToken = current.ownerToken, leaseExpiresAt = current.leaseExpiresAt))
    }

    /** For [update] only. */
    @Update
    suspend fun write(job: UploadJob)

    /**
     * Compare-and-set on the lease. Returns rows affected; 0 means another runner holds it.
     * This is the enforcement point for state-machine I8 — a re-enqueued Worker racing a
     * surviving runner must lose here rather than double-PATCH the same upload URL.
     *
     * Tokens start with the [process] that took them. A lease from any other process is free
     * whatever its expiry: only one instance of a process lives at a time, so its holder is dead,
     * and WorkManager re-runs an interrupted worker well inside the lease it left behind.
     */
    @Query("""
        UPDATE upload_job SET ownerToken = :token, leaseExpiresAt = :expiresAt, updatedAt = :now
        WHERE id = :id AND (ownerToken IS NULL OR ownerToken = :token OR leaseExpiresAt < :now
            OR substr(ownerToken, 1, length(:process)) != :process)
    """)
    suspend fun tryAcquireLease(id: String, process: String, token: String, expiresAt: Long, now: Long): Int

    @Query("UPDATE upload_job SET ownerToken = NULL WHERE id = :id AND ownerToken = :token")
    suspend fun releaseLease(id: String, token: String)

    @Query("UPDATE upload_job SET leaseExpiresAt = :expiresAt WHERE id = :id AND ownerToken = :token")
    suspend fun renewLease(id: String, token: String, expiresAt: Long)

    @Query("UPDATE upload_job SET ownerToken = NULL WHERE leaseExpiresAt < :now")
    suspend fun breakStaleLeases(now: Long)

    /** Completed rows are retained, not deleted — "did it upload last Tuesday?" is a real question. */
    @Transaction
    suspend fun pruneCompleted(before: Long) {
        keepCompleted(before)
        deleteCompleted(before)
    }

    /** For [pruneCompleted] only, like the next. */
    @Query("""
        INSERT OR IGNORE INTO kept_remote (uploadUrl) SELECT uploadUrl FROM upload_job
        WHERE state = 'COMPLETED' AND completedAt < :before AND uploadUrl IS NOT NULL
    """)
    suspend fun keepCompleted(before: Long)

    @Query("DELETE FROM upload_job WHERE state = 'COMPLETED' AND completedAt < :before")
    suspend fun deleteCompleted(before: Long)
}
