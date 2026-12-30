import '../domain/models.dart';

/// 核心端口异常（隔离底层 Rust/FRB 异常类型）。
class CoreException implements Exception {
  const CoreException(this.message);

  final String message;

  @override
  String toString() => 'CoreException($message)';
}

/// 解析得到的播放源（本地缓存文件或远程直链 URL）。
sealed class PlaySource {
  const PlaySource({required this.fromCache});

  final bool fromCache;
}

final class FilePlaySource extends PlaySource {
  const FilePlaySource(this.path, {required super.fromCache});

  final String path;
}

final class UrlPlaySource extends PlaySource {
  const UrlPlaySource(this.url, {required super.fromCache});

  final String url;
}

/// 状态机层依赖的唯一核心端口；生产由 RustCoreApi 实现，测试由 Fake 实现。
abstract interface class CoreApi {
  Future<Settings> loadSettings();
  Future<void> saveSettings(Settings settings);

  Future<PlaybackSession> loadPlaybackSession();
  Future<void> savePlaybackSession(PlaybackSession session);

  Future<PlaySource?> loadPlaySource(int ncmId, {bool refresh = false});
  Future<bool> prefetchSongAudio(int ncmId);

  Future<Profile?> loadProfile();
  Future<List<int>> loadLikedIds();
  Future<void> likeTrack(int ncmId, {required bool liked});
  Future<void> logout();

  Future<LyricPayload> loadNeteaseLyric(int ncmId);
  Future<LyricPayload> loadLocalLyric(String path);

  Stream<LibraryUpdate> get libraryUpdates;

  Future<void> dispose();
}
