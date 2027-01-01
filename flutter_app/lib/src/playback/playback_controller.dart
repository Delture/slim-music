// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../audio/audio_backend.dart';
import '../core/core_api.dart';
import '../domain/models.dart';
import 'playback_core.dart';
import 'playback_state.dart';

/// 播放偏好（音量 / 随机 / 循环）变化回调，用于写 settings.json。
typedef PlaybackPrefsChangedCallback = void Function({
  double? volume,
  bool? shuffle,
  RepeatMode? repeat,
});

/// 播放诊断日志回调；日志内容绝不包含带签名 URL。
typedef PlaybackDiagnosticLogger = void Function(
  String event,
  Map<String, Object?> data,
);

const int _maxRecover = 3;
const Duration _stallTimeout = Duration(seconds: 4);
const Duration _endDedupeWindow = Duration(milliseconds: 600);
const Duration _userSkipDebounce = Duration(milliseconds: 140);
const Duration _transientRetryDelay = Duration(milliseconds: 220);
const Duration _progressPersistCooldown = Duration(seconds: 2);
const Duration _prevSeekThreshold = Duration(seconds: 3);
const int _prefetchRemainMs = 40000;

/// 播放器状态机：队列、切歌、加载代际、恢复与持久化。
class PlaybackController extends ChangeNotifier {
  PlaybackController({
    required CoreApi core,
    required AudioBackend audioBackend,
    PlaybackPrefsChangedCallback? onPlaybackPrefsChanged,
    PlaybackDiagnosticLogger? logger,
    PlaybackDiagnosticLogger? diagnosticLogger,
    math.Random? random,
    double initialVolume = 0.8,
    bool initialShuffle = false,
    RepeatMode initialRepeat = RepeatMode.off,
  }) : _core = core,
       _audioBackend = audioBackend,
       _onPlaybackPrefsChanged = onPlaybackPrefsChanged,
       _logger = logger ?? diagnosticLogger,
       _random = random,
       _state = PlaybackState(
         queue: const [],
         order: const [],
         pos: -1,
         playing: false,
         loading: false,
         buffering: false,
         shuffle: initialShuffle,
         repeat: initialRepeat,
         position: Duration.zero,
         duration: Duration.zero,
         volume: clampVolume(initialVolume),
         error: '',
       );

  final CoreApi _core;
  final AudioBackend _audioBackend;
  final PlaybackPrefsChangedCallback? _onPlaybackPrefsChanged;
  final PlaybackDiagnosticLogger? _logger;
  final math.Random? _random;

  PlaybackState _state;
  PlaybackState get state => _state;

  final ValueNotifier<Duration> _positionNotifier = ValueNotifier<Duration>(
    Duration.zero,
  );

  /// 轻量进度监听：仅 `position` 变化时通知，不触发主 [ChangeNotifier] 全量广播，
  /// 用于进度条、时间文本与歌词高亮，避免 4–10Hz 进度回调导致整页重建。
  ValueListenable<Duration> get positionListenable => _positionNotifier;

  void _syncPositionNotifier(Duration position) {
    if (_positionNotifier.value != position) {
      _positionNotifier.value = position;
    }
  }

  void _updatePositionOnly(Duration position) {
    if (_disposed) return;
    if (_state.position == position) {
      _syncPositionNotifier(position);
      return;
    }
    _state = _state.copyWith(position: position);
    _syncPositionNotifier(position);
  }

  int _userIntentVersion = 0;

  /// 用户 / 外部主动操作版本号；焦点暂停与恢复不递增。
  int get userIntentVersion => _userIntentVersion;

  static const double _duckVolumeFactor = 0.25;

  bool _outputDucked = false;
  bool get outputDucked => _outputDucked;

  double get _effectiveOutputVolume => _outputDucked
      ? clampVolume(_state.volume * _duckVolumeFactor)
      : _state.volume;

  bool _disposed = false;

  AudioHandle? _handle;
  StreamSubscription<AudioEvent>? _handleSub;
  String? _loadedId;
  bool _playingFromUrl = false;

  int _loadToken = 0;
  bool _loadInFlight = false;
  bool _loadAutoplay = false;
  int _autoSkipCount = 0;
  int _recoverAttempts = 0;
  bool _recovering = false;
  int _swappingCount = 0;
  bool _promotingCache = false;

  Timer? _stallTimer;
  Timer? _skipLoadTimer;
  Timer? _persistTimer;
  Timer? _progressPersistTimer;
  Timer? _endDedupeTimer;
  Timer? _retryTimer;
  Completer<void>? _retryCompleter;
  bool _endAdvanceLocked = false;

  int? _prefetchTargetId;
  bool _prefetchInFlight = false;

  bool _suppressPersist = false;
  Duration _lastTickPosition = Duration.zero;

  String? get loadedId => _loadedId;

  bool _isCurrentToken(int token) => !_disposed && token == _loadToken;

  bool get _wantsPlayback => _state.playing;

  static const int _maxTrackDurationMs = 9000000000000;

  Duration _trackDuration(Track track) {
    final ms = track.durationMs;
    if (ms <= 0) return Duration.zero;
    return Duration(
      milliseconds: ms > _maxTrackDurationMs ? _maxTrackDurationMs : ms,
    );
  }

