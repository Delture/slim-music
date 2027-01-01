import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/library/android_local_source.dart';
import 'package:slim_music/src/library/library_controller.dart';
import 'package:slim_music/src/library/library_query.dart';

import 'support/fake_library_core_api.dart';

Track ncmTrack(int id, {String? title, String? cover}) => Track(
  id: 'ncm:$id',
  source: TrackSource.netease,
  title: title ?? '云歌曲$id',
  artists: const ['云歌手'],
  album: '云专辑',
  durationMs: 200000,
  cover: cover,
  ncmId: id,
);

Track localTrack(String name) => Track(
  id: 'local:/music/$name.mp3',
  source: TrackSource.local,
  title: name,
  artists: const ['本地歌手'],
  album: '本地专辑',
  durationMs: 180000,
  path: '/music/$name.mp3',
);

LocalTrack localEntry(Track track, {String? searchKey}) => LocalTrack(
  track: track,
  searchKey:
      searchKey ??
      '${track.title} ${track.artists.join(' ')} ${track.album}'.toLowerCase(),
  sortKey: track.title.toLowerCase(),
  artistKeys: const ['本地歌手'],
);

Playlist playlist(
  int id, {
  String? name,
  int trackCount = 0,
  bool isLiked = false,
  bool owned = true,
  bool subscribed = false,
  int creatorId = 0,
}) => Playlist(
  id: id,
  name: name ?? '云歌单$id',
  trackCount: trackCount,
  isLiked: isLiked,
  owned: owned,
  subscribed: subscribed,
  creatorId: creatorId,
);

LocalPlaylist localPlaylist(
  String id,
  String name, {
  List<Track> tracks = const <Track>[],
}) => LocalPlaylist(id: id, name: name, tracks: tracks, updatedAt: 1000);

Future<void> pump() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class FakeAndroidLocalSource implements AndroidLocalSource {
  final StreamController<void> changesController =
      StreamController<void>.broadcast();

  Future<AndroidLocalQuery> Function(bool requestPermission)? onQuery;
  Future<Map<int, String>> Function()? onLoadAlbumCovers;
  final List<bool> queryCalls = <bool>[];
  int loadAlbumCoversCalls = 0;

  @override
  Stream<void> get changes => changesController.stream;

  @override
  Future<AndroidLocalQuery> query({required bool requestPermission}) {
    queryCalls.add(requestPermission);
    final handler = onQuery;
    if (handler != null) return handler(requestPermission);
    return Future<AndroidLocalQuery>.value(
      const AndroidLocalQuery(
        items: <AndroidLocalTrack>[],
        needsPermission: false,
      ),
    );
  }

  @override
  Future<Map<int, String>> loadAlbumCovers() {
    loadAlbumCoversCalls++;
    final handler = onLoadAlbumCovers;
    if (handler != null) return handler();
    return Future<Map<int, String>>.value(const <int, String>{});
  }

  void emitChange() {
    if (!changesController.isClosed) changesController.add(null);
  }

  Future<void> close() => changesController.close();
}

AndroidLocalTrack androidLocalItem({
  required String uri,
  required String title,
  String artist = '安卓歌手',
  String album = '安卓专辑',
  String folder = '/Music/安卓专辑',
  int albumId = 1,
  String? cover,
  String? path,
  String? id,
}) {
  return AndroidLocalTrack(
    track: Track(
      id: id ?? 'local:$uri',
      source: TrackSource.local,
      title: title,
      artists: <String>[artist],
      album: album,
      durationMs: 180000,
      cover: cover,
      path: path ?? uri,
    ),
    folder: folder,
    albumId: albumId,
  );
}

class _Harness {
  _Harness({
    Profile? initialProfile,
    FakeAndroidLocalSource? androidLocalSource,
  }) : profile = initialProfile,
       androidSource = androidLocalSource {
    controller = LibraryController(
      core: fake,
      libraryUpdates: updates.stream,
      sessionChanges: sessionTick,
      readProfile: () => profile,
      refreshProfile: () async {
        refreshProfileCalls++;
        if (onRefreshProfile != null) await onRefreshProfile!();
      },
      clearLyricCache: () {
        clearLyricCalls++;
        onClearLyric?.call();
      },
      androidLocalSource: androidSource,
    );
  }

  final FakeLibraryCoreApi fake = FakeLibraryCoreApi();
  final FakeAndroidLocalSource? androidSource;
  final StreamController<LibraryUpdate> updates =
      StreamController<LibraryUpdate>.broadcast();
  final ValueNotifier<int> sessionTick = ValueNotifier<int>(0);
  Profile? profile;
  int refreshProfileCalls = 0;
  int clearLyricCalls = 0;
  Future<void> Function()? onRefreshProfile;
  VoidCallback? onClearLyric;
  late final LibraryController controller;

  void switchProfile(Profile? next) {
    profile = next;
    sessionTick.value++;
  }

  Future<void> dispose() async {
    controller.dispose();
    sessionTick.dispose();
    await updates.close();
    await androidSource?.close();
    await fake.close();
  }
}

