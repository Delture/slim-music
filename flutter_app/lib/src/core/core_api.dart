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

/// 曲库、网易云内容、本地歌单与缓存日志操作端口；`libraryUpdates` 由调用方构造注入。
abstract interface class LibraryCoreApi {
  // 认证
  Future<QrKey> loginQrKey();
  Future<int> loginQrCheck(String key);

  // 网易云内容
  Future<List<Track>> loadDailyRecommend();
  Future<CacheHit<List<Playlist>>> loadMyPlaylists({bool refresh = false});
  Future<CacheHit<List<Track>>> loadPlaylistTracks(
    int id, {
    bool refresh = false,
    bool liked = false,
    int? uid,
  });
  Future<List<Track>> searchNetease(String keywords, {int offset = 0});
  Future<int> createNeteasePlaylist(String name);
  Future<void> deleteNeteasePlaylist(int id);
  Future<void> setNeteasePlaylistSubscribed(int id, {required bool subscribed});

  // 本地曲库与本地歌单
  Future<List<LocalTrack>> loadLocalCached();
  Future<List<LocalTrack>> scanLocal();
  Future<List<LocalTrack>> enrichTracks(List<Track> tracks);
  Future<List<LocalPlaylist>> loadLocalPlaylists();
  Future<LocalPlaylist> createLocalPlaylist(String name);
  Future<LocalPlaylist> renameLocalPlaylist(String id, String name);
  Future<void> deleteLocalPlaylist(String id);
  Future<LocalPlaylist> addLocalPlaylistTrack(String id, Track track);
  Future<LocalPlaylist> removeLocalPlaylistTrack(
    String id,
    String trackId, {
    int? index,
  });
  Future<LocalPlaylist> moveLocalPlaylistTrack(
    String id, {
    required int from,
    required int to,
  });

  // 缓存与日志
  Future<CacheStats> loadCacheStats();
  Future<CacheStats> clearCache();
  Future<void> appendPlayLog(String text);
  Future<String> readPlayLog();
  Future<void> clearPlayLog();
}
