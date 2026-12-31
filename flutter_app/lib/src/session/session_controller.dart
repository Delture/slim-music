import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/core_api.dart';
import '../domain/models.dart';
import 'session_state.dart';

export 'session_state.dart';

/// 会话状态机：设置唯一事实来源、红心乐观更新与并发回滚、登出清理、
/// 歌词竞态防护与本地歌词缓存失效。
class SessionController extends ChangeNotifier {
  SessionController({
    required CoreApi core,
    void Function(double volume, bool shuffle, RepeatMode repeat)?
        onPlaybackPrefs,
    Duration saveDebounce = const Duration(milliseconds: 250),
  })  : _core = core, // ignore: prefer_initializing_formals
        _onPlaybackPrefs = onPlaybackPrefs, // ignore: prefer_initializing_formals
        _saveDebounce = saveDebounce { // ignore: prefer_initializing_formals
    _librarySubscription = _core.libraryUpdates.listen(
      _onLibraryUpdate,
      onError: (Object _, StackTrace _) {},
    );
  }

  final CoreApi _core;
  final void Function(double volume, bool shuffle, RepeatMode repeat)?
      _onPlaybackPrefs;
  final Duration _saveDebounce;

  late final StreamSubscription<LibraryUpdate> _librarySubscription;

  SessionState _state = const SessionState();
  Settings _settings = const Settings();
  Profile? _profile;
  Set<int> _likedIds = const <int>{};

  // 设置持久化：250ms 防抖 + 严格串行写队列。
  Timer? _persistTimer;
  Future<void> _saveQueue = Future<void>.value();

  // 红心并发安全：按单曲独立序号 + 会话代际。
  int _likeSeq = 0;
  final Map<int, int> _likeOpSeq = <int, int>{};
  int _sessionEpoch = 0;

  // 资料刷新竞态防护。
  int _profileReqSeq = 0;

  // 歌词竞态与内存缓存。
  int _lyricReqSeq = 0;
  Track? _activeLyricTrack;
  String? _displayedLyricTrackId;
  LyricPayload? _displayedLyric;
  final Map<String, LyricPayload> _lyricCache = <String, LyricPayload>{};

  bool _disposed = false;

  SessionState get state => _state;
  Settings get settings => _state.settings;
  Profile? get profile => _state.profile;
  Set<int> get likedIds => _state.likedIds;
  String? get activeLyricTrackId => _state.activeLyricTrackId;
  String? get displayedLyricTrackId => _state.displayedLyricTrackId;
  LyricPayload? get displayedLyric => _state.displayedLyric;

  bool isLiked(int? ncmId) => _state.isLiked(ncmId);

  /// 加载设置并归一化，同步应用至外部播放器回调，然后拉取用户资料与红心。
  Future<void> init() async {
    final loaded = await _core.loadSettings();
    if (_disposed) return;
    final normalized = _normalizeSettings(loaded);
    _settings = normalized;
    _syncState();
    _onPlaybackPrefs?.call(
      normalized.volume,
      normalized.shuffle,
      normalized.repeat,
    );
    await refreshProfile();
  }

  /// 拉取用户资料；已登录时继续拉取红心集合。所有响应都会校验会话代际与请求序号。
  Future<void> refreshProfile() async {
    final epoch = _sessionEpoch;
    final reqSeq = ++_profileReqSeq;
    Profile? profile;
    try {
      profile = await _core.loadProfile();
    } catch (_) {
      if (!_isCurrentProfileRequest(epoch, reqSeq)) return;
      _profile = null;
      _likedIds = const <int>{};
      _syncState();
      return;
    }
    if (!_isCurrentProfileRequest(epoch, reqSeq)) return;
    _profile = profile;
    if (profile == null) {
      _likedIds = const <int>{};
      _syncState();
      return;
    }
    _syncState();
    try {
      final ids = await _core.loadLikedIds();
      if (!_isCurrentProfileRequest(epoch, reqSeq)) return;
      _likedIds = Set<int>.unmodifiable(ids);
      _syncState();
    } catch (_) {
      // 红心列表拉取失败不推翻已加载的登录资料。
    }
  }

