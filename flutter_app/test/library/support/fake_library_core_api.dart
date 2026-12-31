import 'dart:async';

import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/library/library_query.dart';

/// 可复用的 [LibraryCoreApi] 测试替身：带合理默认值，可通过 handler 精确编排交错。
class FakeLibraryCoreApi implements LibraryCoreApi {
  // ==================== 认证 ====================

  QrKey qrKey = const QrKey(key: 'fake-qr-key', svg: '<svg/>');
  int qrCheckCode = 801;
  Future<QrKey> Function()? onLoginQrKey;
  Future<int> Function(String key)? onLoginQrCheck;

  int loginQrKeyCalls = 0;
  final List<String> loginQrCheckCalls = <String>[];

  // ==================== 网易云内容 ====================

  List<Track> dailyTracks = <Track>[];
  Future<List<Track>> Function()? onLoadDailyRecommend;
  int loadDailyRecommendCalls = 0;

  List<Playlist> myPlaylists = <Playlist>[];
  CacheHit<List<Playlist>>? myPlaylistsHit;
  Future<CacheHit<List<Playlist>>> Function(bool refresh)? onLoadMyPlaylists;
  final List<bool> loadMyPlaylistsCalls = <bool>[];

  final Map<int, List<Track>> playlistTracks = <int, List<Track>>{};
  final Map<int, CacheHit<List<Track>>> playlistTracksHits =
      <int, CacheHit<List<Track>>>{};
  Future<CacheHit<List<Track>>> Function(
    int id,
    bool refresh,
    bool liked,
    int? uid,
  )?
  onLoadPlaylistTracks;
  final List<({int id, bool refresh, bool liked, int? uid})>
  loadPlaylistTracksCalls = <({int id, bool refresh, bool liked, int? uid})>[];

  List<Track> searchResults = <Track>[];
  Future<List<Track>> Function(String keywords, int offset)? onSearchNetease;
  final List<({String keywords, int offset})> searchNeteaseCalls =
      <({String keywords, int offset})>[];

  int createdNeteasePlaylistId = 9001;
  Future<int> Function(String name)? onCreateNeteasePlaylist;
  final List<String> createNeteasePlaylistCalls = <String>[];

  Future<void> Function(int id)? onDeleteNeteasePlaylist;
  final List<int> deleteNeteasePlaylistCalls = <int>[];

  Future<void> Function(int id, bool subscribed)?
  onSetNeteasePlaylistSubscribed;
  final List<({int id, bool subscribed})> setNeteasePlaylistSubscribedCalls =
      <({int id, bool subscribed})>[];

  // ==================== 本地曲库与本地歌单 ====================

  List<LocalTrack> localCachedTracks = <LocalTrack>[];
  List<LocalTrack> scannedTracks = <LocalTrack>[];
  Future<List<LocalTrack>> Function()? onLoadLocalCached;
  Future<List<LocalTrack>> Function()? onScanLocal;
  Future<List<LocalTrack>> Function(List<Track> tracks)? onEnrichTracks;
  int loadLocalCachedCalls = 0;
  int scanLocalCalls = 0;
  int enrichTracksCalls = 0;

  List<LocalPlaylist> localPlaylists = <LocalPlaylist>[];
  Future<List<LocalPlaylist>> Function()? onLoadLocalPlaylists;
  Future<LocalPlaylist> Function(String name)? onCreateLocalPlaylist;
  Future<LocalPlaylist> Function(String id, String name)? onRenameLocalPlaylist;
  Future<void> Function(String id)? onDeleteLocalPlaylist;
  Future<LocalPlaylist> Function(String id, Track track)?
  onAddLocalPlaylistTrack;
  Future<LocalPlaylist> Function(String id, String trackId, int? index)?
  onRemoveLocalPlaylistTrack;
  Future<LocalPlaylist> Function(String id, int from, int to)?
  onMoveLocalPlaylistTrack;

