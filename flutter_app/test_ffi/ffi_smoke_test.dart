import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/bridge/api.dart' as bridge;
import 'package:slim_music/src/bridge/frb_generated.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/core/rust_core_api.dart';
import 'package:slim_music/src/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final rawPath = Platform.environment['SLIM_BRIDGE_LIB'];
    if (rawPath == null || rawPath.trim().isEmpty) {
      fail(
        '缺少环境变量 SLIM_BRIDGE_LIB，请传入 libslim_bridge.so 路径，'
        '例如 SLIM_BRIDGE_LIB=../crates/target/debug/libslim_bridge.so',
      );
    }
    final libFile = File(rawPath).absolute;
    if (!libFile.existsSync()) {
      fail('找不到 SLIM_BRIDGE_LIB 指向的动态库: ${libFile.path}');
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(libFile.path));
  });

  tearDownAll(() {
    RustLib.dispose();
  });

  test('FFI 冒烟：旧数据读出、Track 全字段往返、登出删除 cookie 与资源释放', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'slim-music-ffi-smoke-',
    );
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    final dataDir = Directory('${tempDir.path}/data')
      ..createSync(recursive: true);
    final cacheDir = Directory('${tempDir.path}/cache')
      ..createSync(recursive: true);
    final musicDir = Directory('${tempDir.path}/music')
      ..createSync(recursive: true);
    final audioFile = File('${musicDir.path}/legacy_song.mp3')
      ..writeAsBytesSync([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00]);
    final lrcFile = File('${musicDir.path}/legacy_song.lrc')
      ..writeAsStringSync('[00:01.00]第一行\n[00:02.50]第二行\n');

    // 预置与冻结版 Tauri 2 完全一致的存量文件。
    File('${dataDir.path}/settings.json').writeAsStringSync(
      jsonEncode({
        'quality': 'lossless',
        'localFolders': [musicDir.path],
        'volume': 0.42,
        'shuffle': true,
        'repeat': 'all',
        'cacheEnabled': true,
        'audioCacheMaxMb': 256,
        'accent': 'terracotta',
        'themeAppearance': 'dark',
      }),
    );
    File('${dataDir.path}/cookie.txt')
        .writeAsStringSync('MUSIC_U=legacy_cookie');
    File('${dataDir.path}/playback.json').writeAsStringSync(
      jsonEncode({
        'queue': [
          {
            'id': 'ncm:12345',
            'source': 'netease',
            'title': '存量歌曲',
            'artists': ['周杰伦'],
            'album': '叶惠美',
            'durationMs': 269000,
            'cover': null,
            'path': null,
            'ncmId': 12345,
            'albumArtist': '周杰伦',
            'trackNo': 3,
            'discNo': 1,
            'year': 2003,
            'genre': 'Pop',
            'addedMs': 1700000000123,
          },
        ],
        'order': [0],
        'pos': 0,
        'currentTime': 12.5,
        'wasPlaying': true,
      }),
    );

    final defaultPaths = await bridge.defaultDesktopPaths();
    expect(defaultPaths.dataDir, endsWith('dev.slimmusic.app'));
    expect(defaultPaths.cacheBaseDir, endsWith('dev.slimmusic.app'));

    final api = await RustCoreApi.open(
      dataDir: dataDir.path,
      cacheBaseDir: cacheDir.path,
      watchLocalFolders: false,
    );
    addTearDown(() async {
      await api.dispose();
    });

    expect(Directory('${cacheDir.path}/cache/audio').existsSync(), isTrue);
    expect(Directory('${cacheDir.path}/cache/meta').existsSync(), isTrue);
    expect(Directory('${cacheDir.path}/local_covers').existsSync(), isTrue);

    // 存量 settings.json 读出。
    final loadedSettings = await api.loadSettings();
    expect(loadedSettings.quality, AudioQuality.lossless);
    expect(loadedSettings.localFolders, [musicDir.path]);
    expect(loadedSettings.volume, closeTo(0.42, 1e-12));
    expect(loadedSettings.shuffle, isTrue);
    expect(loadedSettings.repeat, RepeatMode.all);
    expect(loadedSettings.cacheEnabled, isTrue);
    expect(loadedSettings.audioCacheMaxMb, 256);
    expect(loadedSettings.accent, AccentId.terracotta);
    expect(loadedSettings.themeAppearance, ThemeAppearance.dark);

    // 存量 playback.json 读出并保留本地扩展字段。
    final loadedSession = await api.loadPlaybackSession();
    expect(loadedSession.queue.length, 1);
    final legacyTrack = loadedSession.queue.single;
    expect(legacyTrack.id, 'ncm:12345');
    expect(legacyTrack.source, TrackSource.netease);
    expect(legacyTrack.title, '存量歌曲');
    expect(legacyTrack.artists, ['周杰伦']);
    expect(legacyTrack.album, '叶惠美');
    expect(legacyTrack.durationMs, 269000);
    expect(legacyTrack.cover, isNull);
    expect(legacyTrack.path, isNull);
    expect(legacyTrack.ncmId, 12345);
    expect(legacyTrack.albumArtist, '周杰伦');
    expect(legacyTrack.trackNo, 3);
    expect(legacyTrack.discNo, 1);
    expect(legacyTrack.year, 2003);
    expect(legacyTrack.genre, 'Pop');
    expect(legacyTrack.addedMs, 1700000000123);
    expect(loadedSession.order, [0]);
    expect(loadedSession.pos, 0);
    expect(loadedSession.currentTime, const Duration(milliseconds: 12500));
    expect(loadedSession.wasPlaying, isTrue);

    // 往返保存全部 15 个 Track 字段（含本地扩展字段）。
    final localTrack = Track(
      id: 'local:${audioFile.path}',
      source: TrackSource.local,
      title: '本地歌曲',
      artists: const ['歌手A', '歌手B'],
      album: '本地专辑',
      durationMs: 185000,
      cover: '/covers/local.jpg',
      path: audioFile.path,
      ncmId: 777,
      albumArtist: '专辑艺人',
      trackNo: 4,
      discNo: 2,
      year: 2021,
      genre: 'Indie',
      addedMs: 1700000000456,
    );
    const neteaseTrack = Track(
      id: 'ncm:42',
      source: TrackSource.netease,
      title: '云歌曲',
      artists: ['云歌手'],
      album: '云专辑',
      durationMs: 200000,
      ncmId: 42,
    );
    final outbound = PlaybackSession(
      queue: [localTrack, neteaseTrack],
      order: [1, 0],
      pos: 1,
      currentTime: const Duration(milliseconds: 12500),
      wasPlaying: true,
    );
    await api.savePlaybackSession(outbound);
    final roundtrip = await api.loadPlaybackSession();
    expect(roundtrip, outbound);

    // 设置往返保存。
    const updatedSettings = Settings(
      quality: AudioQuality.hires,
      localFolders: ['/music/a'],
      volume: 0.5,
      shuffle: false,
      repeat: RepeatMode.one,
      cacheEnabled: false,
      audioCacheMaxMb: 512,
      accent: AccentId.red,
      themeAppearance: ThemeAppearance.light,
    );
    await api.saveSettings(updatedSettings);
    expect(await api.loadSettings(), updatedSettings);

    // 本地歌词读取与 content:// 明确拒绝。
    expect(lrcFile.existsSync(), isTrue);
    final lyric = await api.loadLocalLyric(audioFile.path);
    expect(lyric.lines.length, 2);
    expect(lyric.lines[0].time, const Duration(milliseconds: 1000));
    expect(lyric.lines[0].text, '第一行');
    expect(lyric.lines[1].time, const Duration(milliseconds: 2500));
    expect(lyric.lines[1].text, '第二行');
    await expectLater(
      () => api.loadLocalLyric(
        'content://media/external/audio/media/1',
      ),
      throwsA(
        isA<CoreException>().having(
          (e) => e.message,
          'message',
          contains('content://'),
        ),
      ),
    );

    // 登出删除存量 cookie.txt。
    final cookieFile = File('${dataDir.path}/cookie.txt');
    expect(cookieFile.existsSync(), isTrue);
    await api.logout();
    expect(cookieFile.existsSync(), isFalse);

    // 释放不透明句柄与流订阅（二次调用幂等）。
    await api.dispose();
    await api.dispose();
  });
}
