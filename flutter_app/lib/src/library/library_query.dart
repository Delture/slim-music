import 'package:flutter/foundation.dart';

import '../domain/models.dart';

/// 本地曲库分组维度。
enum LocalGrouping { album, artist, folder }

/// 本地曲库排序方式。
enum LocalSort { smart, title, artist, album, duration, added }

/// 本地曲库分组结果（不可变）。
@immutable
class LocalGroup {
  LocalGroup({
    required this.key,
    required this.name,
    required this.sub,
    this.cover,
    required List<LocalTrack> tracks,
  }) : tracks = List<LocalTrack>.unmodifiable(tracks);

  final String key;
  final String name;
  final String sub;
  final String? cover;
  final List<LocalTrack> tracks;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LocalGroup &&
        other.key == key &&
        other.name == name &&
        other.sub == sub &&
        other.cover == cover &&
        listEquals(other.tracks, tracks);
  }

  @override
  int get hashCode =>
      Object.hash(key, name, sub, cover, Object.hashAll(tracks));

  @override
  String toString() =>
      'LocalGroup(key: $key, name: $name, sub: $sub, tracks: ${tracks.length})';
}

/// 小写 + 全角转半角 + 首尾修剪，保留词间空白供后续拆分。
String normalizeSearch(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (rune >= 0xFF01 && rune <= 0xFF5E) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else if (rune == 0x3000) {
      buffer.writeCharCode(0x20);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString().toLowerCase().trim();
}

const String _contentScheme = 'content://';

bool _isSeparator(int codeUnit) => codeUnit == 0x2F || codeUnit == 0x5C;

bool _isDriveLetter(int codeUnit) {
  return (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A);
}

int _lastSeparator(String path) {
  final slash = path.lastIndexOf('/');
  final backslash = path.lastIndexOf('\\');
  return slash > backslash ? slash : backslash;
}

/// 去掉末尾分隔符；保留 `content://` 协议头与 Windows 盘符根。
String _trimTrailingSeparators(String path) {
  if (path.isEmpty) return path;
  final minLength = path.startsWith(_contentScheme) ? _contentScheme.length : 0;
  final end = path.length;
  var trimmed = end;
  while (trimmed > minLength && _isSeparator(path.codeUnitAt(trimmed - 1))) {
    trimmed--;
  }
  if (trimmed == 2 &&
      trimmed < path.length &&
      _isDriveLetter(path.codeUnitAt(0)) &&
      path.codeUnitAt(1) == 0x3A &&
      _isSeparator(path.codeUnitAt(2))) {
    return path.substring(0, 3);
  }
  return path.substring(0, trimmed);
}

/// 文件所在目录，兼容 `/` 与 `\`，去掉末尾斜杠；`content://` 保持协议头完整。
String localDirOf(String path) {
  final p = _trimTrailingSeparators(path);
  if (p.isEmpty) return '';
  final index = _lastSeparator(p);
  if (index < 0) return '';
  if (p == _contentScheme) return _contentScheme;
  if (p.startsWith(_contentScheme) && index < _contentScheme.length) {
    return _contentScheme;
  }
  if (index == 0) return p.substring(0, 1);
  if (index == 2 &&
      _isDriveLetter(p.codeUnitAt(0)) &&
      p.codeUnitAt(1) == 0x3A &&
      _isSeparator(p.codeUnitAt(2))) {
    return p.substring(0, 3);
  }
  return p.substring(0, index);
}

/// 路径最后一段，兼容 `/` 与 `\`，会忽略末尾斜杠；`content://` 安全返回。
String localBaseName(String path) {
  final p = _trimTrailingSeparators(path);
  if (p.isEmpty) return '';
  final index = _lastSeparator(p);
  if (index < 0) return p;
  return p.substring(index + 1);
}

/// 多关键词 AND 筛选（空白拆分，大小写与全半角不敏感）。
List<T> filterByQuery<T>(
  Iterable<T> items,
  String query,
  String Function(T) haystackOf,
) {
  final terms = normalizeSearch(query)
      .split(RegExp(r'\s+'))
      .where((term) => term.isNotEmpty)
      .toList(growable: false);
  if (terms.isEmpty) return items.toList();
  final result = <T>[];
  for (final item in items) {
    final haystack = normalizeSearch(haystackOf(item));
    var matched = true;
    for (final term in terms) {
      if (!haystack.contains(term)) {
        matched = false;
        break;
      }
    }
    if (matched) result.add(item);
  }
  return result;
}

String _trackHaystack(Track track) =>
    normalizeSearch([track.title, ...track.artists, track.album].join(' '));

/// 曲目筛选：按归一化后的「标题 + 艺人 + 专辑」匹配。
List<Track> filterTracks(Iterable<Track> tracks, String query) {
  return filterByQuery(tracks, query, _trackHaystack);
}

/// 本地曲目筛选：优先使用预计算 [LocalTrack.searchKey]，为空时回退标题/艺人/专辑。
List<LocalTrack> filterLocalTracks(Iterable<LocalTrack> tracks, String query) {
  return filterByQuery(tracks, query, (local) {
    if (local.searchKey.trim().isNotEmpty) return local.searchKey;
    return _trackHaystack(local.track);
  });
}

class _MutableGroup {
  _MutableGroup(this.key, this.name, this.sub);

  final String key;
  final String name;
  final String sub;
  String? cover;
  final List<LocalTrack> tracks = [];
}

/// 本地曲库分组：专辑 / 艺人（按 artistKeys 合并繁简别名）/ 文件夹。
List<LocalGroup> groupLocalTracks(
  Iterable<LocalTrack> tracks,
  LocalGrouping grouping, {
  String Function(LocalTrack)? folderOf,
}) {
  final groups = <String, _MutableGroup>{};
  void add(String key, String name, String sub, LocalTrack local) {
    final group = groups.putIfAbsent(
      key,
      () => _MutableGroup(key, name, sub),
    );
    final cover = local.track.cover;
    if (group.cover == null && cover != null && cover.isNotEmpty) {
      group.cover = cover;
    }
    group.tracks.add(local);
  }

  for (final local in tracks) {
    final track = local.track;
    switch (grouping) {
      case LocalGrouping.album:
        final who = track.albumArtist ??
            (track.artists.isNotEmpty ? track.artists.first : '');
        final primaryKey =
            local.artistKeys.isNotEmpty ? local.artistKeys.first : who;
        final key =
            '${primaryKey.toLowerCase()}\u0001${track.album.toLowerCase()}';
        add(
          key,
          track.album.isNotEmpty ? track.album : '未知专辑',
          who.isNotEmpty ? who : '未知歌手',
          local,
        );
        break;
      case LocalGrouping.artist:
        if (track.artists.isEmpty) {
          add('', '未知歌手', '', local);
        } else {
          for (var i = 0; i < track.artists.length; i++) {
            final artist = track.artists[i];
            final key = i < local.artistKeys.length
                ? local.artistKeys[i]
                : artist;
            add(key, artist, '', local);
          }
        }
        break;
      case LocalGrouping.folder:
        final dir = folderOf?.call(local) ??
            localDirOf(track.path ?? '');
        final base = localBaseName(dir);
        add(dir, base.isNotEmpty ? base : dir, dir, local);
        break;
    }
  }

  final result = groups.values.map((group) {
    return LocalGroup(
      key: group.key,
      name: group.name,
      sub: group.sub,
      cover: group.cover,
      tracks: group.tracks,
    );
  }).toList();
  result.sort((a, b) {
    final byName = normalizeSearch(a.name).compareTo(normalizeSearch(b.name));
    if (byName != 0) return byName;
    return a.key.compareTo(b.key);
  });
  return List<LocalGroup>.unmodifiable(result);
}

/// 本地曲库排序；返回新列表，不修改输入。
List<LocalTrack> sortLocalTracks(
  Iterable<LocalTrack> tracks,
  LocalSort sort, {
  bool inAlbumDetail = false,
}) {
  final list = tracks.toList();
  int byTitle(LocalTrack a, LocalTrack b) => a.sortKey.compareTo(b.sortKey);
  int byAlbumOrder(LocalTrack a, LocalTrack b) {
    final disc = (a.track.discNo ?? 0).compareTo(b.track.discNo ?? 0);
    if (disc != 0) return disc;
    return (a.track.trackNo ?? 0).compareTo(b.track.trackNo ?? 0);
  }

  String artistKey(LocalTrack local) {
    if (local.artistKeys.isNotEmpty) return local.artistKeys.first;
    final first = local.track.artists.isNotEmpty
        ? local.track.artists.first
        : '';
    return normalizeSearch(first);
  }

  late final int Function(LocalTrack, LocalTrack) compare;
  switch (sort) {
    case LocalSort.smart:
      if (inAlbumDetail) {
        compare = (a, b) {
          final order = byAlbumOrder(a, b);
          return order != 0 ? order : byTitle(a, b);
        };
      } else {
        compare = byTitle;
      }
      break;
    case LocalSort.title:
      compare = (a, b) {
        final title = byTitle(a, b);
        return title != 0 ? title : a.track.title.compareTo(b.track.title);
      };
      break;
    case LocalSort.artist:
      compare = (a, b) {
        final artist = artistKey(a).compareTo(artistKey(b));
        return artist != 0 ? artist : byTitle(a, b);
      };
      break;
    case LocalSort.album:
      compare = (a, b) {
        final album = normalizeSearch(a.track.album)
            .compareTo(normalizeSearch(b.track.album));
        if (album != 0) return album;
        final order = byAlbumOrder(a, b);
        return order != 0 ? order : byTitle(a, b);
      };
      break;
    case LocalSort.duration:
      compare = (a, b) =>
          a.track.durationMs.compareTo(b.track.durationMs);
      break;
    case LocalSort.added:
      compare = (a, b) =>
          (b.track.addedMs ?? 0).compareTo(a.track.addedMs ?? 0);
      break;
  }

  final indexed = <(int, LocalTrack)>[
    for (var i = 0; i < list.length; i++) (i, list[i]),
  ];
  indexed.sort((a, b) {
    final result = compare(a.$2, b.$2);
    return result != 0 ? result : a.$1.compareTo(b.$1);
  });
  return [for (final entry in indexed) entry.$2];
}
