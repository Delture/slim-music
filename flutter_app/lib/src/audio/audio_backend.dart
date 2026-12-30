/// 音频播放源描述。
sealed class AudioSource {
  const AudioSource();
}

final class FileAudioSource extends AudioSource {
  const FileAudioSource(this.path);

  /// 本地文件路径或 Android content:// URI
  final String path;
}

final class NetworkAudioSource extends AudioSource {
  const NetworkAudioSource(this.url);

  final String url;
}

/// 音频句柄上报的事件。
sealed class AudioEvent {
  const AudioEvent();
}

final class AudioPlayingChanged extends AudioEvent {
  const AudioPlayingChanged(this.playing);

  final bool playing;
}

final class AudioPositionChanged extends AudioEvent {
  const AudioPositionChanged(this.position);

  final Duration position;
}

final class AudioDurationChanged extends AudioEvent {
  const AudioDurationChanged(this.duration);

  final Duration duration;
}

final class AudioBufferingChanged extends AudioEvent {
  const AudioBufferingChanged(this.buffering);

  final bool buffering;
}

final class AudioCompleted extends AudioEvent {
  const AudioCompleted();
}

final class AudioFailed extends AudioEvent {
  const AudioFailed(this.message);

  final String message;
}

/// 音频引擎抽象端口：生产由 media_kit 实现，测试使用可控 Fake。
abstract interface class AudioBackend {
  Future<AudioHandle> open(
    AudioSource source, {
    required bool autoplay,
    required Duration startAt,
  });

  /// 设置音量（0.0 ~ 1.0），对已打开和后续打开的句柄均生效。
  Future<void> setVolume(double volume);

  Future<void> dispose();
}

/// 单次打开的音频播放句柄：事件流仅属于本次源，dispose 后不再转发事件。
abstract interface class AudioHandle {
  Stream<AudioEvent> get events;

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);

  /// 幂等：停止播放并释放本句柄对应的底层资源。
  Future<void> dispose();
}
