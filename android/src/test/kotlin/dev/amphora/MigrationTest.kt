package dev.amphora

import android.content.ContentValues
import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import dev.amphora.store.UploadDatabase
import java.io.File
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** A row holds the only copy of its upload's URL, so an app update must carry every one over. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class MigrationTest {

    @Test
    fun rowsWrittenByVersion1AreKept() = runBlocking {
        val context = RuntimeEnvironment.getApplication()
        val file = context.getDatabasePath("old.db").apply { parentFile!!.mkdirs() }
        SQLiteDatabase.openOrCreateDatabase(file, null).use(::writeVersion1)

        val database = Room.databaseBuilder(context, UploadDatabase::class.java, file.path).allowMainThreadQueries().build()

        assertEquals("https://example.test/files/one", database.uploads().get("job")!!.uploadUrl)
        assertEquals(emptyList<String>(), database.uploads().strayRemotes())
        database.close()
    }

    /** As the checked-in schema of that version says. */
    private fun writeVersion1(db: SQLiteDatabase) {
        val schema = JSONObject(File(System.getProperty("amphora.repoRoot"),
            "android/schemas/dev.amphora.store.UploadDatabase/1.json").readText()).getJSONObject("database")
        val table = schema.getJSONArray("entities").getJSONObject(0)
        db.execSQL(table.getString("createSql").replace("\${TABLE_NAME}", "upload_job"))
        schema.getJSONArray("setupQueries").let { for (i in 0 until it.length()) db.execSQL(it.getString(i)) }
        val row = ContentValues()
        val fields = table.getJSONArray("fields")
        for (i in 0 until fields.length()) fields.getJSONObject(i).run {
            if (!optBoolean("notNull")) return@run
            if (getString("affinity") == "TEXT") row.put(getString("columnName"), "{}") else row.put(getString("columnName"), 1)
        }
        row.put("id", "job")
        row.put("sourceKind", "FILE")
        row.put("state", "PAUSED")
        row.put("uploadUrl", "https://example.test/files/one")
        db.insertOrThrow("upload_job", null, row)
        db.version = 1
    }
}
