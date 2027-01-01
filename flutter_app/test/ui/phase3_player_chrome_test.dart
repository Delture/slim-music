import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/ui/pages/home_page.dart';
import 'package:slim_music/src/ui/widgets/apple_media_icons.dart';
import 'package:slim_music/src/ui/widgets/desktop_window_chrome.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _Phase3CoreApi extends FakeCoreApi {
  final Map<int, LyricPayload> lyrics = {};
  final StreamController<LibraryUpdate> _updates =
      StreamController<LibraryUpdate>.broadcast();

  @override
  Future<LyricPayload> loadNeteaseLyric(int ncmId) async {
    return lyrics[ncmId] ?? const LyricPayload(lines: [], raw: '');
  }

  @override
  Stream<LibraryUpdate> get libraryUpdates => _updates.stream;

  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!_updates.isClosed) await _updates.close();
  }
}

class _StubDesktopBridge implements DesktopBridge {
  final StreamController<SystemMediaEvent> _media =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<bool> _maximized = StreamController<bool>.broadcast();

  @override
  Stream<SystemMediaEvent> get mediaEvents => _media.stream;

  @override
  Stream<bool> get maximizedChanges => _maximized.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<String> getAppVersion() async => '2.0.0';

  @override
  Future<String?> pickFolder() async => null;

  @override
  Future<bool> openExternalUrl(String url) async => true;

  @override
  Future<void> mediaUpdate(SystemMediaSnapshot snapshot) async {}

  @override
  Future<void> mediaClear() async {}

  @override
  Future<void> startDragging() async {}

  @override
  Future<void> minimize() async {}

  @override
  Future<void> toggleMaximize() async {}

  @override
  Future<bool> isMaximized() async => false;

  @override
  Future<void> hideToTray() async {}

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> quitApp() async {}

