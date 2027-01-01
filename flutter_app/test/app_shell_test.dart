import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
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

class _GatedSettingsCoreApi extends _ShellCoreApi {
  _GatedSettingsCoreApi(this.gate);

  final Completer<void> gate;

  @override
  Future<Settings> loadSettings() async {
    await gate.future;
    return super.loadSettings();
  }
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

  test('RustLibInitGate 并发多次调用只执行一次 init', () async {
    var initCalls = 0;
    final completer = Completer<void>();
    final gate = RustLibInitGate(
      isInitialized: () => false,
      init: () {
        initCalls++;
        return completer.future;
      },
    );

    final first = gate.ensureInitialized();
    final second = gate.ensureInitialized();
    final third = gate.ensureInitialized();
    expect(initCalls, 1);

    completer.complete();
    await Future.wait<void>([first, second, third]);
    expect(initCalls, 1);
  });

  test('RustLibInitGate 成功后再次调用不重复执行 init', () async {
    var initCalls = 0;
    final gate = RustLibInitGate(
      isInitialized: () => false,
      init: () async {
        initCalls++;
      },
    );

    await gate.ensureInitialized();
    await gate.ensureInitialized();
    await gate.ensureInitialized();
    expect(initCalls, 1);
  });

  test('RustLibInitGate 外部已初始化时直接跳过 init', () async {
    var initCalls = 0;
    final gate = RustLibInitGate(
      isInitialized: () => true,
      init: () async {
        initCalls++;
      },
    );

    await gate.ensureInitialized();
    expect(initCalls, 0);
  });

  test('RustLibInitGate init 失败后清除缓存，重试可成功', () async {
    var initCalls = 0;
    final gate = RustLibInitGate(
      isInitialized: () => false,
      init: () async {
        initCalls++;
        if (initCalls == 1) {
          throw StateError('init failed');
        }
      },
    );

    await expectLater(gate.ensureInitialized(), throwsStateError);
    expect(initCalls, 1);

    await gate.ensureInitialized();
    expect(initCalls, 2);
    await gate.ensureInitialized();
    expect(initCalls, 2);
  });

