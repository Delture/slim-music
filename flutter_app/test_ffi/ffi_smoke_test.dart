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

  test('FFI 冒烟：本地歌单 CRUD、enrich、缓存统计与播放日志', () async {
    final tempDir = await Directory.systemTemp.createTemp(
      'slim-music-ffi-library-',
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
    final api = await RustCoreApi.open(
      dataDir: dataDir.path,
      cacheBaseDir: cacheDir.path,
      watchLocalFolders: false,
    );
    addTearDown(() async {
      await api.dispose();
    });

    // 本地曲库初始为空且返回不可变列表。
    final cached = await api.loadLocalCached();
    expect(cached, isEmpty);
    expect(() => cached.clear(), throwsUnsupportedError);
    final scanned = await api.scanLocal();
    expect(scanned, isEmpty);

    // enrich 保留输入顺序、生成排序/搜索键，并校验非法曲目。
    final localTrack = _sampleLocalTrack();
    const neteaseTrack = Track(
      id: 'ncm:42',
      source: TrackSource.netease,
      title: 'Cloud Song',
      artists: ['Cloud Artist'],
      album: 'Cloud Album',
      durationMs: 200000,
      ncmId: 42,
    );
    final enriched = await api.enrichTracks([localTrack, neteaseTrack]);
    expect(enriched.length, 2);
    expect(enriched[0].track, localTrack);
    expect(enriched[1].track, neteaseTrack);
    expect(enriched[0].searchKey, isNotEmpty);
    expect(enriched[0].sortKey, isNotEmpty);
    expect(enriched[0].artistKeys, isNotEmpty);
    expect(enriched[1].searchKey, isNotEmpty);
    expect(() => enriched.add(enriched.first), throwsUnsupportedError);
    expect(
      () => enriched.first.artistKeys.add('x'),
      throwsUnsupportedError,
    );
    await expectLater(
      () => api.enrichTracks([
        localTrack.copyWith(durationMs: -1),
      ]),
      throwsA(isA<CoreException>()),
    );

    // 本地歌单创建、重命名、增删移动与持久化列表。
    expect(await api.loadLocalPlaylists(), isEmpty);
    final created = await api.createLocalPlaylist('  我的歌单  ');
    expect(created.id, isNotEmpty);
    expect(created.name, '我的歌单');
    expect(created.tracks, isEmpty);
    expect(created.updatedAt, greaterThanOrEqualTo(0));
    final playlistId = created.id;

    final renamed = await api.renameLocalPlaylist(playlistId, '新名字');
    expect(renamed.id, playlistId);
    expect(renamed.name, '新名字');

    await api.addLocalPlaylistTrack(playlistId, localTrack);
    final withBoth = await api.addLocalPlaylistTrack(playlistId, neteaseTrack);
    expect(withBoth.tracks, [localTrack, neteaseTrack]);

    final moved = await api.moveLocalPlaylistTrack(
      playlistId,
      from: 0,
      to: 1,
    );
    expect(moved.tracks, [neteaseTrack, localTrack]);

    final removed = await api.removeLocalPlaylistTrack(
      playlistId,
      localTrack.id,
      index: 1,
    );
    expect(removed.tracks, [neteaseTrack]);

    final playlists = await api.loadLocalPlaylists();
    expect(playlists.length, 1);
    expect(playlists.single.id, playlistId);
    expect(playlists.single.name, '新名字');
    expect(playlists.single.tracks, [neteaseTrack]);
    expect(playlists.single.updatedAt, greaterThanOrEqualTo(0));
    expect(() => playlists.add(playlists.first), throwsUnsupportedError);

    await api.deleteLocalPlaylist(playlistId);
    expect(await api.loadLocalPlaylists(), isEmpty);

    // 非法参数与底层错误统一归一为 CoreException。
    await expectLater(
      () => api.createLocalPlaylist('   '),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      () => api.deleteLocalPlaylist(playlistId),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      () => api.removeLocalPlaylistTrack(playlistId, 'ncm:1', index: -1),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      () => api.moveLocalPlaylistTrack(playlistId, from: -1, to: 0),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      () => api.searchNetease('song', offset: -1),
      throwsA(isA<CoreException>()),
    );
    await expectLater(
      () => api.searchNetease('song', offset: 0x100000000),
      throwsA(isA<CoreException>()),
    );

    // 缓存统计、清理与非负归一。
    final audioCacheFile = File('${cacheDir.path}/cache/audio/7_exhigh.mp3')
      ..writeAsBytesSync([1, 2, 3, 4, 5]);
    final metaCacheFile = File('${cacheDir.path}/cache/meta/playlists.json')
      ..writeAsStringSync('{"savedAt":1700000000,"data":[]}');
    expect(audioCacheFile.existsSync(), isTrue);
    expect(metaCacheFile.existsSync(), isTrue);

    final stats = await api.loadCacheStats();
    expect(stats.audioFiles, 1);
    expect(stats.audioBytes, 5);
    expect(stats.metaBytes, metaCacheFile.lengthSync());
    expect(stats.totalBytes, stats.metaBytes + stats.audioBytes);

    final cleared = await api.clearCache();
    expect(cleared.totalBytes, 0);
    expect(cleared.metaBytes, 0);
    expect(cleared.audioBytes, 0);
    expect(cleared.audioFiles, 0);
    expect(audioCacheFile.existsSync(), isFalse);
    expect(metaCacheFile.existsSync(), isFalse);
    expect(await api.loadCacheStats(), cleared);

    // 播放日志追加、读取、清空。
    expect(await api.readPlayLog(), isEmpty);
    await api.appendPlayLog('line-1\n');
    await api.appendPlayLog('line-2\n');
    expect(await api.readPlayLog(), 'line-1\nline-2\n');
    await api.clearPlayLog();
    expect(await api.readPlayLog(), isEmpty);
  });
}

Track _sampleLocalTrack() {
  return const Track(
    id: 'local:/music/sample.mp3',
    source: TrackSource.local,
    title: 'Sample Song',
    artists: ['Artist A'],
    album: 'Sample Album',
    durationMs: 185000,
    path: '/music/sample.mp3',
    addedMs: 1700000000123,
  );
}
