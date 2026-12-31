import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/models.dart';
import '../platform/android_bridge.dart';
import 'android_audio_filter.dart';
import 'library_query.dart';

/// Android MediaStore 曲目与其分组元信息。
@immutable
class AndroidLocalTrack {
  const AndroidLocalTrack({
    required this.track,
    required this.folder,
    required this.albumId,
  });

  final Track track;
  final String folder;
  final int albumId;
}

/// 一次 Android 本地曲库查询结果。
@immutable
class AndroidLocalQuery {
  const AndroidLocalQuery({required this.items, required this.needsPermission});

  final List<AndroidLocalTrack> items;
  final bool needsPermission;
}

/// Android 本地曲库源抽象。
abstract interface class AndroidLocalSource {
  Stream<void> get changes;
  Future<AndroidLocalQuery> query({required bool requestPermission});
  Future<Map<int, String>> loadAlbumCovers();
}

/// 基于 [AndroidBridge] 的 Android 本地曲库源实现。
final class AndroidLocalLibrarySource implements AndroidLocalSource {
  AndroidLocalLibrarySource(this._bridge);

  final AndroidBridge _bridge;

  @override
  Stream<void> get changes => _bridge.libraryChanges;

  @override
  Future<AndroidLocalQuery> query({required bool requestPermission}) async {
    final hasPermission = await _bridge.hasAudioPermission();
    if (!hasPermission) {
      if (!requestPermission) {
        return const AndroidLocalQuery(
          items: <AndroidLocalTrack>[],
          needsPermission: true,
        );
      }
      final granted = await _bridge.requestAudioPermission();
      if (!granted) {
        return const AndroidLocalQuery(
          items: <AndroidLocalTrack>[],
          needsPermission: true,
        );
      }
    }
    final List<AndroidAudioTrack> raw;
    try {
      raw = await _bridge.queryAudio();
    } on PlatformException catch (error) {
      if (error.code == 'PERMISSION_DENIED') {
        return const AndroidLocalQuery(
          items: <AndroidLocalTrack>[],
          needsPermission: true,
        );
      }
      rethrow;
    }
    final items = <AndroidLocalTrack>[
      for (final item in raw)
        if (shouldIncludeAndroidAudio(
          displayName: _fileNameOf(item.path),
          path: item.path,
          folder: item.folder,
          durationMs: item.durationMs,
        ))
          _mapTrack(item),
    ];
    return AndroidLocalQuery(
      items: List<AndroidLocalTrack>.unmodifiable(items),
      needsPermission: false,
    );
  }

  @override
  Future<Map<int, String>> loadAlbumCovers() async {
    try {
      return await _bridge.loadAlbumCovers();
    } catch (_) {
      return const <int, String>{};
    }
  }

  String _fileNameOf(String path) {
    final unified = path.replaceAll('\\', '/');
    final slash = unified.lastIndexOf('/');
    return slash < 0 ? unified : unified.substring(slash + 1);
  }

  AndroidLocalTrack _mapTrack(AndroidAudioTrack item) {
    final artist = item.artist.trim();
    final cover = item.cover.trim();
    final albumArt = item.albumArt.trim();
    final trackNo = item.track % 1000;
    final discNo = item.track ~/ 1000;
    final folder = item.folder.trim().isNotEmpty
        ? item.folder.trim()
        : localDirOf(item.path.isNotEmpty ? item.path : item.uri);
    final track = Track(
      id: 'local:${item.uri}',
      source: TrackSource.local,
      title: item.title,
      artists: artist.isEmpty ? const <String>[] : <String>[artist],
      album: item.album,
      durationMs: item.durationMs < 0 ? 0 : item.durationMs,
      cover: cover.isNotEmpty
          ? cover
          : albumArt.isNotEmpty
          ? albumArt
          : null,
      path: item.uri,
      ncmId: null,
      trackNo: trackNo > 0 ? trackNo : null,
      discNo: discNo > 0 ? discNo : null,
      year: item.year > 0 ? item.year : null,
      addedMs: item.addedMs > 0 ? item.addedMs : null,
    );
    return AndroidLocalTrack(
      track: track,
      folder: folder,
      albumId: item.albumId,
    );
  }
}