  @override
  Future<void> close() async {
    await _media.close();
    await _maximized.close();
  }
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<AppRuntime> _mountShell(
  WidgetTester tester, {
  required _Phase3CoreApi core,
  DesktopBridge? desktopBridge,
  DesktopChromeStyle? chromeOverride,
}) async {
  final runtime = await AppRuntime.create(
    core: core,
    libraryCore: FakeLibraryCoreApi(),
    audioBackend: FakeAudioBackend(),
    desktopBridge: desktopBridge,
    awaitRestore: true,
  );
  await tester.pumpWidget(
    SlimMusicShellApp(
      runtime: runtime,
      desktopChromeOverride: chromeOverride,
      enableSilentUpdateCheck: false,
    ),
  );
  await tester.pumpAndSettle();
  return runtime;
}

Future<void> _disposeShell(WidgetTester tester, AppRuntime runtime) async {
  await tester.pumpWidget(const SizedBox.shrink());
  unawaited(runtime.dispose());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('Phase 3.1 桌面窗口标题栏独立分层', () {
    testWidgets('macOS 模式独立承载红绿灯留白，页面顶栏与全屏播放页按钮均位于标题栏下方', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));
      final track = neteaseTrack(101, title: '晴天');
      final core = _Phase3CoreApi()
        ..session = PlaybackSession(
          queue: [track],
          order: const [0],
          pos: 0,
          currentTime: const Duration(seconds: 12),
          wasPlaying: false,
        );
      final runtime = await _mountShell(
        tester,
        core: core,
        desktopBridge: _StubDesktopBridge(),
        chromeOverride: DesktopChromeStyle.macos,
      );

      final titleBar = find.byKey(const Key('desktop-title-bar'));
      expect(titleBar, findsOneWidget);
      expect(find.byKey(const Key('macos-traffic-lights-inset')), findsOneWidget);
      expect(find.byKey(const Key('windows-window-buttons')), findsNothing);

      final titleRect = tester.getRect(titleBar);
      expect(titleRect.height, inInclusiveRange(32.0, 36.0));
      expect(
        tester.getRect(find.byKey(const Key('workspace-top-bar-overlay'))).top,
        greaterThanOrEqualTo(titleRect.bottom),
      );
      expect(
        tester.getRect(find.byKey(const Key('topbar-search-pill'))).top,
        greaterThanOrEqualTo(titleRect.bottom),
      );
      expect(
        tester.getRect(find.byKey(const Key('topbar-avatar-button'))).top,
        greaterThanOrEqualTo(titleRect.bottom),
      );
      expect(
        MediaQuery.paddingOf(tester.element(find.byType(HomePage))).top,
        closeTo(58.0, 0.5),
      );
      final searchPillSurface = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byKey(const Key('topbar-search-pill')),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(searchPillSurface.variant, LiquidGlassVariant.pill);
      expect(searchPillSurface.elevated, isTrue);

      // 进入二级页：返回胶囊同样位于独立标题栏下方
      await tester.tap(find.byKey(const Key('topbar-search-pill')));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const Key('topbar-back-button'))).top,
        greaterThanOrEqualTo(titleRect.bottom),
      );

      // 展开全屏播放页：独立标题栏在顶部，收起纯图标在其下方
      await tester.tap(find.byTooltip('展开全屏播放页'));
      await tester.pumpAndSettle();
      final npTitleBar = find.descendant(
        of: find.byKey(const Key('now-playing-page')),
        matching: find.byKey(const Key('desktop-title-bar')),
      );
      expect(npTitleBar, findsOneWidget);
      expect(
        tester.getRect(find.byKey(const Key('np-close-button'))).top,
        greaterThanOrEqualTo(tester.getRect(npTitleBar).bottom),
      );

      expect(tester.takeException(), isNull);
      await _disposeShell(tester, runtime);
    });

    testWidgets('移动端 / 非桌面不渲染 DesktopTitleBar', (tester) async {
      _setViewport(tester, const Size(390, 844));
      final core = _Phase3CoreApi();
      final runtime = await _mountShell(
        tester,
        core: core,
        chromeOverride: DesktopChromeStyle.none,
      );

      expect(find.byKey(const Key('desktop-title-bar')), findsNothing);
      expect(tester.takeException(), isNull);
      await _disposeShell(tester, runtime);
    });
  });

  group('Phase 3.2 Apple Music 风格悬浮播放栏', () {
    for (final appearance in const [ThemeAppearance.dark, ThemeAppearance.light]) {
      testWidgets('桌面端与移动端全圆角长胶囊、无播放键实体底盘且使用粗实矢量图标（${appearance.name}）', (
        tester,
      ) async {
        final track = neteaseTrack(201, title: '夜曲');
        final core = _Phase3CoreApi()
          ..settings = Settings(themeAppearance: appearance)
          ..session = PlaybackSession(
            queue: [track],
            order: const [0],
            pos: 0,
            currentTime: const Duration(seconds: 20),
            wasPlaying: false,
          );

        // 1) 桌面宽窗
        _setViewport(tester, const Size(1280, 800));
        final desktopRuntime = await _mountShell(tester, core: core);
        final desktopCapsule = find.byKey(const Key('desktop-player-capsule'));
        expect(desktopCapsule, findsOneWidget);
        final desktopRect = tester.getRect(desktopCapsule);
        expect(desktopRect.height, inInclusiveRange(58.0, 60.0));
        expect(desktopRect.width, inInclusiveRange(680.0, 780.0));

        final desktopSurface = tester.widget<LiquidGlassSurface>(
          find.descendant(
            of: desktopCapsule,
            matching: find.byType(LiquidGlassSurface),
          ),
        );
        expect(
          desktopSurface.borderRadius,
          const BorderRadius.all(Radius.circular(999)),
        );
        expect(desktopSurface.variant, LiquidGlassVariant.bar);
        expect(desktopSurface.elevated, isTrue);
        expect(desktopSurface.useBackdropTexture, isTrue);

        // 播放键彻底无实体圆形背景盘，且渲染粗实 Apple 播放图标与双三角切歌图标
        final desktopPlayMaterial = tester.widget<Material>(
          find.descendant(
            of: find.byKey(const Key('player-bar-play-pause')),
            matching: find.byType(Material),
          ),
        );
        expect(desktopPlayMaterial.type, MaterialType.transparency);
        expect(find.byType(ApplePlayIcon), findsOneWidget);
        expect(find.byType(AppleSkipPrevIcon), findsOneWidget);
        expect(find.byType(AppleSkipNextIcon), findsOneWidget);

        expect(tester.takeException(), isNull);
        await _disposeShell(tester, desktopRuntime);

        // 2) 移动端竖屏：全圆角长胶囊，无播放键圆盘
        _setViewport(tester, const Size(390, 844));
        final mobileRuntime = await _mountShell(tester, core: core);
        final mobileBar = find.byKey(const Key('mobile-player-bar'));
        expect(mobileBar, findsOneWidget);
        expect(tester.getRect(mobileBar).height, closeTo(58.0, 0.5));

        final mobileSurface = tester.widget<LiquidGlassSurface>(
          find.descendant(
            of: mobileBar,
            matching: find.byType(LiquidGlassSurface),
          ),
        );
        expect(
          mobileSurface.borderRadius,
          const BorderRadius.all(Radius.circular(999)),
        );
        expect(mobileSurface.variant, LiquidGlassVariant.bar);
        expect(mobileSurface.elevated, isTrue);
        expect(mobileSurface.useBackdropTexture, isTrue);

        final mobilePlayMaterial = tester.widget<Material>(
          find.descendant(
            of: find.byKey(const Key('player-bar-play-pause')),
            matching: find.byType(Material),
          ),
        );
        expect(mobilePlayMaterial.type, MaterialType.transparency);
        expect(find.byType(ApplePlayIcon), findsOneWidget);
        expect(find.byType(AppleSkipNextIcon), findsOneWidget);

        expect(tester.takeException(), isNull);
        await _disposeShell(tester, mobileRuntime);
      });
    }
  });

  group('Phase 3.3 Apple Music 风格沉浸全屏播放页', () {
    testWidgets('桌面端去除两个带字大玻璃按钮、去播放键大圆盘、呈现流光背景与大号粗体歌词', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));
      final track = neteaseTrack(301, title: '七里香');
      final core = _Phase3CoreApi()
        ..session = PlaybackSession(
          queue: [track],
          order: const [0],
          pos: 0,
          currentTime: const Duration(seconds: 10),
          wasPlaying: false,
        );
      core.lyrics[301] = const LyricPayload(
        lines: [
          LyricLine(
            time: Duration(seconds: 5),
            text: '窗外的麻雀 在电线杆上多嘴',
            translation: 'Sparrows outside chirp on the wire',
          ),
          LyricLine(
            time: Duration(seconds: 25),
            text: '你说这一句 很有夏天的感觉',
          ),
        ],
        raw: '',
      );

      final runtime = await _mountShell(tester, core: core);

      await tester.tap(find.byTooltip('展开全屏播放页'));
      await tester.pumpAndSettle();

      final npPage = find.byKey(const Key('now-playing-page'));
      expect(npPage, findsOneWidget);

      // 彻底移除两个带文字的大液态玻璃按钮（“收起”与队列数胶囊）
      expect(
        find.descendant(of: npPage, matching: find.byType(LiquidGlassPillButton)),
        findsNothing,
      );
      expect(find.descendant(of: npPage, matching: find.text('收起')), findsNothing);
      expect(find.byKey(const Key('np-close-button')), findsOneWidget);
      expect(find.byKey(const Key('np-queue-button')), findsOneWidget);

      // 流光氛围背景存在
      expect(find.byKey(const Key('now-playing-ambient-backdrop')), findsOneWidget);

      // 播放/暂停键彻底无 56x56 白色实体大圆盘
      final playBtnMaterial = tester.widget<Material>(
        find.byKey(const Key('now-playing-play-pause')),
      );
      expect(playBtnMaterial.type, MaterialType.transparency);
      expect(
        find.descendant(of: npPage, matching: find.byType(ApplePlayIcon)),
        findsOneWidget,
      );

      // 大号粗体歌词（桌面当前句 >= 30px w800，非当前句 >= 24px w700）与上下 ShaderMask 渐隐
      expect(
        find.descendant(of: npPage, matching: find.byType(ShaderMask)),
        findsOneWidget,
      );
      final activeLyricStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('窗外的麻雀 在电线杆上多嘴'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(activeLyricStyle.fontSize, greaterThanOrEqualTo(30.0));
      expect(activeLyricStyle.fontWeight, FontWeight.w800);

      final inactiveLyricStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('你说这一句 很有夏天的感觉'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(inactiveLyricStyle.fontSize, greaterThanOrEqualTo(24.0));
      expect(inactiveLyricStyle.fontWeight, FontWeight.w700);

      // 点击纯图标队列按钮仍可展开悬浮队列抽屉
      await tester.tap(find.byKey(const Key('np-queue-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('queue-drawer-panel')), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _disposeShell(tester, runtime);
    });

    testWidgets('移动端竖屏使用顶部极细下滑把手与底部极简纯图标工具栏，支持切换大号粗体歌词与收起', (
      tester,
    ) async {
      _setViewport(tester, const Size(390, 844));
      final track = neteaseTrack(302, title: '稻香');
      final core = _Phase3CoreApi()
        ..settings = const Settings(themeAppearance: ThemeAppearance.light)
        ..session = PlaybackSession(
          queue: [track],
          order: const [0],
          pos: 0,
          currentTime: const Duration(seconds: 6),
          wasPlaying: false,
        );
      core.lyrics[302] = const LyricPayload(
        lines: [
          LyricLine(time: Duration(seconds: 2), text: '对这个世界如果你有太多的抱怨'),
          LyricLine(time: Duration(seconds: 18), text: '跌倒了就不敢继续往前走'),
        ],
        raw: '',
      );

      final runtime = await _mountShell(tester, core: core);

      // 点击移动端长胶囊展开全屏播放页
      await tester.tap(find.text('稻香'));
      await tester.pumpAndSettle();

      final npPage = find.byKey(const Key('now-playing-page'));
      expect(npPage, findsOneWidget);
      expect(
        find.descendant(of: npPage, matching: find.byType(LiquidGlassPillButton)),
        findsNothing,
      );
      expect(find.byKey(const Key('np-mobile-drag-handle')), findsOneWidget);
      expect(find.byKey(const Key('np-mobile-lyrics-toggle')), findsOneWidget);
      expect(find.byKey(const Key('np-queue-button')), findsOneWidget);

      // 切换移动端歌词视图：验证大号粗体（>= 24px）与点击跳句
      await tester.tap(find.byKey(const Key('np-mobile-lyrics-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('对这个世界如果你有太多的抱怨'), findsOneWidget);

      final activeMobileStyle = tester
          .widget<AnimatedDefaultTextStyle>(
            find
                .ancestor(
                  of: find.text('对这个世界如果你有太多的抱怨'),
                  matching: find.byType(AnimatedDefaultTextStyle),
                )
                .first,
          )
          .style;
      expect(activeMobileStyle.fontSize, greaterThanOrEqualTo(24.0));
      expect(activeMobileStyle.fontWeight, FontWeight.w800);

      // 点击顶部下滑把手收起全屏播放页
      await tester.tap(find.byKey(const Key('np-mobile-drag-handle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('now-playing-page')), findsNothing);

      expect(tester.takeException(), isNull);
      await _disposeShell(tester, runtime);
    });
  });
}
