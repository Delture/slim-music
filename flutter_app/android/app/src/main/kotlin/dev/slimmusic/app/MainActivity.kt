package dev.slimmusic.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.slimmusic.app/paths")
            .setMethodCallHandler { call, result ->
                if (call.method == "getAppPaths") {
                    // 严格对齐 Tauri 2 存量路径：
                    // 数据根目录使用 activity.dataDir（即 applicationInfo.dataDir，含 settings.json/cookie.txt），
                    // 不使用 filesDir；缓存基准目录使用 cacheDir（其下再派生 cache/ 与 local_covers/）。
                    result.success(
                        mapOf(
                            "dataDir" to applicationInfo.dataDir,
                            "cacheBaseDir" to cacheDir.absolutePath,
                        )
                    )
                } else {
                    result.notImplemented()
                }
            }
    }
}
