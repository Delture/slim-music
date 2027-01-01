import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/library/android_local_source.dart';
import 'package:slim_music/src/platform/android_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/ui/pages/home_page.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _AndroidUiCoreApi extends FakeCoreApi {
  final StreamController<LibraryUpdate> _updates =
      StreamController<LibraryUpdate>.broadcast();

  @override
  Stream<LibraryUpdate> get libraryUpdates => _updates.stream;

  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!_updates.isClosed) await _updates.close();
  }
}

class _FakeAndroidBridge implements AndroidBridge {
  int moveToBackCalls = 0;
  final List<({String background, bool light})> systemBarCalls = [];
  bool granted = false;
  List<AndroidAudioTrack> audioTracks = const [];

  final StreamController<SystemMediaEvent> _media =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<void> _library = StreamController<void>.broadcast();
  final StreamController<String> _install = StreamController<String>.broadcast();

  @override
  Future<void> connect() async {}

  @override
  Stream<SystemMediaEvent> get mediaEvents => _media.stream;

  @override
  Stream<void> get libraryChanges => _library.stream;

  @override
  Stream<String> get apkInstallEvents => _install.stream;

  @override
  Future<bool> hasAudioPermission() async => granted;

  @override
  Future<bool> requestAudioPermission() async {
    granted = true;
    return true;
  }

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<List<AndroidAudioTrack>> queryAudio() async => audioTracks;

  @override
  Future<Map<int, String>> loadAlbumCovers() async => const {};

  @override
  Future<AndroidLrcBytes> readLrc(String uri) async => const AndroidLrcBytes();

  @override
  Future<void> setSystemBarTheme({
    required String background,
    required bool light,
  }) async {
    systemBarCalls.add((background: background, light: light));
  }

  @override
  Future<void> moveToBack() async {
    moveToBackCalls++;
  }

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
      const AndroidInstallResult(state: AndroidInstallState.missing);

  @override
  Future<bool> mediaStart(SystemMediaSnapshot snapshot) async => true;

  @override
  Future<bool> mediaUpdate(SystemMediaSnapshot snapshot) async => true;

  @override
  Future<void> mediaStop() async {}

  @override
  Future<void> close() async {
    await _media.close();
    await _library.close();
    await _install.close();
  }
}

void main() {
  testWidgets('Android 根页面返回键退回后台，有二级页时先回退页面；同步系统栏主题', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final core = _AndroidUiCoreApi()
      ..settings = const Settings(themeAppearance: ThemeAppearance.dark);
    final bridge = _FakeAndroidBridge();
    final source = AndroidLocalLibrarySource(bridge);

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () => AppRuntime.create(
          core: core,
          libraryCore: FakeLibraryCoreApi(),
          audioBackend: FakeAudioBackend(),
          androidBridge: bridge,
          androidLocalSource: source,
          awaitRestore: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 系统栏主题同步为深色背景。
    expect(bridge.systemBarCalls, isNotEmpty);
    expect(bridge.systemBarCalls.last.background, '#1F1F1F');
    expect(bridge.systemBarCalls.last.light, isFalse);

    // 根页面按系统返回键：调用 moveToBack。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(bridge.moveToBackCalls, 1);

    // 进入设置页后按系统返回键：先返回主页，不调用 moveToBack。
    await tester.tap(find.byKey(const Key('topbar-avatar-button')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('设备媒体库'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('设备媒体库'), findsOneWidget);
    expect(find.text('添加目录'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(bridge.moveToBackCalls, 1);
    expect(find.text('设备媒体库'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Android 无权限空态授权后按真实文件夹分组并可进入文件夹详情', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(420, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final core = _AndroidUiCoreApi();
    final bridge = _FakeAndroidBridge()
      ..granted = false
      ..audioTracks = const [
        AndroidAudioTrack(
          uri: 'content://media/external/audio/media/1001',
          title: '晴天',
          artist: '周杰伦',
          album: '叶惠美',
          folder: '/storage/emulated/0/Music/JayChou',
          path: '/storage/emulated/0/Music/JayChou/晴天.flac',
          albumId: 9,
          durationMs: 269000,
        ),
      ];
    final source = AndroidLocalLibrarySource(bridge);

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () => AppRuntime.create(
          core: core,
          libraryCore: FakeLibraryCoreApi(),
          audioBackend: FakeAudioBackend(),
          androidBridge: bridge,
          androidLocalSource: source,
          awaitRestore: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 初始未授权：显示 Android 权限引导，而非桌面添加目录提示。
    expect(find.text('需要音频读取权限'), findsOneWidget);
    expect(find.text('允许访问音频'), findsOneWidget);

    // 点击授权并扫描。
    await tester.ensureVisible(find.text('允许访问音频'));
    await tester.tap(find.text('允许访问音频'));
    await tester.pumpAndSettle();

    // 切换到「文件夹」分组，应看到真实目录名 JayChou，点击进入详情页可看到曲目「晴天」。
    await tester.ensureVisible(find.text('文件夹'));
    await tester.tap(find.text('文件夹'));
    await tester.pumpAndSettle();
    expect(find.text('JayChou'), findsOneWidget);

    await tester.ensureVisible(find.text('JayChou'));
    await tester.tap(find.text('JayChou'));
    await tester.pumpAndSettle();
    expect(find.text('晴天'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('Android 悬浮顶栏纳入背景捕获，状态栏高度叠加顶栏 66px 暴露给页面 MediaQuery.padding.top', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(top: 36);
    tester.view.viewPadding = const FakeViewPadding(top: 36);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.resetPadding();
      tester.view.resetViewPadding();
    });

    final core = _AndroidUiCoreApi();
    final bridge = _FakeAndroidBridge();
    final source = AndroidLocalLibrarySource(bridge);

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () => AppRuntime.create(
          core: core,
          libraryCore: FakeLibraryCoreApi(),
          audioBackend: FakeAudioBackend(),
          androidBridge: bridge,
          androidLocalSource: source,
          awaitRestore: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final host = tester.widget<LiquidGlassBackdropHost>(
      find.byType(LiquidGlassBackdropHost),
    );
    expect(
      host.overlays.any(
        (w) => w.key == const Key('workspace-top-bar-overlay'),
      ),
      isTrue,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('route-home')),
        matching: find.byKey(const Key('workspace-top-bar')),
      ),
      findsNothing,
    );
    expect(
      tester.getRect(find.byKey(const Key('workspace-top-bar-overlay'))).top,
      closeTo(36.0, 0.5),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('route-home'))).top,
      closeTo(0.0, 0.5),
    );
    expect(
      MediaQuery.paddingOf(tester.element(find.byType(HomePage))).top,
      closeTo(36.0 + 66.0, 0.5),
    );
    expect(find.byKey(const Key('workspace-ambient-backdrop')), findsOneWidget);

    final searchPillSurface = tester.widget<LiquidGlassSurface>(
      find.descendant(
        of: find.byKey(const Key('topbar-search-pill')),
        matching: find.byType(LiquidGlassSurface),
      ),
    );
    expect(searchPillSurface.variant, LiquidGlassVariant.pill);
    expect(searchPillSurface.elevated, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