  int loadLocalPlaylistsCalls = 0;
  final List<String> createLocalPlaylistCalls = <String>[];
  final List<(String, String)> renameLocalPlaylistCalls = <(String, String)>[];
  final List<String> deleteLocalPlaylistCalls = <String>[];
  final List<(String, Track)> addLocalPlaylistTrackCalls = <(String, Track)>[];
  final List<(String, String, int?)> removeLocalPlaylistTrackCalls =
      <(String, String, int?)>[];
  final List<(String, int, int)> moveLocalPlaylistTrackCalls =
      <(String, int, int)>[];

  int _localPlaylistIdSeq = 0;
  int _localPlaylistClock = 1000;

  // ==================== 缓存与日志 ====================

  CacheStats cacheStats = const CacheStats(
    totalBytes: 1024,
    metaBytes: 256,
    audioBytes: 768,
    audioFiles: 2,
  );
  CacheStats clearedCacheStats = const CacheStats(
    totalBytes: 0,
    metaBytes: 0,
    audioBytes: 0,
    audioFiles: 0,
  );
  Future<CacheStats> Function()? onLoadCacheStats;
  Future<CacheStats> Function()? onClearCache;
  int loadCacheStatsCalls = 0;
  int clearCacheCalls = 0;

  String playLog = '';
  Future<void> Function(String text)? onAppendPlayLog;
  Future<String> Function()? onReadPlayLog;
  Future<void> Function()? onClearPlayLog;
  final List<String> appendPlayLogCalls = <String>[];
  int readPlayLogCalls = 0;
  int clearPlayLogCalls = 0;

  // ==================== 可复用曲库更新流 ====================

  final StreamController<LibraryUpdate> _libraryUpdates =
      StreamController<LibraryUpdate>.broadcast();
  Stream<LibraryUpdate> get libraryUpdates => _libraryUpdates.stream;
  bool get hasLibraryListener => _libraryUpdates.hasListener;

  void emitLibraryUpdate(LibraryUpdate update) {
    if (!_libraryUpdates.isClosed) _libraryUpdates.add(update);
  }

  Future<void> close() => _libraryUpdates.close();

  // ==================== 认证实现 ====================

  @override
  Future<QrKey> loginQrKey() async {
    loginQrKeyCalls++;
    if (onLoginQrKey != null) return onLoginQrKey!();
    return qrKey;
  }

  @override
  Future<int> loginQrCheck(String key) async {
    loginQrCheckCalls.add(key);
    if (onLoginQrCheck != null) return onLoginQrCheck!(key);
    return qrCheckCode;
  }

  // ==================== 网易云内容实现 ====================

  @override
  Future<List<Track>> loadDailyRecommend() async {
    loadDailyRecommendCalls++;
    if (onLoadDailyRecommend != null) return onLoadDailyRecommend!();
    return List<Track>.of(dailyTracks);
  }

  @override
  Future<CacheHit<List<Playlist>>> loadMyPlaylists({
    bool refresh = false,
  }) async {
    loadMyPlaylistsCalls.add(refresh);
    if (onLoadMyPlaylists != null) return onLoadMyPlaylists!(refresh);
    final existing = myPlaylistsHit;
    if (existing != null) return existing;
    return CacheHit<List<Playlist>>(
      data: List<Playlist>.of(myPlaylists),
      fromCache: false,
      ageSecs: 0,
    );
  }

  @override
  Future<CacheHit<List<Track>>> loadPlaylistTracks(
    int id, {
    bool refresh = false,
    bool liked = false,
    int? uid,
  }) async {
    loadPlaylistTracksCalls.add((
      id: id,
      refresh: refresh,
      liked: liked,
      uid: uid,
    ));
    if (onLoadPlaylistTracks != null) {
      return onLoadPlaylistTracks!(id, refresh, liked, uid);
    }
    final hit = playlistTracksHits[id];
    if (hit != null) return hit;
    return CacheHit<List<Track>>(
      data: List<Track>.of(playlistTracks[id] ?? const <Track>[]),
      fromCache: false,
      ageSecs: 0,
    );
  }

  @override
  Future<List<Track>> searchNetease(String keywords, {int offset = 0}) async {
    searchNeteaseCalls.add((keywords: keywords, offset: offset));
    if (onSearchNetease != null) {
      return onSearchNetease!(keywords, offset);
    }
    final start = offset < 0 ? 0 : offset;
    if (start >= searchResults.length) return <Track>[];
    return searchResults.skip(start).take(50).toList(growable: false);
  }

