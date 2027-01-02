import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/ui/widgets/desktop_window_chrome.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _PopoverCoreApi extends FakeCoreApi {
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

class _PopoverDesktopBridge implements DesktopBridge {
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
  Future<String> getAppVersion() async => '2.1.3';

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

Track _sampleTrack() {
  final base = neteaseTrack(802, title: '稻香');
  return Track(
    id: base.id,
    source: base.source,
    title: base.title,
    artists: base.artists,
    album: '魔杰座',
    durationMs: 223000,
    ncmId: base.ncmId,
  );
}

Future<AppRuntime> _mountAndOpenNowPlaying(
  WidgetTester tester, {
  double initialVolume = 0.8,
  bool mobile = false,
}) async {
  final track = _sampleTrack();
  final core = _PopoverCoreApi()
    ..session = PlaybackSession(
      queue: [track],
      order: const [0],
      pos: 0,
      currentTime: const Duration(seconds: 52),
      wasPlaying: false,
    );
  final bridge = _PopoverDesktopBridge();
  final runtime = await AppRuntime.create(
    core: core,
    libraryCore: FakeLibraryCoreApi(),
    audioBackend: FakeAudioBackend(),
    desktopBridge: bridge,
    systemMediaBridge: DesktopSystemMediaBridge(bridge),
    awaitRestore: true,
  );
  await runtime.playback.setVolume(initialVolume, persist: false);

  await tester.pumpWidget(
    SlimMusicShellApp(
      runtime: runtime,
      desktopChromeOverride: mobile
          ? DesktopChromeStyle.none
          : DesktopChromeStyle.macos,
      enableSilentUpdateCheck: false,
    ),
  );
  await tester.pumpAndSettle();

  if (mobile) {
    await tester.tap(find.text('稻香').first);
  } else {
    await tester.tap(find.byTooltip('展开全屏播放页'));
  }
  await tester.pumpAndSettle();

  expect(find.byKey(const Key('now-playing-page')), findsOneWidget);
  return runtime;
}

Future<void> _disposeRuntime(WidgetTester tester, AppRuntime runtime) async {
  await tester.pumpWidget(const SizedBox.shrink());
  unawaited(runtime.dispose());
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _dragHorizontal(
  WidgetTester tester,
  Offset start,
  double totalDx,
) async {
  final gesture = await tester.startGesture(start);
  final firstStep = totalDx.abs() >= 20.0
      ? (totalDx.isNegative ? -20.0 : 20.0)
      : totalDx;
  final remaining = totalDx - firstStep;
  await gesture.moveBy(Offset(firstStep, 0));
  await tester.pump();
  if (remaining != 0) {
    await gesture.moveBy(Offset(remaining, 0));
    await tester.pump();
  }
  await gesture.up();
  await tester.pump();
}

void main() {
  group('桌面全屏播放页音量收起/展开与左列重排', () {
    testWidgets('默认收起仅显示单喇叭图标，布局沿中轴对称且无空洞', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final runtime = await _mountAndOpenNowPlaying(tester, initialVolume: 0.8);

      final leftRect = tester.getRect(
        find.byKey(const Key('np-desktop-left-column')),
      );
      final coverRect = tester.getRect(
        find.byKey(const Key('np-desktop-cover')),
      );
      final seekRect = tester.getRect(
        find.byKey(const Key('np-seek-bar-track')),
      );
      final controlsRect = tester.getRect(
        find.byKey(const Key('np-desktop-controls-row')),
      );
      final utilityRect = tester.getRect(
        find.byKey(const Key('np-desktop-utility-row')),
      );

      // 默认不展开音量滑块与静音按钮。
      expect(
        find.byKey(const Key('np-desktop-volume-button')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);
      expect(find.byKey(const Key('np-desktop-mute-button')), findsNothing);
      expect(tester.getSize(find.byKey(const Key('np-desktop-volume-reveal'))).width, 0);

      // 封面 / 主进度条 / 主播控共享左列纵向中轴；次级工具组位于顶栏右侧不独占左列行高。
      final closeRect = tester.getRect(
        find.byKey(const Key('np-close-button')),
      );
      expect(coverRect.center.dx, closeTo(leftRect.center.dx, 1.0));
      expect(seekRect.center.dx, closeTo(leftRect.center.dx, 1.0));
      expect(controlsRect.center.dx, closeTo(leftRect.center.dx, 1.0));
      expect(utilityRect.center.dy, closeTo(closeRect.center.dy, 2.0));
      expect(utilityRect.left, greaterThan(640.0));
      expect(utilityRect.right, lessThanOrEqualTo(1280.0));

      // 默认工具组紧凑精炼，不拉伸空洞。
      expect(utilityRect.width, lessThan(120.0));
      expect(utilityRect.width, greaterThan(70.0));
      expect(utilityRect.bottom, lessThanOrEqualTo(coverRect.top + 8.0));

      // 高音量状态图标与 tooltip。
      expect(
        find.descendant(
          of: find.byKey(const Key('np-desktop-volume-button')),
          matching: find.byIcon(Icons.volume_up_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('音量 80% · 展开调节'), findsOneWidget);

      // 无障碍语义包含按钮/展开状态与当前音量数值。
      final handle = tester.ensureSemantics();
      final node = tester.getSemantics(
        find.byKey(const Key('np-desktop-volume-button')),
      );
      expect(node.value, '80%');
      expect(node.flagsCollection.isButton, isTrue);
      expect(node.flagsCollection.isExpanded, Tristate.isFalse);
      handle.dispose();

      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    testWidgets('喇叭图标随静音/低/高音量切换，点击喇叭平滑展开过渡并可拖拽与静音', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final runtime = await _mountAndOpenNowPlaying(tester, initialVolume: 0.8);

      final volumeButton = find.byKey(const Key('np-desktop-volume-button'));
      final revealSlot = find.byKey(const Key('np-desktop-volume-reveal'));

      // 高音量图标。
      expect(
        find.descendant(
          of: volumeButton,
          matching: find.byIcon(Icons.volume_up_rounded),
        ),
        findsOneWidget,
      );

      final collapsedUtilityWidth = tester
          .getRect(find.byKey(const Key('np-desktop-utility-row')))
          .width;
      expect(tester.getSize(revealSlot).width, 0);

      // 点击喇叭：展开动画中间帧应处于收缩中途（0 < width < 完整展开宽度）。
      await tester.tap(volumeButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.byKey(const Key('np-desktop-volume-slider')), findsOneWidget);
      final midExpandWidth = tester.getSize(revealSlot).width;
      expect(midExpandWidth, greaterThan(0.0));
      expect(midExpandWidth, lessThan(140.0));

      final midFade = tester.widget<FadeTransition>(
        find
            .descendant(of: revealSlot, matching: find.byType(FadeTransition))
            .first,
      );
      expect(midFade.opacity.value, greaterThan(0.0));
      expect(midFade.opacity.value, lessThan(1.0));

      // 展开完成。
      await tester.pumpAndSettle();
      final expandedRevealWidth = tester.getSize(revealSlot).width;
      expect(expandedRevealWidth, closeTo(146.0, 0.5));
      expect(expandedRevealWidth, greaterThan(midExpandWidth));

      final expandedUtilityRect = tester.getRect(
        find.byKey(const Key('np-desktop-utility-row')),
      );
      final closeRect = tester.getRect(
        find.byKey(const Key('np-close-button')),
      );
      expect(expandedUtilityRect.width, greaterThan(collapsedUtilityWidth));
      expect(expandedUtilityRect.center.dy, closeTo(closeRect.center.dy, 2.0));
      expect(expandedUtilityRect.right, lessThanOrEqualTo(1280.0));
      expect(find.byKey(const Key('np-desktop-mute-button')), findsOneWidget);
      expect(find.byTooltip('收起音量'), findsOneWidget);
      final expandedSemantics = tester.ensureSemantics();
      expect(
        tester
            .getSemantics(volumeButton)
            .flagsCollection
            .isExpanded,
        Tristate.isTrue,
      );
      expandedSemantics.dispose();

      // 展开后点击滑块 25% 位置并向右拖拽到约 75%。
      final sliderFinder = find.byKey(const Key('np-desktop-volume-slider'));
      final sliderRect = tester.getRect(sliderFinder);
      expect(sliderRect.width, closeTo(104.0, 0.1));
      await tester.tapAt(
        Offset(sliderRect.left + sliderRect.width * 0.25, sliderRect.center.dy),
      );
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(0.25, 0.04));

      await _dragHorizontal(
        tester,
        Offset(sliderRect.left + sliderRect.width * 0.25, sliderRect.center.dy),
        sliderRect.width * 0.50,
      );
      expect(runtime.playback.state.volume, closeTo(0.75, 0.08));

      // 调低到低音量区，喇叭图标切换为低音量图标。
      await tester.tapAt(
        Offset(
          sliderRect.left + sliderRect.width * 0.20,
          sliderRect.center.dy,
        ),
      );
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(0.20, 0.04));
      expect(
        find.descendant(
          of: volumeButton,
          matching: find.byIcon(Icons.volume_down_rounded),
        ),
        findsOneWidget,
      );

      // 点击展开条旁的静音按钮：音量归零且喇叭图标切换为静音，取消静音后恢复调低后的值。
      final muteButton = find.byKey(const Key('np-desktop-mute-button'));
      await tester.tap(muteButton);
      await tester.pump();
      expect(runtime.playback.state.volume, 0.0);
      expect(find.byTooltip('取消静音'), findsOneWidget);
      expect(
        find.descendant(
          of: volumeButton,
          matching: find.byIcon(Icons.volume_off_rounded),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: muteButton,
          matching: find.byIcon(Icons.volume_up_rounded),
        ),
        findsOneWidget,
      );

      await tester.tap(muteButton);
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(0.20, 0.02));
      expect(find.byTooltip('静音'), findsOneWidget);
      expect(
        find.descendant(
          of: volumeButton,
          matching: find.byIcon(Icons.volume_down_rounded),
        ),
        findsOneWidget,
      );

      // 再次点击喇叭图标：平滑收起，中间帧宽度逐步回缩，完全收盘后卸载滑块。
      await tester.tap(volumeButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      final midCollapseWidth = tester.getSize(revealSlot).width;
      expect(midCollapseWidth, greaterThan(0.0));
      expect(midCollapseWidth, lessThan(expandedRevealWidth));

      await tester.pumpAndSettle();
      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);
      expect(find.byKey(const Key('np-desktop-mute-button')), findsNothing);
      expect(tester.getSize(revealSlot).width, 0);
      expect(
        tester
            .getRect(find.byKey(const Key('np-desktop-utility-row')))
            .center
            .dy,
        closeTo(closeRect.center.dy, 2.0),
      );

      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    testWidgets('静音初始状态在收起态清晰可见且可展开恢复', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final runtime = await _mountAndOpenNowPlaying(tester, initialVolume: 0.0);

      final volumeButton = find.byKey(const Key('np-desktop-volume-button'));
      expect(
        find.descendant(
          of: volumeButton,
          matching: find.byIcon(Icons.volume_off_rounded),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('已静音 · 展开音量'), findsOneWidget);

      await tester.tap(volumeButton);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('np-desktop-mute-button')));
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(0.8, 0.01));
      expect(
        find.descendant(
          of: volumeButton,
          matching: find.byIcon(Icons.volume_up_rounded),
        ),
        findsOneWidget,
      );

      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    testWidgets('系统开启 disableAnimations 时点击喇叭立即展开/收起', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );

      final runtime = await _mountAndOpenNowPlaying(tester, initialVolume: 0.8);
      final volumeButton = find.byKey(const Key('np-desktop-volume-button'));
      final revealSlot = find.byKey(const Key('np-desktop-volume-reveal'));

      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);

      // 展开：单帧立即到位，不等待动画时长。
      await tester.tap(volumeButton);
      await tester.pump();
      expect(find.byKey(const Key('np-desktop-volume-slider')), findsOneWidget);
      expect(tester.getSize(revealSlot).width, closeTo(146.0, 0.5));

      final sliderRect = tester.getRect(
        find.byKey(const Key('np-desktop-volume-slider')),
      );
      await tester.tapAt(
        Offset(sliderRect.left + sliderRect.width * 0.40, sliderRect.center.dy),
      );
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(0.40, 0.04));

      // 收起：单帧立即卸载，不经过退场动画。
      await tester.tap(volumeButton);
      await tester.pump();
      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);
      expect(find.byKey(const Key('np-desktop-mute-button')), findsNothing);
      expect(tester.getSize(revealSlot).width, 0);

      // 确保无残留动画帧挂起。
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    for (final viewport in const <Size>[
      Size(820, 620),
      Size(1120, 720),
      Size(1280, 800),
      Size(1600, 900),
    ]) {
      testWidgets(
        '${viewport.width.toInt()}x${viewport.height.toInt()} 视口下默认与展开均无溢出且主轴对齐',
        (tester) async {
          _setViewport(tester, viewport);
          final runtime = await _mountAndOpenNowPlaying(tester);
          final leftRect = tester.getRect(
            find.byKey(const Key('np-desktop-left-column')),
          );
          final coverRect = tester.getRect(
            find.byKey(const Key('np-desktop-cover')),
          );
          final seekRect = tester.getRect(
            find.byKey(const Key('np-seek-bar-track')),
          );
          final controlsRect = tester.getRect(
            find.byKey(const Key('np-desktop-controls-row')),
          );
          final utilityRect = tester.getRect(
            find.byKey(const Key('np-desktop-utility-row')),
          );

          final closeRect = tester.getRect(
            find.byKey(const Key('np-close-button')),
          );
          expect(coverRect.center.dx, closeTo(leftRect.center.dx, 1.0));
          expect(seekRect.width, closeTo(leftRect.width, 1.0));
          expect(controlsRect.center.dx, closeTo(leftRect.center.dx, 1.0));
          expect(utilityRect.center.dy, closeTo(closeRect.center.dy, 2.0));
          expect(utilityRect.width, lessThan(120.0));
          expect(utilityRect.right, lessThanOrEqualTo(viewport.width));
          expect(coverRect.bottom, lessThan(seekRect.top));
          expect(seekRect.bottom, lessThan(controlsRect.top));
          expect(controlsRect.bottom, lessThanOrEqualTo(viewport.height));
          expect(
            find.byKey(const Key('np-desktop-volume-slider')),
            findsNothing,
          );

          // 展开后向左侧空白区舒展，不越出左右边界且不挤占左列高度。
          await tester.tap(find.byKey(const Key('np-desktop-volume-button')));
          await tester.pumpAndSettle();
          final expandedRect = tester.getRect(
            find.byKey(const Key('np-desktop-utility-row')),
          );
          expect(expandedRect.center.dy, closeTo(closeRect.center.dy, 2.0));
          expect(expandedRect.left, greaterThan(closeRect.right));
          expect(expandedRect.right, lessThanOrEqualTo(viewport.width));
          expect(expandedRect.bottom, lessThanOrEqualTo(viewport.height));
          expect(
            tester.getSize(find.byKey(const Key('np-desktop-volume-track'))).height,
            lessThan(
              tester.getSize(find.byKey(const Key('np-seek-bar-track'))).height,
            ),
          );

          expect(tester.takeException(), isNull);
          await _disposeRuntime(tester, runtime);
        },
      );
    }

    testWidgets('移动端 390x844 不受桌面音量展开控件影响', (tester) async {
      _setViewport(tester, const Size(390, 844));
      final runtime = await _mountAndOpenNowPlaying(tester, mobile: true);

      expect(find.byKey(const Key('np-desktop-volume-button')), findsNothing);
      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);
      expect(find.byKey(const Key('np-desktop-volume-reveal')), findsNothing);
      expect(find.byKey(const Key('np-mobile-drag-handle')), findsOneWidget);
      expect(find.byKey(const Key('np-mobile-lyrics-toggle')), findsOneWidget);
      expect(find.byKey(const Key('np-queue-button')), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });
  });
}