  void _updateState({
    List<Track>? queue,
    List<int>? order,
    int? pos,
    bool? playing,
    bool? loading,
    bool? buffering,
    bool? shuffle,
    RepeatMode? repeat,
    Duration? position,
    Duration? duration,
    double? volume,
    String? error,
  }) {
    if (_disposed) return;
    _state = _state.copyWith(
      queue: queue,
      order: order,
      pos: pos,
      playing: playing,
      loading: loading,
      buffering: buffering,
      shuffle: shuffle,
      repeat: repeat,
      position: position,
      duration: duration,
      volume: volume,
      error: error,
    );
    _syncPositionNotifier(_state.position);
    notifyListeners();
  }

  void _onPrefsChanged({double? volume, bool? shuffle, RepeatMode? repeat}) {
    final callback = _onPlaybackPrefsChanged;
    if (callback == null) return;
    callback(volume: volume, shuffle: shuffle, repeat: repeat);
  }

  String _sanitizeLog(String input) {
    var value = input.replaceAll(
      RegExp(r'https?://[^\s]+', caseSensitive: false),
      '[url]',
    );
    if (value.length > 360) {
      value = value.substring(0, 360);
    }
    return value;
  }

  void _log(String event, Map<String, Object?> data) {
    final logger = _logger;
    if (logger == null) return;
    final safe = <String, Object?>{};
    data.forEach((key, value) {
      safe[key] = value is String ? _sanitizeLog(value) : value;
    });
    logger(event, safe);
  }

  void _runAsync(Future<void> Function() action) {
    unawaited(() async {
      try {
        await action();
      } catch (_) {
        // 后台清理 / 控制错误不向上冒泡。
      }
    }());
  }

  void _attachHandle(AudioHandle handle) {
    final oldSub = _handleSub;
    _handleSub = null;
    if (oldSub != null) unawaited(oldSub.cancel());
    _handleSub = handle.events.listen((event) {
      if (_disposed || !identical(handle, _handle)) return;
      _onAudioEvent(event);
    }, onError: (Object _) {});
  }

  void _releaseHandle() {
    final sub = _handleSub;
    _handleSub = null;
    if (sub != null) unawaited(sub.cancel());
    final handle = _handle;
    _handle = null;
    _loadedId = null;
    if (handle != null) {
      _runAsync(() => handle.dispose());
    }
  }

  // ---------------------------------------------------------------------------
  // 队列与排列
  // ---------------------------------------------------------------------------

  List<Track> _displayedQueue() {
    if (_state.order.isEmpty) return List<Track>.of(_state.queue);
    return [
      for (final qi in _state.order)
        if (qi >= 0 && qi < _state.queue.length) _state.queue[qi],
    ];
  }

  void _applyDisplayedQueue(List<Track> list, int pos) {
    _updateState(
      queue: list,
      order: List<int>.generate(list.length, (i) => i),
      pos: pos,
    );
  }

  void playList(List<Track> list, {int startIndex = 0}) {
    if (_disposed) return;
    _userIntentVersion++;
    final copy = List<Track>.of(list);
    _autoSkipCount = 0;
    if (copy.isEmpty) {
      _haltPlayback();
      _schedulePersist(200);
      return;
    }
    final computed = computeOrder(
      copy.length,
      startIndex,
      shuffle: _state.shuffle,
      random: _random,
    );
    final target = copy[computed.order[computed.pos]];
    _updateState(
      queue: copy,
      order: computed.order,
      pos: computed.pos,
    );
    _stopCurrentBeforeTrackSwitch(target);
    _log('play_list', {
      'len': copy.length,
      'startIndex': startIndex,
      'shuffle': _state.shuffle,
    });
    unawaited(_loadCurrent(autoplay: true));
  }

  void enqueue(Track track) {
    if (_disposed) return;
    final newQueue = [..._state.queue, track];
    final newOrder = [..._state.order, newQueue.length - 1];
    if (_state.pos < 0) {
      _userIntentVersion++;
      _updateState(
        queue: newQueue,
        order: newOrder,
        pos: newOrder.length - 1,
        playing: false,
        buffering: false,
        position: Duration.zero,
        duration: _trackDuration(track),
        error: '',
      );
      _log('enqueue_first', {'id': track.id, 'queueLen': newQueue.length});
      unawaited(_loadCurrent(autoplay: true));
      return;
    }
    _updateState(
      queue: newQueue,
      order: newOrder,
    );
    _log('enqueue', {'id': track.id, 'queueLen': newQueue.length});
    _maybePrefetchNext(force: true);
    _schedulePersist(400);
  }

  void moveQueueTrack(int from, int to) {
    if (_disposed) return;
    if (_state.order.isEmpty) return;
    final moved = computeMoveQueue(_displayedQueue(), _state.pos, from, to);
    if (moved == null) return;
    _applyDisplayedQueue(moved.list, moved.pos);
    _maybePrefetchNext(force: true);
    _schedulePersist(300);
  }

  /// 按当前显示顺序直接跳转到队列指定位置（不破坏现有随机序）。
  void playQueueIndex(int displayIndex) {
    if (_disposed) return;
    _userIntentVersion++;
    if (displayIndex < 0 || displayIndex >= _state.order.length) return;
    if (displayIndex == _state.pos) {
      unawaited(_playInternal());
      return;
    }
    _autoSkipCount = 0;
    _updateState(pos: displayIndex);
    final target = _state.current;
    if (target == null) return;
    _stopCurrentBeforeTrackSwitch(target);
    _log('queue_jump', {'pos': displayIndex, 'id': target.id});
    unawaited(_loadCurrent(autoplay: true));
    _schedulePersist(300);
  }