  @override
  Future<int> createNeteasePlaylist(String name) async {
    createNeteasePlaylistCalls.add(name);
    if (onCreateNeteasePlaylist != null) {
      return onCreateNeteasePlaylist!(name);
    }
    return createdNeteasePlaylistId;
  }

  @override
  Future<void> deleteNeteasePlaylist(int id) async {
    deleteNeteasePlaylistCalls.add(id);
    if (onDeleteNeteasePlaylist != null) {
      await onDeleteNeteasePlaylist!(id);
    }
  }

  @override
  Future<void> setNeteasePlaylistSubscribed(
    int id, {
    required bool subscribed,
  }) async {
    setNeteasePlaylistSubscribedCalls.add((id: id, subscribed: subscribed));
    if (onSetNeteasePlaylistSubscribed != null) {
      await onSetNeteasePlaylistSubscribed!(id, subscribed);
    }
  }

  // ==================== 本地曲库与本地歌单实现 ====================

  @override
  Future<List<LocalTrack>> loadLocalCached() async {
    loadLocalCachedCalls++;
    if (onLoadLocalCached != null) return onLoadLocalCached!();
    return List<LocalTrack>.of(localCachedTracks);
  }

  @override
  Future<List<LocalTrack>> scanLocal() async {
    scanLocalCalls++;
    if (onScanLocal != null) return onScanLocal!();
    return List<LocalTrack>.of(scannedTracks);
  }

  @override
  Future<List<LocalTrack>> enrichTracks(List<Track> tracks) async {
    enrichTracksCalls++;
    if (onEnrichTracks != null) return onEnrichTracks!(tracks);
    return <LocalTrack>[
      for (final track in tracks)
        LocalTrack(
          track: track,
          searchKey: normalizeSearch(
            <String>[track.title, ...track.artists, track.album].join(' '),
          ),
          sortKey: normalizeSearch(track.title),
          artistKeys: <String>[
            for (final artist in track.artists) normalizeSearch(artist),
          ],
        ),
    ];
  }

  @override
  Future<List<LocalPlaylist>> loadLocalPlaylists() async {
    loadLocalPlaylistsCalls++;
    if (onLoadLocalPlaylists != null) return onLoadLocalPlaylists!();
    return List<LocalPlaylist>.of(localPlaylists);
  }

  @override
  Future<LocalPlaylist> createLocalPlaylist(String name) async {
    createLocalPlaylistCalls.add(name);
    if (onCreateLocalPlaylist != null) return onCreateLocalPlaylist!(name);
    final playlist = LocalPlaylist(
      id: 'local-pl-${++_localPlaylistIdSeq}',
      name: name,
      tracks: const <Track>[],
      updatedAt: ++_localPlaylistClock,
    );
    localPlaylists = <LocalPlaylist>[...localPlaylists, playlist];
    return playlist;
  }

  @override
  Future<LocalPlaylist> renameLocalPlaylist(String id, String name) async {
    renameLocalPlaylistCalls.add((id, name));
    if (onRenameLocalPlaylist != null) return onRenameLocalPlaylist!(id, name);
    final index = localPlaylists.indexWhere((item) => item.id == id);
    if (index < 0) throw CoreException('本地歌单不存在：$id');
    final old = localPlaylists[index];
    final updated = LocalPlaylist(
      id: old.id,
      name: name,
      tracks: old.tracks,
      updatedAt: ++_localPlaylistClock,
    );
    final next = List<LocalPlaylist>.of(localPlaylists);
    next[index] = updated;
    localPlaylists = next;
    return updated;
  }

  @override
  Future<void> deleteLocalPlaylist(String id) async {
    deleteLocalPlaylistCalls.add(id);
    if (onDeleteLocalPlaylist != null) {
      await onDeleteLocalPlaylist!(id);
      return;
    }
    localPlaylists = localPlaylists
        .where((item) => item.id != id)
        .toList(growable: false);
  }

