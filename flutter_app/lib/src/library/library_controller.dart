// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/core_api.dart';
import '../domain/models.dart';
import 'android_local_source.dart';
import 'library_query.dart';

/// 网易云歌单曲目的不可变状态快照。
@immutable
class PlaylistTracksState {
  const PlaylistTracksState({
    this.tracks = const <Track>[],
    this.enrichedTracks,
    this.loading = false,
    this.fromCache = false,
    this.error = '',
  });

  final List<Track> tracks;
  final List<LocalTrack>? enrichedTracks;
  final bool loading;
  final bool fromCache;
  final String error;
}

/// 本地曲库、本地歌单、网易云内容与缓存状态的统一状态层。
///
/// 所有网易云请求都携带账号代际与请求序号，登出/切换账号后旧响应一律丢弃；
/// 列表与曲目采用 SWR 策略，先用缓存即时展示再后台刷新。
class LibraryController extends ChangeNotifier {
  LibraryController({
    required LibraryCoreApi core,
    required Stream<LibraryUpdate> libraryUpdates,
    required Listenable sessionChanges,
    required Profile? Function() readProfile,
    required Future<void> Function() refreshProfile,
    required VoidCallback clearLyricCache,
    AndroidLocalSource? androidLocalSource,
  }) : _core = core,
       _sessionChanges = sessionChanges,
       _readProfile = readProfile,
       _refreshProfile = refreshProfile,
       _clearLyricCache = clearLyricCache,
       _androidLocalSource = androidLocalSource {
    _lastUserId = _readProfile()?.userId;
    _sessionChanges.addListener(_onSessionChanged);
    _librarySubscription = libraryUpdates.listen(
      _onLibraryUpdate,
      onError: (Object _, StackTrace _) {},
    );
    if (_androidLocalSource != null) {
      _androidChangesSubscription = _androidLocalSource.changes.listen(
        (_) => _onAndroidLibraryChanged(),
        onError: (Object _, StackTrace _) {},
      );
    }
  }

  final LibraryCoreApi _core;
  final Listenable _sessionChanges;
  final Profile? Function() _readProfile;
  final Future<void> Function() _refreshProfile;
  final VoidCallback _clearLyricCache;
  final AndroidLocalSource? _androidLocalSource;

  late final StreamSubscription<LibraryUpdate> _librarySubscription;
  StreamSubscription<void>? _androidChangesSubscription;

  bool _disposed = false;
  int? _lastUserId;

  // 本地曲库与本地歌单。
  List<LocalTrack> _localTracks = const <LocalTrack>[];
  Map<String, String> _localFolders = const <String, String>{};
  Map<String, int> _localAlbumIds = const <String, int>{};
  bool _localReady = false;
  bool _localScanning = false;
  bool _localNeedsPermission = false;
  String _localError = '';
  List<LocalPlaylist> _localPlaylists = const <LocalPlaylist>[];
  bool _localPlaylistsLoaded = false;
  int _localGen = 0;
  int _localScanToken = 0;
  int _localReloadSeq = 0;
  Future<void>? _scanInflight;
  int _scanInflightGen = -1;
  bool _scanInflightQuiet = false;
  bool _scanInflightRequestsPermission = false;
  bool _androidPendingQuietRescan = false;
  bool _androidUpgradePending = false;
  bool _androidUpgradeQuiet = false;
  bool _androidUpgradeRequestPermission = false;
  Completer<void>? _androidUpgradeCompleter;
  final _SerialQueue _localPlaylistQueue = _SerialQueue();
  final Map<LocalGrouping, List<LocalGroup>> _localGroupsCache =
      <LocalGrouping, List<LocalGroup>>{};
  final _ConcurrencyGate _playlistFetchGate = _ConcurrencyGate(4);

  // 网易云账号代际与请求序号。
  int _accountEpoch = 0;
  int _dailySeq = 0;
  Future<void>? _dailyInflight;
  int _playlistsSeq = 0;
  final _SerialQueue _neteaseMutationQueue = _SerialQueue();
  int _loginFinalizeSeq = 0;
  Future<int>? _loginFinalizeInflight;

  // 每日推荐。
  List<Track> _dailyTracks = const <Track>[];
  bool _dailyLoading = false;
  String _dailyError = '';

  // 网易云歌单列表。
  List<Playlist> _playlists = const <Playlist>[];
  bool _playlistsFromCache = false;
  bool _playlistsLoading = false;
  String _playlistsError = '';
  int _playlistsRefreshEpoch = 0;

  // 歌单曲目内存缓存与按歌单状态。
  final Map<int, List<Track>> _playlistTracks = <int, List<Track>>{};
  final Map<int, PlaylistTracksState> _playlistTrackStates =
      <int, PlaylistTracksState>{};
  final Map<int, int> _playlistTrackSeq = <int, int>{};
  final Map<(int, bool), Future<void>> _playlistTracksInflight =
      <(int, bool), Future<void>>{};
  int _playlistTrackSeqCounter = 0;

  // 联合搜索。
  String _searchQuery = '';
  List<Track> _searchNeteaseTracks = const <Track>[];
  bool _searchLoading = false;
  bool _searchHasMore = false;
  String _searchError = '';
  int _searchSeq = 0;
  static const int _neteaseSearchPageSize = 50;

  // 缓存统计与清理。
  CacheStats? _cacheStats;
  bool _cacheBusy = false;

  // ==================== 只读状态 ====================