  void removeQueueTrack(int displayIndex) {
    if (_disposed) return;
    final wasPlaying = _state.playing;
    final result = computeRemoveQueue(
      _displayedQueue(),
      _state.pos,
      displayIndex,
    );
    if (result == null) return;
    if (result.list.isEmpty) {
      _haltPlayback();
      _schedulePersist(200);
      return;
    }
    _applyDisplayedQueue(result.list, result.pos);
    if (result.shouldReload) {
      final target = _state.current;
      if (target != null) _stopCurrentBeforeTrackSwitch(target);
      unawaited(_loadCurrent(autoplay: result.autoplayNext && wasPlaying));
      _schedulePersist(300);
      return;
    }
    _maybePrefetchNext(force: true);
    _schedulePersist(300);
  }

  void toggleShuffle() {
    if (_disposed) return;
    final oldOrder = _state.order;
    final curQi = _state.pos >= 0 && _state.pos < oldOrder.length
        ? oldOrder[_state.pos]
        : 0;
    final nextShuffle = !_state.shuffle;
    final computed = computeOrder(
      _state.queue.length,
      curQi,
      shuffle: nextShuffle,
      random: _random,
    );
    _updateState(
      shuffle: nextShuffle,
      order: computed.order,
      pos: computed.pos,
    );
    _onPrefsChanged(shuffle: nextShuffle);
    _schedulePersist(400);
  }

  void cycleRepeat() {
    if (_disposed) return;
    final next = switch (_state.repeat) {
      RepeatMode.off => RepeatMode.all,
      RepeatMode.all => RepeatMode.one,
      RepeatMode.one => RepeatMode.off,
    };
    _updateState(repeat: next);
    _onPrefsChanged(repeat: next);
  }

  /// 启动时从 settings 恢复随机 / 循环，不写回磁盘。
  void applyPlaybackPrefs({required bool shuffle, required RepeatMode repeat}) {
    if (_disposed) return;
    _updateState(shuffle: shuffle, repeat: repeat);
  }

  Future<void> setVolume(double volume, {bool persist = true}) async {
    if (_disposed) return;
    final next = clampVolume(volume);
    _updateState(volume: next);
    if (persist) _onPrefsChanged(volume: next);
    try {
      await _audioBackend.setVolume(_effectiveOutputVolume);
    } catch (_) {
      // 音量下发给底层失败不阻塞 UI 状态。
    }
  }

  /// 临时降音只改变实际输出音量，不修改 [PlaybackState.volume] 也不持久化。
  Future<void> setOutputDucked(bool ducked) async {
    if (_disposed) return;
    if (_outputDucked == ducked) return;
    _outputDucked = ducked;
    try {
      await _audioBackend.setVolume(_effectiveOutputVolume);
    } catch (_) {
      // 降音下发失败不阻塞焦点处理。
    }
  }

  Future<void> seek(Duration position) async {
    if (_disposed) return;
    _userIntentVersion++;
    await _seekInternal(position);
  }

  Future<void> _seekInternal(Duration position) async {
    if (_disposed) return;
    final target = position.isNegative ? Duration.zero : position;
    _updatePositionOnly(target);
    _lastTickPosition = target;
    final handle = _handle;
    if (handle != null) {
      _runAsync(() => handle.seek(target));
    }
    if (_state.playing) _armStallWatch();
    _schedulePersist(400);
    _log('seek', {'positionMs': target.inMilliseconds});
  }

  // ---------------------------------------------------------------------------
  // 播放 / 暂停 / 切歌
  // ---------------------------------------------------------------------------

  Future<void> play() async {
    if (_disposed) return;
    _userIntentVersion++;
    await _playInternal();
  }

  /// 焦点恢复触发的播放：不递增 [userIntentVersion]。
  Future<void> playForFocus() async {
    if (_disposed) return;
    await _playInternal();
  }

  Future<void> _playInternal() async {
    if (_disposed) return;
    final cur = _state.current;
    if (cur == null) return;
    if (_skipLoadTimer != null) {
      _cancelSkipTimer();
      await _loadCurrent(autoplay: true);
      return;
    }
    if (_loadInFlight) {
      if (_loadAutoplay) return;
      _loadAutoplay = true;
      final handle = _handle;
      if (handle != null && _loadedId == cur.id) {
        await _resumeHandle(handle);
      }
      return;
    }
    final handleValid = _handle != null && _loadedId == cur.id;
    if (_state.playing && handleValid) return;
    if (handleValid && _state.error.isEmpty) {
      await _resumeHandle(_handle!);
      return;
    }
    await _loadCurrent(autoplay: true, forceRefresh: _state.error.isNotEmpty);
  }

  Future<void> pause() async {
    if (_disposed) return;
    _userIntentVersion++;
    await _pauseInternal();
  }

  /// 焦点丢失 / 耳机拔出触发的暂停：不递增 [userIntentVersion]。
  Future<void> pauseForFocus() async {
    if (_disposed) return;
    await _pauseInternal();
  }

  Future<void> _pauseInternal() async {
    if (_disposed) return;
    if (_state.current == null) return;
    final inFlightAutoplay = _loadInFlight && _loadAutoplay;
    final isPlaying = _state.playing;
    if (!isPlaying && !inFlightAutoplay) return;
    if (inFlightAutoplay) {
      _loadToken++;
      _loadInFlight = false;
      _loadAutoplay = false;
      _cancelSkipTimer();
      _cancelRetryDelay();
      _updateState(loading: false);
      _log('pause_cancel_load', {'id': _state.current?.id});
    }
    final handle = _handle;
    _clearStallWatch();
    _updateState(playing: false, buffering: false);
    _schedulePersist(300);
    _log('pause', {'id': _state.current?.id});
    if (handle != null && (isPlaying || inFlightAutoplay)) {
      try {
        await handle.pause();
      } catch (_) {
        // 底层暂停失败时状态仍保持暂停，用户再点播放会触发恢复 / 重载。
      }
      if (_disposed || !identical(handle, _handle)) return;
    }
    _maybePromoteToCache();
  }

