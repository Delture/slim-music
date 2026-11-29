package dev.slimmusic.app

import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.View
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat.Type

class MainActivity : TauriActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    // Android 7 的导航栏只支持浅色图标，需要深色底。
    val darkScrim = if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) Color.BLACK else Color.TRANSPARENT
    enableEdgeToEdge(navigationBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, darkScrim))
    super.onCreate(savedInstanceState)

    val content = findViewById<View>(android.R.id.content)
    ViewCompat.setOnApplyWindowInsetsListener(content) { view, insets ->
      val safe = insets.getInsets(Type.systemBars() or Type.displayCutout() or Type.ime())
      view.setPadding(safe.left, safe.top, safe.right, safe.bottom)
      // WebView 只接收剩余的边距，避免网页再为系统栏或键盘留白。
      insets.inset(safe)
    }
    ViewCompat.requestApplyInsets(content)
  }
}
