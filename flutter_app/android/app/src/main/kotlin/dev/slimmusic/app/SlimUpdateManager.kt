package dev.slimmusic.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Android 应用内更新：仅接受 https 下载，支持有限重定向与原子落盘；只持有 applicationContext。
 */
class SlimUpdateManager(context: Context) {
    private val appContext = context.applicationContext
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val lock = Any()

    @Volatile
    private var state: String = "idle"

    @Volatile
    private var received: Long = 0L

    @Volatile
    private var total: Long = 0L

    @Volatile
    private var error: String = ""

    @Volatile
    private var downloadGeneration: Long = 0L

    @Volatile
    private var completedGeneration: Long = 0L

    @Volatile
    private var closed: Boolean = false

    private var pendingInstall: Boolean = false

    private val updateDir: File
        get() = File(appContext.cacheDir, "update")

    private val apkFile: File
        get() = File(updateDir, "update.apk")

    private val partFile: File
        get() = File(updateDir, "update.apk.part")

    private fun statusMap(): Map<String, Any> {
        return mapOf(
            "state" to state,
            "received" to received,
            "total" to total,
            "error" to error
        )
    }

    fun downloadStatus(): Map<String, Any> {
        synchronized(lock) {
            return statusMap()
        }
    }

    fun downloadApk(url: String): Map<String, Any> {
        synchronized(lock) {
            if (state == "downloading") {
                return statusMap()
            }
            if (!isValidHttpsUrl(url)) {
                state = "error"
                received = 0L
                total = 0L
                error = "仅支持合法的 https 下载地址"
                completedGeneration = 0L
                pendingInstall = false
                return statusMap()
            }
            val gen = downloadGeneration + 1L
            downloadGeneration = gen
            completedGeneration = 0L
            pendingInstall = false
            state = "downloading"
            received = 0L
            total = 0L
            error = ""
            try {
                executor.execute {
                    runDownload(url, gen)
                }
            } catch (e: Exception) {
                state = "error"
                error = e.message ?: "下载任务启动失败"
                completedGeneration = 0L
            }
            return statusMap()
        }
    }

    fun close() {
        synchronized(lock) {
            closed = true
            downloadGeneration++
            completedGeneration = 0L
            pendingInstall = false
        }
        executor.shutdownNow()
    }

    private fun isValidHttpsUrl(url: String): Boolean {
        return try {
            val parsed = URL(url)
            parsed.protocol.equals("https", ignoreCase = true) && !parsed.host.isNullOrEmpty()
        } catch (_: Exception) {
            false
        }
    }