  bool _isCurrentProfileRequest(int epoch, int reqSeq) =>
      !_disposed && epoch == _sessionEpoch && reqSeq == _profileReqSeq;

  // ==================== 设置持久化 ====================

  /// 更新音量/随机/循环并同步到播放器，250ms 防抖后落盘。
  void updatePlaybackPrefs({
    double? volume,
    bool? shuffle,
    RepeatMode? repeat,
  }) {
    if (_disposed) return;
    final current = _settings;
    final next = current.copyWith(
      volume: volume == null ? current.volume : _normalizeVolume(volume),
      shuffle: shuffle,
      repeat: repeat,
      localFolders: List<String>.unmodifiable(current.localFolders),
    );
    _settings = next;
    _syncState();
    _onPlaybackPrefs?.call(next.volume, next.shuffle, next.repeat);
    _scheduleDebouncedSave();
  }

  /// 更新外观（强调色/主题外观）并立即持久化。
  Future<void> updateAppearance({
    AccentId? accent,
    ThemeAppearance? themeAppearance,
  }) {
    final current = _settings;
    final next = current.copyWith(
      accent: accent,
      themeAppearance: themeAppearance,
      localFolders: List<String>.unmodifiable(current.localFolders),
    );
    _settings = next;
    _syncState();
    _cancelPersistTimer();
    return _enqueueSave(next);
  }

  /// 保存完整设置并立即持久化；传入设置经过归一化后成为新的内存事实来源。
  Future<void> saveSettings(Settings settings) {
    final next = _normalizeSettings(settings);
    final previous = _settings;
    _settings = next;
    _syncState();
    final playbackChanged = previous.volume != next.volume ||
        previous.shuffle != next.shuffle ||
        previous.repeat != next.repeat;
    if (playbackChanged) {
      _onPlaybackPrefs?.call(next.volume, next.shuffle, next.repeat);
    }
    _cancelPersistTimer();
    return _enqueueSave(next);
  }

  void _scheduleDebouncedSave() {
    _persistTimer?.cancel();
    _persistTimer = Timer(_saveDebounce, () {
      _persistTimer = null;
      if (_disposed) return;
      final snapshot = _settings;
      unawaited(
        _enqueueSave(snapshot).then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      );
    });
  }

  void _cancelPersistTimer() {
    _persistTimer?.cancel();
    _persistTimer = null;
  }