  @override
  Future<LocalPlaylist> addLocalPlaylistTrack(String id, Track track) async {
    addLocalPlaylistTrackCalls.add((id, track));
    if (onAddLocalPlaylistTrack != null) {
      return onAddLocalPlaylistTrack!(id, track);
    }
    final index = localPlaylists.indexWhere((item) => item.id == id);
    if (index < 0) throw CoreException('本地歌单不存在：$id');
    final old = localPlaylists[index];
    final updated = LocalPlaylist(
      id: old.id,
      name: old.name,
      tracks: <Track>[...old.tracks, track],
      updatedAt: ++_localPlaylistClock,
    );
    final next = List<LocalPlaylist>.of(localPlaylists);
    next[index] = updated;
    localPlaylists = next;
    return updated;
  }

  @override
  Future<LocalPlaylist> removeLocalPlaylistTrack(
    String id,
    String trackId, {
    int? index,
  }) async {
    removeLocalPlaylistTrackCalls.add((id, trackId, index));
    if (onRemoveLocalPlaylistTrack != null) {
      return onRemoveLocalPlaylistTrack!(id, trackId, index);
    }
    final playlistIndex = localPlaylists.indexWhere((item) => item.id == id);
    if (playlistIndex < 0) throw CoreException('本地歌单不存在：$id');
    final old = localPlaylists[playlistIndex];
    final tracks = List<Track>.of(old.tracks);
    final target = index ?? tracks.indexWhere((track) => track.id == trackId);
    if (target >= 0 && target < tracks.length) {
      tracks.removeAt(target);
    }
    final updated = LocalPlaylist(
      id: old.id,
      name: old.name,
      tracks: tracks,
      updatedAt: ++_localPlaylistClock,
    );
    final next = List<LocalPlaylist>.of(localPlaylists);
    next[playlistIndex] = updated;
    localPlaylists = next;
    return updated;
  }

  @override
  Future<LocalPlaylist> moveLocalPlaylistTrack(
    String id, {
    required int from,
    required int to,
  }) async {
    moveLocalPlaylistTrackCalls.add((id, from, to));
    if (onMoveLocalPlaylistTrack != null) {
      return onMoveLocalPlaylistTrack!(id, from, to);
    }
    final playlistIndex = localPlaylists.indexWhere((item) => item.id == id);
    if (playlistIndex < 0) throw CoreException('本地歌单不存在：$id');
    final old = localPlaylists[playlistIndex];
    final tracks = List<Track>.of(old.tracks);
    if (from < 0 || from >= tracks.length || to < 0 || to >= tracks.length) {
      throw CoreException('移动下标越界：$from -> $to');
    }
    final track = tracks.removeAt(from);
    tracks.insert(to, track);
    final updated = LocalPlaylist(
      id: old.id,
      name: old.name,
      tracks: tracks,
      updatedAt: ++_localPlaylistClock,
    );
    final next = List<LocalPlaylist>.of(localPlaylists);
    next[playlistIndex] = updated;
    localPlaylists = next;
    return updated;
  }

  // ==================== 缓存与日志实现 ====================

  @override
  Future<CacheStats> loadCacheStats() async {
    loadCacheStatsCalls++;
    if (onLoadCacheStats != null) return onLoadCacheStats!();
    return cacheStats;
  }

  @override
  Future<CacheStats> clearCache() async {
    clearCacheCalls++;
    if (onClearCache != null) return onClearCache!();
    cacheStats = clearedCacheStats;
    return clearedCacheStats;
  }

  @override
  Future<void> appendPlayLog(String text) async {
    appendPlayLogCalls.add(text);
    if (onAppendPlayLog != null) {
      await onAppendPlayLog!(text);
      return;
    }
    playLog += text;
  }

  @override
  Future<String> readPlayLog() async {
    readPlayLogCalls++;
    if (onReadPlayLog != null) return onReadPlayLog!();
    return playLog;
  }

  @override
  Future<void> clearPlayLog() async {
    clearPlayLogCalls++;
    if (onClearPlayLog != null) {
      await onClearPlayLog!();
      return;
    }
    playLog = '';
  }
}
