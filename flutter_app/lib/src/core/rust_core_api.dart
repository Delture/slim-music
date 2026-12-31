import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';

import '../bridge/api.dart' as bridge;
import '../domain/models.dart';
import 'core_api.dart';

/// Android `content://` 歌词原始字节（base64）；译文可选。
typedef ContentLyricBytes = ({String lrcB64, String? tlyricB64});

/// 按 URI 读取歌词原始字节；返回 `null` 表示该 URI 无可用歌词。
typedef ContentLyricReader = Future<ContentLyricBytes?> Function(String uri);

/// 将 base64 编码的歌词字节解析为歌词载荷（译文 sidecar 可选）。
typedef LocalLyricB64Parser = Future<LyricPayload> Function(
  String lrcB64, {
  String? transB64,
});

/// 生产环境 [CoreApi]：薄封装 FRB 生成的 Rust 绑定，并集中完成
/// DTO <-> 领域模型转换、错误归一为 [CoreException] 与资源释放。
///
/// 使用前需确保已调用 `await RustLib.init()`（或注入测试用外部库）。
class RustCoreApi implements CoreApi, LibraryCoreApi {
  RustCoreApi._(
    this._handle, {
    this._readContentLyric,
    this._parseContentLyricB64,
  }) {
    _librarySubscription = _handle.subscribeLibraryUpdates().listen(
      (dto) {
        if (_disposed) return;
        _libraryUpdates.add(
          LibraryUpdate(
            libraryChanged: dto.libraryChanged,
            lyricsChanged: List<String>.unmodifiable(dto.lyricsChanged),
          ),
        );
      },
      onError: (Object error, StackTrace stackTrace) {
        if (_disposed) return;
        _libraryUpdates.addError(_normalizeError(error), stackTrace);
      },
      onDone: () {
        if (!_libraryStreamDone.isCompleted) {
          _libraryStreamDone.complete();
        }
      },
    );
  }

  /// 仅用于纯 Dart 单测注入句柄与歌词回调。
  @visibleForTesting
  factory RustCoreApi.forTesting({
    required bridge.CoreHandle handle,
    ContentLyricReader? readContentLyric,
    LocalLyricB64Parser? parseContentLyricB64,
  }) =>
      RustCoreApi._(
        handle,
        readContentLyric: readContentLyric,
        parseContentLyricB64: parseContentLyricB64,
      );

  final bridge.CoreHandle _handle;
  final ContentLyricReader? _readContentLyric;
  final LocalLyricB64Parser? _parseContentLyricB64;
  final StreamController<LibraryUpdate> _libraryUpdates =
      StreamController<LibraryUpdate>.broadcast();
  final Completer<void> _libraryStreamDone = Completer<void>();
  late final StreamSubscription<bridge.LibraryUpdateDto> _librarySubscription;
  bool _disposed = false;

  /// 打开 Rust 核心并返回可用的 [CoreApi] 实例。
  static Future<RustCoreApi> open({
    required String dataDir,
    required String cacheBaseDir,
    bool watchLocalFolders = true,
    ContentLyricReader? readContentLyric,
    LocalLyricB64Parser? parseContentLyricB64,
  }) async {
    final handle = await _guard(() => bridge.openCore(
          dataDir: dataDir,
          cacheBaseDir: cacheBaseDir,
          watchLocalFolders: watchLocalFolders,
        ));
    return RustCoreApi._(
      handle,
      readContentLyric: readContentLyric,
      parseContentLyricB64: parseContentLyricB64,
    );
  }

  // ==================== 设置与播放会话 ====================

  @override
  Future<Settings> loadSettings() => _guard(() async {
        final dto = await _handle.getSettings();
        return _settingsFromDto(dto);
      });

  @override
  Future<void> saveSettings(Settings settings) => _guard(() async {
        await _handle.saveSettings(settings: _settingsToDto(settings));
      });

  @override
  Future<PlaybackSession> loadPlaybackSession() => _guard(() async {
        final dto = await _handle.getPlaybackSession();
        return _playbackSessionFromDto(dto);
      });