void main() {
  group('本地曲库', () {
    test('init 并行读取缓存索引与本地歌单并快速就绪，不触发扫描', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final cached = localEntry(localTrack('A'));
      h.fake.localCachedTracks = [cached];
      h.fake.localPlaylists = [localPlaylist('pl-1', '我的歌单')];

      await h.controller.init();

      expect(h.fake.loadLocalCachedCalls, 1);
      expect(h.fake.loadLocalPlaylistsCalls, 1);
      expect(h.fake.scanLocalCalls, 0);
      expect(h.controller.localReady, isTrue);
      expect(h.controller.localPlaylistsLoaded, isTrue);
      expect(h.controller.localTracks, [cached]);
      expect(h.controller.localPlaylists.length, 1);
      expect(h.controller.localPlaylists.single.name, '我的歌单');
      expect(h.controller.localError, '');
    });

    test('init 读取失败记录错误但不阻塞启动', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.fake.onLoadLocalCached = () async =>
          throw const CoreException('index missing');
      h.fake.onLoadLocalPlaylists = () async =>
          throw const CoreException('playlists missing');

      await h.controller.init();

      expect(h.controller.localReady, isTrue);
      expect(h.controller.localPlaylistsLoaded, isTrue);
      expect(h.controller.localTracks, isEmpty);
      expect(h.controller.localPlaylists, isEmpty);
      expect(h.controller.localError, isNotEmpty);
    });

    test('scanLocal 并发复用同代际 Future 并切换扫描状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final oldTrack = localEntry(localTrack('Old'));
      h.fake.localCachedTracks = [oldTrack];
      await h.controller.init();

      final gate = Completer<List<LocalTrack>>();
      h.fake.onScanLocal = () => gate.future;
      final future1 = h.controller.scanLocal();
      final future2 = h.controller.scanLocal();

      expect(identical(future1, future2), isTrue);
      expect(h.fake.scanLocalCalls, 1);
      expect(h.controller.localScanning, isTrue);
      expect(h.controller.localError, '');

      final fresh = [
        localEntry(localTrack('New1')),
        localEntry(localTrack('New2')),
      ];
      gate.complete(fresh);
      await future1;

      expect(h.controller.localScanning, isFalse);
      expect(h.controller.localReady, isTrue);
      expect(h.controller.localTracks, fresh);
    });

    test('scanLocal 失败保留旧列表并记录错误，quiet 不切换扫描态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final oldTrack = localEntry(localTrack('Keep'));
      h.fake.localCachedTracks = [oldTrack];
      await h.controller.init();

      h.fake.onScanLocal = () async => throw const CoreException('scan failed');
      await h.controller.scanLocal();

      expect(h.controller.localTracks, [oldTrack]);
      expect(h.controller.localError, 'scan failed');
      expect(h.controller.localScanning, isFalse);

      final gate = Completer<List<LocalTrack>>();
      h.fake.onScanLocal = () => gate.future;
      final quietFuture = h.controller.scanLocal(quiet: true);
      expect(h.controller.localScanning, isFalse);
      final refreshed = [localEntry(localTrack('QuietNew'))];
      gate.complete(refreshed);
      await quietFuture;
      expect(h.controller.localTracks, refreshed);
      expect(h.controller.localError, '');
      expect(h.controller.localScanning, isFalse);
    });

    test('libraryUpdates 仅 libraryChanged 重读缓存，忽略 lyricsChanged', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final first = localEntry(localTrack('First'));
      h.fake.localCachedTracks = [first];
      await h.controller.init();

      final updated = localEntry(localTrack('Updated'));
      h.fake.localCachedTracks = [updated];
      h.updates.add(
        const LibraryUpdate(libraryChanged: false, lyricsChanged: ['/a.lrc']),
      );
      await pump();
      expect(h.fake.loadLocalCachedCalls, 1);
      expect(h.controller.localTracks, [first]);

      h.updates.add(
        const LibraryUpdate(libraryChanged: true, lyricsChanged: []),
      );
      await pump();
      expect(h.fake.loadLocalCachedCalls, 2);
      expect(h.controller.localTracks, [updated]);
    });

    test('libraryUpdates 扫描期间不覆盖扫描结果，晚到缓存也丢弃', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final oldTrack = localEntry(localTrack('Old'));
      h.fake.localCachedTracks = [oldTrack];
      await h.controller.init();

      // 事件在扫描进行中到达：读取缓存但不得覆盖扫描结果。
      final scanGate = Completer<List<LocalTrack>>();
      h.fake.onScanLocal = () => scanGate.future;
      final scanFuture = h.controller.scanLocal();
      h.updates.add(
        const LibraryUpdate(libraryChanged: true, lyricsChanged: []),
      );
      await pump();
      expect(h.controller.localTracks, [oldTrack]);

      final fresh = [localEntry(localTrack('Fresh'))];
      scanGate.complete(fresh);
      await scanFuture;
      expect(h.controller.localTracks, fresh);

      // 事件触发的缓存读取晚于新扫描完成：同样不得覆盖。
      final cachedGate = Completer<List<LocalTrack>>();
      h.fake.onLoadLocalCached = () => cachedGate.future;
      h.updates.add(
        const LibraryUpdate(libraryChanged: true, lyricsChanged: []),
      );
      await pump();
      final scanGate2 = Completer<List<LocalTrack>>();
      h.fake.onScanLocal = () => scanGate2.future;
      final scanFuture2 = h.controller.scanLocal();
      final fresh2 = [localEntry(localTrack('Fresh2'))];
      scanGate2.complete(fresh2);
      await scanFuture2;
      expect(h.controller.localTracks, fresh2);

      cachedGate.complete([localEntry(localTrack('StaleCached'))]);
      await pump();
      expect(h.controller.localTracks, fresh2);
    });

    test(
      'syncLocalAfterFoldersChanged(hasFolders:false) 立即裁剪且不扫描，旧扫描丢弃',
      () async {
        final h = _Harness();
        addTearDown(h.dispose);
        final oldTrack = localEntry(localTrack('Old'));
        h.fake.localCachedTracks = [oldTrack];
        await h.controller.init();

        final oldScanGate = Completer<List<LocalTrack>>();
        h.fake.onScanLocal = () => oldScanGate.future;
        final oldScanFuture = h.controller.scanLocal();
        expect(h.controller.localScanning, isTrue);

        final trimmed = localEntry(localTrack('Trimmed'));
        h.fake.localCachedTracks = [trimmed];
        await h.controller.syncLocalAfterFoldersChanged(hasFolders: false);

        expect(h.fake.scanLocalCalls, 1);
        expect(h.controller.localTracks, [trimmed]);
        expect(h.controller.localScanning, isFalse);

        oldScanGate.complete([localEntry(localTrack('StaleScan'))]);
        await oldScanFuture;
        expect(h.controller.localTracks, [trimmed]);
        expect(h.controller.localScanning, isFalse);
      },
    );

    test('syncLocalAfterFoldersChanged(hasFolders:true) 断开旧扫描并等待新扫描', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final oldTrack = localEntry(localTrack('Old'));
      h.fake.localCachedTracks = [oldTrack];
      await h.controller.init();

      final oldScanGate = Completer<List<LocalTrack>>();
      final newScanGate = Completer<List<LocalTrack>>();
      var scanCall = 0;
      h.fake.onScanLocal = () {
        scanCall++;
        return scanCall == 1 ? oldScanGate.future : newScanGate.future;
      };
      final oldScanFuture = h.controller.scanLocal();
      expect(h.fake.scanLocalCalls, 1);

      final trimmed = localEntry(localTrack('Trimmed'));
      h.fake.localCachedTracks = [trimmed];
      var syncDone = false;
      final syncFuture = h.controller.syncLocalAfterFoldersChanged(
        hasFolders: true,
      );
      unawaited(syncFuture.then((_) => syncDone = true));
      await pump();

      expect(h.fake.scanLocalCalls, 2);
      expect(h.controller.localTracks, [trimmed]);
      expect(syncDone, isFalse);

      oldScanGate.complete([localEntry(localTrack('StaleOldScan'))]);
      await oldScanFuture;
      expect(h.controller.localScanning, isTrue);
      expect(syncDone, isFalse);
      expect(h.controller.localTracks, [trimmed]);

      final fresh = [
        localEntry(localTrack('Fresh1')),
        localEntry(localTrack('Fresh2')),
      ];
      newScanGate.complete(fresh);
      await syncFuture;
      expect(syncDone, isTrue);
      expect(h.controller.localTracks, fresh);
      expect(h.controller.localScanning, isFalse);
    });
  });

  group('本地歌单 CRUD', () {
    test('串行执行且每次成功后同步内存快照', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      await h.controller.init();

      final created = await h.controller.createLocalPlaylist('新歌单');
      expect(h.controller.localPlaylists, [created]);

      final renamed = await h.controller.renameLocalPlaylist(
        created.id,
        '改名歌单',
      );
      expect(renamed.name, '改名歌单');
      expect(h.controller.localPlaylists.single.name, '改名歌单');

      final t1 = localTrack('T1');
      final t2 = localTrack('T2');
      await h.controller.addLocalPlaylistTrack(created.id, t1);
      await h.controller.addLocalPlaylistTrack(created.id, t2);
      await h.controller.addLocalPlaylistTrack(created.id, t1);
      expect(h.controller.localPlaylists.single.tracks.map((t) => t.id), [
        t1.id,
        t2.id,
        t1.id,
      ]);

      await h.controller.removeLocalPlaylistTrack(created.id, t1.id, index: 2);
      expect(h.fake.removeLocalPlaylistTrackCalls.last, (created.id, t1.id, 2));
      expect(h.controller.localPlaylists.single.tracks.map((t) => t.id), [
        t1.id,
        t2.id,
      ]);

      await h.controller.moveLocalPlaylistTrack(created.id, from: 0, to: 1);
      expect(h.fake.moveLocalPlaylistTrackCalls.last, (created.id, 0, 1));
      expect(h.controller.localPlaylists.single.tracks.map((t) => t.id), [
        t2.id,
        t1.id,
      ]);

      await h.controller.refreshLocalPlaylists();
      expect(h.controller.localPlaylists.single.name, '改名歌单');

      await h.controller.deleteLocalPlaylist(created.id);
      expect(h.controller.localPlaylists, isEmpty);
    });

    test('写操作严格串行且失败不改状态也不阻断后续队列', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final seed = localPlaylist('pl-1', '原歌单');
      h.fake.localPlaylists = [seed];
      await h.controller.init();

      final renameGate = Completer<void>();
      final order = <String>[];
      h.fake.onRenameLocalPlaylist = (id, name) async {
        order.add('rename-start');
        await renameGate.future;
        order.add('rename-end');
        return LocalPlaylist(
          id: id,
          name: name,
          tracks: const <Track>[],
          updatedAt: 2000,
        );
      };
      h.fake.onDeleteLocalPlaylist = (id) async {
        order.add('delete:$id');
      };

      final renameFuture = h.controller.renameLocalPlaylist('pl-1', '新名字');
      final deleteFuture = h.controller.deleteLocalPlaylist('pl-1');
      await pump();
      expect(order, ['rename-start']);
      renameGate.complete();
      await renameFuture;
      await deleteFuture;
      expect(order, ['rename-start', 'rename-end', 'delete:pl-1']);
      expect(h.controller.localPlaylists, isEmpty);

      h.fake.localPlaylists = [localPlaylist('pl-2', '原歌单2')];
      await h.controller.refreshLocalPlaylists();
      var shouldFail = true;
      h.fake.onRenameLocalPlaylist = (id, name) async {
        if (shouldFail) throw const CoreException('rename failed');
        return LocalPlaylist(
          id: id,
          name: name,
          tracks: const <Track>[],
          updatedAt: 3000,
        );
      };
      await expectLater(
        h.controller.renameLocalPlaylist('pl-2', '失败名称'),
        throwsA(isA<CoreException>()),
      );
      expect(h.controller.localPlaylists.single.name, '原歌单2');

      shouldFail = false;
      final ok = await h.controller.renameLocalPlaylist('pl-2', '成功名称');
      expect(ok.name, '成功名称');
      expect(h.controller.localPlaylists.single.name, '成功名称');
    });
  });

  group('每日推荐与歌单 SWR', () {
    test('每日推荐：加载态、并发去重、缓存直接返回、强制刷新失败保留旧数据', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final gate = Completer<List<Track>>();
      h.fake.onLoadDailyRecommend = () => gate.future;

      final f1 = h.controller.loadDailyRecommend();
      final f2 = h.controller.loadDailyRecommend();
      expect(identical(f1, f2), isTrue);
      expect(h.fake.loadDailyRecommendCalls, 1);
      expect(h.controller.dailyLoading, isTrue);
      expect(h.controller.dailyTracks, isEmpty);

      final tracks = [ncmTrack(1), ncmTrack(2)];
      gate.complete(tracks);
      await f1;
      expect(h.controller.dailyLoading, isFalse);
      expect(h.controller.dailyTracks, tracks);
      expect(h.controller.dailyError, '');

      await h.controller.loadDailyRecommend();
      expect(h.fake.loadDailyRecommendCalls, 1);

      h.fake.onLoadDailyRecommend = () async =>
          throw const CoreException('daily down');
      await h.controller.loadDailyRecommend(force: true);
      expect(h.fake.loadDailyRecommendCalls, 2);
      expect(h.controller.dailyTracks, tracks);
      expect(h.controller.dailyError, 'daily down');
      expect(h.controller.dailyLoading, isFalse);
    });

    test('歌单列表：磁盘缓存立即展示并自动后台刷新，trackCount 变化失效曲目缓存', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p1 = playlist(1, trackCount: 2);
      h.fake.playlistTracks[p1.id] = [ncmTrack(11), ncmTrack(12)];
      await h.controller.loadPlaylistTracks(p1);
      await pump();
      expect(h.controller.playlistTracksState(p1.id).tracks.length, 2);

      final refreshGate = Completer<CacheHit<List<Playlist>>>();
      h.fake.onLoadMyPlaylists = (refresh) {
        if (refresh) return refreshGate.future;
        return Future<CacheHit<List<Playlist>>>.value(
          CacheHit<List<Playlist>>(data: [p1], fromCache: true, ageSecs: 12),
        );
      };

      await h.controller.loadMyPlaylists();
      expect(h.fake.loadMyPlaylistsCalls, [false, true]);
      expect(h.controller.playlists, [p1]);
      expect(h.controller.playlistsFromCache, isTrue);
      expect(h.controller.playlistsLoading, isFalse);

      final updated = playlist(1, name: '更新后的歌单', trackCount: 3);
      refreshGate.complete(
        CacheHit<List<Playlist>>(data: [updated], fromCache: false, ageSecs: 0),
      );
      await pump();

      expect(h.controller.playlists, [updated]);
      expect(h.controller.playlistsFromCache, isFalse);
      expect(h.controller.playlistsLoading, isFalse);
      expect(h.controller.playlistTracksState(p1.id).tracks, isEmpty);
    });

    test('内存已有歌单时非刷新立即展示并后台刷新', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p1 = playlist(1);
      h.fake.myPlaylists = [p1];
      await h.controller.loadMyPlaylists();
      expect(h.controller.playlists, [p1]);

      final gate = Completer<CacheHit<List<Playlist>>>();
      h.fake.onLoadMyPlaylists = (refresh) {
        if (!refresh) {
          return Future.value(
            CacheHit(data: [p1], fromCache: false, ageSecs: 0),
          );
        }
        return gate.future;
      };
      await h.controller.loadMyPlaylists();
      expect(h.controller.playlists, [p1]);
      expect(h.fake.loadMyPlaylistsCalls, [false, true]);

      final p2 = playlist(2);
      gate.complete(CacheHit(data: [p1, p2], fromCache: false, ageSecs: 0));
      await pump();
      expect(h.controller.playlists, [p1, p2]);
    });

    test('歌单列表：并发响应按序号丢弃旧响应，失败保留旧列表并记录错误', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final pInitial = playlist(1);
      h.fake.myPlaylists = [pInitial];
      await h.controller.loadMyPlaylists();

      final first = Completer<CacheHit<List<Playlist>>>();
      final second = Completer<CacheHit<List<Playlist>>>();
      var call = 0;
      h.fake.onLoadMyPlaylists = (refresh) {
        call++;
        return call == 1 ? first.future : second.future;
      };

      final f1 = h.controller.loadMyPlaylists(refresh: true);
      final f2 = h.controller.loadMyPlaylists(refresh: true);
      expect(h.controller.playlistsLoading, isTrue);

      first.complete(
        CacheHit(
          data: [playlist(9, name: '旧响应')],
          fromCache: false,
          ageSecs: 0,
        ),
      );
      await f1;
      expect(h.controller.playlists, [pInitial]);
      expect(h.controller.playlistsLoading, isTrue);

      final pNew = playlist(2, name: '新响应');
      second.complete(CacheHit(data: [pNew], fromCache: false, ageSecs: 0));
      await f2;
      expect(h.controller.playlists, [pNew]);
      expect(h.controller.playlistsLoading, isFalse);
      expect(h.controller.playlistsError, '');

      h.fake.onLoadMyPlaylists = (refresh) async =>
          throw const CoreException('list failed');
      await h.controller.loadMyPlaylists(refresh: true);
      expect(h.controller.playlists, [pNew]);
      expect(h.controller.playlistsError, 'list failed');
      expect(h.controller.playlistsLoading, isFalse);
    });

    test('歌单曲目：传参、加载态、按 (id, refresh) 去重与内存缓存 SWR', () async {
      final h = _Harness(
        initialProfile: const Profile(userId: 42, nickname: '我'),
      );
      addTearDown(h.dispose);
      final p1 = playlist(7, trackCount: 2, isLiked: true);
      final p2 = playlist(8, trackCount: 0, creatorId: 99);

      final initialGate = Completer<CacheHit<List<Track>>>();
      final refreshGate = Completer<CacheHit<List<Track>>>();
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) {
        if (id == 7 && !refresh) return initialGate.future;
        if (id == 7 && refresh) return refreshGate.future;
        return Future.value(
          CacheHit(data: const <Track>[], fromCache: false, ageSecs: 0),
        );
      };

      final f1 = h.controller.loadPlaylistTracks(p1);
      final f2 = h.controller.loadPlaylistTracks(p1);
      expect(identical(f1, f2), isTrue);
      expect(h.fake.loadPlaylistTracksCalls.length, 1);
      expect(h.fake.loadPlaylistTracksCalls.single, (
        id: 7,
        refresh: false,
        liked: true,
        uid: 42,
      ));
      expect(h.controller.playlistTracksState(7).loading, isTrue);

      final tracks = [ncmTrack(1), ncmTrack(2)];
      initialGate.complete(
        CacheHit(data: tracks, fromCache: false, ageSecs: 0),
      );
      await f1;
      await pump();
      expect(h.controller.playlistTracksState(7).loading, isFalse);
      expect(h.controller.playlistTracksState(7).tracks, tracks);
      expect(h.controller.playlistTracksState(7).error, '');
      expect(
        h.controller
            .playlistTracksState(7)
            .enrichedTracks
            ?.map((e) => e.track.id)
            .toList(),
        [tracks[0].id, tracks[1].id],
      );

      // 内存缓存命中：立即展示旧曲目并触发后台 refresh: true。
      await h.controller.loadPlaylistTracks(p1);
      expect(h.controller.playlistTracksState(7).tracks, tracks);
      expect(h.controller.playlistTracksState(7).fromCache, isTrue);
      expect(h.controller.playlistTracksState(7).loading, isFalse);
      expect(h.fake.loadPlaylistTracksCalls.last, (
        id: 7,
        refresh: true,
        liked: true,
        uid: 42,
      ));

      final fresh = [ncmTrack(3)];
      refreshGate.complete(CacheHit(data: fresh, fromCache: false, ageSecs: 0));
      await pump();
      expect(h.controller.playlistTracksState(7).tracks, fresh);
      expect(h.controller.playlistTracksState(7).fromCache, isFalse);

      await h.controller.loadPlaylistTracks(p2);
      expect(h.fake.loadPlaylistTracksCalls.last, (
        id: 8,
        refresh: false,
        liked: false,
        uid: 99,
      ));
      expect(h.controller.playlistTracksState(8).error, '');
    });

    test('歌单曲目：磁盘缓存全缺封面时自动后台刷新一次并更新状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p = playlist(31, trackCount: 2);
      final oldTracks = [ncmTrack(1), ncmTrack(2, cover: '   ')];
      final freshTracks = [
        ncmTrack(1, cover: 'https://p1.music.126.net/1.jpg?param=200y200'),
        ncmTrack(2, cover: 'https://p1.music.126.net/2.jpg?param=200y200'),
      ];
      final refreshGate = Completer<CacheHit<List<Track>>>();
      var calls = 0;
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) {
        calls++;
        if (!refresh) {
          return Future.value(
            CacheHit(data: oldTracks, fromCache: true, ageSecs: 30),
          );
        }
        return refreshGate.future;
      };

      await h.controller.loadPlaylistTracks(p);
      expect(h.controller.playlistTracksState(p.id).tracks, oldTracks);
      expect(h.controller.playlistTracksState(p.id).fromCache, isTrue);
      expect(calls, 2);
      expect(h.fake.loadPlaylistTracksCalls.map((c) => c.refresh).toList(), [
        false,
        true,
      ]);

      refreshGate.complete(
        CacheHit(data: freshTracks, fromCache: false, ageSecs: 0),
      );
      await pump();
      expect(h.controller.playlistTracksState(p.id).tracks, freshTracks);
      expect(h.controller.playlistTracksState(p.id).fromCache, isFalse);
      await pump();
      expect(calls, 2);
    });

    test('歌单曲目：磁盘缓存网易云曲目有有效封面时不额外触发刷新', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p = playlist(32, trackCount: 2);
      final cached = [
        ncmTrack(3, cover: ' https://p1.music.126.net/3.jpg '),
        ncmTrack(4),
      ];
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) async =>
          CacheHit(data: cached, fromCache: true, ageSecs: 20);

      await h.controller.loadPlaylistTracks(p);
      await pump();
      expect(h.fake.loadPlaylistTracksCalls, hasLength(1));
      expect(h.fake.loadPlaylistTracksCalls.single.refresh, isFalse);
      expect(h.controller.playlistTracksState(p.id).tracks, cached);
    });

    test('歌单曲目：缺封面缓存后台刷新失败保留旧曲目且不循环请求', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p = playlist(33, trackCount: 2);
      final cached = [ncmTrack(5), ncmTrack(6)];
      var calls = 0;
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) async {
        calls++;
        if (!refresh) {
          return CacheHit(data: cached, fromCache: true, ageSecs: 30);
        }
        throw const CoreException('refresh down');
      };

      await h.controller.loadPlaylistTracks(p);
      await pump();
      await pump();
      expect(calls, 2);
      expect(h.controller.playlistTracksState(p.id).tracks, cached);
      expect(h.controller.playlistTracksState(p.id).fromCache, isTrue);
      await pump();
      expect(calls, 2);
    });

    test('歌单曲目：并发请求按每歌单序号丢弃乱序旧响应', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p = playlist(10, trackCount: 2);
      final oldGate = Completer<CacheHit<List<Track>>>();
      final refreshGate = Completer<CacheHit<List<Track>>>();
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) {
        return refresh ? refreshGate.future : oldGate.future;
      };

      final oldFuture = h.controller.loadPlaylistTracks(p);
      final newFuture = h.controller.loadPlaylistTracks(p, refresh: true);
      final oldTracks = [ncmTrack(1), ncmTrack(2)];
      final newTracks = [ncmTrack(3), ncmTrack(4)];

      oldGate.complete(CacheHit(data: oldTracks, fromCache: false, ageSecs: 0));
      await oldFuture;
      expect(h.controller.playlistTracksState(10).tracks, isEmpty);
      expect(h.controller.playlistTracksState(10).loading, isTrue);

      refreshGate.complete(
        CacheHit(data: newTracks, fromCache: false, ageSecs: 0),
      );
      await newFuture;
      expect(h.controller.playlistTracksState(10).tracks, newTracks);
      expect(h.controller.playlistTracksState(10).loading, isFalse);
    });

    test('歌单曲目防空覆盖：预期有曲目却返回空时保留旧列表、重试或标记错误', () async {
      // 1) 刷新返回空：保留已有非空列表并标记错误。
      final h = _Harness();
      addTearDown(h.dispose);
      final p = playlist(1, trackCount: 2);
      final oldTracks = [ncmTrack(1), ncmTrack(2)];
      h.fake.playlistTracks[p.id] = oldTracks;
      await h.controller.loadPlaylistTracks(p);
      await pump();
      expect(h.controller.playlistTracksState(p.id).tracks, oldTracks);

      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) async =>
          CacheHit<List<Track>>(
            data: const <Track>[],
            fromCache: false,
            ageSecs: 0,
          );
      await h.controller.loadPlaylistTracks(p, refresh: true);
      final state = h.controller.playlistTracksState(p.id);
      expect(state.tracks, oldTracks);
      expect(state.loading, isFalse);
      expect(state.error, '歌单曲目暂时未加载出来，请重试');

      // 2) 非 refresh 命中空磁盘缓存：自动强制刷新重试一次。
      final h2 = _Harness();
      addTearDown(h2.dispose);
      final p2 = playlist(2, trackCount: 2);
      final retriedTracks = [ncmTrack(5), ncmTrack(6)];
      final calls = <bool>[];
      h2.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) async {
        calls.add(refresh);
        if (!refresh) {
          return const CacheHit<List<Track>>(
            data: <Track>[],
            fromCache: true,
            ageSecs: 30,
          );
        }
        return CacheHit<List<Track>>(
          data: retriedTracks,
          fromCache: false,
          ageSecs: 0,
        );
      };
      await h2.controller.loadPlaylistTracks(p2);
      expect(calls, [false, true]);
      expect(h2.controller.playlistTracksState(2).tracks, retriedTracks);
      expect(h2.controller.playlistTracksState(2).error, '');
      expect(h2.controller.playlistTracksState(2).loading, isFalse);

      // 3) 非缓存空结果：不重试，直接标记错误。
      final h3 = _Harness();
      addTearDown(h3.dispose);
      final p3 = playlist(3, trackCount: 2);
      var h3Calls = 0;
      h3.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) async {
        h3Calls++;
        return const CacheHit<List<Track>>(
          data: <Track>[],
          fromCache: false,
          ageSecs: 0,
        );
      };
      await h3.controller.loadPlaylistTracks(p3);
      expect(h3Calls, 1);
      expect(h3.controller.playlistTracksState(3).error, '歌单曲目暂时未加载出来，请重试');

      // 4) trackCount == 0 时空列表合法。
      final h4 = _Harness();
      addTearDown(h4.dispose);
      final p4 = playlist(4, trackCount: 0);
      await h4.controller.loadPlaylistTracks(p4);
      expect(h4.controller.playlistTracksState(4).error, '');
      expect(h4.controller.playlistTracksState(4).loading, isFalse);
      expect(h4.controller.playlistTracksState(4).tracks, isEmpty);
    });

    test('歌单曲目：后台 enrich 保留顺序、拒绝乱序结果且晚到不覆盖', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p = playlist(20, trackCount: 2);
      final tracks = [ncmTrack(1), ncmTrack(2)];

      h.fake.playlistTracks[p.id] = tracks;
      h.fake.onEnrichTracks = (input) async => <LocalTrack>[
        localEntry(input[1]),
        localEntry(input[0]),
      ];
      await h.controller.loadPlaylistTracks(p);
      await pump();
      expect(h.controller.playlistTracksState(p.id).tracks, tracks);
      expect(h.controller.playlistTracksState(p.id).enrichedTracks, isNull);

      final firstEnrich = Completer<List<LocalTrack>>();
      final secondEnrich = Completer<List<LocalTrack>>();
      final oldTracks = [ncmTrack(10), ncmTrack(11)];
      final newTracks = [ncmTrack(12), ncmTrack(13)];
      var enrichCall = 0;
      h.fake.onEnrichTracks = (input) {
        enrichCall++;
        return enrichCall == 1 ? firstEnrich.future : secondEnrich.future;
      };
      var trackCall = 0;
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) async {
        trackCall++;
        return CacheHit<List<Track>>(
          data: trackCall == 1 ? oldTracks : newTracks,
          fromCache: false,
          ageSecs: 0,
        );
      };

      await h.controller.loadPlaylistTracks(p, refresh: true);
      await h.controller.loadPlaylistTracks(p, refresh: true);
      expect(h.controller.playlistTracksState(p.id).tracks, newTracks);

      // 旧请求的 enrich 晚到：序号已变，不得覆盖。
      firstEnrich.complete([
        localEntry(oldTracks[0]),
        localEntry(oldTracks[1]),
      ]);
      await pump();
      expect(h.controller.playlistTracksState(p.id).enrichedTracks, isNull);
      expect(h.controller.playlistTracksState(p.id).tracks, newTracks);

      // 当前请求 enrich 顺序一致时才写入。
      secondEnrich.complete([
        localEntry(newTracks[0]),
        localEntry(newTracks[1]),
      ]);
      await pump();
      expect(
        h.controller
            .playlistTracksState(p.id)
            .enrichedTracks
            ?.map((e) => e.track.id)
            .toList(),
        [newTracks[0].id, newTracks[1].id],
      );
      expect(h.controller.playlistTracksState(p.id).tracks, newTracks);
    });
  });

  group('网易云歌单增删改', () {
    test('create 成功后刷新列表；刷新失败仍返回新建 id 并置非致命错误', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final existing = playlist(1);
      h.fake.myPlaylists = [existing];
      await h.controller.loadMyPlaylists();

      final created = playlist(2, name: '新建');
      h.fake.onCreateNeteasePlaylist = (name) async => created.id;
      h.fake.onLoadMyPlaylists = (refresh) async {
        if (!refresh) {
          return CacheHit(data: [existing], fromCache: false, ageSecs: 0);
        }
        return CacheHit(
          data: [existing, created],
          fromCache: false,
          ageSecs: 0,
        );
      };
      final id = await h.controller.createNeteasePlaylist('新建');
      expect(id, created.id);
      expect(h.controller.playlists, [existing, created]);
      expect(h.controller.playlistsError, '');

      h.fake.onLoadMyPlaylists = (refresh) async {
        if (!refresh) {
          return CacheHit(
            data: [existing, created],
            fromCache: false,
            ageSecs: 0,
          );
        }
        throw const CoreException('refresh failed');
      };
      final id2 = await h.controller.createNeteasePlaylist('又一个');
      expect(id2, created.id);
      expect(h.controller.playlists, [existing, created]);
      expect(h.controller.playlistsError, 'refresh failed');
    });

    test('delete 立即移除并清曲目缓存，晚到曲目/列表响应丢弃，刷新失败不回滚', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p1 = playlist(5, trackCount: 2);
      final p2 = playlist(6);
      h.fake.myPlaylists = [p1, p2];
      await h.controller.loadMyPlaylists();

      h.fake.playlistTracks[p1.id] = [ncmTrack(1), ncmTrack(2)];
      await h.controller.loadPlaylistTracks(p1);
      await pump();
      expect(h.controller.playlistTracksState(5).tracks.length, 2);

      final lateTrack = Completer<CacheHit<List<Track>>>();
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) =>
          lateTrack.future;
      final trackFuture = h.controller.loadPlaylistTracks(p1, refresh: true);

      final oldListGate = Completer<CacheHit<List<Playlist>>>();
      final refreshGates = <Completer<CacheHit<List<Playlist>>>>[];
      h.fake.onLoadMyPlaylists = (refresh) {
        if (!refresh) {
          return Future.value(
            CacheHit(data: [p1, p2], fromCache: false, ageSecs: 0),
          );
        }
        if (refreshGates.isEmpty) {
          refreshGates.add(oldListGate);
          return oldListGate.future;
        }
        return Future<CacheHit<List<Playlist>>>.error(
          const CoreException('reconcile failed'),
        );
      };
      final oldListFuture = h.controller.loadMyPlaylists(refresh: true);

      final deleteGate = Completer<void>();
      h.fake.onDeleteNeteasePlaylist = (id) => deleteGate.future;
      final deleteFuture = h.controller.deleteNeteasePlaylist(5);
      await pump();
      expect(h.controller.playlists, [p1, p2]);

      deleteGate.complete();
      await pump();
      expect(h.controller.playlists, [p2]);
      expect(h.controller.playlistTracksState(5).tracks, isEmpty);
      await deleteFuture;
      expect(h.controller.playlists, [p2]);
      expect(h.controller.playlistsError, 'reconcile failed');

      oldListGate.complete(
        CacheHit(data: [p1, p2], fromCache: false, ageSecs: 0),
      );
      await oldListFuture;
      expect(h.controller.playlists, [p2]);

      lateTrack.complete(
        CacheHit(data: [ncmTrack(9)], fromCache: false, ageSecs: 0),
      );
      await trackFuture;
      expect(h.controller.playlistTracksState(5).tracks, isEmpty);
    });

    test('退订立即移除、重新订阅刷新列表；核心失败不改状态且队列继续', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p5 = playlist(5, subscribed: true);
      final p6 = playlist(6, subscribed: true);
      h.fake.myPlaylists = [p5, p6];
      await h.controller.loadMyPlaylists();

      final refreshGate = Completer<CacheHit<List<Playlist>>>();
      h.fake.onLoadMyPlaylists = (refresh) {
        if (refresh) return refreshGate.future;
        return Future.value(
          CacheHit(data: [p5, p6], fromCache: false, ageSecs: 0),
        );
      };
      final unsubscribeFuture = h.controller.setNeteasePlaylistSubscribed(
        6,
        subscribed: false,
      );
      await pump();
      expect(h.controller.playlists, [p5]);
      refreshGate.complete(CacheHit(data: [p5], fromCache: false, ageSecs: 0));
      await unsubscribeFuture;
      expect(h.controller.playlists, [p5]);

      h.fake.onLoadMyPlaylists = (refresh) async =>
          CacheHit(data: [p5, p6], fromCache: false, ageSecs: 0);
      await h.controller.setNeteasePlaylistSubscribed(6, subscribed: true);
      expect(h.controller.playlists, [p5, p6]);

      // 删除失败：状态不变、错误上抛，但队列继续执行后续退订。
      h.fake.myPlaylists = [p5, p6];
      await h.controller.loadMyPlaylists(refresh: true);
      h.fake.onDeleteNeteasePlaylist = (id) async =>
          throw const CoreException('delete failed');
      h.fake.onLoadMyPlaylists = (refresh) async =>
          CacheHit(data: [p5], fromCache: false, ageSecs: 0);
      final deleteFuture = h.controller.deleteNeteasePlaylist(5);
      final subscribeFuture = h.controller.setNeteasePlaylistSubscribed(
        6,
        subscribed: false,
      );

      await expectLater(deleteFuture, throwsA(isA<CoreException>()));
      await subscribeFuture;
      expect(h.controller.playlists, [p5]);
    });
  });

  group('登录与账号代际', () {
    test('requestQrKey 透传，800/801/802 原样返回不触发收尾', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      h.fake.qrKey = const QrKey(key: 'k1', svg: '<svg>');
      final key = await h.controller.requestQrKey();
      expect(key.key, 'k1');
      expect(h.fake.loginQrKeyCalls, 1);

      for (final code in [800, 801, 802]) {
        h.fake.qrCheckCode = code;
        expect(await h.controller.checkQrLogin('k1'), code);
      }
      expect(h.fake.loginQrCheckCalls, ['k1', 'k1', 'k1']);
      expect(h.refreshProfileCalls, 0);
      expect(h.fake.loadDailyRecommendCalls, 0);
      expect(h.fake.loadMyPlaylistsCalls, isEmpty);
    });

    test('803 并发去重收尾：资料刷新失败不阻断，强制并行刷新每日与歌单', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final cachedDaily = [ncmTrack(99)];
      h.fake.dailyTracks = cachedDaily;
      await h.controller.loadDailyRecommend();

      final dailyGate = Completer<List<Track>>();
      final listGate = Completer<CacheHit<List<Playlist>>>();
      h.fake.onLoadDailyRecommend = () => dailyGate.future;
      h.fake.onLoadMyPlaylists = (refresh) => listGate.future;
      h.fake.qrCheckCode = 803;
      h.onRefreshProfile = () async =>
          throw const CoreException('profile refresh failed');

      final f1 = h.controller.checkQrLogin('key');
      final f2 = h.controller.checkQrLogin('key');
      await pump();
      expect(h.refreshProfileCalls, 1);
      expect(h.fake.loadDailyRecommendCalls, 2);
      expect(h.fake.loadMyPlaylistsCalls, [true]);
      expect(h.controller.dailyLoading, isTrue);
      expect(h.controller.playlistsLoading, isTrue);

      final freshDaily = [ncmTrack(1), ncmTrack(2)];
      final freshPlaylists = [playlist(3)];
      dailyGate.complete(freshDaily);
      listGate.complete(
        CacheHit(data: freshPlaylists, fromCache: false, ageSecs: 0),
      );
      expect(await f1, 803);
      expect(await f2, 803);
      expect(h.controller.dailyTracks, freshDaily);
      expect(h.controller.playlists, freshPlaylists);
    });

    test('登出/切换账号立即清空网易云状态并丢弃全部晚到响应', () async {
      final h = _Harness(
        initialProfile: const Profile(userId: 1, nickname: '甲'),
      );
      addTearDown(h.dispose);
      final p1 = playlist(1, trackCount: 1);
      h.fake.dailyTracks = [ncmTrack(1)];
      h.fake.myPlaylists = [p1];
      h.fake.playlistTracks[p1.id] = [ncmTrack(2)];
      h.fake.searchResults = List.generate(50, (i) => ncmTrack(100 + i));
      await h.controller.loadDailyRecommend();
      await h.controller.loadMyPlaylists();
      await h.controller.loadPlaylistTracks(p1);
      await h.controller.searchNetease('旧关键词');
      await pump();
      expect(h.controller.dailyTracks, isNotEmpty);
      expect(h.controller.playlists, [p1]);
      expect(h.controller.playlistTracksState(p1.id).tracks, isNotEmpty);
      expect(h.controller.searchNeteaseTracks.length, 50);
      expect(h.controller.searchHasMore, isTrue);

      final dailyGate = Completer<List<Track>>();
      final listGate = Completer<CacheHit<List<Playlist>>>();
      final trackGate = Completer<CacheHit<List<Track>>>();
      final searchGate = Completer<List<Track>>();
      h.fake.onLoadDailyRecommend = () => dailyGate.future;
      h.fake.onLoadMyPlaylists = (refresh) => listGate.future;
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) =>
          trackGate.future;
      h.fake.onSearchNetease = (keywords, offset) => searchGate.future;

      final pendingDaily = h.controller.loadDailyRecommend(force: true);
      final pendingList = h.controller.loadMyPlaylists(refresh: true);
      final pendingTrack = h.controller.loadPlaylistTracks(p1, refresh: true);
      final pendingSearch = h.controller.searchNetease('新关键词');

      h.switchProfile(null);
      expect(h.controller.dailyTracks, isEmpty);
      expect(h.controller.dailyLoading, isFalse);
      expect(h.controller.dailyError, '');
      expect(h.controller.playlists, isEmpty);
      expect(h.controller.playlistsFromCache, isFalse);
      expect(h.controller.playlistsLoading, isFalse);
      expect(h.controller.playlistsError, '');
      expect(h.controller.playlistTracksState(p1.id).tracks, isEmpty);
      expect(h.controller.playlistTracksState(p1.id).loading, isFalse);
      expect(h.controller.searchQuery, '');
      expect(h.controller.searchNeteaseTracks, isEmpty);
      expect(h.controller.searchHasMore, isFalse);
      expect(h.controller.searchLoading, isFalse);
      expect(h.controller.searchError, '');

      dailyGate.complete([ncmTrack(500)]);
      listGate.complete(
        CacheHit(data: [playlist(500)], fromCache: false, ageSecs: 0),
      );
      trackGate.complete(
        CacheHit(data: [ncmTrack(501)], fromCache: false, ageSecs: 0),
      );
      searchGate.complete([ncmTrack(502)]);
      await Future.wait<void>([
        pendingDaily,
        pendingList,
        pendingTrack,
        pendingSearch,
      ]);
      await pump();

      expect(h.controller.dailyTracks, isEmpty);
      expect(h.controller.playlists, isEmpty);
      expect(h.controller.playlistTracksState(p1.id).tracks, isEmpty);
      expect(h.controller.searchQuery, '');
      expect(h.controller.searchNeteaseTracks, isEmpty);

      // 同一账号资料通知不触发清空；切换到另一账号后可用新响应。
      h.switchProfile(const Profile(userId: 1, nickname: '甲'));
      h.fake.onLoadDailyRecommend = () async => [ncmTrack(600)];
      await h.controller.loadDailyRecommend();
      expect(h.controller.dailyTracks.length, 1);
      h.switchProfile(const Profile(userId: 2, nickname: '乙'));
      expect(h.controller.dailyTracks, isEmpty);
      h.fake.onLoadDailyRecommend = () async => [ncmTrack(700)];
      await h.controller.loadDailyRecommend();
      expect(h.controller.dailyTracks.single.ncmId, 700);
    });
  });

  group('联合搜索', () {
    test('searchLocal 复用本地曲库筛选', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final alpha = localEntry(localTrack('Alpha Song'));
      final beta = localEntry(localTrack('Beta Song'));
      h.fake.localCachedTracks = [alpha, beta];
      await h.controller.init();

      expect(h.controller.searchLocal('alpha'), [alpha]);
      expect(h.controller.searchLocal(''), [alpha, beta]);
      expect(h.controller.searchLocal('不存在'), isEmpty);
    });

    test('searchNetease 分页、hasMore、空串清空状态', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final firstPage = Completer<List<Track>>();
      final secondPage = Completer<List<Track>>();
      h.fake.onSearchNetease = (keywords, offset) {
        return offset == 0 ? firstPage.future : secondPage.future;
      };

      final searchFuture = h.controller.searchNetease('  周杰伦  ');
      expect(h.controller.searchQuery, '周杰伦');
      expect(h.controller.searchLoading, isTrue);
      expect(h.controller.searchNeteaseTracks, isEmpty);
      expect(h.fake.searchNeteaseCalls.single, (keywords: '周杰伦', offset: 0));

      firstPage.complete(List.generate(50, (i) => ncmTrack(i + 1)));
      await searchFuture;
      expect(h.controller.searchNeteaseTracks.length, 50);
      expect(h.controller.searchHasMore, isTrue);
      expect(h.controller.searchLoading, isFalse);

      final moreFuture = h.controller.loadMoreNeteaseSearch();
      expect(h.controller.searchLoading, isTrue);
      expect(h.fake.searchNeteaseCalls.last, (keywords: '周杰伦', offset: 50));
      secondPage.complete(List.generate(20, (i) => ncmTrack(51 + i)));
      await moreFuture;
      expect(h.controller.searchNeteaseTracks.length, 70);
      expect(h.controller.searchHasMore, isFalse);
      expect(h.controller.searchLoading, isFalse);

      final callsBefore = h.fake.searchNeteaseCalls.length;
      await h.controller.loadMoreNeteaseSearch();
      expect(h.fake.searchNeteaseCalls.length, callsBefore);

      await h.controller.searchNetease('   ');
      expect(h.controller.searchQuery, '');
      expect(h.controller.searchNeteaseTracks, isEmpty);
      expect(h.controller.searchHasMore, isFalse);
      expect(h.controller.searchLoading, isFalse);
      expect(h.controller.searchError, '');
    });

    test('关键词切换丢弃旧响应；加载更多失败保留结果；首次失败清空结果', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final gateA = Completer<List<Track>>();
      final gateB = Completer<List<Track>>();
      h.fake.onSearchNetease = (keywords, offset) {
        return keywords == 'A' ? gateA.future : gateB.future;
      };

      final searchA = h.controller.searchNetease('A');
      final searchB = h.controller.searchNetease('B');
      expect(h.controller.searchQuery, 'B');
      expect(h.controller.searchNeteaseTracks, isEmpty);
      expect(h.controller.searchLoading, isTrue);

      gateA.complete([ncmTrack(1)]);
      await searchA;
      expect(h.controller.searchQuery, 'B');
      expect(h.controller.searchNeteaseTracks, isEmpty);
      expect(h.controller.searchLoading, isTrue);

      final trackB = ncmTrack(2);
      gateB.complete([trackB]);
      await searchB;
      expect(h.controller.searchQuery, 'B');
      expect(h.controller.searchNeteaseTracks, [trackB]);
      expect(h.controller.searchLoading, isFalse);

      var call = 0;
      h.fake.onSearchNetease = (keywords, offset) async {
        call++;
        if (offset == 0) {
          return List.generate(50, (i) => ncmTrack(10 + i));
        }
        throw const CoreException('page failed');
      };
      await h.controller.searchNetease('C');
      expect(h.controller.searchNeteaseTracks.length, 50);
      expect(call, 1);
      await h.controller.loadMoreNeteaseSearch();
      expect(h.controller.searchNeteaseTracks.length, 50);
      expect(h.controller.searchError, 'page failed');
      expect(h.controller.searchLoading, isFalse);
      expect(h.controller.searchHasMore, isTrue);

      h.fake.onSearchNetease = (keywords, offset) async =>
          throw const CoreException('search down');
      await h.controller.searchNetease('D');
      expect(h.controller.searchQuery, 'D');
      expect(h.controller.searchNeteaseTracks, isEmpty);
      expect(h.controller.searchHasMore, isFalse);
      expect(h.controller.searchError, 'search down');
      expect(h.controller.searchLoading, isFalse);

      final clearGate = Completer<List<Track>>();
      h.fake.onSearchNetease = (keywords, offset) => clearGate.future;
      final pending = h.controller.searchNetease('E');
      h.controller.clearSearch();
      expect(h.controller.searchQuery, '');
      expect(h.controller.searchLoading, isFalse);
      clearGate.complete([ncmTrack(999)]);
      await pending;
      expect(h.controller.searchQuery, '');
      expect(h.controller.searchNeteaseTracks, isEmpty);
    });
  });

  group('缓存与富化', () {
    test('refreshCacheStats 更新统计；clearCache 清理歌单/曲目并保留本地与每日', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final cachedLocal = localEntry(localTrack('LocalKeep'));
      final localList = localPlaylist('pl-keep', '本地保留');
      final daily = [ncmTrack(1)];
      final p1 = playlist(1, trackCount: 1);
      h.fake.localCachedTracks = [cachedLocal];
      h.fake.localPlaylists = [localList];
      h.fake.dailyTracks = daily;
      h.fake.myPlaylists = [p1];
      h.fake.playlistTracks[p1.id] = [ncmTrack(2)];
      await h.controller.init();
      await h.controller.loadDailyRecommend();
      await h.controller.loadMyPlaylists();
      await h.controller.loadPlaylistTracks(p1);
      await pump();

      const stats1 = CacheStats(
        totalBytes: 4096,
        metaBytes: 1024,
        audioBytes: 3072,
        audioFiles: 3,
      );
      h.fake.cacheStats = stats1;
      await h.controller.refreshCacheStats();
      expect(h.controller.cacheStats, stats1);

      // 清空前的在途列表 / 曲目请求，清空成功后晚到响应不得回填。
      final lateListGate = Completer<CacheHit<List<Playlist>>>();
      final lateTrackGate = Completer<CacheHit<List<Track>>>();
      h.fake.onLoadMyPlaylists = (refresh) => lateListGate.future;
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) =>
          lateTrackGate.future;
      final lateList = h.controller.loadMyPlaylists(refresh: true);
      final lateTrack = h.controller.loadPlaylistTracks(p1, refresh: true);

      final clearGate = Completer<CacheStats>();
      h.fake.onClearCache = () => clearGate.future;
      final clearFuture = h.controller.clearCache();
      expect(h.controller.cacheBusy, isTrue);
      expect(h.controller.cacheStats, stats1);
      expect(h.controller.playlists, [p1]);

      const clearedStats = CacheStats(
        totalBytes: 0,
        metaBytes: 0,
        audioBytes: 0,
        audioFiles: 0,
      );
      clearGate.complete(clearedStats);
      final result = await clearFuture;

      expect(result, clearedStats);
      expect(h.controller.cacheBusy, isFalse);
      expect(h.controller.cacheStats, clearedStats);
      expect(h.controller.playlists, isEmpty);
      expect(h.controller.playlistsFromCache, isFalse);
      expect(h.controller.playlistTracksState(p1.id).tracks, isEmpty);
      expect(h.clearLyricCalls, 1);
      expect(h.controller.dailyTracks, daily);
      expect(h.controller.localTracks, [cachedLocal]);
      expect(h.controller.localPlaylists, [localList]);

      lateListGate.complete(CacheHit(data: [p1], fromCache: false, ageSecs: 0));
      lateTrackGate.complete(
        CacheHit(data: [ncmTrack(9)], fromCache: false, ageSecs: 0),
      );
      await lateList;
      await lateTrack;
      await pump();
      expect(h.controller.playlists, isEmpty);
      expect(h.controller.playlistTracksState(p1.id).tracks, isEmpty);
    });

    test('clearCache 失败保持原状态并抛出异常', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final p1 = playlist(1, trackCount: 1);
      final tracks = [ncmTrack(2)];
      h.fake.myPlaylists = [p1];
      h.fake.playlistTracks[p1.id] = tracks;
      await h.controller.loadMyPlaylists();
      await h.controller.loadPlaylistTracks(p1);
      await pump();

      const stats = CacheStats(
        totalBytes: 100,
        metaBytes: 40,
        audioBytes: 60,
        audioFiles: 1,
      );
      h.fake.cacheStats = stats;
      await h.controller.refreshCacheStats();

      h.fake.onClearCache = () async =>
          throw const CoreException('clear failed');
      await expectLater(
        h.controller.clearCache(),
        throwsA(isA<CoreException>()),
      );

      expect(h.controller.cacheBusy, isFalse);
      expect(h.controller.cacheStats, stats);
      expect(h.controller.playlists, [p1]);
      expect(h.controller.playlistTracksState(p1.id).tracks, tracks);
      expect(h.clearLyricCalls, 0);
    });

    test('enrichTracks 透传核心能力', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final track = ncmTrack(1);
      h.fake.onEnrichTracks = (tracks) async => [localEntry(track)];
      final result = await h.controller.enrichTracks([track]);
      expect(result.single.track, track);
      expect(h.fake.enrichTracksCalls, 1);
    });
  });

  group('并发竞态边界', () {
    test('排队等待期间登出或切换账号时歌单增删改取消且不调用核心', () async {
      for (final nextProfile in <Profile?>[
        null,
        const Profile(userId: 2, nickname: '乙'),
      ]) {
        final h = _Harness(
          initialProfile: const Profile(userId: 1, nickname: '甲'),
        );
        addTearDown(h.dispose);
        final blockerGate = Completer<int>();
        h.fake.onCreateNeteasePlaylist = (name) {
          if (name == '阻塞操作') return blockerGate.future;
          throw StateError('不应调用核心创建：$name');
        };
        h.fake.onDeleteNeteasePlaylist = (id) async {
          fail('登出/切换后不应调用核心删除');
        };
        h.fake.onSetNeteasePlaylistSubscribed = (id, subscribed) async {
          fail('登出/切换后不应调用核心订阅');
        };

        final blocker = h.controller.createNeteasePlaylist('阻塞操作');
        await pump();
        final matcher = throwsA(
          isA<CoreException>().having(
            (error) => error.message,
            'message',
            '登录状态已变化，操作已取消',
          ),
        );
        final queued = <Future<void>>[
          expectLater(h.controller.createNeteasePlaylist('排队创建'), matcher),
          expectLater(h.controller.deleteNeteasePlaylist(5), matcher),
          expectLater(
            h.controller.setNeteasePlaylistSubscribed(6, subscribed: false),
            matcher,
          ),
          expectLater(
            h.controller.setNeteasePlaylistSubscribed(6, subscribed: true),
            matcher,
          ),
        ];

        h.switchProfile(nextProfile);
        blockerGate.complete(9001);
        expect(await blocker, 9001);
        await Future.wait(queued);

        expect(h.fake.createNeteasePlaylistCalls, ['阻塞操作']);
        expect(h.fake.deleteNeteasePlaylistCalls, isEmpty);
        expect(h.fake.setNeteasePlaylistSubscribedCalls, isEmpty);
        expect(h.fake.loadMyPlaylistsCalls, isEmpty);
      }
    });

    test('扫码 803 收尾期间登出取消加载，新扫码不复用旧 Future', () async {
      final h = _Harness(
        initialProfile: const Profile(userId: 1, nickname: '甲'),
      );
      addTearDown(h.dispose);
      final refreshGates = <Completer<void>>[
        Completer<void>(),
        Completer<void>(),
      ];
      var refreshCall = 0;
      h.onRefreshProfile = () {
        final index = refreshCall++;
        return refreshGates[index].future;
      };
      h.fake.qrCheckCode = 803;

      final first = h.controller.checkQrLogin('first');
      await pump();
      expect(h.refreshProfileCalls, 1);

      h.switchProfile(null);

      final second = h.controller.checkQrLogin('second');
      await pump();
      expect(h.refreshProfileCalls, 2);
      expect(h.fake.loginQrCheckCalls, ['first', 'second']);

      refreshGates[0].complete();
      expect(await first, 803);
      expect(h.fake.loadDailyRecommendCalls, 0);
      expect(h.fake.loadMyPlaylistsCalls, isEmpty);

      refreshGates[1].complete();
      expect(await second, 803);
      expect(h.fake.loadDailyRecommendCalls, 1);
      expect(h.fake.loadMyPlaylistsCalls, [true]);
    });

    test('扫码 803 收尾中从 null 登录到新账号不会作废本次收尾', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final refreshGate = Completer<void>();
      h.onRefreshProfile = () async {
        await refreshGate.future;
        h.profile = const Profile(userId: 7, nickname: '新用户');
        h.sessionTick.value++;
      };
      h.fake.qrCheckCode = 803;

      final future = h.controller.checkQrLogin('login');
      await pump();
      expect(h.refreshProfileCalls, 1);

      refreshGate.complete();
      expect(await future, 803);
      expect(h.fake.loadDailyRecommendCalls, 1);
      expect(h.fake.loadMyPlaylistsCalls, [true]);
    });
  });

  group('Android 本地曲库源', () {
    test('init 静默查询且不读桌面缓存，保留本地歌单与目录映射', () async {
      final source = FakeAndroidLocalSource();
      final item = androidLocalItem(
        uri: 'content://media/external/audio/media/1',
        title: '安卓第一首',
        folder: 'Music/专辑',
        albumId: 7,
      );
      source.onQuery = (requestPermission) async {
        expect(requestPermission, isFalse);
        return AndroidLocalQuery(
          items: <AndroidLocalTrack>[item],
          needsPermission: false,
        );
      };
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);
      h.fake.localPlaylists = <LocalPlaylist>[localPlaylist('pl-a', '安卓歌单')];

      await h.controller.init();
      await pump();

      expect(h.controller.usesAndroidLocalSource, isTrue);
      expect(h.fake.loadLocalCachedCalls, 0);
      expect(h.fake.loadLocalPlaylistsCalls, 1);
      expect(source.queryCalls, <bool>[false]);
      expect(h.controller.localReady, isTrue);
      expect(h.controller.localNeedsPermission, isFalse);
      expect(h.controller.localTracks.single.track.id, item.track.id);
      expect(
        h.controller.localFolderOf(h.controller.localTracks.single),
        'Music/专辑',
      );
      expect(h.fake.enrichTracksCalls, 1);
      expect(h.controller.localPlaylists.single.name, '安卓歌单');
    });

    test('init 不等待静默查询即可立即完成并标记 localReady', () async {
      final source = FakeAndroidLocalSource();
      final queryGate = Completer<AndroidLocalQuery>();
      source.onQuery = (_) => queryGate.future;
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);
      h.fake.localPlaylists = <LocalPlaylist>[
        localPlaylist('pl-first', '首帧歌单'),
      ];

      await h.controller.init().timeout(const Duration(milliseconds: 500));

      expect(h.controller.localReady, isTrue);
      expect(h.controller.localScanning, isFalse);
      expect(h.controller.localTracks, isEmpty);
      expect(source.queryCalls, <bool>[false]);
      expect(queryGate.isCompleted, isFalse);
      expect(h.fake.loadLocalCachedCalls, 0);
      expect(h.fake.loadLocalPlaylistsCalls, 1);
      expect(h.controller.localPlaylistsLoaded, isTrue);
      expect(h.controller.localPlaylists.single.name, '首帧歌单');

      queryGate.complete(
        const AndroidLocalQuery(
          items: <AndroidLocalTrack>[],
          needsPermission: false,
        ),
      );
      await pump();
    });

    test('localFolderOf 缺少映射或映射为空时回退路径目录', () async {
      final source = FakeAndroidLocalSource();
      final item = androidLocalItem(
        uri: 'content://media/external/audio/media/1',
        title: 'A',
        folder: '',
        path: '/music/sub/a.mp3',
      );
      source.onQuery = (_) async => AndroidLocalQuery(
        items: <AndroidLocalTrack>[item],
        needsPermission: false,
      );
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);

      await h.controller.init();
      await pump();

      expect(
        h.controller.localFolderOf(h.controller.localTracks.single),
        '/music/sub',
      );
      final detached = localEntry(
        Track(
          id: 'local:/other/b.mp3',
          source: TrackSource.local,
          title: 'B',
          artists: const <String>[],
          album: '',
          durationMs: 1000,
          path: '/other/b.mp3',
        ),
      );
      expect(h.controller.localFolderOf(detached), '/other');
    });

    test('静默查询发现未授权，手动 scanLocal 请求权限；拒绝时保留旧列表并提示', () async {
      final source = FakeAndroidLocalSource();
      final manualGate = Completer<AndroidLocalQuery>();
      var call = 0;
      source.onQuery = (_) {
        call++;
        if (call == 1) {
          return Future<AndroidLocalQuery>.value(
            const AndroidLocalQuery(
              items: <AndroidLocalTrack>[],
              needsPermission: true,
            ),
          );
        }
        return manualGate.future;
      };
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);

      await h.controller.init();
      await pump();

      expect(source.queryCalls, <bool>[false]);
      expect(h.controller.localReady, isTrue);
      expect(h.controller.localNeedsPermission, isTrue);
      expect(h.controller.localError, '');
      expect(h.controller.localTracks, isEmpty);

      final manualFuture = h.controller.scanLocal();
      expect(source.queryCalls, <bool>[false, true]);
      expect(h.controller.localScanning, isTrue);
      expect(h.controller.localError, '');

      final item = androidLocalItem(
        uri: 'content://media/external/audio/media/2',
        title: '授权后',
        cover: '/cache/ok.jpg',
      );
      manualGate.complete(
        AndroidLocalQuery(
          items: <AndroidLocalTrack>[item],
          needsPermission: false,
        ),
      );
      await manualFuture;

      expect(h.controller.localScanning, isFalse);
      expect(h.controller.localNeedsPermission, isFalse);
      expect(h.controller.localError, '');
      expect(h.controller.localTracks.single.track.title, '授权后');

      source.onQuery = (_) async => const AndroidLocalQuery(
        items: <AndroidLocalTrack>[],
        needsPermission: true,
      );
      await h.controller.scanLocal();

      expect(h.controller.localTracks.single.track.title, '授权后');
      expect(h.controller.localNeedsPermission, isTrue);
      expect(h.controller.localError, '未授予音频读取权限');
      expect(h.controller.localScanning, isFalse);
    });

    test('忽略 Rust libraryUpdates，文件夹同步在 Android 模式下不执行', () async {
      final source = FakeAndroidLocalSource();
      final item = androidLocalItem(
        uri: 'content://media/external/audio/media/1',
        title: 'A',
        cover: '/cache/a.jpg',
      );
      source.onQuery = (_) async => AndroidLocalQuery(
        items: <AndroidLocalTrack>[item],
        needsPermission: false,
      );
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);

      await h.controller.init();
      await pump();
      h.updates.add(
        const LibraryUpdate(libraryChanged: true, lyricsChanged: <String>[]),
      );
      await pump();

      expect(h.fake.loadLocalCachedCalls, 0);
      expect(source.queryCalls, <bool>[false]);

      await h.controller.syncLocalAfterFoldersChanged(hasFolders: true);

      expect(h.fake.loadLocalCachedCalls, 0);
      expect(h.fake.scanLocalCalls, 0);
      expect(source.queryCalls, <bool>[false]);
      expect(h.controller.localTracks.single.track.id, item.track.id);
    });

    test('enrichTracks 失败时用 normalizeSearch 兜底，不阻断曲库提交', () async {
      final source = FakeAndroidLocalSource();
      final item = androidLocalItem(
        uri: 'content://media/external/audio/media/1',
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        cover: '/cache/qingtian.jpg',
      );
      source.onQuery = (_) async => AndroidLocalQuery(
        items: <AndroidLocalTrack>[item],
        needsPermission: false,
      );
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);
      h.fake.onEnrichTracks = (_) async =>
          throw const CoreException('enrich failed');

      await h.controller.scanLocal();

      final local = h.controller.localTracks.single;
      expect(local.track.title, '晴天');
      expect(local.searchKey, '晴天 周杰伦 叶惠美');
      expect(local.sortKey, '晴天');
      expect(local.artistKeys, <String>['周杰伦']);
      expect(h.controller.localError, '');
      expect(h.controller.localNeedsPermission, isFalse);
      expect(h.controller.localReady, isTrue);
    });

    test('Changes 变更在空闲时触发静默扫描，扫描中合并为一次尾随静默扫描', () async {
      final source = FakeAndroidLocalSource();
      final firstGate = Completer<AndroidLocalQuery>();
      var call = 0;
      source.onQuery = (_) {
        call++;
        if (call == 1) return firstGate.future;
        return Future<AndroidLocalQuery>.value(
          AndroidLocalQuery(
            items: <AndroidLocalTrack>[
              androidLocalItem(
                uri: 'content://media/external/audio/media/2',
                title: '新曲目',
                cover: '/cache/new.jpg',
              ),
            ],
            needsPermission: false,
          ),
        );
      };
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);

      source.emitChange();
      await pump();
      expect(source.queryCalls, <bool>[false]);
      expect(h.controller.localScanning, isFalse);

      source.emitChange();
      source.emitChange();
      await pump();
      expect(source.queryCalls, <bool>[false]);

      firstGate.complete(
        AndroidLocalQuery(
          items: <AndroidLocalTrack>[
            androidLocalItem(
              uri: 'content://media/external/audio/media/1',
              title: '旧曲目',
              cover: '/cache/old.jpg',
            ),
          ],
          needsPermission: false,
        ),
      );
      await pump();
      await pump();

      expect(source.queryCalls, <bool>[false, false]);
      expect(h.controller.localTracks.single.track.title, '新曲目');
      expect(h.controller.localScanning, isFalse);
    });

    test('静默 inflight 被手动扫描升级，等待完成后请求权限并完成手动结果', () async {
      final source = FakeAndroidLocalSource();
      final quietGate = Completer<AndroidLocalQuery>();
      final manualGate = Completer<AndroidLocalQuery>();
      var call = 0;
      source.onQuery = (_) {
        call++;
        if (call == 1) return quietGate.future;
        return manualGate.future;
      };
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);

      final quietFuture = h.controller.scanLocal(
        quiet: true,
        requestPermission: false,
      );
      final quietFuture2 = h.controller.scanLocal(
        quiet: true,
        requestPermission: false,
      );
      expect(identical(quietFuture, quietFuture2), isTrue);
      expect(source.queryCalls, <bool>[false]);

      final manualFuture = h.controller.scanLocal();
      expect(h.controller.localScanning, isTrue);

      quietGate.complete(
        const AndroidLocalQuery(
          items: <AndroidLocalTrack>[],
          needsPermission: true,
        ),
      );
      await pump();
      expect(source.queryCalls, <bool>[false, true]);
      expect(h.controller.localNeedsPermission, isTrue);
      expect(h.controller.localScanning, isTrue);

      final item = androidLocalItem(
        uri: 'content://media/external/audio/media/3',
        title: '升级授权后',
        cover: '/cache/upgraded.jpg',
      );
      manualGate.complete(
        AndroidLocalQuery(
          items: <AndroidLocalTrack>[item],
          needsPermission: false,
        ),
      );
      await Future.wait<void>([quietFuture, manualFuture]);

      expect(h.controller.localTracks.single.track.title, '升级授权后');
      expect(h.controller.localNeedsPermission, isFalse);
      expect(h.controller.localScanning, isFalse);
    });

    test('封面后台回填只替换 cover 且不重算富化键；已有本地封面不触发加载', () async {
      final source = FakeAndroidLocalSource();
      final coverGate = Completer<Map<int, String>>();
      source.onLoadAlbumCovers = () => coverGate.future;
      source.onQuery = (_) async => AndroidLocalQuery(
        items: <AndroidLocalTrack>[
          androidLocalItem(
            uri: 'content://media/external/audio/media/1',
            title: 'A',
            albumId: 1,
            cover: 'content://media/external/audio/albumart/1',
          ),
          androidLocalItem(
            uri: 'content://media/external/audio/media/2',
            title: 'B',
            albumId: 2,
            cover: null,
          ),
          androidLocalItem(
            uri: 'content://media/external/audio/media/3',
            title: 'C',
            albumId: 3,
            cover: '/cache/c3.jpg',
          ),
        ],
        needsPermission: false,
      );
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);
      h.fake.onEnrichTracks = (tracks) async => <LocalTrack>[
        for (var i = 0; i < tracks.length; i++)
          LocalTrack(
            track: tracks[i],
            searchKey: 'custom-search-$i',
            sortKey: 'custom-sort-$i',
            artistKeys: <String>['custom-artist-$i'],
          ),
      ];

      await h.controller.scanLocal();
      expect(source.loadAlbumCoversCalls, 1);

      var notifications = 0;
      h.controller.addListener(() => notifications++);
      coverGate.complete(<int, String>{
        1: '/cache/a1.jpg',
        2: '/cache/a2.jpg',
        3: '/cache/c3.jpg',
      });
      await pump();

      final tracks = h.controller.localTracks;
      expect(tracks[0].track.cover, '/cache/a1.jpg');
      expect(tracks[1].track.cover, '/cache/a2.jpg');
      expect(tracks[2].track.cover, '/cache/c3.jpg');
      for (var i = 0; i < tracks.length; i++) {
        expect(tracks[i].searchKey, 'custom-search-$i');
        expect(tracks[i].sortKey, 'custom-sort-$i');
        expect(tracks[i].artistKeys, <String>['custom-artist-$i']);
      }
      expect(notifications, 1);

      source.onQuery = (_) async => AndroidLocalQuery(
        items: <AndroidLocalTrack>[
          androidLocalItem(
            uri: 'content://media/external/audio/media/9',
            title: '已有封面',
            albumId: 9,
            cover: '/cache/d9.jpg',
          ),
        ],
        needsPermission: false,
      );
      await h.controller.scanLocal();
      expect(source.loadAlbumCoversCalls, 1);
    });

    test('旧扫描的封面回填晚到不会覆盖新扫描结果，封面异常静默忽略', () async {
      final source = FakeAndroidLocalSource();
      final staleGate = Completer<Map<int, String>>();
      final freshGate = Completer<Map<int, String>>();
      var coverCall = 0;
      source.onLoadAlbumCovers = () {
        coverCall++;
        return coverCall == 1 ? staleGate.future : freshGate.future;
      };
      var queryCall = 0;
      source.onQuery = (_) async {
        queryCall++;
        if (queryCall == 1) {
          return AndroidLocalQuery(
            items: <AndroidLocalTrack>[
              androidLocalItem(
                uri: 'content://media/external/audio/media/1',
                title: '旧扫描',
                albumId: 7,
                cover: 'content://art/7',
              ),
            ],
            needsPermission: false,
          );
        }
        return AndroidLocalQuery(
          items: <AndroidLocalTrack>[
            androidLocalItem(
              uri: 'content://media/external/audio/media/2',
              title: '新扫描',
              albumId: 7,
              cover: 'content://art/7',
            ),
          ],
          needsPermission: false,
        );
      };
      final h = _Harness(androidLocalSource: source);
      addTearDown(h.dispose);

      await h.controller.scanLocal();
      expect(source.loadAlbumCoversCalls, 1);
      await h.controller.scanLocal();
      expect(source.loadAlbumCoversCalls, 2);

      staleGate.complete(<int, String>{7: '/cache/stale7.jpg'});
      await pump();
      expect(h.controller.localTracks.single.track.title, '新扫描');
      expect(h.controller.localTracks.single.track.cover, 'content://art/7');

      freshGate.complete(<int, String>{7: '/cache/fresh7.jpg'});
      await pump();
      expect(h.controller.localTracks.single.track.cover, '/cache/fresh7.jpg');

      source.onLoadAlbumCovers = () async =>
          throw const CoreException('covers failed');
      source.onQuery = (_) async => AndroidLocalQuery(
        items: <AndroidLocalTrack>[
          androidLocalItem(
            uri: 'content://media/external/audio/media/3',
            title: '异常仍保留曲库',
            albumId: 8,
            cover: 'content://art/8',
          ),
        ],
        needsPermission: false,
      );
      await h.controller.scanLocal();
      await pump();
      expect(h.controller.localTracks.single.track.title, '异常仍保留曲库');
      expect(h.controller.localError, '');
    });
  });

  group('启动与加载性能回归', () {
    test('localGroups 按维度缓存并在曲库更新后失效', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final trackA = localEntry(localTrack('A'));
      final trackB = localEntry(localTrack('B'));
      h.fake.localCachedTracks = [trackA, trackB];
      await h.controller.init();

      final albums1 = h.controller.localGroups(LocalGrouping.album);
      final albums2 = h.controller.localGroups(LocalGrouping.album);
      expect(identical(albums1, albums2), isTrue);
      final artists1 = h.controller.localGroups(LocalGrouping.artist);
      final artists2 = h.controller.localGroups(LocalGrouping.artist);
      expect(identical(artists1, artists2), isTrue);
      expect(
        identical(h.controller.localGroups(LocalGrouping.album), albums1),
        isTrue,
      );

      h.fake.scannedTracks = [trackA];
      await h.controller.scanLocal();
      final albumsAfter = h.controller.localGroups(LocalGrouping.album);
      expect(identical(albumsAfter, albums1), isFalse);
      expect(albumsAfter.single.tracks, [trackA]);
      expect(
        identical(h.controller.localGroups(LocalGrouping.album), albumsAfter),
        isTrue,
      );
    });

    test('歌单曲目并发请求有界（最多 4 并发）且全部最终完成', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final gates = <int, Completer<CacheHit<List<Track>>>>{
        for (var i = 1; i <= 6; i++) i: Completer<CacheHit<List<Track>>>(),
      };
      var active = 0;
      var maxActive = 0;
      h.fake.onLoadPlaylistTracks = (id, refresh, liked, uid) {
        active++;
        if (active > maxActive) maxActive = active;
        return gates[id]!.future.whenComplete(() => active--);
      };

      final playlists = [
        for (var i = 1; i <= 6; i++) playlist(i, trackCount: 1),
      ];
      final futures = [
        for (final p in playlists) h.controller.loadPlaylistTracks(p),
      ];
      await pump();
      expect(maxActive, 4);
      expect(h.fake.loadPlaylistTracksCalls.length, 4);

      gates[1]!.complete(
        CacheHit(data: [ncmTrack(1)], fromCache: false, ageSecs: 0),
      );
      await pump();
      expect(h.fake.loadPlaylistTracksCalls.length, 5);
      expect(maxActive, 4);

      for (var i = 2; i <= 6; i++) {
        if (!gates[i]!.isCompleted) {
          gates[i]!.complete(
            CacheHit(data: [ncmTrack(i)], fromCache: false, ageSecs: 0),
          );
        }
      }
      await Future.wait(futures);
      await pump();
      expect(maxActive, 4);
      for (var i = 1; i <= 6; i++) {
        expect(
          h.controller.playlistTracksState(i).tracks.single.id,
          'ncm:$i',
        );
      }
    });

    test('新拉取歌单列表缺封面不触发二次刷新，缓存命中原有后台刷新仍保留', () async {
      final h = _Harness();
      addTearDown(h.dispose);
      final noCover = Playlist(
        id: 88,
        name: '我喜欢的音乐',
        trackCount: 5,
        isLiked: true,
        owned: true,
        subscribed: false,
        creatorId: 1,
      );
      h.fake.onLoadMyPlaylists = (refresh) async =>
          CacheHit(data: [noCover], fromCache: false, ageSecs: 0);

      await h.controller.loadMyPlaylists();
      await pump();
      expect(h.fake.loadMyPlaylistsCalls, [false]);
      expect(h.controller.playlists.single.cover, isNull);

      final h2 = _Harness();
      addTearDown(h2.dispose);
      h2.fake.onLoadMyPlaylists = (refresh) async => CacheHit(
        data: [noCover],
        fromCache: !refresh,
        ageSecs: refresh ? 0 : 30,
      );
      await h2.controller.loadMyPlaylists();
      await pump();
      await pump();
      expect(h2.fake.loadMyPlaylistsCalls, [false, true]);
      expect(h2.controller.playlists.single.id, 88);
    });
  });
}
