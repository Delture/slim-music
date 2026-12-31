package dev.slimmusic.app

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.MediaStore
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Flutter 与 Android 原生能力之间的桥接层。
 * - MethodChannel: dev.slimmusic.app/android
 * - EventChannel:  dev.slimmusic.app/android/events
 * 所有 Channel 结果与事件均在主线程回调。
 */
class SlimAndroidBridge(
    context: Context,
    activity: MainActivity,
    messenger: BinaryMessenger
) {
    private val appContext: Context = context.applicationContext
    private var activity: MainActivity? = activity
    private val libraryRepository = SlimLibraryRepository(appContext)
    private val updateManager = SlimUpdateManager(appContext)
    private val libraryExecutor: ExecutorService = Executors.newFixedThreadPool(2)
    private val mainHandler = Handler(Looper.getMainLooper())

    private val androidChannel = MethodChannel(messenger, CHANNEL_ANDROID)
    private val eventChannel = EventChannel(messenger, CHANNEL_EVENTS)
    private var listeningSink: EventChannel.EventSink? = null

    private var libraryObserverRegistered = false
    private val notifyLibraryChanged = Runnable {
        emitEvent(mapOf("type" to "libraryChanged"))
    }
    private val libraryObserver = object : ContentObserver(Handler(Looper.getMainLooper())) {
        override fun onChange(selfChange: Boolean) {
            scheduleLibraryChanged()
        }

        override fun onChange(selfChange: Boolean, uri: Uri?) {
            scheduleLibraryChanged()
        }
    }

    private data class PendingPermissionRequest(
        val permission: String,
        val result: MethodChannel.Result
    )

    private val permissionQueue = ArrayDeque<PendingPermissionRequest>()
    private var permissionRequestInFlight: PendingPermissionRequest? = null

    private var mediaActive = false
    private var mediaService: SlimMediaService? = null
    private var mediaBound = false
    private var mediaBindingRequested = false
    private var pendingMediaSnapshot: Map<*, *>? = null
    private var mediaBindGeneration: Long = 0L
    private var activeConnection: ServiceConnection? = null

    private fun createServiceConnection(bindGen: Long): ServiceConnection {
        return object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
                if (bindGen != mediaBindGeneration || !mediaBindingRequested) return
                val localBinder = service as? SlimMediaService.LocalBinder ?: return
                mediaService = localBinder.getService()
                mediaBound = true
                val pending = pendingMediaSnapshot
                if (pending != null && (mediaActive || SlimMediaService.isRunning)) {
                    mediaService?.updateSnapshot(pending)
                }
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                if (bindGen != mediaBindGeneration) return
                mediaService = null
                mediaBound = false
                mediaActive = false
                mediaBindingRequested = false
            }

            override fun onBindingDied(name: ComponentName?) {
                if (bindGen != mediaBindGeneration) return
                mediaService = null
                mediaBound = false
                mediaActive = false
                mediaBindingRequested = false
                try {
                    appContext.unbindService(this)
                } catch (_: Exception) {
                }
            }
        }
    }

    init {
        androidChannel.setMethodCallHandler { call, result ->
            handleMethodCall(call, result)
        }
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                listeningSink = events
                globalEventSink = events
                registerLibraryObserver()
            }

            override fun onCancel(arguments: Any?) {
                val sink = listeningSink
                listeningSink = null
                if (globalEventSink === sink) {
                    globalEventSink = null
                }
                unregisterLibraryObserver()
            }
        })
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasAudioPermission" -> result.success(hasAudioPermission())
            "requestAudioPermission" -> requestAudioPermission(result)
            "requestNotificationPermission" -> requestNotificationPermission(result)
            "queryAudio" -> handleQueryAudio(result)
            "albumCovers" -> handleAlbumCovers(result)
            "readLrc" -> handleReadLrc(call, result)
            "setSystemBarTheme" -> handleSetSystemBarTheme(call, result)
            "moveToBack" -> {
                activity?.moveTaskToBack(true)
                result.success(null)
            }
            "getAppVersion" -> handleGetAppVersion(result)
            "openUrl" -> handleOpenUrl(call, result)
            "downloadApk" -> {
                val url = call.argument<String>("url") ?: ""
                result.success(updateManager.downloadApk(url))
            }
            "downloadStatus" -> result.success(updateManager.downloadStatus())
            "installApk" -> result.success(updateManager.installApk())
            "mediaStart" -> {
                val snapshot = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                result.success(handleMediaStart(snapshot))
            }
            "mediaUpdate" -> {
                val snapshot = call.arguments as? Map<*, *> ?: emptyMap<String, Any?>()
                result.success(handleMediaUpdate(snapshot))
            }
            "mediaStop" -> {
                handleMediaStop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun hasAudioPermission(): Boolean {
        val permission = audioPermissionName()
        return ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun audioPermissionName(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    private fun checkPermission(permission: String): Boolean {
        return ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun requestAudioPermission(result: MethodChannel.Result) {
        val permission = audioPermissionName()
        if (checkPermission(permission)) {
            result.success(true)
        } else {
            enqueuePermission(permission, result)
        }
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (checkPermission(permission)) {
            result.success(true)
        } else {
            enqueuePermission(permission, result)
        }
    }

    private fun enqueuePermission(permission: String, result: MethodChannel.Result) {
        val currentActivity = activity
        if (currentActivity == null || currentActivity.isFinishing || currentActivity.isDestroyed) {
            result.error("ACTIVITY_DESTROYED", "Activity 已销毁，无法请求权限", null)
            return
        }
        permissionQueue.addLast(PendingPermissionRequest(permission, result))
        dispatchNextPermission()
    }

    private fun dispatchNextPermission() {
        if (permissionRequestInFlight != null) return
        val currentActivity = activity
        if (currentActivity == null || currentActivity.isFinishing || currentActivity.isDestroyed) {
            failPendingPermissions("ACTIVITY_DESTROYED", "Activity 已销毁，权限请求已取消")
            return
        }
        if (permissionQueue.isEmpty()) return
        val next = permissionQueue.removeFirst()
        permissionRequestInFlight = next
        try {
            ActivityCompat.requestPermissions(
                currentActivity,
                arrayOf(next.permission),
                PERMISSION_REQUEST_CODE
            )
        } catch (e: Exception) {
            permissionRequestInFlight = null
            next.result.error("PERMISSION_REQUEST_FAILED", e.message ?: "权限请求失败", null)
            dispatchNextPermission()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (requestCode != PERMISSION_REQUEST_CODE) return
        val current = permissionRequestInFlight ?: return
        permissionRequestInFlight = null
        val granted = checkPermission(current.permission)
        current.result.success(granted)
        dispatchNextPermission()
    }

    private fun failPendingPermissions(code: String, message: String) {
        val inFlight = permissionRequestInFlight
        permissionRequestInFlight = null
        if (inFlight != null) {
            try {
                inFlight.result.error(code, message, null)
            } catch (_: Exception) {
            }
        }
        while (permissionQueue.isNotEmpty()) {
            val pending = permissionQueue.removeFirst()
            try {
                pending.result.error(code, message, null)
            } catch (_: Exception) {
            }
        }
    }

    private fun handleQueryAudio(result: MethodChannel.Result) {
        if (!hasAudioPermission()) {
            result.error("PERMISSION_DENIED", "未授予音频读取权限", null)
            return
        }
        try {
            libraryExecutor.execute {
                try {
                    val tracks = libraryRepository.queryAudio()
                    mainHandler.post {
                        result.success(mapOf("tracks" to tracks))
                    }
                } catch (_: SecurityException) {
                    mainHandler.post {
                        result.error("PERMISSION_DENIED", "未授予音频读取权限", null)
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        result.error("QUERY_FAILED", e.message ?: "查询本地音乐失败", null)
                    }
                }
            }
        } catch (e: Exception) {
            result.error("TASK_REJECTED", e.message ?: "后台任务不可用", null)
        }
    }

    private fun handleAlbumCovers(result: MethodChannel.Result) {
        try {
            libraryExecutor.execute {
                try {
                    val covers = libraryRepository.albumCovers()
                    mainHandler.post {
                        result.success(mapOf("covers" to covers))
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        result.error("COVERS_FAILED", e.message ?: "读取专辑封面失败", null)
                    }
                }
            }
        } catch (e: Exception) {
            result.error("TASK_REJECTED", e.message ?: "后台任务不可用", null)
        }
    }

    private fun handleReadLrc(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri") ?: ""
        try {
            libraryExecutor.execute {
                try {
                    val data = libraryRepository.readLrc(uri)
                    val lrcB64 = data["lrcB64"] ?: ""
                    val tlyricB64 = data["tlyricB64"] ?: ""
                    mainHandler.post {
                        result.success(
                            mapOf(
                                "lrcB64" to lrcB64,
                                "tlyricB64" to tlyricB64
                            )
                        )
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        result.error("LRC_FAILED", e.message ?: "读取歌词失败", null)
                    }
                }
            }
        } catch (e: Exception) {
            result.error("TASK_REJECTED", e.message ?: "后台任务不可用", null)
        }
    }

    private fun handleSetSystemBarTheme(call: MethodCall, result: MethodChannel.Result) {
        val background = call.argument<String>("background")
        val light = call.argument<Boolean>("light") ?: false
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("NO_ACTIVITY", "Activity 不可用", null)
            return
        }
        try {
            val color = Color.parseColor(background ?: "#000000")
            val window = currentActivity.window
            window.setBackgroundDrawable(ColorDrawable(color))
            val controller = WindowCompat.getInsetsController(window, window.decorView)
            controller.isAppearanceLightStatusBars = light
            controller.isAppearanceLightNavigationBars = light
            result.success(null)
        } catch (e: Exception) {
            result.error("SET_SYSTEM_BAR_FAILED", e.message ?: "设置系统栏失败", null)
        }
    }

    private fun handleGetAppVersion(result: MethodChannel.Result) {
        try {
            val packageInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.packageManager.getPackageInfo(
                    appContext.packageName,
                    PackageManager.PackageInfoFlags.of(0)
                )
            } else {
                getPackageInfoLegacy()
            }
            val versionName = packageInfo.versionName?.trim()
            if (versionName.isNullOrEmpty()) {
                result.error("VERSION_UNAVAILABLE", "无法读取应用版本号", null)
            } else {
                result.success(versionName)
            }
        } catch (e: Exception) {
            result.error("VERSION_UNAVAILABLE", e.message ?: "无法读取应用版本号", null)
        }
    }

    @Suppress("DEPRECATION")
    private fun getPackageInfoLegacy(): PackageInfo {
        return appContext.packageManager.getPackageInfo(appContext.packageName, 0)
    }

    private fun handleOpenUrl(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url") ?: ""
        val uri = try {
            Uri.parse(url)
        } catch (_: Exception) {
            null
        }
        val scheme = uri?.scheme?.lowercase()
        if (uri == null ||
            (scheme != "http" && scheme != "https") ||
            uri.host.isNullOrEmpty()
        ) {
            result.success(false)
            return
        }
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            val context = activity ?: appContext
            context.startActivity(intent)
            result.success(true)
        } catch (_: Exception) {
            result.success(false)
        }
    }

    private fun handleMediaStart(snapshot: Map<*, *>): Boolean {
        val started = SlimMediaService.start(appContext, snapshot)
        if (!started) return false
        mediaActive = true
        pendingMediaSnapshot = snapshot
        val service = mediaService
        if (service != null) {
            service.updateSnapshot(snapshot)
        } else {
            bindMediaService()
        }
        return true
    }

    private fun handleMediaUpdate(snapshot: Map<*, *>): Boolean {
        pendingMediaSnapshot = snapshot
        val service = mediaService
        if (service != null) {
            return service.updateSnapshot(snapshot)
        }
        if (!mediaActive && SlimMediaService.isRunning) {
            mediaActive = true
        }
        if (mediaActive) {
            bindMediaService()
            return true
        }
        return false
    }

    private fun handleMediaStop() {
        mediaActive = false
        pendingMediaSnapshot = null
        val service = mediaService
        mediaService = null
        try {
            service?.shutdown()
        } catch (_: Exception) {
        }
        unbindMediaServiceOnly()
        try {
            appContext.stopService(Intent(appContext, SlimMediaService::class.java))
        } catch (_: Exception) {
        }
    }

    private fun bindMediaService() {
        if (mediaBindingRequested || mediaBound) return
        mediaBindGeneration++
        val bindGen = mediaBindGeneration
        val connection = createServiceConnection(bindGen)
        activeConnection = connection
        try {
            val intent = Intent(appContext, SlimMediaService::class.java)
            val bound = appContext.bindService(intent, connection, Context.BIND_AUTO_CREATE)
            mediaBindingRequested = bound
            if (!bound && activeConnection === connection) {
                activeConnection = null
            }
        } catch (_: Exception) {
            mediaBindingRequested = false
            if (activeConnection === connection) {
                activeConnection = null
            }
        }
    }

    private fun unbindMediaServiceOnly() {
        mediaActive = false
        pendingMediaSnapshot = null
        mediaService = null
        mediaBound = false
        mediaBindingRequested = false
        mediaBindGeneration++
        val connection = activeConnection
        activeConnection = null
        if (connection != null) {
            try {
                appContext.unbindService(connection)
            } catch (_: Exception) {
            }
        }
    }

    fun onResume() {
        try {
            if (updateManager.onActivityResume()) {
                emitEvent(mapOf("type" to "apkInstall", "state" to "installerLaunched"))
            }
        } catch (_: Exception) {
        }
    }

    /** Activity 销毁入口；仅纯粹配置变更时保留前台媒体服务，其余销毁停止媒体服务。 */
    fun onActivityDestroyed(stopMedia: Boolean) {
        failPendingPermissions("ACTIVITY_DESTROYED", "Activity 已销毁，待决请求已取消")
        activity = null
        updateManager.close()
        if (stopMedia) {
            handleMediaStop()
        } else {
            // 配置变更：不停止前台媒体服务，只释放旧 Activity 的本地绑定
            unbindMediaServiceOnly()
        }
        unregisterLibraryObserver()
        val sink = listeningSink
        listeningSink = null
        if (globalEventSink === sink) {
            globalEventSink = null
        }
        try {
            androidChannel.setMethodCallHandler(null)
        } catch (_: Exception) {
        }
        try {
            eventChannel.setStreamHandler(null)
        } catch (_: Exception) {
        }
        try {
            libraryExecutor.shutdownNow()
        } catch (_: Exception) {
        }
    }

    private fun registerLibraryObserver() {
        if (libraryObserverRegistered) return
        try {
            appContext.contentResolver.registerContentObserver(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                true,
                libraryObserver
            )
            libraryObserverRegistered = true
        } catch (_: Exception) {
        }
    }

    private fun unregisterLibraryObserver() {
        mainHandler.removeCallbacks(notifyLibraryChanged)
        if (!libraryObserverRegistered) return
        try {
            appContext.contentResolver.unregisterContentObserver(libraryObserver)
        } catch (_: Exception) {
        }
        libraryObserverRegistered = false
    }

    private fun scheduleLibraryChanged() {
        mainHandler.removeCallbacks(notifyLibraryChanged)
        mainHandler.postDelayed(notifyLibraryChanged, LIBRARY_DEBOUNCE_MS)
    }

    companion object {
        private const val CHANNEL_ANDROID = "dev.slimmusic.app/android"
        private const val CHANNEL_EVENTS = "dev.slimmusic.app/android/events"
        private const val PERMISSION_REQUEST_CODE = 4201
        private const val LIBRARY_DEBOUNCE_MS = 1200L

        private val eventHandler = Handler(Looper.getMainLooper())

        @Volatile
        var globalEventSink: EventChannel.EventSink? = null

        fun emitEvent(event: Map<String, Any?>) {
            eventHandler.post {
                try {
                    globalEventSink?.success(event)
                } catch (_: Exception) {
                }
            }
        }
    }
}
