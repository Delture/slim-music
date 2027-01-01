// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import '../domain/models.dart';
import '../playback/playback_controller.dart';
import '../playback/playback_state.dart';
import 'system_media_bridge.dart';

/// 把 [PlaybackController] 与系统媒体端口双向同步：
/// 出站合并节流，入站命令与音频焦点串行处理。
class SystemMediaSync {
  SystemMediaSync({
    required PlaybackController playback,
    required SystemMediaBridge bridge,
    Duration positionInterval = const Duration(seconds: 1),
    Duration seekThreshold = const Duration(seconds: 2),
    DateTime Function()? now,
    Duration disposeTimeout = const Duration(milliseconds: 800),
  }) : _playback = playback,
       _bridge = bridge,
       _positionInterval = positionInterval,
       _seekThreshold = seekThreshold,
       _now = now ?? DateTime.now,
       _disposeTimeout = disposeTimeout,
       _lastUserIntentVersion = playback.userIntentVersion;

  final PlaybackController _playback;
  final SystemMediaBridge _bridge;
  final Duration _positionInterval;
  final Duration _seekThreshold;
  final DateTime Function() _now;
  final Duration _disposeTimeout;

  int _intentEpoch = 0;
  int _lastUserIntentVersion;

  bool _pausedByTransientFocus = false;
  int? _pausedByFocusIntentVersion;

  bool _started = false;
  bool _detached = false;
  bool _disposed = false;

  StreamSubscription<SystemMediaEvent>? _bridgeSub;
  Timer? _positionTimer;
  Future<void> _inboundTail = Future<void>.value();

  SystemMediaSnapshot? _lastScheduled;
  bool _hasMedia = false;
  DateTime? _lastSendAt;

  int _generation = 0;
  bool _sending = false;
  SystemMediaSnapshot? _pendingSnapshot;
  int _pendingGeneration = 0;
  bool _pendingClear = false;

  /// 启动：先订阅桥事件，再监听播放器并同步初始状态。
  void start() {
    if (_started || _disposed) return;
    _started = true;
    _detached = false;
    _bridgeSub = _bridge.events.listen(
      _enqueueInbound,
      onError: (Object _) {
        // 系统媒体输入流错误忽略，不打断播放。
      },
    );
    _lastUserIntentVersion = _playback.userIntentVersion;
    _playback.addListener(_onPlaybackChanged);
    _playback.positionListenable.addListener(_onPlaybackChanged);
    _onPlaybackChanged();
  }

  /// 解绑：停止监听、取消定时器与降音，不再产生新的出站同步。
  Future<void> detach() async {
    final wasStarted = _started;
    _started = false;
    _detached = true;
    if (wasStarted) {
      _playback.removeListener(_onPlaybackChanged);
      _playback.positionListenable.removeListener(_onPlaybackChanged);
    }
    _positionTimer?.cancel();
    _positionTimer = null;
    _pendingSnapshot = null;
    _pendingClear = false;
    _pendingGeneration = 0;
    _generation++;
    _lastScheduled = null;
    _hasMedia = false;
    _lastSendAt = null;
    final sub = _bridgeSub;
    _bridgeSub = null;
    if (sub != null) {
      try {
        unawaited(sub.cancel().catchError((Object _) {}));
      } catch (_) {
        // 取消事件订阅失败不阻塞解绑。
      }
    }
    try {
      await _playback.setOutputDucked(false);
    } catch (_) {
      // 取消降音 best-effort。
    }
  }

