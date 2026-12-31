import 'package:flutter/foundation.dart';

/// 曲目来源：本地或网易云。
enum TrackSource { local, netease }

/// 循环模式：关闭 / 列表循环 / 单曲循环。
enum RepeatMode { off, all, one }

/// 网易云音质档位（与 slim-core QUALITY_LEVELS 对齐）。
enum AudioQuality { standard, higher, exhigh, lossless, hires }

/// 强调色选项（与 settings.json 存量字段对齐）。
enum AccentId { red, terracotta }

/// 主题外观选项（与 settings.json 存量字段对齐）。
enum ThemeAppearance { system, light, dark }

/// 统一曲目模型：完整保留本地扩展标签字段，避免往返 playback.json 丢失数据。
@immutable
class Track {
  const Track({
    required this.id,
    required this.source,
    required this.title,
    required this.artists,
    required this.album,
    required this.durationMs,
    this.cover,
    this.path,
    this.ncmId,
    this.albumArtist,
    this.trackNo,
    this.discNo,
    this.year,
    this.genre,
    this.addedMs,
  });

  /// 全局唯一 id："ncm:<歌曲id>" 或 "local:<文件路径>"
  final String id;
  final TrackSource source;
  final String title;
  final List<String> artists;
  final String album;
  final int durationMs;

  /// 封面：网易云为 URL；本地为封面缓存路径或 Android content:// URI
  final String? cover;

  /// 本地文件绝对路径或 Android content:// URI
  final String? path;

  /// 网易云歌曲 id
  final int? ncmId;

  /// 本地标签扩展字段
  final String? albumArtist;
  final int? trackNo;
  final int? discNo;
  final int? year;
  final String? genre;
  final int? addedMs;

  Track copyWith({
    String? id,
    TrackSource? source,
    String? title,
    List<String>? artists,
    String? album,
    int? durationMs,
    Object? cover = _unset,
    Object? path = _unset,
    Object? ncmId = _unset,
    Object? albumArtist = _unset,
    Object? trackNo = _unset,
    Object? discNo = _unset,
    Object? year = _unset,
    Object? genre = _unset,
    Object? addedMs = _unset,
  }) {
    return Track(
      id: id ?? this.id,
      source: source ?? this.source,
      title: title ?? this.title,
      artists: artists ?? this.artists,
      album: album ?? this.album,
      durationMs: durationMs ?? this.durationMs,
      cover: identical(cover, _unset) ? this.cover : cover as String?,
      path: identical(path, _unset) ? this.path : path as String?,
      ncmId: identical(ncmId, _unset) ? this.ncmId : ncmId as int?,
      albumArtist: identical(albumArtist, _unset)
          ? this.albumArtist
          : albumArtist as String?,
      trackNo: identical(trackNo, _unset) ? this.trackNo : trackNo as int?,
      discNo: identical(discNo, _unset) ? this.discNo : discNo as int?,
      year: identical(year, _unset) ? this.year : year as int?,
      genre: identical(genre, _unset) ? this.genre : genre as String?,
      addedMs: identical(addedMs, _unset) ? this.addedMs : addedMs as int?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Track &&
        other.id == id &&
        other.source == source &&
        other.title == title &&
        listEquals(other.artists, artists) &&
        other.album == album &&
        other.durationMs == durationMs &&
        other.cover == cover &&
        other.path == path &&
        other.ncmId == ncmId &&
        other.albumArtist == albumArtist &&
        other.trackNo == trackNo &&
        other.discNo == discNo &&
        other.year == year &&
        other.genre == genre &&
        other.addedMs == addedMs;
  }

  @override
  int get hashCode => Object.hash(
        id,
        source,
        title,
        Object.hashAll(artists),
        album,
        durationMs,
        cover,
        path,
        ncmId,
        albumArtist,
        trackNo,
        discNo,
        year,
        genre,
        addedMs,
      );

  @override
  String toString() => 'Track(id: $id, source: $source, title: $title)';
}

/// 应用设置（与 settings.json 字段对齐）。
@immutable
class Settings {
  const Settings({
    this.quality = AudioQuality.exhigh,
    this.localFolders = const [],
    this.volume = 0.8,
    this.shuffle = false,
    this.repeat = RepeatMode.off,
    this.cacheEnabled = true,
    this.audioCacheMaxMb = 2048,
    this.accent = AccentId.red,
    this.themeAppearance = ThemeAppearance.system,
  });