  Future<void> togglePlay() async {
    if (_disposed) return;
    _userIntentVersion++;
    await _togglePlayInternal();
  }

  Future<void> _togglePlayInternal() async {
    if (_disposed) return;
    final cur = _state.current;
    if (cur == null) return;

    // ① 140ms 连点防抖期间：取消防抖并立即按自动播放加载。
    if (_skipLoadTimer != null) {
      _cancelSkipTimer();
      await _loadCurrent(autoplay: true);
      return;
    }
    // ② 已在途自动播放：不重复取链。
    if (_loadInFlight && _loadAutoplay) return;
    // ③ 在途预加载（autoplay=false）：升级为自动播放。
    if (_loadInFlight && !_loadAutoplay) {
      _loadAutoplay = true;
      final handle = _handle;
      if (handle != null && _loadedId == cur.id) {
        await _resumeHandle(handle);
      }
      return;
    }
    // ④ 按当前意图切换播放 / 暂停 / 重载。
    if (_state.playing) {
      await _pauseInternal();
    } else {
      await _playInternal();
    }
  }

  void next({bool auto = false}) {
    if (_disposed) return;
    if (!auto) _userIntentVersion++;
    if (_state.order.isEmpty) return;
    if (auto && _state.repeat == RepeatMode.one) {
      final cur = _state.current;
      final handle = _handle;
      if (cur != null && handle != null && _loadedId == cur.id) {
        _updatePositionOnly(Duration.zero);
        _lastTickPosition = Duration.zero;
        _armStallWatch();
        _runAsync(() async {
          await handle.seek(Duration.zero);
          if (_disposed || !identical(handle, _handle)) return;
          await _resumeHandle(handle);
        });
        _schedulePersist(300);
      } else {
        unawaited(_loadCurrent(autoplay: true));
      }
      return;
    }

    final length = _state.order.length;
    final pos = _state.pos;
    int nextPos;
    if (pos + 1 < length) {
      nextPos = pos + 1;
    } else if (_state.repeat != RepeatMode.off || !auto) {
      nextPos = 0;
    } else {
      // 自动播放到末首且 repeat=off：停在末首并暂停。
      _clearStallWatch();
      final handle = _handle;
      if (handle != null) {
        _runAsync(() => handle.pause());
      }
      _updateState(playing: false, buffering: false);
      _schedulePersist(300);
      _log('next_end_stop', {'pos': pos});
      return;
    }

    _updateState(pos: nextPos);
    final target = _state.current;
    if (target == null) return;
    _stopCurrentBeforeTrackSwitch(target);
    _log('next', {'auto': auto, 'pos': nextPos});
    if (auto) {
      unawaited(_loadCurrent(autoplay: true));
    } else {
      _scheduleUserSkipLoad();
    }
    _schedulePersist(300);
  }

  void prev() {
    if (_disposed) return;
    _userIntentVersion++;
    if (_state.order.isEmpty) return;
    final cur = _state.current;
    final loadedCurrent = cur != null && _loadedId == cur.id;
    if (loadedCurrent && _state.position > _prevSeekThreshold) {
      unawaited(_seekInternal(Duration.zero));
      _schedulePersist(300);
      return;
    }
    final pos = _state.pos > 0 ? _state.pos - 1 : _state.order.length - 1;
    _updateState(pos: pos);
    final target = _state.current;
    if (target != null) _stopCurrentBeforeTrackSwitch(target);
    _scheduleUserSkipLoad();
    _schedulePersist(300);
  }

  void _stopCurrentBeforeTrackSwitch(Track target) {
    _loadToken++;
    _loadInFlight = true;
    _loadAutoplay = false;
    _cancelSkipTimer();
    _cancelRetryDelay();
    _clearStallWatch();
    _playingFromUrl = false;
    _releaseHandle();
    _lastTickPosition = Duration.zero;
    _updateState(
      playing: false,
      loading: true,
      buffering: false,
      error: '',
      position: Duration.zero,
      duration: _trackDuration(target),
    );
    _log('track_switch', {
      'id': target.id,
      'pos': _state.pos,
      'shuffle': _state.shuffle,
    });
  }

  void _scheduleUserSkipLoad() {
    _loadToken++;
    _loadInFlight = true;
    _loadAutoplay = true;
    _updateState(loading: true, error: '');
    _clearStallWatch();
    _cancelSkipTimer();
    _skipLoadTimer = Timer(_userSkipDebounce, () {
      _skipLoadTimer = null;
      if (_disposed) return;
      unawaited(_loadCurrent(autoplay: true));
    });
    _log('user_skip_scheduled', {'pos': _state.pos});
  }

  void _haltPlayback() {
    _loadToken++;
    _loadInFlight = false;
    _loadAutoplay = false;
    _autoSkipCount = 0;
    _playingFromUrl = false;
    _loadedId = null;
    _recovering = false;
    _cancelSkipTimer();
    _cancelRetryDelay();
    _clearStallWatch();
    _cancelEndDedupe();
    _persistTimer?.cancel();
    _persistTimer = null;
    _progressPersistTimer?.cancel();
    _progressPersistTimer = null;
    _releaseHandle();
    _lastTickPosition = Duration.zero;
    _updateState(
      queue: const [],
      order: const [],
      pos: -1,
      playing: false,
      loading: false,
      buffering: false,
      position: Duration.zero,
      duration: Duration.zero,
      error: '',
    );
  }

