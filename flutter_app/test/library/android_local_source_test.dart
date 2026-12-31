import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/library/android_local_source.dart';
import 'package:slim_music/src/platform/android_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';

class _FakeAndroidBridge implements AndroidBridge {
  final StreamController<SystemMediaEvent> mediaController =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<void> libraryController =
      StreamController<void>.broadcast();
  final StreamController<String> installController =
      StreamController<String>.broadcast();

  bool hasPermission = true;
  bool grantPermission = true;
  List<AndroidAudioTrack> tracks = <AndroidAudioTrack>[];
  Map<int, String> covers = <int, String>{};
  Object? queryError;
  Object? coversError;
  int hasAudioPermissionCalls = 0;
  int requestAudioPermissionCalls = 0;
  int queryAudioCalls = 0;
  int loadAlbumCoversCalls = 0;

  @override
  Future<void> connect() async {}

  @override
  Stream<SystemMediaEvent> get mediaEvents => mediaController.stream;

  @override
  Stream<void> get libraryChanges => libraryController.stream;

  @override
  Stream<String> get apkInstallEvents => installController.stream;

  @override
  Future<bool> hasAudioPermission() async {
    hasAudioPermissionCalls++;
    return hasPermission;
  }

  @override
  Future<bool> requestAudioPermission() async {
    requestAudioPermissionCalls++;
    hasPermission = grantPermission;
    return grantPermission;
  }

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<List<AndroidAudioTrack>> queryAudio() async {
    queryAudioCalls++;
    final error = queryError;
    if (error != null) throw error;
    return List<AndroidAudioTrack>.of(tracks);
  }

  @override
  Future<Map<int, String>> loadAlbumCovers() async {
    loadAlbumCoversCalls++;
    final error = coversError;
    if (error != null) throw error;
    return Map<int, String>.of(covers);
  }

  @override
  Future<AndroidLrcBytes> readLrc(String uri) async => const AndroidLrcBytes();

  @override
  Future<void> setSystemBarTheme({
    required String background,
    required bool light,
  }) async {}

  @override
  Future<void> moveToBack() async {}

  @override
  Future<String> getAppVersion() async => '2.0.0';

  @override
  Future<bool> openUrl(String url) async => true;

  @override
  Future<AndroidDownloadStatus> downloadApk(String url) async =>
      const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);

  @override
  Future<AndroidDownloadStatus> downloadStatus() async =>
      const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);

  @override
  Future<AndroidInstallResult> installApk() async =>
      const AndroidInstallResult(state: AndroidInstallState.started);

  @override
  Future<bool> mediaStart(SystemMediaSnapshot snapshot) async => true;

  @override
  Future<bool> mediaUpdate(SystemMediaSnapshot snapshot) async => true;

  @override
  Future<void> mediaStop() async {}

  @override
  Future<void> close() async {
    await mediaController.close();
    await libraryController.close();
    await installController.close();
  }
}

