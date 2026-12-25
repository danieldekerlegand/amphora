package dev.amphora.example

import android.os.Bundle
import com.facebook.react.ReactActivity
import com.facebook.react.ReactActivityDelegate
import com.facebook.react.defaults.DefaultNewArchitectureEntryPoint.fabricEnabled
import com.facebook.react.defaults.DefaultReactActivityDelegate

class MainActivity : ReactActivity() {

  override fun getMainComponentName(): String = "AmphoraExample"

  override fun createReactActivityDelegate(): ReactActivityDelegate =
      object : DefaultReactActivityDelegate(this, mainComponentName, fabricEnabled) {
        // For e2e/android.sh, which names a file and a server to try them with, or a screen to show.
        override fun getLaunchOptions() = Bundle().apply {
          for (key in listOf("source", "endpoint", "demo")) intent.getStringExtra(key)?.let { putString(key, it) }
        }
      }
}
