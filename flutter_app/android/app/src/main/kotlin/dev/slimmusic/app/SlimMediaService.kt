package dev.slimmusic.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import androidx.annotation.RequiresApi
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * 仅承担 Android 系统媒体外壳：前台服务、MediaSessionCompat、通知栏、音频焦点与耳机拔出事件。
 * 不持有播放器；所有播放指令通过 EventChannel 回传给 Flutter 的 media_kit。
 */
class SlimMediaService : Service() {
    private enum class FocusState { NONE, HELD, TRANSIENT_LOSS }

    private val binder = LocalBinder()
    private val mainHandler = Handler(Looper.getMainLooper())

    private lateinit var audioManager: AudioManager
    private lateinit var notificationManager: NotificationManager

    private var snapshot: MediaSnapshot? = null
    private var currentTrackId: String? = null
    private var artworkUri: String? = null
    private var artworkBitmap: Bitmap? = null
    private var artworkRequested: Boolean = false
    private var artworkCache: SlimArtworkCache? = null
    private var session: MediaSessionCompat? = null
    private var foregroundStarted: Boolean = false
    private var stopped: Boolean = false
    private var receiverRegistered: Boolean = false
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastDirectUpdateAt: Long = 0L

    private var lastIntentEpoch: Long = 0L
    private var focusState: FocusState = FocusState.NONE
    private var currentFocusRequestId: Long = 0L
    private var focusRequestId: Long = 0L
    private var focusRequestEpoch: Long = 0L
    private var transientLossEpoch: Long = 0L
    private var activeFocusRequest: AudioFocusRequest? = null
    private var legacyFocusListener: AudioManager.OnAudioFocusChangeListener? = null