void main() {
  group('AndroidLocalLibrarySource', () {
    test('未授权且不请求权限时直接返回 needsPermission，不调 queryAudio', () async {
      final bridge = _FakeAndroidBridge()..hasPermission = false;
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      final result = await source.query(requestPermission: false);

      expect(result.needsPermission, isTrue);
      expect(result.items, isEmpty);
      expect(bridge.requestAudioPermissionCalls, 0);
      expect(bridge.queryAudioCalls, 0);
    });

    test('未授权且请求被拒时返回 needsPermission，不调 queryAudio', () async {
      final bridge = _FakeAndroidBridge()
        ..hasPermission = false
        ..grantPermission = false;
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      final result = await source.query(requestPermission: true);

      expect(result.needsPermission, isTrue);
      expect(result.items, isEmpty);
      expect(bridge.requestAudioPermissionCalls, 1);
      expect(bridge.queryAudioCalls, 0);
    });

    test('请求授权通过后查询并按冻结规则映射曲目', () async {
      final bridge = _FakeAndroidBridge()
        ..hasPermission = false
        ..grantPermission = true
        ..tracks = <AndroidAudioTrack>[
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/1',
            title: '晴天',
            artist: '  周杰伦  ',
            album: '叶惠美',
            folder: '  Music/周杰伦  ',
            path: '/storage/emulated/0/Music/周杰伦/晴天.mp3',
            albumId: 11,
            durationMs: 269000,
            albumArt: ' content://media/external/audio/albumart/11 ',
            cover: '  /cache/covers/a11.jpg  ',
            track: 2003,
            year: 2003,
            addedMs: 1700000000000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/2',
            title: '七里香',
            artist: '   ',
            album: '七里香',
            folder: '   ',
            path: '/storage/emulated/0/Music/七里香/七里香.mp3',
            albumId: 12,
            durationMs: -1,
            albumArt: ' content://media/external/audio/albumart/12 ',
            cover: '   ',
            track: 7,
            year: 0,
            addedMs: 0,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/3',
            title: '无封面',
            artist: '',
            album: '',
            folder: '',
            path: '/storage/emulated/0/Music/无封面/无封面.flac',
            albumId: 13,
            durationMs: 180000,
            albumArt: '  ',
            cover: '',
            track: 0,
            year: -1,
            addedMs: -5,
          ),
        ];
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      final result = await source.query(requestPermission: true);

      expect(result.needsPermission, isFalse);
      expect(bridge.requestAudioPermissionCalls, 1);
      expect(bridge.queryAudioCalls, 1);
      expect(result.items.length, 3);

      final first = result.items[0];
      expect(first.track.id, 'local:content://media/external/audio/media/1');
      expect(first.track.source.name, 'local');
      expect(first.track.title, '晴天');
      expect(first.track.artists, ['周杰伦']);
      expect(first.track.album, '叶惠美');
      expect(first.track.durationMs, 269000);
      expect(first.track.cover, '/cache/covers/a11.jpg');
      expect(first.track.path, 'content://media/external/audio/media/1');
      expect(first.track.ncmId, isNull);
      expect(first.track.trackNo, 3);
      expect(first.track.discNo, 2);
      expect(first.track.year, 2003);
      expect(first.track.addedMs, 1700000000000);
      expect(first.folder, 'Music/周杰伦');
      expect(first.albumId, 11);

      final second = result.items[1];
      expect(second.track.artists, isEmpty);
      expect(second.track.durationMs, 0);
      expect(second.track.cover, 'content://media/external/audio/albumart/12');
      expect(second.track.trackNo, 7);
      expect(second.track.discNo, isNull);
      expect(second.track.year, isNull);
      expect(second.track.addedMs, isNull);
      expect(second.folder, '/storage/emulated/0/Music/七里香');

      final third = result.items[2];
      expect(third.track.cover, isNull);
      expect(third.track.trackNo, isNull);
      expect(third.track.discNo, isNull);
      expect(third.track.year, isNull);
      expect(third.track.addedMs, isNull);
      expect(third.folder, '/storage/emulated/0/Music/无封面');
      expect(third.albumId, 13);
    });

    test('query 过滤通话录音、短语音与黑名单目录，保留合法曲目', () async {
      final bridge = _FakeAndroidBridge()
        ..tracks = <AndroidAudioTrack>[
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/10',
            title: '通话录音',
            path: '/storage/emulated/0/MIUI/sound_recorder/call_rec/2026.mp3',
            albumId: 21,
            durationMs: 60000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/11',
            title: '短语音',
            path: '/storage/emulated/0/Music/voice.m4a',
            albumId: 22,
            durationMs: 3000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/12',
            title: '语音文件',
            path: '/storage/emulated/0/Music/voice.amr',
            albumId: 23,
            durationMs: 60000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/13',
            title: '目录黑名单',
            folder: 'Music/Recordings/Call Recordings',
            albumId: 24,
            durationMs: 60000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/14',
            title: 'Warp Records Song',
            path: '/storage/emulated/0/Music/Warp Records/Album/01.flac',
            albumId: 25,
            durationMs: 200000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/15',
            title: 'QQMusic Song',
            path: '/storage/emulated/0/Tencent/QQMusic/a.mp3',
            albumId: 25,
            durationMs: 180000,
          ),
          const AndroidAudioTrack(
            uri: 'content://media/external/audio/media/16',
            title: '未知时长',
            path: '/storage/emulated/0/Music/Records/02.mp3',
            albumId: 25,
            durationMs: -1,
          ),
        ];
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      final result = await source.query(requestPermission: false);

      expect(result.needsPermission, isFalse);
      expect(result.items.map((item) => item.track.id).toList(), <String>[
        'local:content://media/external/audio/media/14',
        'local:content://media/external/audio/media/15',
        'local:content://media/external/audio/media/16',
      ]);
      expect(result.items[2].track.durationMs, 0);
    });

    test('queryAudio 因权限撤销抛出 PERMISSION_DENIED 时降级返回', () async {
      final bridge = _FakeAndroidBridge()
        ..queryError = PlatformException(code: 'PERMISSION_DENIED');
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      final result = await source.query(requestPermission: false);

      expect(result.needsPermission, isTrue);
      expect(result.items, isEmpty);
    });

    test('queryAudio 其他平台异常原样抛出', () async {
      final bridge = _FakeAndroidBridge()
        ..queryError = PlatformException(code: 'QUERY_FAILED');
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      await expectLater(
        source.query(requestPermission: false),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'QUERY_FAILED',
          ),
        ),
      );
    });

    test('changes 透传 libraryChanges；封面读取失败返回空 map', () async {
      final bridge = _FakeAndroidBridge();
      addTearDown(bridge.close);
      final source = AndroidLocalLibrarySource(bridge);

      var emitCount = 0;
      final sub = source.changes.listen((_) => emitCount++);
      addTearDown(sub.cancel);
      bridge.libraryController.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(emitCount, 1);

      bridge.covers = {11: '/cache/a11.jpg'};
      expect(await source.loadAlbumCovers(), {11: '/cache/a11.jpg'});
      expect(bridge.loadAlbumCoversCalls, 1);

      bridge.coversError = PlatformException(code: 'COVER_FAILED');
      expect(await source.loadAlbumCovers(), isEmpty);
      expect(bridge.loadAlbumCoversCalls, 2);
    });
  });
}