  List<LocalTrack> get localTracks => _localTracks;
  bool get localReady => _localReady;
  bool get localScanning => _localScanning;
  bool get localNeedsPermission => _localNeedsPermission;
  String get localError => _localError;
  bool get usesAndroidLocalSource => _androidLocalSource != null;
  List<LocalPlaylist> get localPlaylists => _localPlaylists;
  bool get localPlaylistsLoaded => _localPlaylistsLoaded;

  String localFolderOf(LocalTrack track) {
    final folder = _localFolders[track.track.id];
    if (folder != null && folder.isNotEmpty) return folder;
    return localDirOf(track.track.path ?? '');
  }

  /// 按维度缓存的本地分组，曲库或目录映射变更时整体失效。
  List<LocalGroup> localGroups(LocalGrouping grouping) {
    if (_localTracks.isEmpty) return const <LocalGroup>[];
    final cached = _localGroupsCache[grouping];
    if (cached != null) return cached;
    final groups = groupLocalTracks(
      _localTracks,
      grouping,
      folderOf: localFolderOf,
    );
    _localGroupsCache[grouping] = groups;
    return groups;
  }

  List<Track> get dailyTracks => _dailyTracks;
  bool get dailyLoading => _dailyLoading;
  String get dailyError => _dailyError;

  List<Playlist> get playlists => _playlists;
  bool get playlistsFromCache => _playlistsFromCache;
  bool get playlistsLoading => _playlistsLoading;
  String get playlistsError => _playlistsError;
  int get playlistsRefreshEpoch => _playlistsRefreshEpoch;

  String get searchQuery => _searchQuery;
  List<Track> get searchNeteaseTracks => _searchNeteaseTracks;
  bool get searchLoading => _searchLoading;
  bool get searchHasMore => _searchHasMore;
  String get searchError => _searchError;

  CacheStats? get cacheStats => _cacheStats;
  bool get cacheBusy => _cacheBusy;

  PlaylistTracksState playlistTracksState(int playlistId) {
    return _playlistTrackStates[playlistId] ?? const PlaylistTracksState();
  }

  // ==================== 生命周期 ====================

