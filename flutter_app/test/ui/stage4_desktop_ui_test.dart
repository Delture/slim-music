import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/desktop_update_installer.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/platform/update_service.dart';
import 'package:slim_music/src/ui/pages/home_page.dart';
import 'package:slim_music/src/ui/widgets/desktop_window_chrome.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _DesktopUiCoreApi extends FakeCoreApi {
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

class _FakeDesktopBridge implements DesktopBridge {
  final StreamController<SystemMediaEvent> _media =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<bool> _maximized = StreamController<bool>.broadcast();

  bool maximized = false;
  int minimizeCalls = 0;
  int toggleMaximizeCalls = 0;
  int hideToTrayCalls = 0;
  int startDraggingCalls = 0;
  int closeCalls = 0;
  final List<String> openedUrls = [];

  Future<String?> Function()? onPickFolder;

  @override
  Stream<SystemMediaEvent> get mediaEvents => _media.stream;

  @override
  Stream<bool> get maximizedChanges => _maximized.stream;

  void emitMaximized(bool value) {
    maximized = value;
    if (!_maximized.isClosed) _maximized.add(value);
  }

  @override
  Future<void> connect() async {}

  @override
  Future<String> getAppVersion() async => '2.0.0-dev.1';

  @override
  Future<String?> pickFolder() async {
    final handler = onPickFolder;
    if (handler != null) return handler();
    return null;
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    openedUrls.add(url);
    return true;
  }

  @override
  Future<void> mediaUpdate(SystemMediaSnapshot snapshot) async {}

  @override
  Future<void> mediaClear() async {}

  @override
  Future<void> startDragging() async {
    startDraggingCalls++;
  }

  @override
  Future<void> minimize() async {
    minimizeCalls++;
  }

  @override
  Future<void> toggleMaximize() async {
    toggleMaximizeCalls++;
    emitMaximized(!maximized);
  }

  @override
  Future<bool> isMaximized() async => maximized;

  @override
  Future<void> hideToTray() async {
    hideToTrayCalls++;
  }

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> quitApp() async {}

  @override
  Future<void> close() async {
    closeCalls++;
    await _media.close();
    await _maximized.close();
  }
}

class _StaticUpdateFetcher implements UpdateFetcher {
  _StaticUpdateFetcher(this.payload);

  final Map<String, Object?> payload;
  bool closed = false;

