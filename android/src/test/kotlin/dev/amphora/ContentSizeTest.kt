package dev.amphora

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import dev.amphora.core.AndroidContentSource
import java.io.File
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * What a real [ContentProvider] may say about a size, read through the real resolver. A size taken as 0
 * uploads nothing and reports success, so "unknown" has to be an error.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class ContentSizeTest {

    private val provider = Robolectric.setupContentProvider(Provider::class.java, "sizes")

    @Before
    fun setUp() {
        provider.file = File(RuntimeEnvironment.getApplication().filesDir, "backing").apply { writeBytes(ByteArray(1234)) }
    }

    @Test fun theStatedSizeIsUsed() { provider.size = 77; assertEquals(77, describe()) }
    @Test fun aMissingSizeIsReadFromTheFile() { provider.size = null; assertEquals(1234, describe()) }
    @Test fun aSizeOfZeroIsCheckedAgainstTheFile() { provider.size = 0; assertEquals(1234, describe()) }

    @Test
    fun aSizeNobodyKnowsIsRefused() {
        provider.file = null
        for (stated in listOf(null, 0L)) {
            provider.size = stated
            val outcome = runCatching { describe() }
            assertTrue("$stated gave $outcome", outcome.exceptionOrNull() is IOException)
        }
    }

    private fun describe() = AndroidContentSource(RuntimeEnvironment.getApplication()).describe("content://sizes/one").sizeBytes

    class Provider : ContentProvider() {
        var size: Long? = null
        var file: File? = null

        override fun onCreate() = true
        override fun query(uri: Uri, columns: Array<String>?, where: String?, args: Array<String>?, order: String?): Cursor =
            MatrixCursor(arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)).apply { addRow(arrayOf("one", size)) }
        override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor? =
            file?.let { ParcelFileDescriptor.open(it, ParcelFileDescriptor.MODE_READ_ONLY) }
        override fun getType(uri: Uri): String? = null
        override fun insert(uri: Uri, values: ContentValues?): Uri? = null
        override fun delete(uri: Uri, where: String?, args: Array<String>?) = 0
        override fun update(uri: Uri, values: ContentValues?, where: String?, args: Array<String>?) = 0
    }
}
