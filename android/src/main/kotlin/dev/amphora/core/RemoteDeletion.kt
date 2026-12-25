package dev.amphora.core

import dev.amphora.store.UploadDao
import dev.amphora.transport.TusTransport

/**
 * True once the remote is no longer this job's to delete. False is the server refusing or out of reach, and
 * then the remote is still there to be asked about next time.
 *
 * A server that names an upload after its file gives a second upload of that file the first one's URL. The
 * remote is the second one's from then on, finished or not. Asked once the request is ready to go, because the
 * host may take its time over a token.
 */
internal suspend fun TusTransport.deleteUnlessNamed(dao: UploadDao, uploadUrl: String): Boolean =
    runCatching { terminate(uploadUrl, unless = { dao.isNamed(uploadUrl) }) }.getOrDefault(false)