  /// 释放：幂等解绑，并在超时保护内尽力清理桥；永不卡死退出。
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await detach();
    await _bestEffort(_bridge.clear);
    await _bestEffort(_bridge.dispose);
  }

  Future<void> _bestEffort(Future<void> Function() action) async {
    try {
      await action().timeout(_disposeTimeout);
    } catch (_) {
      // 释放阶段平台异常与超时均忽略。
    }
  }

  // ---------------------------------------------------------------------------
  // 出站同步
  // ---------------------------------------------------------------------------

  void _onPlaybackChanged() {
    if (_detached || _disposed) return;
    final version = _playback.userIntentVersion;
    if (version != _lastUserIntentVersion) {
      _lastUserIntentVersion = version;
      _intentEpoch++;
      _pausedByTransientFocus = false;
      _pausedByFocusIntentVersion = null;
    }
    final state = _playback.state;
    final track = state.current;
    if (_playback.outputDucked &&
        (track == null ||
            (!state.playing &&
                !state.buffering &&
                !state.loading &&
                !_pausedByTransientFocus))) {
      unawaited(_playback.setOutputDucked(false));
    }
    if (track == null) {
      if (_hasMedia) _requestClear();
      return;
    }
    final snapshot = _buildSnapshot(state, track);
    final prev = _lastScheduled;
    final metadataChanged = prev == null || !snapshot.sameMetadataAs(prev);
    final playbackChanged =
        prev == null ||
        prev.playing != snapshot.playing ||
        prev.loading != snapshot.loading ||
        prev.buffering != snapshot.buffering ||
        prev.intentEpoch != snapshot.intentEpoch ||
        prev.canNext != snapshot.canNext ||
        prev.canPrevious != snapshot.canPrevious;
    if (metadataChanged || playbackChanged) {
      _emitImmediately(snapshot);
      return;
    }
    if (snapshot.positionMs == prev.positionMs) return;
    if (!state.playing) {
      _cancelPositionTimer();
      return;
    }
    final jumpMs = (snapshot.positionMs - prev.positionMs).abs();
    if (jumpMs > _seekThreshold.inMilliseconds) {
      _emitImmediately(snapshot);
      return;
    }
    final now = _now();
    final last = _lastSendAt;
    final elapsed = last == null ? _positionInterval : now.difference(last);
    final safeElapsed = elapsed.isNegative ? Duration.zero : elapsed;
    if (safeElapsed >= _positionInterval) {
      _emitImmediately(snapshot);
      return;
    }
    if (_positionTimer != null) return;
    final remaining = _positionInterval - safeElapsed;
    _positionTimer = Timer(remaining, _onPositionTimer);
  }

  void _onPositionTimer() {
    _positionTimer = null;
    if (_detached || _disposed) return;
    final state = _playback.state;
    final track = state.current;
    if (track == null || !state.playing) return;
    final snapshot = _buildSnapshot(state, track);
    final prev = _lastScheduled;
    if (prev != null &&
        snapshot.positionMs == prev.positionMs &&
        snapshot.sameMetadataAs(prev) &&
        snapshot.playing == prev.playing &&
        snapshot.buffering == prev.buffering &&
        snapshot.intentEpoch == prev.intentEpoch) {
      return;
    }
    _lastScheduled = snapshot;
    _lastSendAt = _now();
    _hasMedia = true;
    _requestUpdate(snapshot);
  }

  SystemMediaSnapshot _buildSnapshot(PlaybackState state, Track track) {
    final durationMs = state.duration > Duration.zero
        ? state.duration.inMilliseconds
        : track.durationMs;
    final rawPositionMs = state.position.inMilliseconds;
    final canSwitch = state.order.isNotEmpty;
    final cover = track.cover;
    final normalizedCover = cover == null || cover.isEmpty
        ? null
        : cover.toLowerCase().startsWith('http://')
        ? 'https://${cover.substring(7)}'
        : cover;
    return SystemMediaSnapshot(
      id: track.id,
      title: track.title,
      artist: track.artists.join(' / '),
      album: track.album,
      durationMs: durationMs < 0 ? 0 : durationMs,
      artworkUri: normalizedCover,
      positionMs: rawPositionMs < 0 ? 0 : rawPositionMs,
      playing: state.playing,
      loading: state.loading,
      buffering: state.buffering,
      canNext: canSwitch,
      canPrevious: canSwitch,
      intentEpoch: _intentEpoch,
    );
  }

  void _emitImmediately(SystemMediaSnapshot snapshot) {
    _cancelPositionTimer();
    _lastScheduled = snapshot;
    _lastSendAt = _now();
    _hasMedia = true;
    _requestUpdate(snapshot);
  }

  void _cancelPositionTimer() {
    _positionTimer?.cancel();
    _positionTimer = null;
  }

  void _requestUpdate(SystemMediaSnapshot snapshot) {
    if (_detached || _disposed) return;
    _pendingSnapshot = snapshot;
    _pendingGeneration = _generation;
    unawaited(_pumpOutbound());
  }

  void _requestClear() {
    if (_detached || _disposed) return;
    _generation++;
    _pendingSnapshot = null;
    _pendingGeneration = _generation;
    _pendingClear = true;
    _lastScheduled = null;
    _hasMedia = false;
    _lastSendAt = null;
    _cancelPositionTimer();
    unawaited(_pumpOutbound());
  }

  Future<void> _pumpOutbound() async {
    if (_sending || _detached || _disposed) return;
    if (_pendingClear) {
      _pendingClear = false;
      _sending = true;
      try {
        await _bridge.clear();
      } catch (_) {
        // 平台清理失败不向状态机抛出。
      } finally {
        _sending = false;
      }
      if (_detached || _disposed) {
        _pendingSnapshot = null;
        return;
      }
      unawaited(_pumpOutbound());
      return;
    }
    final snapshot = _pendingSnapshot;
    if (snapshot == null) return;
    final generation = _pendingGeneration;
    _pendingSnapshot = null;
    if (generation != _generation) return;
    _sending = true;
    try {
      await _bridge.update(snapshot);
    } catch (_) {
      // 平台更新失败不向状态机抛出。
    } finally {
      _sending = false;
    }
    if (_detached || _disposed) return;
    unawaited(_pumpOutbound());
  }

  // ---------------------------------------------------------------------------
  // 入站事件
  // ---------------------------------------------------------------------------

  void _enqueueInbound(SystemMediaEvent event) {
    _inboundTail = _inboundTail.then((_) async {
      if (_detached || _disposed) return;
      try {
        await _handleInbound(event);
      } catch (_) {
        // 单条事件失败不影响后续事件顺序处理。
      }
    });
  }

  Future<void> _handleInbound(SystemMediaEvent event) async {
    switch (event) {
      case SystemMediaCommandEvent(:final command, :final positionMs):
        await _handleCommand(command, positionMs);
      case SystemMediaFocusEvent(:final change, :final intentEpoch):
        await _handleFocus(change, intentEpoch);
      case SystemMediaBecomingNoisyEvent():
        _pausedByTransientFocus = false;
        _pausedByFocusIntentVersion = null;
        await _playback.setOutputDucked(false);
        await _playback.pause();
    }
  }

  Future<void> _handleCommand(
    SystemMediaCommand command,
    int? positionMs,
  ) async {
    _pausedByTransientFocus = false;
    _pausedByFocusIntentVersion = null;
    switch (command) {
      case SystemMediaCommand.play:
        await _playback.play();
      case SystemMediaCommand.pause:
        await _playback.pause();
      case SystemMediaCommand.toggle:
        await _playback.togglePlay();
      case SystemMediaCommand.next:
        _playback.next();
      case SystemMediaCommand.previous:
        _playback.prev();
      case SystemMediaCommand.seek:
        final raw = positionMs ?? 0;
        final durationMs = _playback.state.duration.inMilliseconds;
        var clamped = raw < 0 ? 0 : raw;
        if (durationMs > 0 && clamped > durationMs) clamped = durationMs;
        await _playback.seek(Duration(milliseconds: clamped));
    }
  }

  Future<void> _handleFocus(AudioFocusChange change, int eventEpoch) async {
    switch (change) {
      case AudioFocusChange.lossTransientCanDuck:
        await _playback.setOutputDucked(true);
      case AudioFocusChange.gain:
        await _playback.setOutputDucked(false);
        if (_detached || _disposed) return;
        if (eventEpoch != _intentEpoch) return;
        if (!_pausedByTransientFocus) return;
        if (_pausedByFocusIntentVersion != _playback.userIntentVersion) return;
        if (_playback.state.current == null || _playback.state.playing) return;
        _pausedByTransientFocus = false;
        _pausedByFocusIntentVersion = null;
        _intentEpoch++;
        await _playback.playForFocus();
      case AudioFocusChange.lossTransient:
        if (eventEpoch != _intentEpoch) return;
        final state = _playback.state;
        if (!state.playing && !state.loading) return;
        final wasPlaying = state.playing;
        final wasLoading = state.loading;
        _pausedByTransientFocus = true;
        _pausedByFocusIntentVersion = _playback.userIntentVersion;
        await _playback.pauseForFocus();
        if (!wasPlaying && wasLoading && _playback.state.loading) {
          // 预加载（非自动播放）不会被焦点暂停取消，撤销标记。
          _pausedByTransientFocus = false;
          _pausedByFocusIntentVersion = null;
        }
      case AudioFocusChange.loss:
      case AudioFocusChange.denied:
        if (eventEpoch != _intentEpoch) return;
        _pausedByTransientFocus = false;
        _pausedByFocusIntentVersion = null;
        await _playback.setOutputDucked(false);
        await _playback.pauseForFocus();
    }
  }
}
