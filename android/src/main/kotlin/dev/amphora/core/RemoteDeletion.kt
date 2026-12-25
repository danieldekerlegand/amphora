package dev.amphora.core

import dev.amphora.store.UploadDao
import dev.amphora.transport.TusTransport

/**
 * True once the remote is no longer this job's to delete. False is the server refusing or out of reach, and
 * then the remote is still there to be asked about next time.
 *
 * A server that names an upload after its file gives a second upload of that file the first one's URL. The
 * remote is the second one's from then on, finished or not.
 */
internal suspend fun TusTransport.deleteUnlessNamed(dao: UploadDao, uploadUrl: String): Boolean =
    dao.isNamed(uploadUrl) || runCatching { terminate(uploadUrl) }.getOrDefault(false)
