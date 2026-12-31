package dev.slimmusic.app

import android.os.Build
import android.provider.MediaStore

/**
 * Android 本地音频过滤规则。
 * 需与 Dart 侧 lib/src/library/android_audio_filter.dart 保持严格一致。
 */
internal object AndroidAudioFilter {
    const val MIN_DURATION_MS = 15_000L

    private val VOICE_EXTENSIONS = arrayOf(
        ".amr",
        ".awb",
        ".3gp",
        ".3gpp",
        ".qcp"
    )

    private val BLOCKED_DIRECTORY_SEGMENTS = setOf(
        // 通话与系统录音
        "callrec",
        "callrecord",
        "callrecords",
        "callrecording",
        "callrecordings",
        "phonerecord",
        "phonerecording",
        "phonerecordings",
        "soundrecord",
        "soundrecorder",
        "voicerecord",
        "voicerecorder",
        "voicenotes",
        "recordings",
        "recorder",
        "record",
        // 系统提示音与通讯软件
        "ringtones",
        "notifications",
        "alarms",
        "wechat",
        "micromsg",
        "mobileqq",
        "dingtalk",
        "whatsapp",
        "telegram"
    )

    /** 构造 MediaStore 音频查询 selection，queryAudio 与 albumCovers 共用。 */
    fun buildSelection(sdkInt: Int): String {
        val clauses = ArrayList<String>(6)
        clauses.add("${MediaStore.Audio.Media.IS_MUSIC} != 0")
        clauses.add("(${MediaStore.Audio.Media.IS_RINGTONE} IS NULL OR ${MediaStore.Audio.Media.IS_RINGTONE} = 0)")
        clauses.add("(${MediaStore.Audio.Media.IS_ALARM} IS NULL OR ${MediaStore.Audio.Media.IS_ALARM} = 0)")
        clauses.add("(${MediaStore.Audio.Media.IS_NOTIFICATION} IS NULL OR ${MediaStore.Audio.Media.IS_NOTIFICATION} = 0)")
        clauses.add("(${MediaStore.Audio.Media.IS_PODCAST} IS NULL OR ${MediaStore.Audio.Media.IS_PODCAST} = 0)")
        if (sdkInt >= Build.VERSION_CODES.S) {
            clauses.add("(${MediaStore.Audio.Media.IS_RECORDING} IS NULL OR ${MediaStore.Audio.Media.IS_RECORDING} = 0)")
        }
        return clauses.joinToString(" AND ")
    }

    /**
     * 过滤非音乐录音。durationMs 为 null 表示 MediaStore 时长为 SQL NULL（未知），保留。
     * path 为 DATA 完整路径（只取父目录段），folder 为 RELATIVE_PATH 或目录（取全部段）。
     */
    fun shouldInclude(
        displayName: String,
        path: String,
        folder: String,
        durationMs: Long?
    ): Boolean {
        if (durationMs != null && durationMs >= 0 && durationMs < MIN_DURATION_MS) return false
        if (hasVoiceExtension(displayName) || hasVoiceExtension(fileNameOf(path))) return false
        if (hasBlockedDirectory(parentDirectoryOf(path)) || hasBlockedDirectory(folder)) return false
        return true
    }

    private fun hasVoiceExtension(name: String): Boolean {
        if (name.isEmpty()) return false
        val lower = name.lowercase()
        return VOICE_EXTENSIONS.any { lower.endsWith(it) }
    }

    private fun hasBlockedDirectory(rawDirectory: String): Boolean {
        if (rawDirectory.isEmpty()) return false
        val segments = rawDirectory.replace('\\', '/').split('/')
        for (segment in segments) {
            if (segment.isEmpty()) continue
            val normalized = normalizeSegment(segment)
            if (normalized.isNotEmpty() && BLOCKED_DIRECTORY_SEGMENTS.contains(normalized)) {
                return true
            }
        }
        return false
    }

    private fun normalizeSegment(segment: String): String {
        val lower = segment.lowercase()
        val builder = StringBuilder(lower.length)
        for (ch in lower) {
            if (ch == '_' || ch == '-' || ch == ' ') continue
            builder.append(ch)
        }
        return builder.toString()
    }

    private fun parentDirectoryOf(path: String): String {
        if (path.isEmpty()) return ""
        val unified = path.replace('\\', '/')
        val slash = unified.lastIndexOf('/')
        return if (slash < 0) "" else unified.substring(0, slash)
    }

    private fun fileNameOf(path: String): String {
        if (path.isEmpty()) return ""
        val unified = path.replace('\\', '/')
        val slash = unified.lastIndexOf('/')
        return if (slash < 0) unified else unified.substring(slash + 1)
    }
}
