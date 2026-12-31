import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/diagnostics/play_log_service.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/library/library_controller.dart';

import 'library/support/fake_library_core_api.dart';
import 'playback/support/fakes.dart';

class _ShellCoreApi extends FakeCoreApi {
  Profile? mockProfile;
  int localLyricLoads = 0;
  final StreamController<LibraryUpdate> _libraryUpdates =
      StreamController<LibraryUpdate>.broadcast();

  bool get hasLibraryUpdateListener => _libraryUpdates.hasListener;

  Future<void> close() => _libraryUpdates.close();

  @override
  Future<Profile?> loadProfile() async => mockProfile;

  @override
  Future<LyricPayload> loadLocalLyric(String path) async {
    localLyricLoads++;
    return LyricPayload(
      lines: [LyricLine(time: Duration.zero, text: '歌词：$path')],
      raw: '歌词：$path',
    );
  }

  @override
  Stream<LibraryUpdate> get libraryUpdates => _libraryUpdates.stream;
}

class _FailingSettingsCoreApi extends _ShellCoreApi {
  @override
  Future<Settings> loadSettings() async =>
      throw StateError('loadSettings failed');
}

void main() {
  test('AppRuntime 装配后同步初始音量、双向偏好无回环且切歌自动加载歌词', () async {
    final core = _ShellCoreApi()
      ..settings = const Settings(
        volume: 0.65,
        shuffle: true,
        repeat: RepeatMode.all,
      )
      ..session = PlaybackSession(
        queue: [
          localTrack('a', title: '曲目 A'),
          neteaseTrack(101, title: '曲目 B'),
        ],
        order: const [0, 1],
        pos: 0,
        currentTime: const Duration(seconds: 12),
        wasPlaying: false,
      );
    final backend = FakeAudioBackend();
    addTearDown(core.close);

    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: backend,
      awaitRestore: true,
    );
    addTearDown(runtime.dispose);

    expect(runtime.playback.state.volume, closeTo(0.65, 1e-9));
    expect(runtime.playback.state.shuffle, isTrue);
    expect(runtime.playback.state.repeat, RepeatMode.all);
    expect(backend.volumeCalls, [0.65]);
    expect(runtime.playback.state.playing, isFalse);
    expect(runtime.playback.state.position, const Duration(seconds: 12));

    // 播放器改音量：同步到 Session，但不反向重复调用 audioBackend.setVolume。
    await runtime.playback.setVolume(0.4);
    expect(runtime.session.settings.volume, closeTo(0.4, 1e-9));
    expect(backend.volumeCalls, [0.65, 0.4]);

    // 恢复首曲已驱动歌词加载目标指向当前曲目。
    expect(runtime.session.activeLyricTrackId, 'local:a');
  });

  testWidgets('SlimMusicBootstrapApp 外壳可渲染并响应播控切换', (tester) async {
    final core = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '测试用户')
      ..loadSourceHandler = ((id, refresh) async =>
          UrlPlaySource('https://example.com/$id.mp3', fromCache: false))
      ..session = PlaybackSession(
        queue: [neteaseTrack(42, title: '夜曲')],
        order: const [0],
        pos: 0,
        currentTime: Duration.zero,
        wasPlaying: false,
      );
    final backend = FakeAudioBackend();
    final libraryCore = FakeLibraryCoreApi();
    addTearDown(core.close);

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () => AppRuntime.create(
          core: core,
          libraryCore: libraryCore,
          audioBackend: backend,
          awaitRestore: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('测试用户'), findsOneWidget);
    expect(find.textContaining('夜曲'), findsOneWidget);
    expect(find.byTooltip('播放'), findsOneWidget);

    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('暂停'), findsOneWidget);
  });

  test('AppRuntime 非空装配 library/playLog，日志回调连通且清缓存联动歌词缓存', () async {
    final core = _ShellCoreApi();
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();
    addTearDown(core.close);
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: libraryCore,
      audioBackend: backend,
      awaitRestore: true,
    );
    addTearDown(runtime.dispose);

    expect(runtime.libraryCore, same(libraryCore));
    expect(runtime.library, isA<LibraryController>());
    expect(runtime.playLog, isA<PlayLogService>());

    // 播放诊断日志回调已连通：播放器产生日志并刷盘到 LibraryCoreApi。
    await runtime.playback.seek(const Duration(milliseconds: 3200));
    await runtime.playLog.flush();
    expect(libraryCore.appendPlayLogCalls, isNotEmpty);
    expect(libraryCore.playLog, contains('[seek]'));
    expect(libraryCore.playLog, contains('"positionMs":3200'));

    // 清缓存联动 session.clearLyricCache：保留当前显示歌词但作废内存缓存。
    final lyricTrack = localTrack('lyric-cache');
    await runtime.session.loadLyricForTrack(lyricTrack);
    expect(core.localLyricLoads, 1);
    expect(runtime.session.displayedLyric, isNotNull);
    expect(runtime.session.displayedLyricTrackId, lyricTrack.id);

    await runtime.library.clearCache();
    expect(runtime.library.cacheStats, libraryCore.clearedCacheStats);
    expect(runtime.session.displayedLyric, isNotNull);
    expect(runtime.session.displayedLyricTrackId, lyricTrack.id);
    expect(core.localLyricLoads, 1);

    await runtime.session.loadLyricForTrack(lyricTrack);
    expect(core.localLyricLoads, 2);
  });

  test('AppRuntime.dispose 释放资源且不残留监听', () async {
    final core = _ShellCoreApi();
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();
    addTearDown(core.close);
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: libraryCore,
      audioBackend: backend,
      awaitRestore: true,
    );
    expect(core.hasLibraryUpdateListener, isTrue);

    await runtime.playback.seek(const Duration(seconds: 1));
    await runtime.dispose();

    expect(core.disposed, isTrue);
    expect(backend.disposed, isTrue);
    expect(backend.disposeCalls, 1);
    expect(core.hasLibraryUpdateListener, isFalse);
    expect(libraryCore.playLog, contains('[seek]'));
    final appendsAfterDispose = libraryCore.appendPlayLogCalls.length;

    await runtime.dispose();
    expect(backend.disposeCalls, 1);

    runtime.playLog.log('after_dispose', {'id': 1});
    await runtime.playLog.flush();
    expect(libraryCore.appendPlayLogCalls.length, appendsAfterDispose);
  });

  test('AppRuntime 创建后按本地文件夹与登录态后台预热曲库', () async {
    final core = _ShellCoreApi()
      ..settings = const Settings(localFolders: ['/music'])
      ..mockProfile = const Profile(userId: 7, nickname: '测试');
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();
    addTearDown(core.close);
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: libraryCore,
      audioBackend: backend,
      awaitRestore: true,
    );
    addTearDown(runtime.dispose);

    await Future<void>.delayed(Duration.zero);
    expect(libraryCore.scanLocalCalls, 1);
    expect(libraryCore.loadMyPlaylistsCalls, [false]);
    expect(libraryCore.loadDailyRecommendCalls, 1);
  });

  test('AppRuntime.create 初始化失败时清理已创建资源', () async {
    final core = _FailingSettingsCoreApi();
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();
    addTearDown(core.close);

    await expectLater(
      AppRuntime.create(
        core: core,
        libraryCore: libraryCore,
        audioBackend: backend,
        awaitRestore: true,
      ),
      throwsA(isA<StateError>()),
    );

    expect(backend.disposed, isTrue);
    expect(backend.disposeCalls, 1);
    expect(core.hasLibraryUpdateListener, isFalse);
    expect(core.disposed, isFalse);
  });
}