  @override
  Future<void> savePlaybackSession(PlaybackSession session) =>
      _guard(() async {
        await _handle.savePlaybackSession(
          session: _playbackSessionToDto(session),
        );
      });

  // ==================== 播放源 ====================

  @override
  Future<PlaySource?> loadPlaySource(int ncmId, {bool refresh = false}) =>
      _guard(() async {
        final dto = await _handle.songPlaySrc(ncmId: ncmId, refresh: refresh);
        return _playSourceFromDto(dto);
      });

  @override
  Future<bool> prefetchSongAudio(int ncmId) => _guard(() async {
        return _handle.prefetchSongAudio(ncmId: ncmId);
      });

  // ==================== 会话与账号 ====================

  @override
  Future<Profile?> loadProfile() => _guard(() async {
        final dto = await _handle.profile();
        if (dto == null) return null;
        return Profile(
          userId: dto.userId,
          nickname: dto.nickname,
          avatar: dto.avatar,
        );
      });

  @override
  Future<List<int>> loadLikedIds() => _guard(() async {
        final ids = await _handle.likedIds();
        return List<int>.unmodifiable(ids);
      });

  @override
  Future<void> likeTrack(int ncmId, {required bool liked}) => _guard(() async {
        await _handle.likeTrack(ncmId: ncmId, like: liked);
      });

  @override
  Future<void> logout() => _guard(() async {
        await _handle.logout();
      });

  // ==================== 歌词 ====================

  @override
  Future<LyricPayload> loadNeteaseLyric(int ncmId) => _guard(() async {
        final dto = await _handle.getLyric(ncmId: ncmId);
        return _lyricFromDto(dto);
      });

  @override
  Future<LyricPayload> loadLocalLyric(String path) => _guard(() async {
        if (path.startsWith('content://')) {
          return _loadContentLyric(
            path,
            readContentLyric: _readContentLyric,
            parseContentLyricB64: _parseContentLyricB64,
          );
        }
        final dto = await _handle.getLocalLyricFile(path: path);
        return _lyricFromDto(dto);
      });

  /// 仅用于纯 Dart 单测验证 `content://` 歌词读取与解析链路。
  @visibleForTesting
  static Future<LyricPayload> loadContentLyric(
    String uri, {
    ContentLyricReader? readContentLyric,
    LocalLyricB64Parser? parseContentLyricB64,
  }) =>
      _guard(
        () => _loadContentLyric(
          uri,
          readContentLyric: readContentLyric,
          parseContentLyricB64: parseContentLyricB64,
        ),
      );

  static Future<LyricPayload> _loadContentLyric(
    String uri, {
    ContentLyricReader? readContentLyric,
    LocalLyricB64Parser? parseContentLyricB64,
  }) async {
    if (readContentLyric == null) {
      throw const CoreException(
        'Android content:// 歌词路径需由宿主读取后解析，不能直接传给 Rust 核心',
      );
    }
    final bytes = await readContentLyric(uri);
    if (bytes == null || bytes.lrcB64.isEmpty) {
      return const LyricPayload(lines: [], raw: '');
    }
    final parser = parseContentLyricB64 ?? _parseLocalLyricB64;
    return parser(bytes.lrcB64, transB64: bytes.tlyricB64);
  }

  static Future<LyricPayload> _parseLocalLyricB64(
    String lrcB64, {
    String? transB64,
  }) async {
    final dto = await bridge.parseLocalLyricB64(
      lrcB64: lrcB64,
      transB64: transB64,
    );
    return _lyricFromDto(dto);
  }

  // ==================== 认证 ====================

  @override
  Future<QrKey> loginQrKey() => _guard(() async {
        final dto = await _handle.loginQrKey();
        return QrKey(key: dto.key, svg: dto.svg);
      });

  @override
  Future<int> loginQrCheck(String key) => _guard(() async {
        return _handle.loginQrCheck(key: key);
      });

  // ==================== 网易云内容 ====================

