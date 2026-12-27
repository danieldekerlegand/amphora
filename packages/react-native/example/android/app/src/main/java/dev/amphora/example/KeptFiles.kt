package dev.amphora.example

import android.content.Intent
import com.facebook.react.ReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.bridge.ReadableArray
import com.facebook.react.uimanager.ViewManager

/** The other end of `pickFile` in src/pick.ts: Android lends the app each file until it is given back. */
class KeptFiles(private val context: ReactApplicationContext) : ReactContextBaseJavaModule(context) {
  override fun getName() = "KeptFiles"

  /** Gives back what no upload in [uris] needs, unless it was lent since [launchedAt]. */
  @ReactMethod
  fun keepOnly(uris: ReadableArray, launchedAt: Double, promise: Promise) {
    try {
      val wanted = uris.toArrayList().toSet()
      val resolver = context.contentResolver
      for (loan in resolver.persistedUriPermissions) {
        if (loan.uri.toString() in wanted || loan.persistedTime >= launchedAt) continue
        val read = if (loan.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0
        val write = if (loan.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0
        resolver.releasePersistableUriPermission(loan.uri, read or write)
      }
      promise.resolve(null)
    } catch (e: Exception) {
      promise.reject("E_FILE", e)
    }
  }
}

class KeptFilesPackage : ReactPackage {
  override fun createNativeModules(context: ReactApplicationContext): List<NativeModule> = listOf(KeptFiles(context))
  override fun createViewManagers(context: ReactApplicationContext): List<ViewManager<*, *>> = emptyList()
}