  final AudioQuality quality;
  final List<String> localFolders;
  final double volume;
  final bool shuffle;
  final RepeatMode repeat;
  final bool cacheEnabled;
  final int audioCacheMaxMb;
  final AccentId accent;
  final ThemeAppearance themeAppearance;

  Settings copyWith({
    AudioQuality? quality,
    List<String>? localFolders,
    double? volume,
    bool? shuffle,
    RepeatMode? repeat,
    bool? cacheEnabled,
    int? audioCacheMaxMb,
    AccentId? accent,
    ThemeAppearance? themeAppearance,
  }) {
    return Settings(
      quality: quality ?? this.quality,
      localFolders: localFolders ?? this.localFolders,
      volume: volume ?? this.volume,
      shuffle: shuffle ?? this.shuffle,
      repeat: repeat ?? this.repeat,
      cacheEnabled: cacheEnabled ?? this.cacheEnabled,
      audioCacheMaxMb: audioCacheMaxMb ?? this.audioCacheMaxMb,
      accent: accent ?? this.accent,
      themeAppearance: themeAppearance ?? this.themeAppearance,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Settings &&
        other.quality == quality &&
        listEquals(other.localFolders, localFolders) &&
        other.volume == volume &&
        other.shuffle == shuffle &&
        other.repeat == repeat &&
        other.cacheEnabled == cacheEnabled &&
        other.audioCacheMaxMb == audioCacheMaxMb &&
        other.accent == accent &&
        other.themeAppearance == themeAppearance;
  }

  @override
  int get hashCode => Object.hash(
        quality,
        Object.hashAll(localFolders),
        volume,
        shuffle,
        repeat,
        cacheEnabled,
        audioCacheMaxMb,
        accent,
        themeAppearance,
      );
}

/// 持久化播放会话快照（对应 playback.json）。
@immutable
class PlaybackSession {
  const PlaybackSession({
    required this.queue,
    required this.order,
    required this.pos,
    required this.currentTime,
    required this.wasPlaying,
  });

  final List<Track> queue;
  final List<int> order;
  final int pos;
  final Duration currentTime;
  final bool wasPlaying;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaybackSession &&
        listEquals(other.queue, queue) &&
        listEquals(other.order, order) &&
        other.pos == pos &&
        other.currentTime == currentTime &&
        other.wasPlaying == wasPlaying;
  }

  @override
  int get hashCode => Object.hash(
        Object.hashAll(queue),
        Object.hashAll(order),
        pos,
        currentTime,
        wasPlaying,
      );
}

/// 网易云用户资料。
@immutable
class Profile {
  const Profile({
    required this.userId,
    required this.nickname,
    this.avatar,
  });

  final int userId;
  final String nickname;
  final String? avatar;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Profile &&
        other.userId == userId &&
        other.nickname == nickname &&
        other.avatar == avatar;
  }

  @override
  int get hashCode => Object.hash(userId, nickname, avatar);
}

/// 单行歌词（含可选译文）。
@immutable
class LyricLine {
  const LyricLine({
    required this.time,
    required this.text,
    this.translation,
  });

  final Duration time;
  final String text;
  final String? translation;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricLine &&
        other.time == time &&
        other.text == text &&
        other.translation == translation;
  }

  @override
  int get hashCode => Object.hash(time, text, translation);
}

/// 歌词载荷。
@immutable
class LyricPayload {
  const LyricPayload({
    required this.lines,
    required this.raw,
    this.translated,
  });

  final List<LyricLine> lines;
  final String raw;
  final String? translated;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LyricPayload &&
        listEquals(other.lines, lines) &&
        other.raw == raw &&
        other.translated == translated;
  }

  @override
  int get hashCode => Object.hash(Object.hashAll(lines), raw, translated);
}

/// 本地曲库增量更新事件（桌面监听广播）。
@immutable
class LibraryUpdate {
  const LibraryUpdate({
    required this.libraryChanged,
    required this.lyricsChanged,
  });

  final bool libraryChanged;
  final List<String> lyricsChanged;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LibraryUpdate &&
        other.libraryChanged == libraryChanged &&
        listEquals(other.lyricsChanged, lyricsChanged);
  }

  @override
  int get hashCode => Object.hash(libraryChanged, Object.hashAll(lyricsChanged));
}

/// 网易云登录二维码（key 用于轮询，svg 用于渲染）。
@immutable
class QrKey {
  const QrKey({required this.key, required this.svg});

  final String key;
  final String svg;

  String get loginUrl => 'https://music.163.com/login?codekey=$key';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is QrKey && other.key == key && other.svg == svg;
  }

  @override
  int get hashCode => Object.hash(key, svg);

  @override
  String toString() => 'QrKey(key: $key)';
}