  @override
  Future<List<Track>> loadDailyRecommend() => _guard(() async {
        final dtos = await _handle.dailyRecommend();
        return List<Track>.unmodifiable(dtos.map(_trackFromDto));
      });

  @override
  Future<CacheHit<List<Playlist>>> loadMyPlaylists({
    bool refresh = false,
  }) =>
      _guard(() async {
        final dto = await _handle.myPlaylists(refresh: refresh);
        return CacheHit<List<Playlist>>(
          data: List<Playlist>.unmodifiable(dto.data.map(_playlistFromDto)),
          fromCache: dto.fromCache,
          ageSecs: _nonNegative(dto.ageSecs),
        );
      });

  @override
  Future<CacheHit<List<Track>>> loadPlaylistTracks(
    int id, {
    bool refresh = false,
    bool liked = false,
    int? uid,
  }) =>
      _guard(() async {
        final dto = await _handle.playlistTracks(
          id: id,
          refresh: refresh,
          liked: liked,
          uid: uid,
        );
        return CacheHit<List<Track>>(
          data: List<Track>.unmodifiable(dto.data.map(_trackFromDto)),
          fromCache: dto.fromCache,
          ageSecs: _nonNegative(dto.ageSecs),
        );
      });

  @override
  Future<List<Track>> searchNetease(String keywords, {int offset = 0}) =>
      _guard(() async {
        if (offset < 0 || offset > 0xFFFFFFFF) {
          throw CoreException('搜索 offset 超出 u32 范围: $offset');
        }
        final dtos = await _handle.search(keywords: keywords, offset: offset);
        return List<Track>.unmodifiable(dtos.map(_trackFromDto));
      });

  @override
  Future<int> createNeteasePlaylist(String name) => _guard(() async {
        return _handle.playlistCreate(name: name);
      });

  @override
  Future<void> deleteNeteasePlaylist(int id) => _guard(() async {
        await _handle.playlistDelete(id: id);
      });

  @override
  Future<void> setNeteasePlaylistSubscribed(
    int id, {
    required bool subscribed,
  }) =>
      _guard(() async {
        await _handle.playlistSubscribe(id: id, subscribe: subscribed);
      });

  // ==================== 本地曲库与本地歌单 ====================

  @override
  Future<List<LocalTrack>> loadLocalCached() => _guard(() async {
        final dtos = await _handle.localCached();
        return List<LocalTrack>.unmodifiable(dtos.map(_localTrackFromDto));
      });

  @override
  Future<List<LocalTrack>> scanLocal() => _guard(() async {
        final dtos = await _handle.scanLocal();
        return List<LocalTrack>.unmodifiable(dtos.map(_localTrackFromDto));
      });

  @override
  Future<List<LocalTrack>> enrichTracks(List<Track> tracks) => _guard(() async {
        final dtos = await bridge.localEnrich(
          tracks: tracks.map(_trackToDto).toList(growable: false),
        );
        return List<LocalTrack>.unmodifiable(dtos.map(_localTrackFromDto));
      });

  @override
  Future<List<LocalPlaylist>> loadLocalPlaylists() => _guard(() async {
        final dtos = await _handle.localPlaylistsList();
        return List<LocalPlaylist>.unmodifiable(
          dtos.map(_localPlaylistFromDto),
        );
      });

  @override
  Future<LocalPlaylist> createLocalPlaylist(String name) => _guard(() async {
        final dto = await _handle.localPlaylistCreate(name: name);
        return _localPlaylistFromDto(dto);
      });

  @override
  Future<LocalPlaylist> renameLocalPlaylist(String id, String name) =>
      _guard(() async {
        final dto = await _handle.localPlaylistRename(id: id, name: name);
        return _localPlaylistFromDto(dto);
      });

  @override
  Future<void> deleteLocalPlaylist(String id) => _guard(() async {
        await _handle.localPlaylistDelete(id: id);
      });

  @override
  Future<LocalPlaylist> addLocalPlaylistTrack(String id, Track track) =>
      _guard(() async {
        final dto = await _handle.localPlaylistAddTrack(
          id: id,
          track: _trackToDto(track),
        );
        return _localPlaylistFromDto(dto);
      });

