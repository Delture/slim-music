package dev.slimmusic.app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Handler
import android.os.Looper
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * 系统媒体通知使用的最小封面缓存：
 * - 后台解码绝对路径 / file:// / content:// / https://；
 * - 按最长边 512px 采样缩放；
 * - 只保留当前一张 Bitmap，并用代际号阻止旧曲目封面覆盖新曲目。
 */
class SlimArtworkCache(context: Context) {
    private val appContext = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val generation = AtomicLong(0L)

    @Volatile
    private var current: Bitmap? = null

    @Volatile
    private var released = false

    /** 发起加载。回调始终在主线程触发；无封面或失败时回调 null。 */
    fun load(uri: String?, onLoaded: (Bitmap?) -> Unit) {
        if (released) {
            onLoaded(null)
            return
        }
        val gen = generation.incrementAndGet()
        current = null
        if (uri.isNullOrBlank()) {
            onLoaded(null)
            return
        }
        try {
            executor.execute {
                val bitmap = try {
                    decode(uri)
                } catch (_: Throwable) {
                    null
                }
                mainHandler.post {
                    if (released || generation.get() != gen) {
                        return@post
                    }
                    current = bitmap
                    try {
                        onLoaded(bitmap)
                    } catch (_: Exception) {
                    }
                }
            }
        } catch (_: Exception) {
            onLoaded(null)
        }
    }

    /** 切换曲目时立即丢弃旧封面与仍在途的解码结果。 */
    fun clear() {
        generation.incrementAndGet()
        current = null
    }

    fun release() {
        released = true
        generation.incrementAndGet()
        current = null
        try {
            executor.shutdownNow()
        } catch (_: Exception) {
        }
        mainHandler.removeCallbacksAndMessages(null)
    }

    private fun decode(rawUri: String): Bitmap? {
        val trimmed = rawUri.trim()
        if (trimmed.isEmpty()) return null
        return when {
            trimmed.startsWith("https://", ignoreCase = true) -> decodeHttps(trimmed)
            trimmed.startsWith("http://", ignoreCase = true) -> null
            trimmed.startsWith("content://", ignoreCase = true) -> {
                val uri = Uri.parse(trimmed)
                decodeSampled {
                    appContext.contentResolver.openInputStream(uri)
                }
            }
            trimmed.startsWith("file://", ignoreCase = true) -> {
                val path = Uri.parse(trimmed).path ?: return null
                decodeFile(File(path))
            }
            else -> decodeFile(File(trimmed))
        }
    }

    private fun decodeFile(file: File): Bitmap? {
        if (!file.exists() || !file.canRead()) return null
        return decodeSampled { file.inputStream() }
    }

    private fun decodeSampled(open: () -> InputStream?): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        open()?.use { input ->
            BitmapFactory.decodeStream(input, null, bounds)
        }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val sample = calculateInSampleSize(bounds.outWidth, bounds.outHeight, MAX_EDGE)
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = open()?.use { input ->
            BitmapFactory.decodeStream(input, null, options)
        } ?: return null
        return scaleDownToMaxEdge(decoded, MAX_EDGE)
    }

    private fun decodeHttps(urlString: String): Bitmap? {
        val bytes = downloadBytes(urlString) ?: return null
        if (bytes.isEmpty()) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val sample = calculateInSampleSize(bounds.outWidth, bounds.outHeight, MAX_EDGE)
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: return null
        return scaleDownToMaxEdge(decoded, MAX_EDGE)
    }

    private fun downloadBytes(urlString: String): ByteArray? {
        var currentUrl = try {
            URL(urlString)
        } catch (_: Exception) {
            return null
        }
        var hops = 0
        while (true) {
            if (!currentUrl.protocol.equals("https", ignoreCase = true) || currentUrl.host.isNullOrEmpty()) {
                return null
            }
            val rawConnection = try {
                currentUrl.openConnection() as? HttpURLConnection
            } catch (_: Exception) {
                null
            }
            val connection = rawConnection ?: return null
            var nextUrl: URL? = null
            try {
                connection.instanceFollowRedirects = false
                connection.connectTimeout = CONNECT_TIMEOUT_MS
                connection.readTimeout = READ_TIMEOUT_MS
                connection.setRequestProperty("User-Agent", "SlimMusic")
                val code = connection.responseCode
                if (code in 300..399) {
                    val location = connection.getHeaderField("Location")
                    if (location.isNullOrEmpty() || hops >= MAX_REDIRECTS) return null
                    hops++
                    val next = URL(currentUrl, location)
                    if (!next.protocol.equals("https", ignoreCase = true) || next.host.isNullOrEmpty()) {
                        return null
                    }
                    nextUrl = next
                } else if (code != 200) {
                    return null
                } else {
                    val declaredLength = connection.contentLengthLong
                    if (declaredLength > MAX_ARTWORK_BYTES) throw Exception("封面过大")
                    val out = ByteArrayOutputStream()
                    connection.inputStream.use { input ->
                        val buffer = ByteArray(16 * 1024)
                        var total = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read == 0) continue
                            total += read
                            if (total > MAX_ARTWORK_BYTES) throw Exception("封面过大")
                            out.write(buffer, 0, read)
                        }
                    }
                    return out.toByteArray()
                }
            } catch (_: Exception) {
                return null
            } finally {
                try {
                    connection.disconnect()
                } catch (_: Exception) {
                }
            }
            currentUrl = nextUrl ?: return null
        }
    }

    private fun calculateInSampleSize(width: Int, height: Int, maxEdge: Int): Int {
        var sample = 1
        var w = width
        var h = height
        while (maxOf(w, h) / 2 >= maxEdge) {
            w /= 2
            h /= 2
            sample *= 2
        }
        return sample
    }

    private fun scaleDownToMaxEdge(src: Bitmap, maxEdge: Int): Bitmap {
        val maxSide = maxOf(src.width, src.height)
        if (maxSide <= maxEdge) return src
        val scale = maxEdge.toFloat() / maxSide.toFloat()
        val width = (src.width * scale).toInt().coerceAtLeast(1)
        val height = (src.height * scale).toInt().coerceAtLeast(1)
        return try {
            val scaled = Bitmap.createScaledBitmap(src, width, height, true)
            if (scaled !== src) {
                try {
                    src.recycle()
                } catch (_: Throwable) {
                }
            }
            scaled
        } catch (_: Throwable) {
            src
        }
    }

    companion object {
        private const val MAX_EDGE = 512
        private const val MAX_ARTWORK_BYTES = 4L * 1024L * 1024L
        private const val CONNECT_TIMEOUT_MS = 10_000
        private const val READ_TIMEOUT_MS = 15_000
        private const val MAX_REDIRECTS = 5
    }
}
