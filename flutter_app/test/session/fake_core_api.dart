import 'dart:async';

import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';

/// 可控的 [CoreApi] 测试替身：默认可立即完成，也可通过 handler 注入 Completer 精确编排交错。
class FakeCoreApi implements CoreApi {
  FakeCoreApi();

  Settings loadedSettings = const Settings();
  PlaybackSession loadedPlaybackSession = const PlaybackSession(
    queue: [],
    order: [],
    pos: -1,
    currentTime: Duration.zero,
    wasPlaying: false,
  );
  Profile? profile;
  List<int> likedIds = [];
  PlaySource? playSource;
  bool prefetchResult = false;
  final Map<int, LyricPayload> neteaseLyrics = {};
  final Map<String, LyricPayload> localLyrics = {};

  Future<Settings> Function()? onLoadSettings;
  Future<void> Function(Settings settings)? onSaveSettings;
  Future<PlaybackSession> Function()? onLoadPlaybackSession;
  Future<void> Function(PlaybackSession session)? onSavePlaybackSession;
  Future<PlaySource?> Function(int ncmId, bool refresh)? onLoadPlaySource;
  Future<bool> Function(int ncmId)? onPrefetchSongAudio;
  Future<Profile?> Function()? onLoadProfile;
  Future<List<int>> Function()? onLoadLikedIds;
  Future<void> Function(int ncmId, bool liked)? onLikeTrack;
  Future<void> Function()? onLogout;
  Future<LyricPayload> Function(int ncmId)? onLoadNeteaseLyric;
  Future<LyricPayload> Function(String path)? onLoadLocalLyric;

  final StreamController<LibraryUpdate> _libraryUpdates =
      StreamController<LibraryUpdate>.broadcast();

  bool disposed = false;
  int saveAttemptsCount = 0;
  int saveInFlight = 0;
  int maxSaveInFlight = 0;
  final List<Settings> saveAttempts = [];
  final List<Settings> completedSaves = [];
  final List<PlaybackSession> savedPlaybackSessions = [];
  final List<int> profileCalls = [];
  final List<int> likedIdsCalls = [];
  final List<(int, bool)> likeCalls = [];
  final List<int> logoutCalls = [];
  final List<int> neteaseLyricCalls = [];
  final List<String> localLyricCalls = [];
  final List<int> playSourceCalls = [];
  final List<int> prefetchCalls = [];

  bool get hasLibraryListener => _libraryUpdates.hasListener;

  void emitLibraryUpdate(LibraryUpdate update) {
    if (!_libraryUpdates.isClosed) {
      _libraryUpdates.add(update);
    }
  }

  @override
  Stream<LibraryUpdate> get libraryUpdates => _libraryUpdates.stream;

  @override
  Future<Settings> loadSettings() async {
    if (onLoadSettings != null) return onLoadSettings!();
    return loadedSettings;
  }

  @override
  Future<void> saveSettings(Settings settings) async {
    saveAttemptsCount++;
    saveAttempts.add(settings);
    saveInFlight++;
    if (saveInFlight > maxSaveInFlight) maxSaveInFlight = saveInFlight;
    try {
      if (onSaveSettings != null) {
        await onSaveSettings!(settings);
      } else {
        loadedSettings = settings;
      }
      completedSaves.add(settings);
    } finally {
      saveInFlight--;
    }
  }

  @override
  Future<PlaybackSession> loadPlaybackSession() async {
    if (onLoadPlaybackSession != null) return onLoadPlaybackSession!();
    return loadedPlaybackSession;
  }

  @override
  Future<void> savePlaybackSession(PlaybackSession session) async {
    if (onSavePlaybackSession != null) {
      await onSavePlaybackSession!(session);
    } else {
      loadedPlaybackSession = session;
    }
    savedPlaybackSessions.add(session);
  }

  @override
  Future<PlaySource?> loadPlaySource(int ncmId, {bool refresh = false}) async {
    playSourceCalls.add(ncmId);
    if (onLoadPlaySource != null) return onLoadPlaySource!(ncmId, refresh);
    return playSource;
  }

  @override
  Future<bool> prefetchSongAudio(int ncmId) async {
    prefetchCalls.add(ncmId);
    if (onPrefetchSongAudio != null) return onPrefetchSongAudio!(ncmId);
    return prefetchResult;
  }

  @override
  Future<Profile?> loadProfile() async {
    profileCalls.add(profileCalls.length);
    if (onLoadProfile != null) return onLoadProfile!();
    return profile;
  }

  @override
  Future<List<int>> loadLikedIds() async {
    likedIdsCalls.add(likedIdsCalls.length);
    if (onLoadLikedIds != null) return onLoadLikedIds!();
    return List<int>.of(likedIds);
  }

  @override
  Future<void> likeTrack(int ncmId, {required bool liked}) async {
    likeCalls.add((ncmId, liked));
    if (onLikeTrack != null) {
      await onLikeTrack!(ncmId, liked);
    }
  }

  @override
  Future<void> logout() async {
    logoutCalls.add(logoutCalls.length);
    if (onLogout != null) {
      await onLogout!();
    }
  }

  @override
  Future<LyricPayload> loadNeteaseLyric(int ncmId) async {
    neteaseLyricCalls.add(ncmId);
    if (onLoadNeteaseLyric != null) return onLoadNeteaseLyric!(ncmId);
    final payload = neteaseLyrics[ncmId];
    if (payload == null) {
      throw CoreException('FakeCoreApi：缺少网易云歌词 $ncmId');
    }
    return payload;
  }

  @override
  Future<LyricPayload> loadLocalLyric(String path) async {
    localLyricCalls.add(path);
    if (onLoadLocalLyric != null) return onLoadLocalLyric!(path);
    final payload = localLyrics[path];
    if (payload == null) {
      throw CoreException('FakeCoreApi：缺少本地歌词 $path');
    }
    return payload;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _libraryUpdates.close();
  }
}