  @override
  Future<LocalPlaylist> removeLocalPlaylistTrack(
    String id,
    String trackId, {
    int? index,
  }) =>
      _guard(() async {
        if (index != null && index < 0) {
          throw CoreException('移除本地歌单曲目的 index 不能为负数: $index');
        }
        final dto = await _handle.localPlaylistRemoveTrack(
          id: id,
          trackId: trackId,
          index: index,
        );
        return _localPlaylistFromDto(dto);
      });

  @override
  Future<LocalPlaylist> moveLocalPlaylistTrack(
    String id, {
    required int from,
    required int to,
  }) =>
      _guard(() async {
        if (from < 0 || to < 0) {
          throw CoreException('移动本地歌单曲目的位置不能为负数: from=$from, to=$to');
        }
        final dto = await _handle.localPlaylistMoveTrack(
          id: id,
          from: from,
          to: to,
        );
        return _localPlaylistFromDto(dto);
      });

  // ==================== 缓存与日志 ====================

  @override
  Future<CacheStats> loadCacheStats() => _guard(() async {
        final dto = await _handle.cacheStats();
        return _cacheStatsFromDto(dto);
      });

  @override
  Future<CacheStats> clearCache() => _guard(() async {
        final dto = await _handle.cacheClear();
        return _cacheStatsFromDto(dto);
      });

  @override
  Future<void> appendPlayLog(String text) => _guard(() async {
        await _handle.appendPlayLog(text: text);
      });

  @override
  Future<String> readPlayLog() => _guard(() async {
        return _handle.readPlayLog();
      });

  @override
  Future<void> clearPlayLog() => _guard(() async {
        await _handle.clearPlayLog();
      });

  // ==================== 曲库更新广播 ====================