    private fun runDownload(url: String, gen: Long) {
        val dir = updateDir
        val part = partFile
        val apk = apkFile
        var connection: HttpURLConnection? = null
        try {
            if (!dir.exists() && !dir.mkdirs()) {
                throw Exception("无法创建更新目录")
            }
            // 新下载代际先清理旧安装包与临时文件
            if (apk.exists() && !apk.delete()) {
                throw Exception("无法清理旧安装包")
            }
            if (part.exists() && !part.delete()) {
                throw Exception("无法清理临时安装包")
            }
            var currentUrl = URL(url)
            var hops = 0
            while (true) {
                if (!currentUrl.protocol.equals("https", ignoreCase = true) || currentUrl.host.isNullOrEmpty()) {
                    throw Exception("仅支持 https 下载地址")
                }
                val rawCandidate = try {
                    currentUrl.openConnection() as? HttpURLConnection
                } catch (_: Exception) {
                    null
                }
                val candidate = rawCandidate ?: throw Exception("无法建立下载连接")
                connection = candidate
                candidate.instanceFollowRedirects = false
                candidate.connectTimeout = 15_000
                candidate.readTimeout = 30_000
                candidate.setRequestProperty("User-Agent", "SlimMusic")
                val code = candidate.responseCode
                if (code in 300..399) {
                    val location = candidate.getHeaderField("Location")
                    candidate.disconnect()
                    connection = null
                    if (location.isNullOrEmpty()) {
                        throw Exception("重定向缺少 Location")
                    }
                    if (hops >= 8) {
                        throw Exception("重定向次数过多")
                    }
                    hops++
                    val next = try {
                        URL(currentUrl, location)
                    } catch (_: Exception) {
                        throw Exception("无效的重定向地址")
                    }
                    if (!next.protocol.equals("https", ignoreCase = true) || next.host.isNullOrEmpty()) {
                        throw Exception("重定向必须保持 https")
                    }
                    currentUrl = next
                    continue
                }
                if (code != 200) {
                    candidate.disconnect()
                    connection = null
                    throw Exception("HTTP $code")
                }
                break
            }
            val conn = connection ?: throw Exception("无法建立下载连接")
            val declaredLength = conn.contentLengthLong
            synchronized(lock) {
                if (closed || downloadGeneration != gen) {
                    throw Exception("下载已取消")
                }
                total = if (declaredLength > 0L) declaredLength else 0L
                received = 0L
            }
            var written = 0L
            conn.inputStream.use { input ->
                val output = FileOutputStream(part)
                try {
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        if (closed || downloadGeneration != gen) {
                            throw Exception("下载已取消")
                        }
                        val read = input.read(buffer)
                        if (read < 0) break
                        if (read == 0) continue
                        if (closed || downloadGeneration != gen) {
                            throw Exception("下载已取消")
                        }
                        output.write(buffer, 0, read)
                        written += read
                        received = written
                    }
                    output.flush()
                    output.fd.sync()
                } finally {
                    try {
                        output.close()
                    } catch (_: Exception) {
                    }
                }
            }
            if (declaredLength >= 0L && written != declaredLength) {
                throw Exception("下载文件大小不一致")
            }
            synchronized(lock) {
                if (closed || downloadGeneration != gen) {
                    try {
                        if (part.exists()) part.delete()
                    } catch (_: Exception) {
                    }
                    return
                }
                if (!part.renameTo(apk)) {
                    try {
                        if (part.exists()) part.delete()
                    } catch (_: Exception) {
                    }
                    throw Exception("重命名安装包失败")
                }
                received = written
                total = if (declaredLength > 0L) declaredLength else written
                error = ""
                completedGeneration = gen
                state = "done"
            }
        } catch (e: Exception) {
            try {
                if (part.exists()) part.delete()
            } catch (_: Exception) {
            }
            synchronized(lock) {
                if (downloadGeneration == gen) {
                    completedGeneration = 0L
                    error = e.message ?: "下载失败"
                    state = "error"
                }
            }
        } finally {
            try {
                connection?.disconnect()
            } catch (_: Exception) {
            }
        }
    }

    fun installApk(): Map<String, Any> {
        val valid = synchronized(lock) {
            state == "done" &&
                downloadGeneration != 0L &&
                completedGeneration == downloadGeneration
        }
        val apk = apkFile
        if (!valid || !apk.exists()) {
            pendingInstall = false
            return mapOf("state" to "missing", "message" to "安装包不存在或尚未下载完成")
        }
        if (canRequestPackageInstalls()) {
            pendingInstall = false
            return launchInstaller(apk)
        }
        pendingInstall = true
        return try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:" + appContext.packageName)
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
            mapOf("state" to "permissionRequired")
        } catch (e: Exception) {
            pendingInstall = false
            mapOf("state" to "failed", "message" to (e.message ?: "无法打开未知来源设置"))
        }
    }

    /** 从系统未知来源授权页返回时调用；成功拉起安装器返回 true。 */
    fun onActivityResume(): Boolean {
        if (!pendingInstall) return false
        if (!canRequestPackageInstalls()) return false
        val valid = synchronized(lock) {
            state == "done" &&
                downloadGeneration != 0L &&
                completedGeneration == downloadGeneration
        }
        val apk = apkFile
        if (!valid || !apk.exists()) {
            pendingInstall = false
            return false
        }
        pendingInstall = false
        val result = launchInstaller(apk)
        return result["state"] == "started"
    }

    private fun canRequestPackageInstalls(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            appContext.packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    private fun launchInstaller(file: File): Map<String, Any> {
        return try {
            val uri = FileProvider.getUriForFile(
                appContext,
                appContext.packageName + ".fileprovider",
                file
            )
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            appContext.startActivity(intent)
            mapOf("state" to "started")
        } catch (e: Exception) {
            mapOf("state" to "failed", "message" to (e.message ?: "启动安装器失败"))
        }
    }
}