  // ---------------------------------------------------------------------------
  // 加载与句柄
  // ---------------------------------------------------------------------------

  Future<PlaySource?> _resolveSrc(
    Track track, {
    required bool forceRefresh,
  }) async {
    if (track.source == TrackSource.local && track.path != null) {
      return FilePlaySource(track.path!, fromCache: false);
    }
    if (track.source == TrackSource.netease && track.ncmId != null) {
      final got = await _core.loadPlaySource(
        track.ncmId!,
        refresh: forceRefresh,
      );
      if (got == null) return null;
      if (got is FilePlaySource) return got;
      if (got is UrlPlaySource) {
        return UrlPlaySource(_normalizeUrl(got.url), fromCache: got.fromCache);
      }
    }
    return null;
  }

  String _normalizeUrl(String url) {
    if (url.toLowerCase().startsWith('http://')) {
      return 'https://${url.substring(7)}';
    }
    return url;
  }

  Future<void> _loadCurrent({
    bool autoplay = true,
    Duration? seekTo,
    bool forceRefresh = false,
    bool retried = false,
    bool fromAutoSkip = false,
    bool fromRecovery = false,
  }) async {
    if (_disposed) return;
    final track = _state.current;
    if (track == null) {
      _loadInFlight = false;
      _loadAutoplay = false;
      _updateState(loading: false);
      return;
    }
    if (!fromAutoSkip) _autoSkipCount = 0;
    _cancelSkipTimer();
    _cancelRetryDelay();
    final token = ++_loadToken;
    _loadAutoplay = autoplay;
    _loadInFlight = true;
    if (!fromRecovery) _recoverAttempts = 0;
    final target = seekTo != null && seekTo > Duration.zero
        ? seekTo
        : Duration.zero;
    _updateState(
      loading: true,
      error: '',
      position: target,
      duration: _state.duration > Duration.zero
          ? _state.duration
          : _trackDuration(track),
    );
    _clearStallWatch();
    _releaseHandle();
    _lastTickPosition = target;
    _log('load', {
      'id': track.id,
      'ncmId': track.ncmId,
      'title': track.title,
      'autoplay': autoplay,
      'seekToMs': target.inMilliseconds,
      'forceRefresh': forceRefresh,
      'retried': retried,
      'fromAutoSkip': fromAutoSkip,
      'pos': _state.pos,
      'queueLen': _state.queue.length,
    });
    try {
      PlaySource? resolved;
      try {
        resolved = await _resolveSrc(track, forceRefresh: forceRefresh);
      } catch (e) {
        _log('url_fail', {
          'ncmId': track.ncmId,
          'forceRefresh': forceRefresh,
          'err': _sanitizeLog(e.toString()),
        });
        rethrow;
      }
      if (!_isCurrentToken(token)) return;
      if (resolved == null) {
        _loadedId = null;
        _playingFromUrl = false;
        final repeatOne = _state.repeat == RepeatMode.one;
        final skipLimitReached = _autoSkipCount + 1 >= _state.order.length;
        if (!_loadAutoplay || repeatOne || skipLimitReached) {
          _clearStallWatch();
          _releaseHandle();
          _updateState(
            playing: false,
            buffering: false,
            error: '无法播放「${track.title}」（无版权或需要 VIP）',
          );
          _log('no_url_stop', {
            'id': track.id,
            'autoSkipCount': _autoSkipCount,
            'repeat': _state.repeat.name,
          });
          _schedulePersist(300);
          return;
        }
        _autoSkipCount++;
        _updateState(error: '无法播放「${track.title}」（无版权或需要 VIP），已跳过');
        _log('no_url', {'id': track.id, 'autoSkipCount': _autoSkipCount});
        await _advanceAutoSkip();
        return;
      }
      _autoSkipCount = 0;
      _playingFromUrl = resolved is UrlPlaySource;
      final audioSource = switch (resolved) {
        FilePlaySource(:final path) => FileAudioSource(path),
        UrlPlaySource(:final url) => NetworkAudioSource(url),
      };
      if (!_isCurrentToken(token)) return;
      final openAutoplay = _loadAutoplay;
      _log('open', {
        'id': track.id,
        'fromUrl': _playingFromUrl,
        'autoplay': openAutoplay,
        'startMs': target.inMilliseconds,
      });
      final handle = await _audioBackend.open(
        audioSource,
        autoplay: openAutoplay,
        startAt: target,
      );
      if (!_isCurrentToken(token)) {
        _runAsync(() => handle.dispose());
        return;
      }
      _handle = handle;
      _loadedId = track.id;
      _attachHandle(handle);
      _updateState(
        position: target,
        duration: _state.duration > Duration.zero
            ? _state.duration
            : _trackDuration(track),
        buffering: false,
      );
      if (!openAutoplay && _loadAutoplay) {
        _log('open_upgrade_play', {'id': track.id});
        await handle.play();
        if (!_isCurrentToken(token)) return;
        _updateState(playing: true, error: '');
        _armStallWatch();
      } else if (openAutoplay) {
        _updateState(playing: true, error: '');
        _armStallWatch();
      } else {
        _updateState(playing: false);
      }
      _lastTickPosition = target;
      _maybePrefetchNext(force: true);
      _schedulePersist(400);
      _log('loaded', {'id': track.id, 'fromUrl': _playingFromUrl});
    } catch (e) {
      if (!_isCurrentToken(token)) return;
      _releaseHandle();
      _playingFromUrl = false;
      _updateState(playing: false, buffering: false);
      if (!retried && isTransientPlayError(e)) {
        _log('load_retry', {'id': track.id, 'err': _sanitizeLog(e.toString())});
        await _retryDelay();
        if (!_isCurrentToken(token)) return;
        await _loadCurrent(
          autoplay: _loadAutoplay,
          seekTo: target > Duration.zero ? target : null,
          forceRefresh: true,
          retried: true,
          fromAutoSkip: fromAutoSkip,
          fromRecovery: fromRecovery,
        );
        return;
      }
      _updateState(error: friendlyPlayError(e, title: track.title));
      _log('load_fail', {'id': track.id, 'err': _sanitizeLog(e.toString())});
      _schedulePersist(400);
    } finally {
      if (token == _loadToken) {
        _loadInFlight = false;
        _loadAutoplay = false;
        _updateState(loading: false);
        _schedulePersist(400);
      }
    }
  }