  @override
  Future<UpdateHttpResponse> fetch(Uri uri, {required Duration timeout}) async {
    return UpdateHttpResponse(
      statusCode: 200,
      bodyBytes: utf8.encode(jsonEncode(payload)),
    );
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

void main() {
  testWidgets('Windows 无边框顶栏控制按钮、最大化同步与全屏播放页顶栏保持可用', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final core = _DesktopUiCoreApi()
      ..session = PlaybackSession(
        queue: [localTrack('a', title: '青花瓷')],
        order: const [0],
        pos: 0,
        currentTime: Duration.zero,
        wasPlaying: false,
      );
    final bridge = _FakeDesktopBridge();
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: FakeAudioBackend(),
      desktopBridge: bridge,
      systemMediaBridge: DesktopSystemMediaBridge(bridge),
      awaitRestore: true,
    );

    await tester.pumpWidget(
      SlimMusicShellApp(
        runtime: runtime,
        desktopChromeOverride: DesktopChromeStyle.windows,
        enableSilentUpdateCheck: false,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('desktop-title-bar')), findsOneWidget);
    expect(find.byKey(const Key('windows-window-buttons')), findsOneWidget);

    // 页面顶栏与操作按钮全部位于独立桌面标题栏下方，不与 Windows 三金刚平齐。
    final titleBarRect = tester.getRect(find.byKey(const Key('desktop-title-bar')));
    final topBarOverlay = find.byKey(const Key('workspace-top-bar-overlay'));
    expect(topBarOverlay, findsOneWidget);
    final backdropHost = tester.widget<LiquidGlassBackdropHost>(
      find.byType(LiquidGlassBackdropHost),
    );
    expect(
      backdropHost.overlays.any(
        (w) => w.key == const Key('workspace-top-bar-overlay'),
      ),
      isTrue,
    );
    final topBarRect = tester.getRect(find.byKey(const Key('workspace-top-bar')));
    final avatarRect = tester.getRect(find.byKey(const Key('topbar-avatar-button')));
    expect(tester.getRect(topBarOverlay).top, greaterThanOrEqualTo(titleBarRect.bottom));
    expect(topBarRect.top, greaterThanOrEqualTo(titleBarRect.bottom));
    expect(avatarRect.top, greaterThanOrEqualTo(titleBarRect.bottom));
    expect(
      MediaQuery.paddingOf(tester.element(find.byType(HomePage))).top,
      closeTo(58.0, 0.5),
    );

    await tester.tap(find.byKey(const Key('win-btn-minimize')));
    await tester.tap(find.byKey(const Key('win-btn-maximize')));
    await tester.tap(find.byKey(const Key('win-btn-close')));
    await tester.pumpAndSettle();

    expect(bridge.minimizeCalls, 1);
    expect(bridge.toggleMaximizeCalls, 1);
    expect(bridge.hideToTrayCalls, 1);
    expect(find.byTooltip('向下还原'), findsOneWidget);

    // 独立标题栏拖拽区双击触发最大化/还原。
    final dragAreaCenter = tester.getCenter(
      find.byKey(const Key('desktop-titlebar-drag-area')),
    );
    await tester.tapAt(dragAreaCenter);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(dragAreaCenter);
    await tester.pumpAndSettle();
    expect(bridge.toggleMaximizeCalls, 2);

    // 打开全屏播放页：独立标题栏保留 Windows 窗口按钮，且收起图标位于标题栏下方。
    await tester.tap(find.textContaining('青花瓷').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('now-playing-page')), findsOneWidget);
    final npTitleBar = find.descendant(
      of: find.byKey(const Key('now-playing-page')),
      matching: find.byKey(const Key('desktop-title-bar')),
    );
    expect(npTitleBar, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('now-playing-page')),
        matching: find.byKey(const Key('windows-window-buttons')),
      ),
      findsOneWidget,
    );
    final npCloseRect = tester.getRect(find.byKey(const Key('np-close-button')));
    expect(npCloseRect.top, greaterThanOrEqualTo(tester.getRect(npTitleBar).bottom));

    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(runtime.dispose());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('桌面设置页目录选择区分成功/取消/异常降级，且关于与更新支持检查与打开链接', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final core = _DesktopUiCoreApi();
    final bridge = _FakeDesktopBridge();
    final fetcher = _StaticUpdateFetcher({
      'version': '2.1.0',
      'notes': '支持 macOS / Windows 托盘与系统媒体控制',
      'platforms': {
        'windows-x86_64': {
          'url':
              'https://github.com/Delture/slim-music/releases/download/v2.1.0/SlimMusic_2.1.0_x64-setup.exe',
        },
      },
    });
    final updater = UpdateService(
      platform: UpdatePlatform.windowsX64,
      readCurrentVersion: bridge.getAppVersion,
      fetcher: fetcher,
      desktopBridge: bridge,
    );
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: FakeAudioBackend(),
      desktopBridge: bridge,
      updateService: updater,
      awaitRestore: true,
    );

    await tester.pumpWidget(
      SlimMusicShellApp(
        runtime: runtime,
        desktopChromeOverride: DesktopChromeStyle.macos,
        enableSilentUpdateCheck: false,
      ),
    );
    await tester.pumpAndSettle();

    // macOS 模式不渲染 Windows 窗口按钮。
    expect(find.byKey(const Key('windows-window-buttons')), findsNothing);

    // 主动触发更新检查后，主页顶栏展示轻量更新胶囊，且使用真实液态玻璃而非实心色块。
    await updater.checkUpdate();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('topbar-update-pill')), findsOneWidget);
    expect(find.text('新版本 v2.1.0'), findsOneWidget);
    final updatePillSurface = tester.widget<LiquidGlassSurface>(
      find.byKey(const Key('topbar-update-pill')),
    );
    expect(updatePillSurface.variant, LiquidGlassVariant.pill);
    expect(updatePillSurface.elevated, isTrue);
    expect(updatePillSurface.useBackdropTexture, isTrue);
    expect(updatePillSurface.accentTint, isTrue);

    // 点击顶栏更新胶囊直达设置页。
    await tester.tap(find.text('新版本 v2.1.0'));
    await tester.pumpAndSettle();

    // 1) 原生目录选择取消：静默返回，不弹回退输入框。
    bridge.onPickFolder = () async => null;
    await tester.scrollUntilVisible(
      find.text('添加目录'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('添加目录'));
    await tester.pumpAndSettle();
    expect(find.text('添加本地音乐目录'), findsNothing);

    // 2) 原生目录选择成功：直接写入设置，不弹输入框。
    bridge.onPickFolder = () async => '/Users/delt/Music';
    await tester.tap(find.text('添加目录'));
    await tester.pumpAndSettle();
    expect(runtime.session.settings.localFolders, ['/Users/delt/Music']);
    expect(find.text('添加本地音乐目录'), findsNothing);

    // 3) 原生目录选择器抛异常：自动降级为手动输入对话框。
    bridge.onPickFolder = () async => throw PlatformException(code: 'FAILED');
    await tester.tap(find.text('添加目录'));
    await tester.pumpAndSettle();
    expect(find.text('添加本地音乐目录'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // 4) 滚动至「关于与更新」，点击下载新版本，验证打开受信任下载链接。
    await tester.scrollUntilVisible(
      find.byKey(const Key('settings-install-update-btn')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('支持 macOS / Windows 托盘'), findsOneWidget);
    await tester.tap(find.byKey(const Key('settings-install-update-btn')));
    await tester.pumpAndSettle();
    expect(bridge.openedUrls, [
      'https://github.com/Delture/slim-music/releases/download/v2.1.0/SlimMusic_2.1.0_x64-setup.exe',
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(runtime.dispose());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('桌面设置页展示下载进度、取消与便携版回退按钮', (tester) async {
    tester.view.physicalSize = const Size(1180, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final core = _DesktopUiCoreApi();
    final bridge = _FakeDesktopBridge();
    final fetcher = _StaticUpdateFetcher({
      'version': '2.2.0',
      'notes': '支持桌面端应用内更新',
      'platforms': {
        'windows-x86_64': {
          'url':
              'https://github.com/Delture/slim-music/releases/download/v2.2.0/SlimMusic_2.2.0_x64-setup.exe',
          'signature': 'ZGVtby1zaWc=',
        },
        'windows-x86_64-nsis': {
          'url':
              'https://github.com/Delture/slim-music/releases/download/v2.2.0/SlimMusic_2.2.0_x64-setup.exe',
          'signature': 'ZGVtby1zaWc=',
        },
      },
    });
    final installer = _FakeDesktopInstaller(
      preflightResult: const DesktopUpdatePreflight(
        ok: true,
        code: 'OK',
        message: '受管安装',
      ),
    );
    final downloader = _ControllableArtifactDownloader();
    final updater = UpdateService(
      platform: UpdatePlatform.windowsX64,
      readCurrentVersion: bridge.getAppVersion,
      fetcher: fetcher,
      desktopBridge: bridge,
      desktopInstaller: installer,
      artifactDownloader: downloader,
    );
    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: FakeAudioBackend(),
      desktopBridge: bridge,
      updateService: updater,
      awaitRestore: true,
    );

    await tester.pumpWidget(
      SlimMusicShellApp(
        runtime: runtime,
        desktopChromeOverride: DesktopChromeStyle.windows,
        enableSilentUpdateCheck: false,
      ),
    );
    await tester.pumpAndSettle();

    await updater.checkUpdate();
    await tester.pumpAndSettle();
    await tester.tap(find.text('新版本 v2.2.0'));
    await tester.pumpAndSettle();

    // 1) 滚动到底部，点击「下载并安装」后展示下载进度条与取消按钮
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('下载并安装'), findsOneWidget);

    await tester.tap(find.byKey(const Key('settings-install-update-btn')));
    await tester.pump();
    await tester.pump();
    downloader.emitProgress(50, 100);
    await tester.pump();

    expect(find.byKey(const Key('settings-update-progress')), findsOneWidget);
    expect(find.text('下载进度 50%'), findsOneWidget);
    expect(find.byKey(const Key('settings-cancel-update-btn')), findsOneWidget);

    // 2) 点击取消按钮中止下载并恢复可重试状态
    await tester.tap(find.byKey(const Key('settings-cancel-update-btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('settings-update-progress')), findsNothing);
    expect(find.text('已取消下载'), findsOneWidget);

    // 3) 切换为便携版预检失败：展示提示与「下载安装版」回退按钮并可打开受信任链接
    installer.preflightResult = const DesktopUpdatePreflight(
      ok: false,
      code: 'WINDOWS_PORTABLE',
      message: '便携版不支持应用内更新，请下载安装版',
    );
    await tester.tap(find.byKey(const Key('settings-install-update-btn')));
    await tester.pumpAndSettle();
    expect(find.text('便携版不支持应用内更新，请下载安装版'), findsOneWidget);
    expect(find.byKey(const Key('settings-fallback-update-btn')), findsOneWidget);
    expect(find.text('下载安装版'), findsOneWidget);

    await tester.drag(find.byType(ListView).first, const Offset(0, -200));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('settings-fallback-update-btn')));
    await tester.pumpAndSettle();
    expect(bridge.openedUrls, [
      'https://github.com/Delture/slim-music/releases/download/v2.2.0/SlimMusic_2.2.0_x64-setup.exe',
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(runtime.dispose());
    await tester.pump(const Duration(seconds: 2));
  });
}

class _FakeDesktopInstaller implements DesktopUpdateInstaller {
  _FakeDesktopInstaller({required this.preflightResult});

  DesktopUpdatePreflight preflightResult;

  @override
  Future<DesktopUpdatePreflight> preflight() async => preflightResult;

  @override
  Future<DesktopUpdateInstallResult> install({
    required String artifactPath,
    required String signature,
    required String expectedVersion,
  }) async {
    return const DesktopUpdateInstallResult(
      ok: true,
      quitNow: true,
      code: 'WINDOWS_INSTALLER_STARTED',
      message: '已启动安装程序',
    );
  }

  @override
  Future<void> quitForUpdate() async {}
}

class _ControllableArtifactDownloader implements UpdateArtifactDownloader {
  UpdateDownloadProgressCallback? _onProgress;

  void emitProgress(int received, int total) {
    _onProgress?.call(received, total);
  }

  @override
  Future<String> download({
    required Uri url,
    required UpdateDownloadCancelToken cancelToken,
    required UpdateDownloadProgressCallback onProgress,
    int maxBytes = defaultUpdateDownloadMaxBytes,
  }) {
    _onProgress = onProgress;
    final completer = Completer<String>();
    cancelToken.addListener(() {
      if (!completer.isCompleted) {
        completer.completeError(const UpdateDownloadCancelled());
      }
    });
    return completer.future;
  }
}