  /// 启动时并行读取本地曲库缓存与本地歌单，快速标记就绪，不阻塞全盘扫描。
  Future<void> init() async {
    final gen = _localGen;
    Future<void> loadLocal() async {
      if (_androidLocalSource != null) {
        if (_disposed) return;
        _localReady = true;
        _notify();
        unawaited(
          scanLocal(
            quiet: true,
            requestPermission: false,
          ).catchError((Object _) {}),
        );
        return;
      }
      try {
        final tracks = await _core.loadLocalCached();
        if (_disposed) return;
        if (gen == _localGen) {
          _localTracks = List<LocalTrack>.unmodifiable(tracks);
          _localGroupsCache.clear();
        }
      } catch (error) {
        if (_disposed) return;
        if (gen == _localGen) {
          _localError = _errorText(error);
        }
      }
      if (_disposed) return;
      _localReady = true;
      _notify();
    }

    Future<void> loadPlaylists() async {
      try {
        final lists = await _core.loadLocalPlaylists();
        if (_disposed) return;
        _localPlaylists = List<LocalPlaylist>.unmodifiable(lists);
      } catch (error) {
        if (_disposed) return;
        if (_localError.isEmpty) {
          _localError = _errorText(error);
        }
      }
      if (_disposed) return;
      _localPlaylistsLoaded = true;
      _notify();
    }

    await Future.wait<void>([loadLocal(), loadPlaylists()]);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionChanges.removeListener(_onSessionChanged);
    unawaited(_librarySubscription.cancel());
    final androidSub = _androidChangesSubscription;
    _androidChangesSubscription = null;
    if (androidSub != null) {
      unawaited(androidSub.cancel());
    }
    final pendingUpgrade = _androidUpgradeCompleter;
    _androidUpgradeCompleter = null;
    _androidUpgradePending = false;
    if (pendingUpgrade != null && !pendingUpgrade.isCompleted) {
      pendingUpgrade.complete();
    }
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // ==================== 本地曲库 ====================

  /// 扫描本地曲库；同代际并发调用复用同一 Future，失败保留旧列表。
  Future<void> scanLocal({bool quiet = false, bool? requestPermission}) {
    if (_disposed) return Future<void>.value();
    if (_androidLocalSource != null) {
      return _scanLocalAndroid(
        quiet: quiet,
        requestPermission: requestPermission ?? !quiet,
      );
    }
    final existing = _scanInflight;
    if (existing != null) return existing;
    final gen = _localGen;
    final scanToken = ++_localScanToken;
    if (!quiet) {
      _localScanning = true;
      _localError = '';
      _notify();
    }
    late final Future<void> future;
    future =
        () async {
          try {
            final tracks = await _core.scanLocal();
            if (_disposed) return;
            if (gen != _localGen || scanToken != _localScanToken) return;
            _localTracks = List<LocalTrack>.unmodifiable(tracks);
            _localGroupsCache.clear();
            _localError = '';
            _localReady = true;
            if (!quiet) _localScanning = false;
            _notify();
          } catch (error) {
            if (_disposed) return;
            if (gen != _localGen || scanToken != _localScanToken) return;
            _localError = _errorText(error);
            _localReady = true;
            if (!quiet) _localScanning = false;
            _notify();
          }
        }().whenComplete(() {
          if (identical(_scanInflight, future)) {
            _scanInflight = null;
          }
        });
    _scanInflight = future;
    return future;
  }

  Future<void> _scanLocalAndroid({
    required bool quiet,
    required bool requestPermission,
  }) {
    if (_disposed) return Future<void>.value();
    final gen = _localGen;
    final existing = _scanInflight;
    if (existing != null && _scanInflightGen == gen) {
      final covered =
          (!_scanInflightQuiet || quiet) &&
          (_scanInflightRequestsPermission || !requestPermission);
      if (covered) return existing;
      return _queueAndroidUpgrade(
        quiet: quiet,
        requestPermission: requestPermission,
      );
    }
    return _startAndroidScan(
      gen: gen,
      quiet: quiet,
      requestPermission: requestPermission,
    );
  }

  Future<void> _queueAndroidUpgrade({
    required bool quiet,
    required bool requestPermission,
  }) {
    if (!_androidUpgradePending) {
      _androidUpgradePending = true;
      _androidUpgradeQuiet = quiet;
      _androidUpgradeRequestPermission = requestPermission;
      _androidUpgradeCompleter = Completer<void>();
    } else {
      _androidUpgradeQuiet = _androidUpgradeQuiet && quiet;
      _androidUpgradeRequestPermission =
          _androidUpgradeRequestPermission || requestPermission;
    }
    if (!quiet) {
      _localScanning = true;
      _localError = '';
      _notify();
    }
    return _androidUpgradeCompleter!.future;
  }

  Future<void> _startAndroidScan({
    required int gen,
    required bool quiet,
    required bool requestPermission,
  }) {
    final source = _androidLocalSource;
    if (source == null) return Future<void>.value();
    final scanToken = ++_localScanToken;
    _scanInflightGen = gen;
    _scanInflightQuiet = quiet;
    _scanInflightRequestsPermission = requestPermission;
    if (!quiet) {
      _localScanning = true;
      _localError = '';
      _notify();
    }
    late final Future<void> future;
    future =
        () async {
          try {
            final result = await source.query(
              requestPermission: requestPermission,
            );
            if (_disposed) return;
            if (gen != _localGen || scanToken != _localScanToken) return;
            if (result.needsPermission) {
              _localNeedsPermission = true;
              _localError = quiet ? '' : '未授予音频读取权限';
              _localReady = true;
              if (!quiet) _localScanning = false;
              _notify();
              return;
            }
            await _commitAndroidTracks(
              result.items,
              gen: gen,
              scanToken: scanToken,
              quiet: quiet,
            );
          } catch (error) {
            if (_disposed) return;
            if (gen != _localGen || scanToken != _localScanToken) return;
            _localError = _errorText(error);
            _localReady = true;
            if (!quiet) _localScanning = false;
            _notify();
          }
        }().whenComplete(() {
          if (identical(_scanInflight, future)) {
            _scanInflight = null;
            _scanInflightGen = -1;
            _scanInflightQuiet = false;
            _scanInflightRequestsPermission = false;
          }
          _scheduleAndroidFollowUps();
        });
    _scanInflight = future;
    return future;
  }

  Future<void> _commitAndroidTracks(
    List<AndroidLocalTrack> items, {
    required int gen,
    required int scanToken,
    required bool quiet,
  }) async {
    final tracks = <Track>[for (final item in items) item.track];
    List<LocalTrack> enriched;
    try {
      final result = await _core.enrichTracks(tracks);
      if (_disposed || gen != _localGen || scanToken != _localScanToken) {
        return;
      }
      enriched = _matchesTrackIds(result, tracks)
          ? result
          : _fallbackEnrichTracks(tracks);
    } catch (_) {
      if (_disposed || gen != _localGen || scanToken != _localScanToken) {
        return;
      }
      enriched = _fallbackEnrichTracks(tracks);
    }
    final folders = <String, String>{
      for (final item in items) item.track.id: item.folder,
    };
    final albumIds = <String, int>{
      for (final item in items) item.track.id: item.albumId,
    };
    _localTracks = List<LocalTrack>.unmodifiable(enriched);
    _localFolders = Map<String, String>.unmodifiable(folders);
    _localAlbumIds = Map<String, int>.unmodifiable(albumIds);
    _localGroupsCache.clear();
    _localNeedsPermission = false;
    _localError = '';
    _localReady = true;
    if (!quiet) _localScanning = false;
    _notify();
    final hasMissingCover = items.any((item) {
      final cover = item.track.cover;
      return cover == null || cover.startsWith('content://');
    });
    if (hasMissingCover) {
      unawaited(_backfillAndroidCovers(gen: gen, scanToken: scanToken));
    }
  }

  List<LocalTrack> _fallbackEnrichTracks(List<Track> tracks) {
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

  Future<void> _backfillAndroidCovers({
    required int gen,
    required int scanToken,
  }) async {
    final source = _androidLocalSource;
    if (source == null) return;
    final Map<int, String> covers;
    try {
      covers = await source.loadAlbumCovers();
    } catch (_) {
      return;
    }
    if (_disposed || covers.isEmpty) return;
    if (gen != _localGen || scanToken != _localScanToken) return;
    final current = _localTracks;
    if (current.isEmpty) return;
    final albumIds = _localAlbumIds;
    var changed = false;
    final updated = <LocalTrack>[];
    for (final local in current) {
      final track = local.track;
      final albumId = albumIds[track.id];
      final nextCover = albumId == null ? null : covers[albumId];
      if (nextCover == null || nextCover.isEmpty || nextCover == track.cover) {
        updated.add(local);
        continue;
      }
      changed = true;
      updated.add(
        LocalTrack(
          track: track.copyWith(cover: nextCover),
          searchKey: local.searchKey,
          sortKey: local.sortKey,
          artistKeys: local.artistKeys,
        ),
      );
    }
    if (!changed) return;
    if (_disposed || gen != _localGen || scanToken != _localScanToken) return;
    _localTracks = List<LocalTrack>.unmodifiable(updated);
    _localGroupsCache.clear();
    _notify();
  }

  void _onAndroidLibraryChanged() {
    if (_disposed) return;
    if (_scanInflight != null || _localScanning) {
      _androidPendingQuietRescan = true;
      return;
    }
    unawaited(scanLocal(quiet: true, requestPermission: false));
  }

  void _scheduleAndroidFollowUps() {
    if (_disposed) return;
    if (_scanInflight != null) return;
    if (_androidUpgradePending) {
      final quiet = _androidUpgradeQuiet;
      final requestPermission = _androidUpgradeRequestPermission;
      final completer = _androidUpgradeCompleter;
      _androidUpgradePending = false;
      _androidUpgradeQuiet = false;
      _androidUpgradeRequestPermission = false;
      _androidUpgradeCompleter = null;
      _androidPendingQuietRescan = false;
      final next = _startAndroidScan(
        gen: _localGen,
        quiet: quiet,
        requestPermission: requestPermission,
      );
      if (completer != null) {
        unawaited(
          next.whenComplete(() {
            if (!completer.isCompleted) completer.complete();
          }),
        );
      }
      return;
    }
    if (_androidPendingQuietRescan) {
      _androidPendingQuietRescan = false;
      unawaited(scanLocal(quiet: true, requestPermission: false));
    }
  }

  void _onLibraryUpdate(LibraryUpdate update) {
    if (_disposed || _androidLocalSource != null || !update.libraryChanged) {
      return;
    }
    final gen = _localGen;
    final scanToken = _localScanToken;
    final reloadSeq = ++_localReloadSeq;
    final scanWasActive = _scanInflight != null || _localScanning;
    unawaited(() async {
      try {
        final tracks = await _core.loadLocalCached();
        if (_disposed) return;
        if (gen != _localGen || scanToken != _localScanToken) return;
        if (reloadSeq != _localReloadSeq) return;
        if (scanWasActive || _localScanning || _scanInflight != null) return;
        _localTracks = List<LocalTrack>.unmodifiable(tracks);
        _localGroupsCache.clear();
        _localError = '';
        _localReady = true;
        _notify();
      } catch (_) {
        // 索引读取失败保留现有曲库。
      }
    }());
  }

  /// 文件夹设置变化后重新校准本地曲库：先读取裁剪后的索引，再按需强制新扫描。
  Future<void> syncLocalAfterFoldersChanged({required bool hasFolders}) async {
    if (_disposed) return;
    if (_androidLocalSource != null) return;
    final gen = ++_localGen;
    _localScanToken++;
    _scanInflight = null;
    if (!hasFolders) {
      _localScanning = false;
    }
    try {
      final tracks = await _core.loadLocalCached();
      if (_disposed || gen != _localGen) return;
      _localTracks = List<LocalTrack>.unmodifiable(tracks);
      _localGroupsCache.clear();
      _localError = '';
      _localReady = true;
      _notify();
    } catch (error) {
      if (_disposed || gen != _localGen) return;
      _localError = _errorText(error);
      _localReady = true;
      _notify();
    }
    if (_disposed || gen != _localGen) return;
    if (!hasFolders) return;
    await scanLocal();
  }

  // ==================== 本地歌单 ====================

  Future<void> refreshLocalPlaylists() {
    return _localPlaylistQueue.run(() async {
      final lists = await _core.loadLocalPlaylists();
      if (_disposed) return;
      _localPlaylists = List<LocalPlaylist>.unmodifiable(lists);
      _localPlaylistsLoaded = true;
      _notify();
    });
  }

  Future<LocalPlaylist> createLocalPlaylist(String name) {
    return _localPlaylistQueue.run(() async {
      final playlist = await _core.createLocalPlaylist(name);
      _upsertLocalPlaylist(playlist);
      return playlist;
    });
  }

  Future<LocalPlaylist> renameLocalPlaylist(String id, String name) {
    return _localPlaylistQueue.run(() async {
      final playlist = await _core.renameLocalPlaylist(id, name);
      _upsertLocalPlaylist(playlist);
      return playlist;
    });
  }

  Future<void> deleteLocalPlaylist(String id) {
    return _localPlaylistQueue.run(() async {
      await _core.deleteLocalPlaylist(id);
      if (_disposed) return;
      _localPlaylists = List<LocalPlaylist>.unmodifiable(
        _localPlaylists.where((item) => item.id != id),
      );
      _notify();
    });
  }

  Future<LocalPlaylist> addLocalPlaylistTrack(String id, Track track) {
    return _localPlaylistQueue.run(() async {
      final playlist = await _core.addLocalPlaylistTrack(id, track);
      _upsertLocalPlaylist(playlist);
      return playlist;
    });
  }

  Future<LocalPlaylist> removeLocalPlaylistTrack(
    String id,
    String trackId, {
    int? index,
  }) {
    return _localPlaylistQueue.run(() async {
      final playlist = await _core.removeLocalPlaylistTrack(
        id,
        trackId,
        index: index,
      );
      _upsertLocalPlaylist(playlist);
      return playlist;
    });
  }

  Future<LocalPlaylist> moveLocalPlaylistTrack(
    String id, {
    required int from,
    required int to,
  }) {
    return _localPlaylistQueue.run(() async {
      final playlist = await _core.moveLocalPlaylistTrack(
        id,
        from: from,
        to: to,
      );
      _upsertLocalPlaylist(playlist);
      return playlist;
    });
  }

  void _upsertLocalPlaylist(LocalPlaylist playlist) {
    if (_disposed) return;
    final next = List<LocalPlaylist>.of(_localPlaylists);
    final index = next.indexWhere((item) => item.id == playlist.id);
    if (index >= 0) {
      next[index] = playlist;
    } else {
      next.add(playlist);
    }
    _localPlaylists = List<LocalPlaylist>.unmodifiable(next);
    _localPlaylistsLoaded = true;
    _notify();
  }

  // ==================== 登录与账号代际 ====================

  Future<QrKey> requestQrKey() => _core.loginQrKey();

  /// 轮询扫码状态；803 成功后单次去重收尾并刷新资料、每日推荐与歌单。
  Future<int> checkQrLogin(String key) async {
    final code = await _core.loginQrCheck(key);
    if (code != 803) return code;
    return _finalizeQrLogin();
  }

  Future<int> _finalizeQrLogin() {
    if (_disposed) return Future<int>.value(803);
    final existing = _loginFinalizeInflight;
    if (existing != null) return existing;
    final finalizeSeq = _loginFinalizeSeq;
    late final Future<int> future;
    future =
        () async {
          if (_disposed) return 803;
          try {
            await _refreshProfile();
          } catch (_) {
            // 资料刷新失败不阻断后续内容加载。
          }
          if (_disposed || finalizeSeq != _loginFinalizeSeq) return 803;
          await Future.wait<void>([
            loadDailyRecommend(force: true),
            loadMyPlaylists(refresh: true),
          ]);
          return 803;
        }().whenComplete(() {
          if (identical(_loginFinalizeInflight, future)) {
            _loginFinalizeInflight = null;
          }
        });
    _loginFinalizeInflight = future;
    return future;
  }

  void _onSessionChanged() {
    if (_disposed) return;
    final userId = _readProfile()?.userId;
    if (userId == _lastUserId) return;
    if (_lastUserId != null) {
      _loginFinalizeSeq++;
      _loginFinalizeInflight = null;
    }
    _lastUserId = userId;
    _accountEpoch++;
    _dailySeq++;
    _dailyTracks = const <Track>[];
    _dailyLoading = false;
    _dailyError = '';
    _dailyInflight = null;
    _playlistsSeq++;
    _playlists = const <Playlist>[];
    _playlistsFromCache = false;
    _playlistsLoading = false;
    _playlistsError = '';
    _playlistTracks.clear();
    _playlistTrackStates.clear();
    _playlistTrackSeq.clear();
    _playlistTracksInflight.clear();
    _searchSeq++;
    _searchQuery = '';
    _searchNeteaseTracks = const <Track>[];
    _searchLoading = false;
    _searchHasMore = false;
    _searchError = '';
    _notify();
  }

  // ==================== 每日推荐 ====================

  Future<void> loadDailyRecommend({bool force = false}) {
    if (_disposed) return Future<void>.value();
    if (!force && _dailyTracks.isNotEmpty) return Future<void>.value();
    final existing = _dailyInflight;
    if (existing != null) return existing;
    final epoch = _accountEpoch;
    final seq = ++_dailySeq;
    _dailyLoading = true;
    _dailyError = '';
    _notify();
    late final Future<void> future;
    future = _runDailyLoad(epoch, seq).whenComplete(() {
      if (identical(_dailyInflight, future)) {
        _dailyInflight = null;
      }
    });
    _dailyInflight = future;
    return future;
  }

  Future<void> _runDailyLoad(int epoch, int seq) async {
    try {
      final tracks = await _core.loadDailyRecommend();
      if (_disposed || epoch != _accountEpoch || seq != _dailySeq) return;
      _dailyTracks = List<Track>.unmodifiable(tracks);
      _dailyLoading = false;
      _dailyError = '';
      _notify();
    } catch (error) {
      if (_disposed || epoch != _accountEpoch || seq != _dailySeq) return;
      _dailyLoading = false;
      _dailyError = _errorText(error);
      _notify();
    }
  }

  // ==================== 网易云歌单列表 ====================

  Future<void> loadMyPlaylists({bool refresh = false}) async {
    if (_disposed) return;
    if (!refresh && _playlists.isNotEmpty) {
      unawaited(_startPlaylistsLoad(refresh: true, background: true));
      return;
    }
    await _startPlaylistsLoad(refresh: refresh, background: false);
  }

  Future<void> _startPlaylistsLoad({
    required bool refresh,
    required bool background,
  }) {
    if (_disposed) return Future<void>.value();
    final epoch = _accountEpoch;
    final seq = ++_playlistsSeq;
    if (!background) {
      _playlistsLoading = true;
      _playlistsError = '';
      _notify();
    }
    return () async {
      try {
        final hit = await _core.loadMyPlaylists(refresh: refresh);
        if (_disposed || epoch != _accountEpoch || seq != _playlistsSeq) {
          return;
        }
        final fresh = List<Playlist>.unmodifiable(hit.data);
        final previous = _playlists;
        _invalidateChangedPlaylistTracks(previous, fresh);
        _playlists = _mergeCachedPlaylistCovers(fresh);
        _playlistsFromCache = refresh ? false : hit.fromCache;
        _playlistsLoading = false;
        _playlistsError = '';
        if (refresh) {
          _playlistsRefreshEpoch++;
        }
        _notify();
        if (!refresh && hit.fromCache) {
          unawaited(_startPlaylistsLoad(refresh: true, background: true));
        }
      } catch (error) {
        if (_disposed || epoch != _accountEpoch || seq != _playlistsSeq) {
          return;
        }
        _playlistsLoading = false;
        _playlistsError = _errorText(error);
        _notify();
      }
    }();
  }

  void _invalidateChangedPlaylistTracks(
    List<Playlist> previous,
    List<Playlist> fresh,
  ) {
    if (previous.isEmpty) return;
    final previousById = <int, Playlist>{
      for (final playlist in previous) playlist.id: playlist,
    };
    for (final playlist in fresh) {
      final old = previousById[playlist.id];
      if (old != null && old.trackCount != playlist.trackCount) {
        _invalidatePlaylistTracksState(playlist.id);
      }
    }
  }

  // ==================== 网易云歌单曲目 ====================

  Future<void> loadPlaylistTracks(Playlist playlist, {bool refresh = false}) {
    if (_disposed) return Future<void>.value();
    final id = playlist.id;
    if (!refresh) {
      final cached = _usablePlaylistTracks(playlist);
      if (cached != null) {
        final existing = _playlistTrackStates[id];
        _playlistTrackStates[id] = PlaylistTracksState(
          tracks: cached,
          enrichedTracks: _matchingEnriched(existing?.enrichedTracks, cached),
          loading: false,
          fromCache: true,
          error: '',
        );
        _notify();
        unawaited(
          _startPlaylistTracksLoad(playlist, refresh: true, background: true),
        );
        return Future<void>.value();
      }
    }
    return _startPlaylistTracksLoad(
      playlist,
      refresh: refresh,
      background: false,
    );
  }

  List<Track>? _usablePlaylistTracks(Playlist playlist) {
    final cached = _playlistTracks[playlist.id];
    if (cached == null) return null;
    if (cached.isEmpty && playlist.trackCount > 0) return null;
    return cached;
  }

  Future<void> _startPlaylistTracksLoad(
    Playlist playlist, {
    required bool refresh,
    required bool background,
  }) {
    if (_disposed) return Future<void>.value();
    final id = playlist.id;
    final key = (id, refresh);
    final existing = _playlistTracksInflight[key];
    if (existing != null) return existing;

    final epoch = _accountEpoch;
    final seq = ++_playlistTrackSeqCounter;
    _playlistTrackSeq[id] = seq;

    if (!background) {
      final previous = _playlistTrackStates[id];
      final tracks = previous?.tracks ?? _playlistTracks[id] ?? const <Track>[];
      _playlistTrackStates[id] = PlaylistTracksState(
        tracks: tracks,
        enrichedTracks: previous?.enrichedTracks,
        loading: true,
        fromCache: previous?.fromCache ?? false,
        error: '',
      );
      _notify();
    }

    late final Future<void> future;
    future =
        _runPlaylistTracksLoad(
          playlist,
          refresh: refresh,
          epoch: epoch,
          seq: seq,
        ).whenComplete(() {
          if (identical(_playlistTracksInflight[key], future)) {
            _playlistTracksInflight.remove(key);
          }
        });
    _playlistTracksInflight[key] = future;
    return future;
  }

  bool _isCurrentTrackRequest(int epoch, int id, int seq) {
    return !_disposed && epoch == _accountEpoch && _playlistTrackSeq[id] == seq;
  }

  Future<void> _runPlaylistTracksLoad(
    Playlist playlist, {
    required bool refresh,
    required int epoch,
    required int seq,
  }) async {
    final id = playlist.id;
    try {
      final uid = playlist.creatorId > 0
          ? playlist.creatorId
          : _readProfile()?.userId;
      final hit = await _playlistFetchGate.run(
        () => _core.loadPlaylistTracks(
          id,
          refresh: refresh,
          liked: playlist.isLiked,
          uid: uid,
        ),
      );
      if (!_isCurrentTrackRequest(epoch, id, seq)) return;
      final unexpectedEmpty = hit.data.isEmpty && playlist.trackCount > 0;
      if (unexpectedEmpty) {
        if (!refresh && hit.fromCache) {
          await loadPlaylistTracks(playlist, refresh: true);
          return;
        }
        _markPlaylistTracksError(id, '歌单曲目暂时未加载出来，请重试');
        return;
      }
      final tracks = List<Track>.unmodifiable(hit.data);
      _playlistTracks[id] = tracks;
      _backfillPlaylistCoverFromTracks(id, tracks);
      _playlistTrackStates[id] = PlaylistTracksState(
        tracks: tracks,
        enrichedTracks: null,
        loading: false,
        fromCache: refresh ? false : hit.fromCache,
        error: '',
      );
      _notify();
      if (!refresh && hit.fromCache && _allNeteaseTracksMissingCover(tracks)) {
        unawaited(
          _startPlaylistTracksLoad(playlist, refresh: true, background: true),
        );
      }
      if (tracks.isNotEmpty) {
        unawaited(_enrichPlaylistTracks(id, epoch, seq, tracks));
      }
    } catch (error) {
      if (!_isCurrentTrackRequest(epoch, id, seq)) return;
      final previous = _playlistTrackStates[id];
      final tracks = _preservedTracks(id);
      _playlistTrackStates[id] = PlaylistTracksState(
        tracks: tracks,
        enrichedTracks: _matchingEnriched(previous?.enrichedTracks, tracks),
        loading: false,
        fromCache: previous?.fromCache ?? false,
        error: _errorText(error),
      );
      _notify();
    }
  }

  /// 歌单列表刷新后，若个别非空歌单接口未带封面而本地已加载其曲目，则用首曲有效封面兜底。
  List<Playlist> _mergeCachedPlaylistCovers(List<Playlist> playlists) {
    var changed = false;
    final merged = <Playlist>[];
    for (final pl in playlists) {
      final hasCover = pl.cover != null && pl.cover!.trim().isNotEmpty;
      if (hasCover) {
        merged.add(pl);
        continue;
      }
      final fallbackCover = _firstTrackCover(_playlistTracks[pl.id]);
      if (fallbackCover != null) {
        changed = true;
        merged.add(
          Playlist(
            id: pl.id,
            name: pl.name,
            cover: fallbackCover,
            trackCount: pl.trackCount,
            isLiked: pl.isLiked,
            owned: pl.owned,
            subscribed: pl.subscribed,
            creatorId: pl.creatorId,
          ),
        );
      } else {
        merged.add(pl);
      }
    }
    return changed ? List<Playlist>.unmodifiable(merged) : playlists;
  }

  void _backfillPlaylistCoverFromTracks(int playlistId, List<Track> tracks) {
    final fallbackCover = _firstTrackCover(tracks);
    if (fallbackCover == null) return;
    final index = _playlists.indexWhere((pl) => pl.id == playlistId);
    if (index < 0) return;
    final current = _playlists[index];
    if (current.cover != null && current.cover!.trim().isNotEmpty) return;
    final updated = List<Playlist>.of(_playlists);
    updated[index] = Playlist(
      id: current.id,
      name: current.name,
      cover: fallbackCover,
      trackCount: current.trackCount,
      isLiked: current.isLiked,
      owned: current.owned,
      subscribed: current.subscribed,
      creatorId: current.creatorId,
    );
    _playlists = List<Playlist>.unmodifiable(updated);
  }

  String? _firstTrackCover(List<Track>? tracks) {
    if (tracks == null) return null;
    for (final track in tracks) {
      final cover = track.cover?.trim();
      if (cover != null && cover.isNotEmpty) return cover;
    }
    return null;
  }

  bool _allNeteaseTracksMissingCover(List<Track> tracks) {
    var hasNetease = false;
    for (final track in tracks) {
      if (track.source != TrackSource.netease) continue;
      hasNetease = true;
      final cover = track.cover?.trim();
      if (cover != null && cover.isNotEmpty) return false;
    }
    return hasNetease;
  }

  List<Track> _preservedTracks(int id) {
    final previous = _playlistTrackStates[id];
    if (previous != null && previous.tracks.isNotEmpty) return previous.tracks;
    final cached = _playlistTracks[id];
    if (cached != null && cached.isNotEmpty) return cached;
    return previous?.tracks ?? cached ?? const <Track>[];
  }

  void _markPlaylistTracksError(int id, String message) {
    final previous = _playlistTrackStates[id];
    final tracks = _preservedTracks(id);
    _playlistTrackStates[id] = PlaylistTracksState(
      tracks: tracks,
      enrichedTracks: _matchingEnriched(previous?.enrichedTracks, tracks),
      loading: false,
      fromCache: previous?.fromCache ?? false,
      error: message,
    );
    _notify();
  }

  List<LocalTrack>? _matchingEnriched(
    List<LocalTrack>? enriched,
    List<Track> tracks,
  ) {
    if (enriched == null) return null;
    if (enriched.length != tracks.length) return null;
    for (var i = 0; i < tracks.length; i++) {
      if (enriched[i].track.id != tracks[i].id) return null;
    }
    return enriched;
  }

  Future<void> _enrichPlaylistTracks(
    int id,
    int epoch,
    int seq,
    List<Track> tracks,
  ) async {
    try {
      final enriched = await _playlistFetchGate.run(
        () => _core.enrichTracks(tracks),
      );
      if (!_isCurrentTrackRequest(epoch, id, seq)) return;
      final normalized = List<LocalTrack>.unmodifiable(enriched);
      if (!_matchesTrackIds(normalized, tracks)) return;
      final state = _playlistTrackStates[id];
      if (state == null) return;
      if (!_sameTrackIds(state.tracks, tracks)) return;
      _playlistTrackStates[id] = PlaylistTracksState(
        tracks: state.tracks,
        enrichedTracks: normalized,
        loading: state.loading,
        fromCache: state.fromCache,
        error: state.error,
      );
      _notify();
    } catch (_) {
      // 拼音富化失败静默忽略。
    }
  }

  bool _matchesTrackIds(List<LocalTrack> enriched, List<Track> tracks) {
    if (enriched.length != tracks.length) return false;
    for (var i = 0; i < tracks.length; i++) {
      if (enriched[i].track.id != tracks[i].id) return false;
    }
    return true;
  }

  bool _sameTrackIds(List<Track> a, List<Track> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  void _invalidatePlaylistTracksState(int id) {
    _playlistTracks.remove(id);
    _playlistTrackStates.remove(id);
    _playlistTrackSeq[id] = ++_playlistTrackSeqCounter;
    _playlistTracksInflight.removeWhere((key, _) => key.$1 == id);
  }

  // ==================== 网易云歌单增删改 ====================

  Future<int> createNeteasePlaylist(String name) {
    final epoch = _accountEpoch;
    return _neteaseMutationQueue.run(() async {
      if (_disposed || epoch != _accountEpoch) {
        throw const CoreException('登录状态已变化，操作已取消');
      }
      final id = await _core.createNeteasePlaylist(name);
      if (_disposed || epoch != _accountEpoch) return id;
      await loadMyPlaylists(refresh: true);
      return id;
    });
  }

  Future<void> deleteNeteasePlaylist(int id) {
    final epoch = _accountEpoch;
    return _neteaseMutationQueue.run(() async {
      if (_disposed || epoch != _accountEpoch) {
        throw const CoreException('登录状态已变化，操作已取消');
      }
      await _core.deleteNeteasePlaylist(id);
      if (_disposed || epoch != _accountEpoch) return;
      _removePlaylistImmediately(id);
      await loadMyPlaylists(refresh: true);
    });
  }

  Future<void> setNeteasePlaylistSubscribed(
    int id, {
    required bool subscribed,
  }) {
    final epoch = _accountEpoch;
    return _neteaseMutationQueue.run(() async {
      if (_disposed || epoch != _accountEpoch) {
        throw const CoreException('登录状态已变化，操作已取消');
      }
      await _core.setNeteasePlaylistSubscribed(id, subscribed: subscribed);
      if (_disposed || epoch != _accountEpoch) return;
      if (!subscribed) {
        _removePlaylistImmediately(id);
        await loadMyPlaylists(refresh: true);
      } else {
        _playlistsSeq++;
        await loadMyPlaylists(refresh: true);
      }
    });
  }

  void _removePlaylistImmediately(int id) {
    _playlists = List<Playlist>.unmodifiable(
      _playlists.where((playlist) => playlist.id != id),
    );
    _playlistsSeq++;
    _invalidatePlaylistTracksState(id);
    _notify();
  }

  // ==================== 联合搜索 ====================

  List<LocalTrack> searchLocal(String query) {
    return filterLocalTracks(_localTracks, query);
  }

  Future<void> searchNetease(String keywords) async {
    if (_disposed) return;
    final query = keywords.trim();
    if (query.isEmpty) {
      clearSearch();
      return;
    }
    final seq = ++_searchSeq;
    _searchQuery = query;
    _searchNeteaseTracks = const <Track>[];
    _searchHasMore = false;
    _searchLoading = true;
    _searchError = '';
    _notify();
    try {
      final result = await _core.searchNetease(query, offset: 0);
      if (_disposed || seq != _searchSeq) return;
      _searchNeteaseTracks = List<Track>.unmodifiable(result);
      _searchHasMore = result.length >= _neteaseSearchPageSize;
      _searchLoading = false;
      _searchError = '';
      _notify();
    } catch (error) {
      if (_disposed || seq != _searchSeq) return;
      _searchNeteaseTracks = const <Track>[];
      _searchHasMore = false;
      _searchLoading = false;
      _searchError = _errorText(error);
      _notify();
    }
  }

  Future<void> loadMoreNeteaseSearch() async {
    if (_disposed) return;
    if (_searchLoading || !_searchHasMore || _searchQuery.trim().isEmpty) {
      return;
    }
    final query = _searchQuery;
    final seq = ++_searchSeq;
    final offset = _searchNeteaseTracks.length;
    _searchLoading = true;
    _searchError = '';
    _notify();
    try {
      final result = await _core.searchNetease(query, offset: offset);
      if (_disposed || seq != _searchSeq) return;
      _searchNeteaseTracks = List<Track>.unmodifiable(<Track>[
        ..._searchNeteaseTracks,
        ...result,
      ]);
      _searchHasMore = result.length >= _neteaseSearchPageSize;
      _searchLoading = false;
      _searchError = '';
      _notify();
    } catch (error) {
      if (_disposed || seq != _searchSeq) return;
      _searchLoading = false;
      _searchError = _errorText(error);
      _notify();
    }
  }

  void clearSearch() {
    if (_disposed) return;
    _searchSeq++;
    _searchQuery = '';
    _searchNeteaseTracks = const <Track>[];
    _searchLoading = false;
    _searchHasMore = false;
    _searchError = '';
    _notify();
  }

  // ==================== 缓存与拼音富化 ====================

  Future<void> refreshCacheStats() async {
    if (_disposed) return;
    try {
      final stats = await _core.loadCacheStats();
      if (_disposed) return;
      _cacheStats = stats;
      _notify();
    } catch (_) {
      // 读取失败保留现有统计快照。
    }
  }

  Future<CacheStats> clearCache() async {
    _cacheBusy = true;
    _notify();
    try {
      final stats = await _core.clearCache();
      if (!_disposed) {
        _cacheStats = stats;
        _playlists = const <Playlist>[];
        _playlistsFromCache = false;
        _playlistsLoading = false;
        _playlistsError = '';
        _playlistsSeq++;
        _playlistTracks.clear();
        _playlistTrackStates.clear();
        _playlistTrackSeq.clear();
        _playlistTracksInflight.clear();
        _clearLyricCache();
      }
      return stats;
    } finally {
      if (!_disposed) {
        _cacheBusy = false;
        _notify();
      }
    }
  }

  Future<List<LocalTrack>> enrichTracks(List<Track> tracks) {
    return _core.enrichTracks(tracks);
  }

  String _errorText(Object error) {
    if (error is CoreException) return error.message;
    final text = error.toString();
    return text.isEmpty ? '未知错误' : text;
  }
}

/// 有界并发门：最多同时放行 [maxConcurrent] 个任务，其余按 FIFO 排队。
class _ConcurrencyGate {
  _ConcurrencyGate(this.maxConcurrent);

  final int maxConcurrent;
  int _active = 0;
  final List<void Function()> _waiters = <void Function()>[];

  Future<T> run<T>(Future<T> Function() action) {
    if (_active < maxConcurrent) {
      _active++;
      return _runWithSlot(action);
    }
    final completer = Completer<T>();
    _waiters.add(() {
      _runWithSlot(action).then(
        (value) {
          if (!completer.isCompleted) completer.complete(value);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      );
    });
    return completer.future;
  }

  Future<T> _runWithSlot<T>(Future<T> Function() action) async {
    try {
      return await action();
    } finally {
      _release();
    }
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeAt(0);
      next();
    } else {
      _active--;
    }
  }
}

/// 串行任务队列：任务失败只反馈给调用方，不阻断后续任务。
class _SerialQueue {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (error, stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}