    inner class LocalBinder : Binder() {
        fun getService(): SlimMediaService = this@SlimMediaService
    }

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                SlimAndroidBridge.emitEvent(mapOf("type" to "becomingNoisy"))
            }
        }
    }

    private val sessionCallback = object : MediaSessionCompat.Callback() {
        override fun onPlay() {
            emitMediaCommand("play")
        }

        override fun onPause() {
            emitMediaCommand("pause")
        }

        override fun onSkipToNext() {
            emitMediaCommand("next")
        }

        override fun onSkipToPrevious() {
            emitMediaCommand("previous")
        }

        override fun onSeekTo(pos: Long) {
            emitMediaCommand("seek", pos)
        }
    }

    override fun onCreate() {
        super.onCreate()
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        createNotificationChannel()
        ensureInitialized()
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureInitialized()
        val action = intent?.action
        if (action == ACTION_TOGGLE || action == ACTION_NEXT || action == ACTION_PREVIOUS) {
            if (snapshot == null) {
                stopSelf()
                return START_NOT_STICKY
            }
            if (!startForegroundNow()) {
                shutdown()
                return START_NOT_STICKY
            }
            when (action) {
                ACTION_TOGGLE -> emitMediaCommand("toggle")
                ACTION_NEXT -> emitMediaCommand("next")
                ACTION_PREVIOUS -> emitMediaCommand("previous")
            }
            return START_NOT_STICKY
        }

        val incoming = if (intent != null) readSnapshotExtras(intent) else null
        if (incoming != null) {
            val startStamp = intent?.getLongExtra(EXTRA_START_STAMP, 0L) ?: 0L
            val staleStart = startStamp > 0L &&
                lastDirectUpdateAt > 0L &&
                snapshot != null &&
                lastDirectUpdateAt >= startStamp
            if (!staleStart) {
                applySnapshot(incoming)
            }
            val activeSnapshot = snapshot
            if (activeSnapshot != null) {
                if (!startForegroundNow()) {
                    shutdown()
                    return START_NOT_STICKY
                }
                handleFocusForSnapshot(activeSnapshot)
                updateWakeLock(activeSnapshot.playing)
                maybeLoadArtwork(activeSnapshot)
            } else {
                stopSelf()
            }
        } else {
            if (snapshot != null) {
                if (!startForegroundNow()) {
                    shutdown()
                    return START_NOT_STICKY
                }
            } else {
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        shutdown()
        try {
            super.onTaskRemoved(rootIntent)
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        cleanupResources()
        super.onDestroy()
    }

    /** 供绑定方高频更新快照；必须在主线程调用。 */
    fun updateSnapshot(snapshotMap: Map<*, *>): Boolean {
        if (stopped) return false
        ensureInitialized()
        val incoming = MediaSnapshot.fromMap(snapshotMap)
        lastDirectUpdateAt = SystemClock.elapsedRealtime()
        applySnapshot(incoming)
        handleFocusForSnapshot(incoming)
        updateWakeLock(incoming.playing)
        maybeLoadArtwork(incoming)
        return true
    }

    /** 幂等停止：停止前台、放弃焦点、释放 MediaSession/广播/唤醒锁/封面缓存并 stopSelf。 */
    fun shutdown() {
        cleanupResources()
        stopSelf()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "SlimMusic 播放",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "后台播放控制与媒体信息"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun ensureInitialized() {
        stopped = false
        if (artworkCache == null) {
            artworkCache = SlimArtworkCache(applicationContext)
        }
        if (session == null) {
            try {
                val newSession = MediaSessionCompat(this, "SlimMusic")
                newSession.setCallback(sessionCallback, mainHandler)
                newSession.setActive(true)
                session = newSession
            } catch (_: Exception) {
            }
        }
        if (!receiverRegistered) {
            try {
                ContextCompat.registerReceiver(
                    this,
                    noisyReceiver,
                    IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                    ContextCompat.RECEIVER_NOT_EXPORTED
                )
                receiverRegistered = true
            } catch (_: Exception) {
            }
        }
    }

    private fun applySnapshot(incoming: MediaSnapshot) {
        val trackChanged = currentTrackId != incoming.id
        if (trackChanged) {
            artworkCache?.clear()
            artworkBitmap = null
            artworkUri = null
            artworkRequested = false
            currentTrackId = incoming.id
        }
        if (artworkUri != incoming.artworkUri) {
            artworkCache?.clear()
            artworkBitmap = null
            artworkUri = incoming.artworkUri
            artworkRequested = false
        }
        snapshot = incoming
        lastIntentEpoch = maxOf(lastIntentEpoch, incoming.intentEpoch)
        updateSessionState(incoming)
        if (foregroundStarted) {
            refreshNotification()
        }
    }

    private fun maybeLoadArtwork(snap: MediaSnapshot) {
        val target = snap.artworkUri ?: return
        if (artworkUri != target) return
        if (artworkRequested) return
        artworkRequested = true
        val requestedTrackId = snap.id
        artworkCache?.load(target) { bitmap ->
            if (!stopped &&
                currentTrackId == requestedTrackId &&
                artworkUri == target
            ) {
                artworkBitmap = bitmap
                val current = snapshot
                if (current != null) {
                    updateSessionMetadata(current)
                    if (foregroundStarted) {
                        refreshNotification()
                    }
                }
            }
        }
    }

    private fun updateSessionState(snap: MediaSnapshot) {
        updateSessionMetadata(snap)
        val activeSession = session ?: return
        val playbackState = when {
            snap.buffering -> PlaybackStateCompat.STATE_BUFFERING
            snap.playing -> PlaybackStateCompat.STATE_PLAYING
            else -> PlaybackStateCompat.STATE_PAUSED
        }
        val speed = if (snap.playing && !snap.buffering) 1f else 0f
        var actions: Long = PlaybackStateCompat.ACTION_PLAY
            .or(PlaybackStateCompat.ACTION_PAUSE)
            .or(PlaybackStateCompat.ACTION_PLAY_PAUSE)
            .or(PlaybackStateCompat.ACTION_SEEK_TO)
        if (snap.canNext) {
            actions = actions.or(PlaybackStateCompat.ACTION_SKIP_TO_NEXT)
        }
        if (snap.canPrevious) {
            actions = actions.or(PlaybackStateCompat.ACTION_SKIP_TO_PREVIOUS)
        }
        val state = PlaybackStateCompat.Builder()
            .setActions(actions)
            .setState(
                playbackState,
                snap.positionMs.coerceAtLeast(0L),
                speed,
                SystemClock.elapsedRealtime()
            )
            .build()
        activeSession.setPlaybackState(state)
    }

    private fun updateSessionMetadata(snap: MediaSnapshot) {
        val activeSession = session ?: return
        val builder = MediaMetadataCompat.Builder()
            .putString(MediaMetadataCompat.METADATA_KEY_TITLE, snap.title)
            .putString(MediaMetadataCompat.METADATA_KEY_ARTIST, snap.artist)
            .putString(MediaMetadataCompat.METADATA_KEY_ALBUM, snap.album)
            .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, snap.durationMs)
        artworkBitmap?.let { bitmap ->
            builder.putBitmap(MediaMetadataCompat.METADATA_KEY_ALBUM_ART, bitmap)
        }
        activeSession.setMetadata(builder.build())
    }

    private fun startForegroundNow(): Boolean {
        val snap = snapshot ?: return false
        return try {
            val notification = buildNotification(snap)
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
            foregroundStarted = true
            isRunning = true
            true
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun refreshNotification() {
        val snap = snapshot ?: return
        if (!foregroundStarted) return
        try {
            notificationManager.notify(NOTIFICATION_ID, buildNotification(snap))
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun buildNotification(snap: MediaSnapshot): Notification {
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val contentIntent = PendingIntent.getActivity(
            this,
            PI_CONTENT,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            piFlags
        )
        val previousIntent = PendingIntent.getService(
            this,
            PI_PREVIOUS,
            Intent(this, SlimMediaService::class.java).setAction(ACTION_PREVIOUS),
            piFlags
        )
        val toggleIntent = PendingIntent.getService(
            this,
            PI_TOGGLE,
            Intent(this, SlimMediaService::class.java).setAction(ACTION_TOGGLE),
            piFlags
        )
        val nextIntent = PendingIntent.getService(
            this,
            PI_NEXT,
            Intent(this, SlimMediaService::class.java).setAction(ACTION_NEXT),
            piFlags
        )

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_slimmusic)
            .setContentTitle(snap.title.ifEmpty { "SlimMusic" })
            .setContentText(
                listOf(snap.artist, snap.album)
                    .filter { it.isNotEmpty() }
                    .joinToString(" · ")
                    .ifEmpty { "SlimMusic" }
            )
            .setContentIntent(contentIntent)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(snap.playing)
            .setPriority(NotificationCompat.PRIORITY_LOW)

        artworkBitmap?.let { bitmap ->
            builder.setLargeIcon(bitmap)
        }
        if (snap.durationMs >= 1000L) {
            val durationSec = (snap.durationMs / 1000L)
                .coerceAtMost(Int.MAX_VALUE.toLong())
                .toInt()
            val positionSec = (snap.positionMs.coerceAtLeast(0L) / 1000L)
                .coerceIn(0L, durationSec.toLong())
                .toInt()
            builder.setProgress(durationSec, positionSec, false)
        }

        builder.addAction(
            NotificationCompat.Action(
                R.drawable.ic_media_previous,
                "上一首",
                previousIntent
            )
        )
        builder.addAction(
            NotificationCompat.Action(
                if (snap.playing) R.drawable.ic_media_pause else R.drawable.ic_media_play,
                if (snap.playing) "暂停" else "播放",
                toggleIntent
            )
        )
        builder.addAction(
            NotificationCompat.Action(
                R.drawable.ic_media_next,
                "下一首",
                nextIntent
            )
        )

        val style = androidx.media.app.NotificationCompat.MediaStyle()
            .setShowActionsInCompactView(0, 1, 2)
        session?.sessionToken?.let { token ->
            style.setMediaSession(token)
        }
        builder.setStyle(style)
        return builder.build()
    }

    private fun handleFocusForSnapshot(snap: MediaSnapshot) {
        if (!snap.playing) {
            if (!snap.buffering && !snap.loading && focusState == FocusState.HELD) {
                abandonFocus()
            }
            return
        }
        when (focusState) {
            FocusState.NONE -> requestFocus(snap.intentEpoch)
            FocusState.HELD -> {
                if (!hasActiveFocusRequest()) {
                    requestFocus(snap.intentEpoch)
                }
            }
            FocusState.TRANSIENT_LOSS -> {
                if (snap.intentEpoch > transientLossEpoch) {
                    requestFocus(snap.intentEpoch)
                }
            }
        }
    }

    private fun hasActiveFocusRequest(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activeFocusRequest != null
        } else {
            legacyFocusListener != null
        }
    }

    private fun requestFocus(epoch: Long) {
        abandonFocus()
        val requestId = ++focusRequestId
        currentFocusRequestId = requestId
        focusRequestEpoch = epoch
        val listener = AudioManager.OnAudioFocusChangeListener { change ->
            if (requestId == currentFocusRequestId) {
                handleFocusChange(change)
            }
        }
        val granted = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                requestFocusOnO(listener)
            } else {
                requestFocusLegacy(listener)
            }
        } catch (_: Exception) {
            false
        }
        if (granted) {
            focusState = FocusState.HELD
            transientLossEpoch = 0L
        } else {
            currentFocusRequestId = 0L
            activeFocusRequest = null
            legacyFocusListener = null
            focusState = FocusState.NONE
            focusRequestEpoch = 0L
            transientLossEpoch = 0L
            emitMediaFocus("denied", epoch)
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun requestFocusOnO(listener: AudioManager.OnAudioFocusChangeListener): Boolean {
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attributes)
            .setWillPauseWhenDucked(false)
            .setOnAudioFocusChangeListener(listener, mainHandler)
            .build()
        activeFocusRequest = request
        return audioManager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    @Suppress("DEPRECATION")
    private fun requestFocusLegacy(listener: AudioManager.OnAudioFocusChangeListener): Boolean {
        legacyFocusListener = listener
        return audioManager.requestAudioFocus(
            listener,
            AudioManager.STREAM_MUSIC,
            AudioManager.AUDIOFOCUS_GAIN
        ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun handleFocusChange(change: Int) {
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                focusState = FocusState.HELD
                emitMediaFocus("gain", lastIntentEpoch)
            }
            AudioManager.AUDIOFOCUS_LOSS -> {
                abandonFocus()
                emitMediaFocus("loss", lastIntentEpoch)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                focusState = FocusState.TRANSIENT_LOSS
                transientLossEpoch = lastIntentEpoch
                emitMediaFocus("lossTransient", lastIntentEpoch)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                focusState = FocusState.HELD
                emitMediaFocus("lossTransientCanDuck", lastIntentEpoch)
            }
        }
    }

    private fun abandonFocus() {
        val request = activeFocusRequest
        val legacy = legacyFocusListener
        currentFocusRequestId = 0L
        activeFocusRequest = null
        legacyFocusListener = null
        focusState = FocusState.NONE
        focusRequestEpoch = 0L
        transientLossEpoch = 0L
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                if (request != null) {
                    abandonFocusOnO(request)
                }
            } else {
                if (legacy != null) {
                    abandonFocusLegacy(legacy)
                }
            }
        } catch (_: Exception) {
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun abandonFocusOnO(request: AudioFocusRequest) {
        audioManager.abandonAudioFocusRequest(request)
    }

    @Suppress("DEPRECATION")
    private fun abandonFocusLegacy(listener: AudioManager.OnAudioFocusChangeListener) {
        audioManager.abandonAudioFocus(listener)
    }

    private fun emitMediaCommand(command: String, positionMs: Long? = null) {
        SlimAndroidBridge.emitEvent(
            mapOf(
                "type" to "mediaCommand",
                "command" to command,
                "positionMs" to positionMs
            )
        )
    }

    private fun emitMediaFocus(change: String, intentEpoch: Long) {
        SlimAndroidBridge.emitEvent(
            mapOf(
                "type" to "mediaFocus",
                "change" to change,
                "intentEpoch" to intentEpoch
            )
        )
    }

    private fun updateWakeLock(playing: Boolean) {
        if (playing) {
            try {
                val lock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "SlimMusic:Playback")
                    .apply { setReferenceCounted(false) }
                    .also { wakeLock = it }
                if (!lock.isHeld) {
                    lock.acquire(WAKE_LOCK_TIMEOUT_MS)
                }
            } catch (_: Exception) {
            }
        } else {
            releaseWakeLock()
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { lock ->
                if (lock.isHeld) {
                    lock.release()
                }
            }
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    private fun cleanupResources() {
        stopped = true
        foregroundStarted = false
        isRunning = false
        lastDirectUpdateAt = 0L
        try {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        abandonFocus()
        releaseWakeLock()
        if (receiverRegistered) {
            try {
                unregisterReceiver(noisyReceiver)
            } catch (_: Exception) {
            }
            receiverRegistered = false
        }
        try {
            artworkCache?.release()
        } catch (_: Exception) {
        }
        artworkCache = null
        artworkBitmap = null
        artworkUri = null
        artworkRequested = false
        currentTrackId = null
        snapshot = null
        try {
            session?.setActive(false)
            session?.release()
        } catch (_: Exception) {
        }
        session = null
        try {
            notificationManager.cancel(NOTIFICATION_ID)
        } catch (_: Exception) {
        }
        mainHandler.removeCallbacksAndMessages(null)
    }

    companion object {
        private const val CHANNEL_ID = "slimmusic_playback"
        private const val NOTIFICATION_ID = 1001

        private const val ACTION_START = "dev.slimmusic.app.action.MEDIA_START"
        private const val ACTION_TOGGLE = "dev.slimmusic.app.action.MEDIA_TOGGLE"
        private const val ACTION_NEXT = "dev.slimmusic.app.action.MEDIA_NEXT"
        private const val ACTION_PREVIOUS = "dev.slimmusic.app.action.MEDIA_PREVIOUS"

        private const val EXTRA_ID = "id"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_ARTIST = "artist"
        private const val EXTRA_ALBUM = "album"
        private const val EXTRA_DURATION_MS = "durationMs"
        private const val EXTRA_ARTWORK_URI = "artworkUri"
        private const val EXTRA_POSITION_MS = "positionMs"
        private const val EXTRA_PLAYING = "playing"
        private const val EXTRA_BUFFERING = "buffering"
        private const val EXTRA_LOADING = "loading"
        private const val EXTRA_CAN_NEXT = "canNext"
        private const val EXTRA_CAN_PREVIOUS = "canPrevious"
        private const val EXTRA_INTENT_EPOCH = "intentEpoch"
        private const val EXTRA_START_STAMP = "_startStamp"

        private const val PI_CONTENT = 100
        private const val PI_PREVIOUS = 101
        private const val PI_TOGGLE = 102
        private const val PI_NEXT = 103

        private const val WAKE_LOCK_TIMEOUT_MS = 6 * 60 * 60 * 1000L

        @Volatile
        var isRunning: Boolean = false

        fun start(context: Context, snapshot: Map<*, *>): Boolean {
            val snap = MediaSnapshot.fromMap(snapshot)
            val intent = Intent(context, SlimMediaService::class.java).apply {
                action = ACTION_START
                putSnapshotExtras(this, snap)
                putExtra(EXTRA_START_STAMP, SystemClock.elapsedRealtime())
            }
            return try {
                ContextCompat.startForegroundService(context.applicationContext, intent)
                true
            } catch (_: SecurityException) {
                false
            } catch (_: IllegalStateException) {
                // Android 12+ 的 ForegroundServiceStartNotAllowedException 是 IllegalStateException 子类
                false
            } catch (_: Exception) {
                false
            }
        }

        private fun putSnapshotExtras(intent: Intent, snap: MediaSnapshot) {
            intent.putExtra(EXTRA_ID, snap.id)
            intent.putExtra(EXTRA_TITLE, snap.title)
            intent.putExtra(EXTRA_ARTIST, snap.artist)
            intent.putExtra(EXTRA_ALBUM, snap.album)
            intent.putExtra(EXTRA_DURATION_MS, snap.durationMs)
            val artwork = snap.artworkUri
            if (artwork != null) {
                intent.putExtra(EXTRA_ARTWORK_URI, artwork)
            } else {
                intent.removeExtra(EXTRA_ARTWORK_URI)
            }
            intent.putExtra(EXTRA_POSITION_MS, snap.positionMs)
            intent.putExtra(EXTRA_PLAYING, snap.playing)
            intent.putExtra(EXTRA_BUFFERING, snap.buffering)
            intent.putExtra(EXTRA_LOADING, snap.loading)
            intent.putExtra(EXTRA_CAN_NEXT, snap.canNext)
            intent.putExtra(EXTRA_CAN_PREVIOUS, snap.canPrevious)
            intent.putExtra(EXTRA_INTENT_EPOCH, snap.intentEpoch)
        }

        private fun readSnapshotExtras(intent: Intent): MediaSnapshot {
            return MediaSnapshot(
                id = intent.getStringExtra(EXTRA_ID) ?: "",
                title = intent.getStringExtra(EXTRA_TITLE) ?: "",
                artist = intent.getStringExtra(EXTRA_ARTIST) ?: "",
                album = intent.getStringExtra(EXTRA_ALBUM) ?: "",
                durationMs = intent.getLongExtra(EXTRA_DURATION_MS, 0L),
                artworkUri = intent.getStringExtra(EXTRA_ARTWORK_URI)?.takeIf { it.isNotEmpty() },
                positionMs = intent.getLongExtra(EXTRA_POSITION_MS, 0L),
                playing = intent.getBooleanExtra(EXTRA_PLAYING, false),
                buffering = intent.getBooleanExtra(EXTRA_BUFFERING, false),
                loading = intent.getBooleanExtra(EXTRA_LOADING, false),
                canNext = intent.getBooleanExtra(EXTRA_CAN_NEXT, false),
                canPrevious = intent.getBooleanExtra(EXTRA_CAN_PREVIOUS, false),
                intentEpoch = intent.getLongExtra(EXTRA_INTENT_EPOCH, 0L)
            )
        }
    }
}

private data class MediaSnapshot(
    val id: String,
    val title: String,
    val artist: String,
    val album: String,
    val durationMs: Long,
    val artworkUri: String?,
    val positionMs: Long,
    val playing: Boolean,
    val buffering: Boolean,
    val canNext: Boolean,
    val canPrevious: Boolean,
    val intentEpoch: Long,
    val loading: Boolean = false
) {
    companion object {
        fun fromMap(map: Map<*, *>): MediaSnapshot {
            var id = ""
            var title = ""
            var artist = ""
            var album = ""
            var durationMs = 0L
            var artworkUri: String? = null
            var positionMs = 0L
            var playing = false
            var buffering = false
            var loading = false
            var canNext = false
            var canPrevious = false
            var intentEpoch = 0L
            for ((rawKey, value) in map) {
                when (rawKey as? String) {
                    "id" -> id = value as? String ?: ""
                    "title" -> title = value as? String ?: ""
                    "artist" -> artist = value as? String ?: ""
                    "album" -> album = value as? String ?: ""
                    "durationMs" -> durationMs = (value as? Number)?.toLong() ?: 0L
                    "artworkUri" -> artworkUri = (value as? String)?.takeIf { it.isNotEmpty() }
                    "positionMs" -> positionMs = (value as? Number)?.toLong() ?: 0L
                    "playing" -> playing = value as? Boolean ?: false
                    "buffering" -> buffering = value as? Boolean ?: false
                    "loading" -> loading = value as? Boolean ?: false
                    "canNext" -> canNext = value as? Boolean ?: false
                    "canPrevious" -> canPrevious = value as? Boolean ?: false
                    "intentEpoch" -> intentEpoch = (value as? Number)?.toLong() ?: 0L
                }
            }
            return MediaSnapshot(
                id = id,
                title = title,
                artist = artist,
                album = album,
                durationMs = durationMs,
                artworkUri = artworkUri,
                positionMs = positionMs,
                playing = playing,
                buffering = buffering,
                loading = loading,
                canNext = canNext,
                canPrevious = canPrevious,
                intentEpoch = intentEpoch
            )
        }
    }
}
