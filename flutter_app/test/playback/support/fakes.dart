import 'dart:async';

import 'package:slim_music/src/audio/audio_backend.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';

class OpenCall {
  OpenCall({
    required this.source,
    required this.autoplay,
    required this.startAt,
  });

  final AudioSource source;
  final bool autoplay;
  final Duration startAt;
}

class FakeAudioHandle implements AudioHandle {
  FakeAudioHandle({
    required this.source,
    required this.autoplay,
    required this.startAt,
  });

  final AudioSource source;
  final bool autoplay;
  final Duration startAt;

  final StreamController<AudioEvent> _events =
      StreamController<AudioEvent>.broadcast(sync: true);

  bool disposed = false;
  int disposeCalls = 0;
  int playCalls = 0;
  int pauseCalls = 0;
  final List<Duration> seekCalls = [];

  @override
  Stream<AudioEvent> get events => _events.stream;

  void emitRaw(AudioEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  void emitPlaying(bool playing) => emitRaw(AudioPlayingChanged(playing));
  void emitPosition(Duration position) =>
      emitRaw(AudioPositionChanged(position));
  void emitDuration(Duration duration) =>
      emitRaw(AudioDurationChanged(duration));
  void emitBuffering(bool buffering) =>
      emitRaw(AudioBufferingChanged(buffering));
  void emitCompleted() => emitRaw(const AudioCompleted());
  void emitFailed(String message) => emitRaw(AudioFailed(message));

  @override
  Future<void> play() async {
    playCalls++;
    if (disposed) return;
    emitPlaying(true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    if (disposed) return;
    emitPlaying(false);
  }

  @override
  Future<void> seek(Duration position) async {
    seekCalls.add(position);
    if (disposed) return;
    emitRaw(AudioPositionChanged(position));
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (disposed) return;
    disposed = true;
  }
}

typedef OpenHandler = Future<AudioHandle> Function(
  AudioSource source,
  bool autoplay,
  Duration startAt,
);

class FakeAudioBackend implements AudioBackend {
  final List<OpenCall> openCalls = [];
  final List<FakeAudioHandle> handles = [];
  final List<double> volumeCalls = [];
  double volume = 1.0;
  bool disposed = false;
  int disposeCalls = 0;
  OpenHandler? openHandler;

  @override
  Future<AudioHandle> open(
    AudioSource source, {
    required bool autoplay,
    required Duration startAt,
  }) async {
    openCalls.add(
      OpenCall(source: source, autoplay: autoplay, startAt: startAt),
    );
    if (openHandler != null) {
      return openHandler!(source, autoplay, startAt);
    }
    final handle = FakeAudioHandle(
      source: source,
      autoplay: autoplay,
      startAt: startAt,
    );
    handles.add(handle);
    return handle;
  }

  @override
  Future<void> setVolume(double value) async {
    volume = value;
    volumeCalls.add(value);
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    disposed = true;
  }
}

typedef LoadSourceHandler = Future<PlaySource?> Function(
  int ncmId,
  bool refresh,
);
typedef PrefetchHandler = Future<bool> Function(int ncmId);

class FakeCoreApi implements CoreApi {
  Settings settings = const Settings();
  PlaybackSession? session;
  final List<PlaybackSession> savedSessions = [];
  Future<PlaybackSession> Function()? loadSessionHandler;
  Future<void> Function(PlaybackSession)? saveSessionHandler;
  LoadSourceHandler? loadSourceHandler;
  PrefetchHandler? prefetchHandler;
  final List<({int ncmId, bool refresh})> loadSourceCalls = [];
  final List<int> prefetchCalls = [];
  bool disposed = false;

  @override
  Future<Settings> loadSettings() async => settings;

  @override
  Future<void> saveSettings(Settings value) async {
    settings = value;
  }

  @override
  Future<PlaybackSession> loadPlaybackSession() async {
    final handler = loadSessionHandler;
    if (handler != null) return handler();
    return session ??
        const PlaybackSession(
          queue: [],
          order: [],
          pos: -1,
          currentTime: Duration.zero,
          wasPlaying: false,
        );
  }

  @override
  Future<void> savePlaybackSession(PlaybackSession value) async {
    savedSessions.add(value);
    final handler = saveSessionHandler;
    if (handler != null) await handler(value);
  }

  @override
  Future<PlaySource?> loadPlaySource(int ncmId, {bool refresh = false}) async {
    loadSourceCalls.add((ncmId: ncmId, refresh: refresh));
    final handler = loadSourceHandler;
    if (handler != null) return handler(ncmId, refresh);
    return null;
  }

  @override
  Future<bool> prefetchSongAudio(int ncmId) async {
    prefetchCalls.add(ncmId);
    final handler = prefetchHandler;
    if (handler != null) return handler(ncmId);
    return false;
  }

  @override
  Future<Profile?> loadProfile() async => null;

  @override
  Future<List<int>> loadLikedIds() async => const [];

  @override
  Future<void> likeTrack(int ncmId, {required bool liked}) async {}

  @override
  Future<void> logout() async {}

  @override
  Future<LyricPayload> loadNeteaseLyric(int ncmId) async =>
      const LyricPayload(lines: [], raw: '');

  @override
  Future<LyricPayload> loadLocalLyric(String path) async =>
      const LyricPayload(lines: [], raw: '');

  @override
  Stream<LibraryUpdate> get libraryUpdates => const Stream<LibraryUpdate>.empty();

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

Track neteaseTrack(int ncmId, {String? title, int durationMs = 200000}) {
  return Track(
    id: 'ncm:$ncmId',
    source: TrackSource.netease,
    title: title ?? 'T$ncmId',
    artists: const ['歌手'],
    album: '专辑',
    durationMs: durationMs,
    cover: null,
    path: null,
    ncmId: ncmId,
  );
}

Track localTrack(String name, {String? title, int durationMs = 200000}) {
  return Track(
    id: 'local:$name',
    source: TrackSource.local,
    title: title ?? name,
    artists: const ['本地歌手'],
    album: '本地专辑',
    durationMs: durationMs,
    cover: null,
    path: '/music/$name.flac',
    ncmId: null,
  );
}