  testWidgets('Rust 桥初始化成功后后续启动失败，重试不再二次初始化并恢复主壳', (tester) async {
    var rustInitCalls = 0;
    final gate = RustLibInitGate(
      isInitialized: () => false,
      init: () async {
        rustInitCalls++;
      },
    );
    final core = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '重试恢复');
    final backend = FakeAudioBackend();
    addTearDown(core.close);
    var attempts = 0;
    AppRuntime? runtime;

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () async {
          attempts++;
          await gate.ensureInitialized();
          if (attempts == 1) {
            throw StateError('after rust init failed');
          }
          runtime = await AppRuntime.create(
            core: core,
            libraryCore: FakeLibraryCoreApi(),
            audioBackend: backend,
            awaitRestore: true,
          );
          return runtime!;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(attempts, 1);
    expect(rustInitCalls, 1);
    expect(find.textContaining('启动失败'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(rustInitCalls, 1);
    expect(find.text('重试恢复'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    await runtime?.dispose();
  });

  testWidgets('启动等待期仅显示中性灰画布，无转圈与初始化文案（系统深色）', (tester) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    final pending = Completer<AppRuntime>();

    await tester.pumpWidget(
      SlimMusicBootstrapApp(runtimeLoader: () => pending.future),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('正在初始化 SlimMusic 核心…'), findsNothing);
    expect(find.textContaining('正在初始化'), findsNothing);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, const Color(0xFF1F1F1F));
    final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(region.value.statusBarIconBrightness, Brightness.light);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('启动等待期仅显示中性灰画布，无转圈与初始化文案（系统浅色）', (tester) async {
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.light;
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    final pending = Completer<AppRuntime>();

    await tester.pumpWidget(
      SlimMusicBootstrapApp(runtimeLoader: () => pending.future),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('正在初始化 SlimMusic 核心…'), findsNothing);
    expect(find.textContaining('正在初始化'), findsNothing);
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, const Color(0xFFF5F5F7));
    final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
    );
    expect(region.value.statusBarIconBrightness, Brightness.dark);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('启动抛错显示克制错误与重试按钮，点击重试成功进入主壳', (tester) async {
    final core = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '测试用户');
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();
    addTearDown(core.close);
    var attempts = 0;
    AppRuntime? runtime;

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () async {
          attempts++;
          if (attempts == 1) {
            throw StateError('boot failed');
          }
          runtime = await AppRuntime.create(
            core: core,
            libraryCore: libraryCore,
            audioBackend: backend,
            awaitRestore: true,
          );
          return runtime!;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(attempts, 1);
    expect(find.textContaining('启动失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('测试用户'), findsOneWidget);
    expect(find.text('重试'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    await runtime?.dispose();
  });

  testWidgets('旧启动请求晚到成功不覆盖新重试结果，且旧 Runtime 被释放', (tester) async {
    final staleCompleter = Completer<AppRuntime>();
    final liveCore = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '新运行');
    final staleCore = _ShellCoreApi();
    final liveBackend = FakeAudioBackend();
    final staleBackend = FakeAudioBackend();
    addTearDown(liveCore.close);
    addTearDown(staleCore.close);
    AppRuntime? liveRuntime;
    var calls = 0;

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () async {
          calls++;
          if (calls == 1) {
            throw StateError('first failed');
          }
          if (calls == 2) {
            return staleCompleter.future;
          }
          liveRuntime = await AppRuntime.create(
            core: liveCore,
            libraryCore: FakeLibraryCoreApi(),
            audioBackend: liveBackend,
            awaitRestore: true,
          );
          return liveRuntime!;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);

    // 同一帧内连续触发两次重试，模拟旧请求仍在途时新重试已成功。
    final retryButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '重试'),
    );
    retryButton.onPressed!();
    retryButton.onPressed!();
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(find.text('新运行'), findsOneWidget);

    final staleRuntime = await AppRuntime.create(
      core: staleCore,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: staleBackend,
      awaitRestore: true,
    );
    staleCompleter.complete(staleRuntime);
    await tester.pumpAndSettle();

    expect(staleCore.disposed, isTrue);
    expect(staleBackend.disposed, isTrue);
    expect(find.text('新运行'), findsOneWidget);
    expect(find.textContaining('启动失败'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    await liveRuntime?.dispose();
  });

  testWidgets('旧启动请求晚到失败不覆盖新重试成功结果', (tester) async {
    final staleCompleter = Completer<AppRuntime>();
    final liveCore = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '重试成功');
    final liveBackend = FakeAudioBackend();
    addTearDown(liveCore.close);
    AppRuntime? liveRuntime;
    var calls = 0;

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () async {
          calls++;
          if (calls == 1) {
            throw StateError('first failed');
          }
          if (calls == 2) {
            return staleCompleter.future;
          }
          liveRuntime = await AppRuntime.create(
            core: liveCore,
            libraryCore: FakeLibraryCoreApi(),
            audioBackend: liveBackend,
            awaitRestore: true,
          );
          return liveRuntime!;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);

    final retryButton = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '重试'),
    );
    retryButton.onPressed!();
    retryButton.onPressed!();
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(find.text('重试成功'), findsOneWidget);

    staleCompleter.completeError(StateError('stale failed'));
    await tester.pumpAndSettle();

    expect(find.text('重试成功'), findsOneWidget);
    expect(find.textContaining('启动失败'), findsNothing);
    expect(find.text('重试'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    await liveRuntime?.dispose();
  });

  testWidgets('非主题会话通知不重建 MaterialApp，主题按强调色缓存复用', (tester) async {
    final core = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '主题用户')
      ..settings = const Settings(
        themeAppearance: ThemeAppearance.dark,
        accent: AccentId.terracotta,
      );
    final backend = FakeAudioBackend();
    final libraryCore = FakeLibraryCoreApi();
    addTearDown(core.close);
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: libraryCore,
      audioBackend: backend,
      awaitRestore: true,
    );

    await tester.pumpWidget(
      SlimMusicShellApp(runtime: runtime, enableSilentUpdateCheck: false),
    );
    await tester.pumpAndSettle();

    final before = tester.widget<MaterialApp>(find.byType(MaterialApp));
    runtime.session.updatePlaybackPrefs(shuffle: true);
    await tester.pump();
    final afterNonTheme = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(identical(before, afterNonTheme), isTrue);
    expect(identical(before.theme, afterNonTheme.theme), isTrue);
    expect(identical(before.darkTheme, afterNonTheme.darkTheme), isTrue);

    final lightFuture = runtime.session.updateAppearance(
      themeAppearance: ThemeAppearance.light,
    );
    await tester.pump();
    await lightFuture;
    final afterMode = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(identical(before.theme, afterMode.theme), isTrue);
    expect(identical(before.darkTheme, afterMode.darkTheme), isTrue);
    expect(afterMode.themeMode, ThemeMode.light);

    final accentFuture = runtime.session.updateAppearance(
      accent: AccentId.red,
    );
    await tester.pump();
    await accentFuture;
    final afterAccent = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(identical(before.theme, afterAccent.theme), isFalse);
    expect(identical(before.darkTheme, afterAccent.darkTheme), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(runtime.dispose());
    await tester.pump(const Duration(seconds: 2));
  });

  test('AppRuntime.create 并行启动本地曲库读取与设置加载', () async {
    final settingsGate = Completer<void>();
    final core = _GatedSettingsCoreApi(settingsGate)
      ..settings = const Settings(localFolders: ['/music'], volume: 0.5);
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();
    addTearDown(core.close);

    final createFuture = AppRuntime.create(
      core: core,
      libraryCore: libraryCore,
      audioBackend: backend,
      awaitRestore: true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(libraryCore.loadLocalCachedCalls, 1);
    expect(libraryCore.loadLocalPlaylistsCalls, 1);

    settingsGate.complete();
    final runtime = await createFuture;
    addTearDown(runtime.dispose);
    expect(runtime.session.settings.volume, closeTo(0.5, 1e-9));
  });
}