  Future<void> _advanceAutoSkip() async {
    if (_state.order.isEmpty) return;
    if (_state.pos + 1 < _state.order.length) {
      _updateState(pos: _state.pos + 1);
    } else if (_state.repeat == RepeatMode.all) {
      _updateState(pos: 0);
    } else {
      _updateState(playing: false, buffering: false);
      _clearStallWatch();
      _schedulePersist(300);
      return;
    }
    final cur = _state.current;
    _updateState(
      position: Duration.zero,
      duration: cur != null ? _trackDuration(cur) : Duration.zero,
    );
    _lastTickPosition = Duration.zero;
    await _loadCurrent(autoplay: true, fromAutoSkip: true);
  }

  Future<void> _resumeHandle(AudioHandle handle) async {
    if (_disposed || !identical(handle, _handle)) return;
    try {
      await handle.play();
      if (_disposed || !identical(handle, _handle)) return;
      _updateState(playing: true, error: '');
      _armStallWatch();
      _schedulePersist(300);
      _log('play', {'id': _state.current?.id});
    } catch (e) {
      if (_disposed || !identical(handle, _handle)) return;
      _log('play_fail', {
        'id': _state.current?.id,
        'err': _sanitizeLog(e.toString()),
      });
      _updateState(playing: false);
      if (_recoverAttempts < _maxRecover) {
        final force = _recoverAttempts > 0;
        _recoverAttempts++;
        await _recoverPlayback(
          forceRefresh: force,
          seekTo: _state.position > Duration.zero ? _state.position : null,
        );
      } else {
        _updateState(error: friendlyPlayError(e, title: _state.current?.title));
        _schedulePersist(300);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 音频事件
  // ---------------------------------------------------------------------------

  void _onAudioEvent(AudioEvent event) {
    if (_disposed) return;
    switch (event) {
      case AudioPlayingChanged(:final playing):
        if (playing) {
          _updateState(playing: true, error: '');
          _armStallWatch();
          _schedulePersist(500);
          _log('playing', {'id': _state.current?.id});
        } else {
          final wasPlaying = _state.playing;
          _clearStallWatch();
          _updateState(playing: false, buffering: false);
          _schedulePersist(300);
          _log('paused', {'id': _state.current?.id});
          if (wasPlaying) _maybePromoteToCache();
        }
      case AudioPositionChanged(:final position):
        final advanced = position > _lastTickPosition;
        _updatePositionOnly(position);
        if (advanced) {
          _recoverAttempts = 0;
          _lastTickPosition = position;
          if (_state.playing) _armStallWatch();
        } else if (position < _lastTickPosition) {
          _lastTickPosition = position;
        }
        _maybePrefetchNext(force: false);
        _handleProgressPersistence();
      case AudioDurationChanged(:final duration):
        if (duration > Duration.zero) {
          _updateState(duration: duration);
        }
      case AudioBufferingChanged(:final buffering):
        _updateState(buffering: buffering);
        if (buffering && _state.playing) {
          _ensureStallWatch();
        }
      case AudioCompleted():
        _log('completed', {'id': _state.current?.id});
        _onEndReached();
      case AudioFailed(:final message):
        _onAudioFailed(message);
    }
  }

  void _onEndReached() {
    if (_disposed) return;
    if (_endAdvanceLocked) {
      _log('end_dedupe', {'id': _state.current?.id});
      return;
    }
    _endAdvanceLocked = true;
    _endDedupeTimer?.cancel();
    _endDedupeTimer = Timer(_endDedupeWindow, () {
      _endDedupeTimer = null;
      _endAdvanceLocked = false;
    });
    _autoSkipCount = 0;
    _log('advance_from_end', {'id': _state.current?.id, 'pos': _state.pos});
    next(auto: true);
  }

  bool _currentIsNearEnd() {
    final duration = _state.duration > Duration.zero
        ? _state.duration
        : _trackDuration(_state.current ?? _emptyTrack);
    return duration > Duration.zero && isNearEnd(_state.position, duration);
  }

  static const Track _emptyTrack = Track(
    id: '',
    source: TrackSource.local,
    title: '',
    artists: [],
    album: '',
    durationMs: 0,
  );

  void _onAudioFailed(String message) {
    if (_loadInFlight || _recovering || _swappingCount > 0) {
      _log('media_error_ignored', {
        'loading': _loadInFlight,
        'recovering': _recovering,
        'swapping': _swappingCount,
      });
      return;
    }
    final track = _state.current;
    if (track == null) return;
    final nearEnd = _currentIsNearEnd();
    final wantsPlayback = _wantsPlayback;
    _log('media_error', {
      'id': track.id,
      'wants': wantsPlayback,
      'nearEnd': nearEnd,
      'message': _sanitizeLog(message),
    });
    if (wantsPlayback && nearEnd) {
      _updateState(error: '');
      _onEndReached();
      return;
    }
    if (!wantsPlayback) {
      _updateState(playing: false, error: '');
      return;
    }
    if (_recoverAttempts < _maxRecover) {
      final force = _recoverAttempts > 0;
      _recoverAttempts++;
      unawaited(
        _recoverPlayback(
          forceRefresh: force,
          seekTo: _state.position > Duration.zero ? _state.position : null,
        ),
      );
      return;
    }
    _clearStallWatch();
    _playingFromUrl = false;
    _releaseHandle();
    _updateState(
      playing: false,
      buffering: false,
      error: friendlyPlayError('playback error', title: track.title),
    );
    _schedulePersist(300);
    _log('media_error_max', {'id': track.id});
  }

  void _armStallWatch() {
    if (_disposed) return;
    _stallTimer?.cancel();
    _stallTimer = null;
    if (!_wantsPlayback) return;
    _startStallTimer();
  }

  void _ensureStallWatch() {
    if (_disposed || _stallTimer != null || !_wantsPlayback) return;
    _startStallTimer();
  }

  void _startStallTimer() {
    _stallTimer = Timer(_stallTimeout, () {
      _stallTimer = null;
      if (_disposed) return;
      unawaited(_checkStallAndRecover());
    });
  }

  void _clearStallWatch() {
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  Future<void> _checkStallAndRecover() async {
    if (_disposed || _recovering || _loadInFlight || _swappingCount > 0) return;
    final track = _state.current;
    if (track == null || !_wantsPlayback) return;
    if (_recoverAttempts >= _maxRecover) {
      _clearStallWatch();
      _playingFromUrl = false;
      _releaseHandle();
      _updateState(
        playing: false,
        buffering: false,
        error: '播放卡住：${track.title}',
      );
      _schedulePersist(300);
      _log('stall_max', {'id': track.id, 'attempts': _recoverAttempts});
      return;
    }
    final force = _recoverAttempts > 0;
    _recoverAttempts++;
    _log('stall_recover', {
      'id': track.id,
      'attempt': _recoverAttempts,
      'forceRefresh': force,
    });
    await _recoverPlayback(
      forceRefresh: force,
      seekTo: _state.position > Duration.zero ? _state.position : null,
    );
  }

  Future<void> _recoverPlayback({
    required bool forceRefresh,
    Duration? seekTo,
  }) async {
    if (_disposed || _recovering) return;
    if (_state.current == null) return;
    _recovering = true;
    _clearStallWatch();
    final target = seekTo != null && seekTo > Duration.zero
        ? seekTo
        : (_state.position > Duration.zero ? _state.position : null);
    try {
      await _loadCurrent(
        autoplay: true,
        seekTo: target,
        forceRefresh: forceRefresh,
        fromRecovery: true,
      );
    } finally {
      _recovering = false;
    }
  }

  // ---------------------------------------------------------------------------
  // 暂停换缓存
  // ---------------------------------------------------------------------------

  void _maybePromoteToCache() {
    if (_disposed) return;
    if (!_playingFromUrl) return;
    if (_promotingCache || _recovering || _swappingCount > 0 || _loadInFlight) {
      return;
    }
    if (_state.playing || _wantsPlayback) return;
    if (_state.error.isNotEmpty) return;
    if (_currentIsNearEnd()) return;
    final track = _state.current;
    if (track == null ||
        track.source != TrackSource.netease ||
        track.ncmId == null) {
      return;
    }
    if (_handle == null || _loadedId != track.id) return;
    unawaited(_promoteToCache(track));
  }

  Future<void> _promoteToCache(Track track) async {
    if (_promotingCache || _disposed) return;
    final token = _loadToken;
    _promotingCache = true;
    _swappingCount++;
    _log('promote_check', {'id': track.id, 'ncmId': track.ncmId});
    try {
      final src = await _core.loadPlaySource(track.ncmId!, refresh: false);
      if (_disposed || token != _loadToken) return;
      if (src is! FilePlaySource) return;
      if (_state.playing || _loadInFlight || _recovering) return;
      if (_state.current?.id != track.id) return;
      if (_currentIsNearEnd()) return;
      final pos = _state.position;
      final newHandle = await _audioBackend.open(
        FileAudioSource(src.path),
        autoplay: false,
        startAt: pos,
      );
      if (_disposed || token != _loadToken) {
        _runAsync(() => newHandle.dispose());
        return;
      }
      if (_state.playing || _loadInFlight || _recovering) {
        _runAsync(() => newHandle.dispose());
        return;
      }
      if (_state.current?.id != track.id) {
        _runAsync(() => newHandle.dispose());
        return;
      }
      final oldHandle = _handle;
      final oldSub = _handleSub;
      _handleSub = null;
      if (oldSub != null) unawaited(oldSub.cancel());
      _handle = newHandle;
      _loadedId = track.id;
      _playingFromUrl = false;
      _recoverAttempts = 0;
      _lastTickPosition = _state.position;
      _attachHandle(newHandle);
      if (oldHandle != null) _runAsync(() => oldHandle.dispose());
      _updateState(position: _state.position, buffering: false, playing: false);
      _schedulePersist(400);
      _log('promote_done', {'id': track.id});
    } catch (e) {
      _log('promote_fail', {'id': track.id, 'err': _sanitizeLog(e.toString())});
    } finally {
      _swappingCount = math.max(0, _swappingCount - 1);
      _promotingCache = false;
    }
  }

  // ---------------------------------------------------------------------------
  // 预取
  // ---------------------------------------------------------------------------

  Track? _peekNextTrack() {
    final order = _state.order;
    final pos = _state.pos;
    if (order.isEmpty || pos < 0) return null;
    if (_state.repeat == RepeatMode.one) return null;
    var nextPos = pos + 1;
    if (nextPos >= order.length) {
      if (_state.repeat == RepeatMode.off) return null;
      nextPos = 0;
    }
    final qi = order[nextPos];
    if (qi < 0 || qi >= _state.queue.length) return null;
    if (qi == order[pos]) return null;
    return _state.queue[qi];
  }

  void _maybePrefetchNext({bool force = false}) {
    if (_disposed) return;
    final next = _peekNextTrack();
    if (next == null ||
        next.source != TrackSource.netease ||
        next.ncmId == null) {
      return;
    }
    final targetId = next.ncmId!;
    if (_prefetchInFlight && _prefetchTargetId == targetId) return;
    if (!force && _prefetchTargetId == targetId) return;
    if (!force) {
      final metaDurationMs = _state.current?.durationMs ?? 0;
      final durationMs = _state.duration > Duration.zero
          ? _state.duration.inMilliseconds
          : metaDurationMs;
      if (!(durationMs > 0)) return;
      final remainMs = durationMs - _state.position.inMilliseconds;
      if (remainMs > _prefetchRemainMs || remainMs < 0) return;
    }
    _prefetchTargetId = targetId;
    _prefetchInFlight = true;
    _log('prefetch', {'ncmId': targetId, 'force': force});
    Future<bool>.sync(() => _core.prefetchSongAudio(targetId)).then(
      (_) {
        if (_prefetchTargetId == targetId) {
          _prefetchInFlight = false;
        }
      },
      onError: (Object _) {
        if (_prefetchTargetId == targetId) {
          _prefetchTargetId = null;
          _prefetchInFlight = false;
        }
      },
    );
  }

  // ---------------------------------------------------------------------------
  // 持久化与恢复
  // ---------------------------------------------------------------------------

  void _schedulePersist([int delayMs = 800]) {
    if (_suppressPersist || _disposed) return;
    _persistTimer?.cancel();
    _persistTimer = Timer(Duration(milliseconds: delayMs), () {
      _persistTimer = null;
      if (_suppressPersist || _disposed) return;
      final snapshot = buildSessionSnapshot(
        queue: _state.queue,
        order: _state.order,
        pos: _state.pos,
        currentTime: _state.position,
      );
      Future<void>.sync(() => _core.savePlaybackSession(snapshot))
          .catchError((Object _) {});
    });
  }

  void _handleProgressPersistence() {
    if (_suppressPersist || _disposed) return;
    if (_progressPersistTimer != null) return;
    _progressPersistTimer = Timer(_progressPersistCooldown, () {
      _progressPersistTimer = null;
    });
    _schedulePersist(1500);
  }

  Future<void> restoreSession() async {
    if (_disposed) return;
    final restoreToken = _loadToken;
    _suppressPersist = true;
    try {
      final snapshot = await _core.loadPlaybackSession();
      if (!_isCurrentToken(restoreToken)) return;
      final restored = normalizeRestoredSession(
        snapshot,
        shuffle: _state.shuffle,
        random: _random,
      );
      if (restored == null) return;
      _updateState(
        queue: restored.queue,
        order: restored.order,
        pos: restored.pos,
      );
      final cur = _state.current;
      if (cur != null) {
        _updateState(
          duration: _trackDuration(cur),
          position: restored.seekTo,
          playing: false,
          buffering: false,
          error: '',
        );
      }
      await _loadCurrent(autoplay: false, seekTo: restored.seekTo);
    } catch (e) {
      _log('restore_failed', {'err': _sanitizeLog(e.toString())});
    } finally {
      _suppressPersist = false;
      if (!_disposed) _schedulePersist(1000);
    }
  }

  // ---------------------------------------------------------------------------
  // 定时器辅助
  // ---------------------------------------------------------------------------

  void _cancelSkipTimer() {
    _skipLoadTimer?.cancel();
    _skipLoadTimer = null;
  }

  Future<void> _retryDelay() {
    final completer = Completer<void>();
    _retryCompleter = completer;
    _retryTimer = Timer(_transientRetryDelay, () {
      _retryTimer = null;
      if (identical(_retryCompleter, completer)) _retryCompleter = null;
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }

  void _cancelRetryDelay() {
    _retryTimer?.cancel();
    _retryTimer = null;
    final completer = _retryCompleter;
    _retryCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _cancelEndDedupe() {
    _endDedupeTimer?.cancel();
    _endDedupeTimer = null;
    _endAdvanceLocked = false;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _loadToken++;
    _loadInFlight = false;
    _loadAutoplay = false;
    _cancelSkipTimer();
    _cancelRetryDelay();
    _clearStallWatch();
    _cancelEndDedupe();
    _persistTimer?.cancel();
    _persistTimer = null;
    _progressPersistTimer?.cancel();
    _progressPersistTimer = null;
    final sub = _handleSub;
    _handleSub = null;
    if (sub != null) unawaited(sub.cancel());
    final handle = _handle;
    _handle = null;
    _loadedId = null;
    if (handle != null) {
      try {
        await handle.dispose();
      } catch (_) {
        // 释放阶段异常忽略。
      }
    }
    try {
      await _audioBackend.dispose();
    } catch (_) {
      // 释放阶段异常忽略。
    }
    _positionNotifier.dispose();
    super.dispose();
  }
}