/// 网易云歌单摘要。
@immutable
class Playlist {
  const Playlist({
    required this.id,
    required this.name,
    this.cover,
    required this.trackCount,
    required this.isLiked,
    required this.owned,
    required this.subscribed,
    required this.creatorId,
  });

  final int id;
  final String name;
  final String? cover;
  final int trackCount;
  final bool isLiked;
  final bool owned;
  final bool subscribed;
  final int creatorId;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Playlist &&
        other.id == id &&
        other.name == name &&
        other.cover == cover &&
        other.trackCount == trackCount &&
        other.isLiked == isLiked &&
        other.owned == owned &&
        other.subscribed == subscribed &&
        other.creatorId == creatorId;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        cover,
        trackCount,
        isLiked,
        owned,
        subscribed,
        creatorId,
      );

  @override
  String toString() => 'Playlist(id: $id, name: $name)';
}

/// 本地曲目：组合 [Track] 并附带后端预计算的搜索 / 排序 / 艺人分组键。
@immutable
class LocalTrack {
  LocalTrack({
    required this.track,
    required this.searchKey,
    required this.sortKey,
    required List<String> artistKeys,
  }) : artistKeys = List<String>.unmodifiable(artistKeys);

  factory LocalTrack.fromTrack(
    Track track, {
    required String searchKey,
    required String sortKey,
    required List<String> artistKeys,
  }) {
    return LocalTrack(
      track: track,
      searchKey: searchKey,
      sortKey: sortKey,
      artistKeys: artistKeys,
    );
  }

  final Track track;
  final String searchKey;
  final String sortKey;
  final List<String> artistKeys;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LocalTrack &&
        other.track == track &&
        other.searchKey == searchKey &&
        other.sortKey == sortKey &&
        listEquals(other.artistKeys, artistKeys);
  }

  @override
  int get hashCode => Object.hash(
        track,
        searchKey,
        sortKey,
        Object.hashAll(artistKeys),
      );

  @override
  String toString() =>
      'LocalTrack(track: $track, searchKey: $searchKey, sortKey: $sortKey)';
}

/// 本地歌单（对应 local_playlists.json）。
@immutable
class LocalPlaylist {
  LocalPlaylist({
    required this.id,
    required this.name,
    required List<Track> tracks,
    required this.updatedAt,
  }) : tracks = List<Track>.unmodifiable(tracks);

  final String id;
  final String name;
  final List<Track> tracks;
  final int updatedAt;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LocalPlaylist &&
        other.id == id &&
        other.name == name &&
        listEquals(other.tracks, tracks) &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        Object.hashAll(tracks),
        updatedAt,
      );

  @override
  String toString() =>
      'LocalPlaylist(id: $id, name: $name, tracks: ${tracks.length})';
}

/// 带缓存元信息的返回结果；[data] 为列表时按元素结构比较相等。
@immutable
class CacheHit<T> {
  const CacheHit({
    required this.data,
    required this.fromCache,
    required this.ageSecs,
  });

  final T data;
  final bool fromCache;
  final int ageSecs;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CacheHit<T> &&
        _structuralEquals(other.data, data) &&
        other.fromCache == fromCache &&
        other.ageSecs == ageSecs;
  }

  @override
  int get hashCode =>
      Object.hash(_structuralHash(data), fromCache, ageSecs);

  @override
  String toString() =>
      'CacheHit(fromCache: $fromCache, ageSecs: $ageSecs, data: $data)';
}

/// 缓存占用统计。
@immutable
class CacheStats {
  const CacheStats({
    required this.totalBytes,
    required this.metaBytes,
    required this.audioBytes,
    required this.audioFiles,
  });

  final int totalBytes;
  final int metaBytes;
  final int audioBytes;
  final int audioFiles;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is CacheStats &&
        other.totalBytes == totalBytes &&
        other.metaBytes == metaBytes &&
        other.audioBytes == audioBytes &&
        other.audioFiles == audioFiles;
  }

  @override
  int get hashCode =>
      Object.hash(totalBytes, metaBytes, audioBytes, audioFiles);

  @override
  String toString() =>
      'CacheStats(totalBytes: $totalBytes, metaBytes: $metaBytes, '
      'audioBytes: $audioBytes, audioFiles: $audioFiles)';
}

bool _structuralEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_structuralEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

int _structuralHash(Object? value) {
  if (value is List) {
    return Object.hashAll(value.map(_structuralHash));
  }
  return value?.hashCode ?? 0;
}

const Object _unset = Object();
