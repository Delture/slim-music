import 'dart:async';

import 'package:media_kit/media_kit.dart' as media_kit;

import 'audio_backend.dart';

/// `media_kit` 播放器适配器。
///
/// 把 `Player` 的流与命令收敛为可注入的最小接口，便于在没有系统 libmpv 的
/// 测试环境中完整验证 `MediaKitAudioBackend` 的契约。
abstract interface class MediaKitPlayerAdapter {
  Stream<bool> get playingStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get bufferingStream;
  Stream<bool> get completedStream;
  Stream<String> get errorStream;

  /// 用 `play: false` 打开媒体；`start` 仅通过 `Media.start` 传入。
  Future<void> openMedia(String uri, {Duration? start});

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);

  /// 0..100 的 media_kit 音量。
  Future<void> setVolume(double volume);
  Future<void> stop();
  Future<void> dispose();
}

typedef MediaKitPlayerFactory = MediaKitPlayerAdapter Function();

/// 兼容简短命名：创建独立 `MediaKitPlayerAdapter` 的工厂。
typedef PlayerFactory = MediaKitPlayerFactory;

class _RealMediaKitPlayerAdapter implements MediaKitPlayerAdapter {
  _RealMediaKitPlayerAdapter(this._player);

  final media_kit.Player _player;

  @override
  Stream<bool> get playingStream => _player.stream.playing;

  @override
  Stream<Duration> get positionStream => _player.stream.position;

  @override
  Stream<Duration> get durationStream => _player.stream.duration;

  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;

  @override
  Stream<bool> get completedStream => _player.stream.completed;

  @override
  Stream<String> get errorStream => _player.stream.error;

  @override
  Future<void> openMedia(String uri, {Duration? start}) {
    final media = media_kit.Media(uri, start: start);
    return _player.open(media, play: false);
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}

/// 基于 `media_kit` 的音频后端：每个源使用独立的 `Player` 实例，事件严格隔离。
class MediaKitAudioBackend implements AudioBackend {
  MediaKitAudioBackend({
    MediaKitPlayerFactory? playerFactory,
    double initialVolume = 1.0,
  })  : _playerFactory =
            playerFactory ?? (() => _RealMediaKitPlayerAdapter(media_kit.Player())),
        _volume = _clampVolume(initialVolume);

  final MediaKitPlayerFactory _playerFactory;
  final List<_MediaKitAudioHandle> _activeHandles = [];
  double _volume;
  bool _disposed = false;

  static double _clampVolume(double value) {
    if (!value.isFinite) return 0.8;
    return value.clamp(0.0, 1.0).toDouble();
  }

  @override
  Future<AudioHandle> open(
    AudioSource source, {
    required bool autoplay,
    required Duration startAt,
  }) async {
    if (_disposed) {
      throw StateError('MediaKitAudioBackend has been disposed');
    }
    final adapter = _playerFactory();
    final handle = _MediaKitAudioHandle._(this, adapter, startAt);
    _activeHandles.add(handle);
    try {
      await adapter.setVolume(_volume * 100.0);
      final uri = switch (source) {
        FileAudioSource(:final path) => path,
        NetworkAudioSource(:final url) => url,
      };
      final start = startAt > Duration.zero ? startAt : null;
      await adapter.openMedia(uri, start: start);
      if (handle._disposed) return handle;
      handle._subscribe();
      if (autoplay) {
        await adapter.play();
      }
      return handle;
    } catch (_) {
      await handle.dispose();
      rethrow;
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    _volume = _clampVolume(volume);
    final volume100 = _volume * 100.0;
    final handles = List<_MediaKitAudioHandle>.of(_activeHandles);
    for (final handle in handles) {
      if (handle._disposed) continue;
      try {
        await handle._adapter.setVolume(volume100);
      } catch (_) {
        // 单个句柄失效不影响其余句柄的音量更新。
      }
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final handles = List<_MediaKitAudioHandle>.of(_activeHandles);
    _activeHandles.clear();
    await Future.wait(handles.map((handle) => handle.dispose()));
  }

  void _removeHandle(_MediaKitAudioHandle handle) {
    _activeHandles.remove(handle);
  }
}

class _MediaKitAudioHandle implements AudioHandle {
  _MediaKitAudioHandle._(this._backend, this._adapter, this._startAt)
      : _guardActive = _startAt > Duration.zero;

  final MediaKitAudioBackend _backend;
  final MediaKitPlayerAdapter _adapter;
  final Duration _startAt;
  final StreamController<AudioEvent> _controller =
      StreamController<AudioEvent>();
  final List<StreamSubscription<Object?>> _subscriptions = [];

  bool _disposed = false;
  bool _guardActive;
  bool _wasCompleted = false;
  String? _lastError;

  @override
  Stream<AudioEvent> get events => _controller.stream;

  void _subscribe() {
    _subscriptions.addAll([
      _adapter.playingStream.listen(
        (value) {
          if (_disposed) return;
          _emit(AudioPlayingChanged(value));
        },
        onError: (Object _) {},
      ),
      _adapter.positionStream.listen(
        _onPosition,
        onError: (Object _) {},
      ),
      _adapter.durationStream.listen(
        (value) {
          if (_disposed) return;
          _emit(AudioDurationChanged(value));
        },
        onError: (Object _) {},
      ),
      _adapter.bufferingStream.listen(
        (value) {
          if (_disposed) return;
          _emit(AudioBufferingChanged(value));
        },
        onError: (Object _) {},
      ),
      _adapter.completedStream.listen(
        (value) {
          if (_disposed) return;
          final rising = value && !_wasCompleted;
          _wasCompleted = value;
          if (rising) _emit(const AudioCompleted());
        },
        onError: (Object _) {},
      ),
      _adapter.errorStream.listen(
        _onError,
        onError: (Object _) {},
      ),
    ]);
  }

  void _onPosition(Duration position) {
    if (_disposed) return;
    if (_guardActive) {
      // 打开阶段 / 初始定位完成前，丢弃 libmpv 刚打开时的 0 值位置事件。
      if (position == Duration.zero) return;
      final lowerUs = _startAt.inMicroseconds - 1000000;
      final lower = Duration(microseconds: lowerUs < 0 ? 0 : lowerUs);
      final upper = _startAt + const Duration(seconds: 1);
      if (position >= lower && position <= upper) {
        _guardActive = false;
      }
    }
    _emit(AudioPositionChanged(position));
  }

  void _onError(String message) {
    if (_disposed) return;
    if (message.trim().isEmpty) return;
    if (_lastError == message) return;
    _lastError = message;
    _emit(AudioFailed(message));
  }

  void _emit(AudioEvent event) {
    if (_disposed || _controller.isClosed) return;
    _controller.add(event);
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    await _adapter.play();
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    await _adapter.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    _guardActive = false;
    await _adapter.seek(position);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _backend._removeHandle(this);
    final subscriptions = List<StreamSubscription<Object?>>.of(_subscriptions);
    _subscriptions.clear();
    for (final subscription in subscriptions) {
      try {
        await subscription.cancel();
      } catch (_) {
        // 取消订阅失败不阻塞后续释放。
      }
    }
    // 单订阅 controller 无监听者时 close() 的 Future 不会完成，因此不 await。
    final closing = _controller.close();
    unawaited(closing.catchError((Object _) {}));
    try {
      await _adapter.stop();
    } catch (_) {
      // 释放阶段吞掉底层停止异常，继续 dispose。
    }
    try {
      await _adapter.dispose();
    } catch (_) {
      // 释放阶段幂等安全。
    }
  }
}