  @override
  Stream<LibraryUpdate> get libraryUpdates => _libraryUpdates.stream;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    // 先释放核心句柄：Rust 侧 broadcast Sender 析构后监听任务收到 Closed 并关闭 StreamSink；
    // FRB 2.13.0 的 ReceivePort 流在 Rust 端尚未关闭时直接 cancel() 不会返回，因此先等待流结束再取消订阅。
    _handle.dispose();
    try {
      await _libraryStreamDone.future.timeout(const Duration(seconds: 2));
      await _librarySubscription.cancel();
    } catch (_) {
      // 底层流关闭异常或超时不应阻塞资源释放。
    }
    unawaited(_libraryUpdates.close());
  }

  // ==================== DTO <-> 领域模型映射 ====================

  static Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on CoreException {
      rethrow;
    } catch (error) {
      throw _normalizeError(error);
    }
  }

  static CoreException _normalizeError(Object error) {
    if (error is CoreException) return error;
    if (error is AnyhowException) return CoreException(error.message);
    return CoreException(error.toString());
  }

  static int _nonNegative(int value) => value < 0 ? 0 : value;

  static double _normalizeVolume(double value) {
    if (!value.isFinite) return 0.8;
    return value.clamp(0.0, 1.0).toDouble();
  }

  static int _normalizeCacheMaxMb(int value) {
    if (value <= 0) return 2048;
    if (value < 100) return 100;
    if (value > 51200) return 51200;
    return value;
  }

  static AudioQuality _qualityFromString(String value) => switch (value) {
        'standard' => AudioQuality.standard,
        'higher' => AudioQuality.higher,
        'exhigh' => AudioQuality.exhigh,
        'lossless' => AudioQuality.lossless,
        'hires' => AudioQuality.hires,
        _ => AudioQuality.exhigh,
      };

  static RepeatMode _repeatFromString(String value) => switch (value) {
        'all' => RepeatMode.all,
        'one' => RepeatMode.one,
        'off' => RepeatMode.off,
        _ => RepeatMode.off,
      };

  static AccentId _accentFromString(String value) => switch (value) {
        'terracotta' => AccentId.terracotta,
        'red' => AccentId.red,
        _ => AccentId.red,
      };

  static ThemeAppearance _themeFromString(String value) => switch (value) {
        'light' => ThemeAppearance.light,
        'dark' => ThemeAppearance.dark,
        'system' => ThemeAppearance.system,
        _ => ThemeAppearance.system,
      };

  static Settings _settingsFromDto(bridge.SettingsDto dto) {
    return Settings(
      quality: _qualityFromString(dto.quality),
      localFolders: List<String>.unmodifiable(dto.localFolders),
      volume: _normalizeVolume(dto.volume),
      shuffle: dto.shuffle,
      repeat: _repeatFromString(dto.repeat),
      cacheEnabled: dto.cacheEnabled,
      audioCacheMaxMb: _normalizeCacheMaxMb(dto.audioCacheMaxMb),
      accent: _accentFromString(dto.accent),
      themeAppearance: _themeFromString(dto.themeAppearance),
    );
  }

  static bridge.SettingsDto _settingsToDto(Settings settings) {
    if (!settings.volume.isFinite ||
        settings.volume < 0.0 ||
        settings.volume > 1.0) {
      throw CoreException('音量必须在 0.0 到 1.0 之间: ${settings.volume}');
    }
    if (settings.audioCacheMaxMb < 0) {
      throw CoreException(
        'audio_cache_max_mb 不能为负数: ${settings.audioCacheMaxMb}',
      );
    }
    return bridge.SettingsDto(
      quality: settings.quality.name,
      localFolders: List<String>.of(settings.localFolders),
      volume: settings.volume,
      shuffle: settings.shuffle,
      repeat: settings.repeat.name,
      cacheEnabled: settings.cacheEnabled,
      audioCacheMaxMb: settings.audioCacheMaxMb,
      accent: settings.accent.name,
      themeAppearance: settings.themeAppearance.name,
    );
  }

  static Track _trackFromDto(bridge.TrackDto dto) {
    final source = switch (dto.source) {
      'local' => TrackSource.local,
      'netease' => TrackSource.netease,
      _ => throw CoreException('未知曲目来源: ${dto.source}'),
    };
    if (dto.durationMs < 0) {
      throw CoreException('曲目 ${dto.id} 的 durationMs 不能为负数: ${dto.durationMs}');
    }
    if (dto.addedMs != null && dto.addedMs! < 0) {
      throw CoreException('曲目 ${dto.id} 的 addedMs 不能为负数: ${dto.addedMs}');
    }
    return Track(
      id: dto.id,
      source: source,
      title: dto.title,
      artists: List<String>.unmodifiable(dto.artists),
      album: dto.album,
      durationMs: dto.durationMs,
      cover: dto.cover,
      path: dto.path,
      ncmId: dto.ncmId,
      albumArtist: dto.albumArtist,
      trackNo: dto.trackNo,
      discNo: dto.discNo,
      year: dto.year,
      genre: dto.genre,
      addedMs: dto.addedMs,
    );
  }

  static bridge.TrackDto _trackToDto(Track track) {
    if (track.durationMs < 0) {
      throw CoreException(
        '曲目 ${track.id} 的 durationMs 不能为负数: ${track.durationMs}',
      );
    }
    if (track.addedMs != null && track.addedMs! < 0) {
      throw CoreException(
        '曲目 ${track.id} 的 addedMs 不能为负数: ${track.addedMs}',
      );
    }
    int? checkU32(int? value, String field) {
      if (value == null) return null;
      if (value < 0 || value > 0xFFFFFFFF) {
        throw CoreException('曲目 ${track.id} 的 $field 超出 u32 范围: $value');
      }
      return value;
    }

    return bridge.TrackDto(
      id: track.id,
      source: switch (track.source) {
        TrackSource.local => 'local',
        TrackSource.netease => 'netease',
      },
      title: track.title,
      artists: List<String>.of(track.artists),
      album: track.album,
      durationMs: track.durationMs,
      cover: track.cover,
      path: track.path,
      ncmId: track.ncmId,
      albumArtist: track.albumArtist,
      trackNo: checkU32(track.trackNo, 'trackNo'),
      discNo: checkU32(track.discNo, 'discNo'),
      year: checkU32(track.year, 'year'),
      genre: track.genre,
      addedMs: track.addedMs,
    );
  }

  static PlaybackSession _playbackSessionFromDto(
    bridge.PlaybackSessionDto dto,
  ) {
    return PlaybackSession(
      queue: List<Track>.unmodifiable(dto.queue.map(_trackFromDto)),
      order: List<int>.unmodifiable(dto.order),
      pos: dto.pos,
      currentTime: _secondsToDuration(dto.currentTime),
      wasPlaying: dto.wasPlaying,
    );
  }

  static bridge.PlaybackSessionDto _playbackSessionToDto(
    PlaybackSession session,
  ) {
    final micros = session.currentTime.inMicroseconds;
    final seconds = micros > 0 ? micros / Duration.microsecondsPerSecond : 0.0;
    return bridge.PlaybackSessionDto(
      queue: session.queue.map(_trackToDto).toList(growable: false),
      order: List<int>.of(session.order),
      pos: session.pos,
      currentTime: seconds,
      wasPlaying: session.wasPlaying,
    );
  }

  static Duration _secondsToDuration(double seconds) {
    if (!seconds.isFinite || seconds <= 0) return Duration.zero;
    const maxSeconds = 9.0e12; // 约 28 万年，远大于音频时长但避免 int64 溢出
    if (seconds >= maxSeconds) {
      return const Duration(microseconds: 0x7FFFFFFFFFFFFFFF);
    }
    return Duration(
      microseconds: (seconds * Duration.microsecondsPerSecond).round(),
    );
  }

  static PlaySource? _playSourceFromDto(bridge.PlaySourceDto? dto) {
    if (dto == null) return null;
    return switch (dto.kind) {
      'file' => FilePlaySource(dto.value, fromCache: dto.fromCache),
      'url' => UrlPlaySource(dto.value, fromCache: dto.fromCache),
      _ => throw CoreException('未知播放源类型: ${dto.kind}'),
    };
  }

  static Playlist _playlistFromDto(bridge.PlaylistDto dto) {
    return Playlist(
      id: dto.id,
      name: dto.name,
      cover: dto.cover,
      trackCount: _nonNegative(dto.trackCount),
      isLiked: dto.isLiked,
      owned: dto.owned,
      subscribed: dto.subscribed,
      creatorId: dto.creatorId,
    );
  }

  static LocalTrack _localTrackFromDto(bridge.LocalTrackDto dto) {
    return LocalTrack.fromTrack(
      _trackFromDto(dto.track),
      searchKey: dto.searchKey,
      sortKey: dto.sortKey,
      artistKeys: List<String>.unmodifiable(dto.artistKeys),
    );
  }

  static LocalPlaylist _localPlaylistFromDto(bridge.LocalPlaylistDto dto) {
    return LocalPlaylist(
      id: dto.id,
      name: dto.name,
      tracks: List<Track>.unmodifiable(dto.tracks.map(_trackFromDto)),
      updatedAt: _nonNegative(dto.updatedAt),
    );
  }

  static CacheStats _cacheStatsFromDto(bridge.CacheStatsDto dto) {
    return CacheStats(
      totalBytes: _nonNegative(dto.totalBytes),
      metaBytes: _nonNegative(dto.metaBytes),
      audioBytes: _nonNegative(dto.audioBytes),
      audioFiles: _nonNegative(dto.audioFiles),
    );
  }

  static LyricPayload _lyricFromDto(bridge.LyricPayloadDto dto) {
    const maxLyricTimeMs = 9000000000000;
    return LyricPayload(
      lines: List<LyricLine>.unmodifiable(
        dto.lines.map((line) {
          final rawMs = line.timeMs;
          final ms = rawMs < 0
              ? 0
              : (rawMs > maxLyricTimeMs ? maxLyricTimeMs : rawMs);
          return LyricLine(
            time: Duration(milliseconds: ms),
            text: line.text,
            translation: line.translation,
          );
        }),
      ),
      raw: dto.raw,
      translated: dto.translated,
    );
  }
}
