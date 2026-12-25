package dev.amphora.example

import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import androidx.core.view.WindowCompat
import com.facebook.react.ReactActivity
import com.facebook.react.ReactActivityDelegate
import com.facebook.react.defaults.DefaultNewArchitectureEntryPoint.fabricEnabled
import com.facebook.react.defaults.DefaultReactActivityDelegate

class MainActivity : ReactActivity() {

  override fun getMainComponentName(): String = "AmphoraExample"

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    WindowCompat.setDecorFitsSystemWindows(window, false)
    colorBars(resources.configuration)
  }

  override fun onConfigurationChanged(newConfig: Configuration) {
    super.onConfigurationChanged(newConfig)
    colorBars(newConfig)
  }

  /** For the evidence that src/report.ts writes down. */
  private fun device() = Bundle().apply {
    putString("model", "${Build.MANUFACTURER} ${Build.MODEL}")
    putString("system", "Android ${Build.VERSION.RELEASE}")
    putString("build", Build.DISPLAY)
    putString("app", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
  }

  private fun colorBars(configuration: Configuration) {
    val night = configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES
    WindowCompat.getInsetsController(window, window.decorView).apply {
      isAppearanceLightStatusBars = !night
      isAppearanceLightNavigationBars = !night
    }
  }

  override fun createReactActivityDelegate(): ReactActivityDelegate =
      object : DefaultReactActivityDelegate(this, mainComponentName, fabricEnabled) {
        // For e2e/android.sh, which names a file and a server to try them with, or a screen to show.
        override fun getLaunchOptions() = Bundle().apply {
          for (key in listOf("source", "endpoint", "demo")) intent.getStringExtra(key)?.let { putString(key, it) }
          putBundle("device", device())
        }
      }
}
