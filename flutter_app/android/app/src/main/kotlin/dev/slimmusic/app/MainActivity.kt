package dev.slimmusic.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var bridge: SlimAndroidBridge? = null
    private var pathsChannel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        bridge?.onActivityDestroyed(stopMedia = false)
        pathsChannel?.setMethodCallHandler(null)

        val paths = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "dev.slimmusic.app/paths"
        )
        paths.setMethodCallHandler { call, result ->
            if (call.method == "getAppPaths") {
                // 严格对齐 Tauri 2 存量路径：
                // 数据根目录使用 activity.dataDir（即 applicationInfo.dataDir，含 settings.json/cookie.txt），
                // 不使用 filesDir；缓存基准目录使用 cacheDir（其下再派生 cache/ 与 local_covers/）。
                result.success(
                    mapOf(
                        "dataDir" to applicationInfo.dataDir,
                        "cacheBaseDir" to cacheDir.absolutePath
                    )
                )
            } else {
                result.notImplemented()
            }
        }
        pathsChannel = paths

        bridge = SlimAndroidBridge(
            applicationContext,
            this,
            flutterEngine.dartExecutor.binaryMessenger
        )
    }

    override fun onResume() {
        super.onResume()
        bridge?.onResume()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        bridge?.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onDestroy() {
        val stopMedia = !isChangingConfigurations
        bridge?.onActivityDestroyed(stopMedia)
        bridge = null
        pathsChannel?.setMethodCallHandler(null)
        pathsChannel = null
        super.onDestroy()
    }
}