  /// 串行写队列：后发出的新快照必定在前一个写完成后才落盘，绝不会被旧快照反覆盖。
  Future<void> _enqueueSave(Settings snapshot) {
    final operation = _saveQueue.then((_) => _core.saveSettings(snapshot));
    _saveQueue = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Settings _normalizeSettings(Settings settings) {
    return settings.copyWith(
      volume: _normalizeVolume(settings.volume),
      localFolders: List<String>.unmodifiable(settings.localFolders),
    );
  }

  double _normalizeVolume(double value) {
    if (!value.isFinite) return 0.8;
    return value.clamp(0.0, 1.0).toDouble();
  }

  // ==================== 红心并发安全 ====================

  /// 乐观切换红心：失败时仅在仍为同一曲目的最新操作且未登出时回滚该单曲。
  Future<bool> toggleLike(int ncmId) async {
    final next = !_likedIds.contains(ncmId);
    final seq = ++_likeSeq;
    final epoch = _sessionEpoch;
    _likeOpSeq[ncmId] = seq;
    final updated = Set<int>.of(_likedIds);
    if (next) {
      updated.add(ncmId);
    } else {
      updated.remove(ncmId);
    }
    _likedIds = Set<int>.unmodifiable(updated);
    _syncState();
    try {
      await _core.likeTrack(ncmId, liked: next);
      return next;
    } catch (_) {
      if (_likeOpSeq[ncmId] == seq && _sessionEpoch == epoch) {
        final rolled = Set<int>.of(_likedIds);
        if (next) {
          rolled.remove(ncmId);
        } else {
          rolled.add(ncmId);
        }
        _likedIds = Set<int>.unmodifiable(rolled);
        _syncState();
      }
      rethrow;
    } finally {
      if (_likeOpSeq[ncmId] == seq) {
        _likeOpSeq.remove(ncmId);
      }
    }
  }

  // ==================== 登出 ====================

  /// 退出登录：立即清空所有用户态与歌词缓存并作废在途请求，再调用核心删除 cookie。
  /// 即使核心登出失败也保持已清空状态，异常原样向上抛出。
  Future<void> logout() async {
    _sessionEpoch++;
    _profileReqSeq++;
    _likeOpSeq.clear();
    _profile = null;
    _likedIds = const <int>{};
    _lyricReqSeq++;
    _activeLyricTrack = null;
    _displayedLyric = null;
    _displayedLyricTrackId = null;
    _lyricCache.clear();
    _syncState();
    await _core.logout();
  }

  // ==================== 歌词竞态与缓存 ====================

  /// 清空歌词内存缓存供后续重新加载；不清空当前已显示的歌词。
  void clearLyricCache() {
    if (_disposed) return;
    _lyricCache.clear();
  }

  /// 加载指定曲目的歌词：切歌立即清空旧显示歌词；只接受当前请求与当前曲目的响应。
  Future<void> loadLyricForTrack(Track? track, {bool forceRefresh = false}) async {
    if (_disposed) return;
    if (track == null) {
      _lyricReqSeq++;
      _activeLyricTrack = null;
      _displayedLyric = null;
      _displayedLyricTrackId = null;
      _syncState();
      return;
    }

    final epoch = _sessionEpoch;
    final reqSeq = ++_lyricReqSeq;
    final switched = _activeLyricTrack?.id != track.id;
    _activeLyricTrack = track;
    if (switched) {
      _displayedLyric = null;
      _displayedLyricTrackId = null;
    }
    if (!forceRefresh) {
      final cached = _lyricCache[track.id];
      if (cached != null) {
        _displayedLyric = cached;
        _displayedLyricTrackId = track.id;
        _syncState();
        return;
      }
    }
    _syncState();

    LyricPayload payload;
    try {
      final Future<LyricPayload>? request;
      if (track.source == TrackSource.netease) {
        final ncmId = track.ncmId;
        request = ncmId == null ? null : _core.loadNeteaseLyric(ncmId);
      } else {
        final path = track.path;
        request = path == null ? null : _core.loadLocalLyric(path);
      }
      if (request == null) return;
      payload = await request;
    } catch (_) {
      return;
    }

    if (_disposed ||
        epoch != _sessionEpoch ||
        reqSeq != _lyricReqSeq ||
        _activeLyricTrack?.id != track.id) {
      return;
    }
    _lyricCache[track.id] = payload;
    _displayedLyric = payload;
    _displayedLyricTrackId = track.id;
    _syncState();
  }

  void _onLibraryUpdate(LibraryUpdate update) {
    if (_disposed) return;
    final changedPaths = update.lyricsChanged;
    if (changedPaths.isEmpty) return;
    final changedIds = <String>{
      for (final path in changedPaths) 'local:$path',
    };
    for (final id in changedIds) {
      _lyricCache.remove(id);
    }
    final active = _activeLyricTrack;
    if (active == null) return;
    if (active.source != TrackSource.local || active.path == null) return;
    final affected = changedPaths.contains(active.path) ||
        changedIds.contains(active.id);
    if (!affected) return;
    unawaited(loadLyricForTrack(active, forceRefresh: true));
  }

  // ==================== 内部 ====================

  void _syncState() {
    _state = SessionState(
      settings: _settings,
      profile: _profile,
      likedIds: _likedIds,
      activeLyricTrackId: _activeLyricTrack?.id,
      displayedLyricTrackId: _displayedLyricTrackId,
      displayedLyric: _displayedLyric,
    );
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelPersistTimer();
    unawaited(_librarySubscription.cancel());
    _lyricCache.clear();
    super.dispose();
  }
}
