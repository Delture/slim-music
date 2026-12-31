package dev.slimmusic.app

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Base64
import android.util.Size
import androidx.core.content.ContextCompat
import java.io.File

/**
 * Android MediaStore / 本地歌词读取。
 * 只持有 applicationContext；所有耗时方法由调用方在后台 Executor 上执行。
 */
class SlimLibraryRepository(context: Context) {
    private val appContext = context.applicationContext

    fun hasAudioPermission(): Boolean {
        val permission = audioPermissionName()
        return ContextCompat.checkSelfPermission(appContext, permission) == PackageManager.PERMISSION_GRANTED
    }

    private fun audioPermissionName(): String =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    fun queryAudio(): List<Map<String, Any>> {
        val tracks = ArrayList<Map<String, Any>>()
        val base = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val columns = mutableListOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATA,
            MediaStore.Audio.Media.DISPLAY_NAME,
            MediaStore.Audio.Media.TRACK,
            MediaStore.Audio.Media.YEAR,
            MediaStore.Audio.Media.DATE_ADDED
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            columns.add(MediaStore.MediaColumns.VOLUME_NAME)
            columns.add(MediaStore.MediaColumns.RELATIVE_PATH)
        }
        val coverDir = File(appContext.cacheDir, "local_covers")
        appContext.contentResolver.query(
            base,
            columns.toTypedArray(),
            AndroidAudioFilter.buildSelection(Build.VERSION.SDK_INT),
            null,
            "${MediaStore.Audio.Media.TITLE} COLLATE NOCASE ASC"
        )?.use { cursor ->
            val iId = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val iTitle = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val iArtist = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val iAlbum = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val iAlbumId = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            val iDuration = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val iData = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
            val iName = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
            val iTrack = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.TRACK)
            val iYear = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.YEAR)
            val iAdded = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATE_ADDED)
            val iVolume = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.MediaColumns.VOLUME_NAME)
            } else {
                -1
            }
            val iRelative = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
            } else {
                -1
            }
            while (cursor.moveToNext()) {
                val durationMs = if (cursor.isNull(iDuration)) null else cursor.getLong(iDuration)
                val id = cursor.getLong(iId)
                val albumId = cursor.getLong(iAlbumId)
                val data = cursor.getString(iData)
                val path = data ?: ""
                val displayName = cursor.getString(iName) ?: ""
                val relative = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && iRelative >= 0) {
                    cursor.getString(iRelative)?.trimEnd('/') ?: ""
                } else {
                    ""
                }
                var folder = if (path.isNotEmpty()) {
                    File(path).parent ?: ""
                } else {
                    ""
                }
                if (folder.isEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val volume = if (iVolume >= 0) cursor.getString(iVolume) ?: "" else ""
                    folder = when {
                        volume.isNotEmpty() && relative.isNotEmpty() -> "$volume/$relative"
                        volume.isNotEmpty() -> volume
                        else -> relative
                    }
                }
                if (!AndroidAudioFilter.shouldInclude(displayName, path, folder, durationMs) ||
                    (relative.isNotEmpty() && !AndroidAudioFilter.shouldInclude(displayName, "", relative, durationMs))
                ) {
                    continue
                }
                val coverFile = File(coverDir, "a$albumId.jpg")
                val cover = if (coverFile.exists()) coverFile.absolutePath else ""
                val rawArtist = cursor.getString(iArtist)
                val artist = if (rawArtist.isNullOrEmpty() || rawArtist == "<unknown>") "" else rawArtist
                val rawTitle = cursor.getString(iTitle)
                val title = rawTitle ?: cursor.getString(iName) ?: ""
                val item = LinkedHashMap<String, Any>()
                item["uri"] = Uri.withAppendedPath(base, id.toString()).toString()
                item["title"] = title
                item["artist"] = artist
                item["album"] = cursor.getString(iAlbum) ?: ""
                item["albumId"] = albumId
                item["durationMs"] = durationMs ?: -1L
                item["path"] = path
                item["folder"] = folder
                item["albumArt"] = "content://media/external/audio/albumart/$albumId"
                item["cover"] = cover
                item["track"] = cursor.getInt(iTrack)
                item["year"] = cursor.getInt(iYear)
                item["addedMs"] = cursor.getLong(iAdded) * 1000L
                tracks.add(item)
            }
        }
        return tracks
    }

    fun albumCovers(): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        if (!hasAudioPermission()) return out
        val dir = File(appContext.cacheDir, "local_covers")
        try {
            dir.mkdirs()
        } catch (_: Throwable) {
        }
        val base = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val firstOf = LinkedHashMap<Long, Long>()
        try {
            val columns = mutableListOf(
                MediaStore.Audio.Media._ID,
                MediaStore.Audio.Media.ALBUM_ID,
                MediaStore.Audio.Media.DURATION,
                MediaStore.Audio.Media.DATA,
                MediaStore.Audio.Media.DISPLAY_NAME
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                columns.add(MediaStore.MediaColumns.RELATIVE_PATH)
            }
            appContext.contentResolver.query(
                base,
                columns.toTypedArray(),
                AndroidAudioFilter.buildSelection(Build.VERSION.SDK_INT),
                null,
                null
            )?.use { cursor ->
                val iId = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
                val iAlbum = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
                val iDuration = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
                val iData = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
                val iName = cursor.getColumnIndexOrThrow(MediaStore.Audio.Media.DISPLAY_NAME)
                val iRelative = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    cursor.getColumnIndex(MediaStore.MediaColumns.RELATIVE_PATH)
                } else {
                    -1
                }
                while (cursor.moveToNext()) {
                    val durationMs = if (cursor.isNull(iDuration)) null else cursor.getLong(iDuration)
                    val data = cursor.getString(iData) ?: ""
                    val displayName = cursor.getString(iName) ?: ""
                    val relative = if (iRelative >= 0) cursor.getString(iRelative) ?: "" else ""
                    if (!AndroidAudioFilter.shouldInclude(displayName, data, relative, durationMs)) {
                        continue
                    }
                    val albumId = cursor.getLong(iAlbum)
                    if (!firstOf.containsKey(albumId)) {
                        firstOf[albumId] = cursor.getLong(iId)
                    }
                }
            }
        } catch (_: Throwable) {
            return out
        }
        for ((albumId, id) in firstOf) {
            try {
                val path = albumCover(dir, albumId, Uri.withAppendedPath(base, id.toString()))
                if (path.isNotEmpty()) {
                    out[albumId.toString()] = path
                }
            } catch (_: Throwable) {
                // 单专辑解码失败（含 OOM）不影响其它专辑
            }
        }
        return out
    }

    private fun albumCover(dir: File, albumId: Long, audioUri: Uri): String {
        val big = File(dir, "a$albumId.jpg")
        if (big.exists()) return big.absolutePath
        val none = File(dir, "a$albumId.none")
        if (none.exists()) return ""
        var bmp: Bitmap? = null
        try {
            bmp = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appContext.contentResolver.loadThumbnail(audioUri, Size(512, 512), null)
            } else {
                val art = Uri.parse("content://media/external/audio/albumart/$albumId")
                val options = BitmapFactory.Options().apply { inSampleSize = 2 }
                appContext.contentResolver.openInputStream(art)?.use { input ->
                    BitmapFactory.decodeStream(input, null, options)
                }
            }
        } catch (_: Throwable) {
        }
        val bitmap = bmp
        if (bitmap == null) {
            try {
                none.createNewFile()
            } catch (_: Throwable) {
            }
            return ""
        }
        return try {
            saveScaledJpeg(bitmap, 96, File(dir, "a${albumId}_s.jpg"))
            saveScaledJpeg(bitmap, 512, big)
            big.absolutePath
        } catch (_: Throwable) {
            try {
                if (big.exists()) big.delete()
            } catch (_: Throwable) {
            }
            ""
        } finally {
            try {
                bitmap.recycle()
            } catch (_: Throwable) {
            }
        }
    }

    private fun saveScaledJpeg(src: Bitmap, maxSide: Int, dest: File) {
        val scale = minOf(1f, maxSide.toFloat() / maxOf(src.width, src.height).toFloat())
        val out = if (scale < 1f) {
            Bitmap.createScaledBitmap(
                src,
                (src.width * scale).toInt().coerceAtLeast(1),
                (src.height * scale).toInt().coerceAtLeast(1),
                true
            )
        } else {
            src
        }
        try {
            dest.outputStream().use { stream ->
                out.compress(Bitmap.CompressFormat.JPEG, 85, stream)
            }
        } finally {
            if (out !== src) {
                try {
                    out.recycle()
                } catch (_: Throwable) {
                }
            }
        }
    }

    fun readLrc(uri: String): Map<String, String> {
        var raw: ByteArray? = null
        var transRaw: ByteArray? = null
        try {
            var path: String? = null
            if (uri.isNotEmpty()) {
                appContext.contentResolver.query(
                    Uri.parse(uri),
                    arrayOf(MediaStore.Audio.Media.DATA),
                    null,
                    null,
                    null
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
                        if (index >= 0) {
                            path = cursor.getString(index)
                        }
                    }
                }
            }
            val audioPath = path
            if (audioPath != null) {
                val audio = File(audioPath)
                raw = readLrcBytes(File(audio.parentFile, audio.nameWithoutExtension + ".lrc"))
                if (raw != null) {
                    transRaw = findTransLrc(audio)
                }
            }
        } catch (_: Exception) {
        }
        val lrcB64 = raw?.let { Base64.encodeToString(it, Base64.NO_WRAP) } ?: ""
        val tlyricB64 = transRaw?.let { Base64.encodeToString(it, Base64.NO_WRAP) } ?: ""
        return mapOf("lrcB64" to lrcB64, "tlyricB64" to tlyricB64)
    }

    /** 译文 sidecar 文件名中缀，须与 Rust 端 TRANS_MIDS 保持一致。 */
    private val transMids = arrayOf(
        ".trans", ".tlyric", ".translation",
        ".zh-hans", ".zh-hant", ".zh-cn", ".zh-tw",
        ".zh", ".cn", ".chs", ".cht",
        ".翻译", ".译",
        "_trans", "_zh"
    )

    private fun readLrcBytes(f: File): ByteArray? {
        try {
            if (f.canRead()) return f.readBytes()
        } catch (_: Exception) {
        }
        return try {
            val filesUri = MediaStore.Files.getContentUri("external")
            val selection = "${MediaStore.MediaColumns.DATA} = ?"
            appContext.contentResolver.query(
                filesUri,
                arrayOf(MediaStore.MediaColumns._ID),
                selection,
                arrayOf(f.absolutePath),
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val id = cursor.getLong(0)
                    val uri = Uri.withAppendedPath(filesUri, id.toString())
                    appContext.contentResolver.openInputStream(uri)?.use { input ->
                        input.readBytes()
                    }
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun findTransLrc(audio: File): ByteArray? {
        val dir = audio.parentFile ?: return null
        val stem = audio.nameWithoutExtension
        for (mid in transMids) {
            val bytes = readLrcBytes(File(dir, stem + mid + ".lrc"))
            if (bytes != null) return bytes
        }
        try {
            dir.listFiles()?.forEach { file ->
                val name = file.name
                val lower = name.lowercase()
                val stemLower = stem.lowercase()
                if (lower.endsWith(".lrc") &&
                    lower.startsWith(stemLower) &&
                    name.length > stem.length + 4
                ) {
                    val mid = name.substring(stem.length, name.length - 4)
                    if (transMids.any { it.equals(mid, ignoreCase = true) }) {
                        val bytes = readLrcBytes(file)
                        if (bytes != null) return bytes
                    }
                }
            }
        } catch (_: Exception) {
        }
        return null
    }
}
