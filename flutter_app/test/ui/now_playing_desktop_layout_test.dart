import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/ui/widgets/apple_media_icons.dart';
import 'package:slim_music/src/ui/widgets/desktop_window_chrome.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _Issue8CoreApi extends FakeCoreApi {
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

class _Issue8DesktopBridge implements DesktopBridge {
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
  Future<String> getAppVersion() async => '2.1.2';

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
  const durationMs = 240000; // 4:00
  final base = neteaseTrack(801, title: '七里香');
  return Track(
    id: base.id,
    source: base.source,
    title: base.title,
    artists: base.artists,
    album: '七里香',
    durationMs: durationMs,
    ncmId: base.ncmId,
  );
}

Future<AppRuntime> _mountAndOpenNowPlaying(
  WidgetTester tester, {
  required DesktopChromeStyle chromeStyle,
  bool mobile = false,
  ThemeAppearance? appearance,
  LyricPayload? lyric,
}) async {
  final track = _sampleTrack();
  final core = _Issue8CoreApi()
    ..session = PlaybackSession(
      queue: [track],
      order: const [0],
      pos: 0,
      currentTime: const Duration(seconds: 48),
      wasPlaying: false,
    );
  if (appearance != null) {
    core.settings = Settings(themeAppearance: appearance);
  }
  if (lyric != null) {
    final ncmId = track.ncmId;
    if (ncmId != null) {
      core.lyrics[ncmId] = lyric;
    }
  }
  final bridge = _Issue8DesktopBridge();
  final runtime = await AppRuntime.create(
    core: core,
    libraryCore: FakeLibraryCoreApi(),
    audioBackend: FakeAudioBackend(),
    desktopBridge: bridge,
    systemMediaBridge: DesktopSystemMediaBridge(bridge),
    awaitRestore: true,
  );
  await runtime.playback.setVolume(0.8, persist: false);

  await tester.pumpWidget(
    SlimMusicShellApp(
      runtime: runtime,
      desktopChromeOverride: chromeStyle,
      enableSilentUpdateCheck: false,
    ),
  );
  await tester.pumpAndSettle();

  if (mobile) {
    await tester.tap(find.text('七里香').first);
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

Color _trackColor(WidgetTester tester, Key trackKey) {
  return tester
      .widget<ColoredBox>(
        find
            .descendant(
              of: find.byKey(trackKey),
              matching: find.byType(ColoredBox),
            )
            .first,
      )
      .color;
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
  group('桌面端全屏播放页左列排版与默认收起音量控件', () {
    for (final viewport in const <Size>[
      Size(1120, 720),
      Size(1280, 800),
      Size(1600, 900),
    ]) {
      testWidgets(
        '${viewport.width.toInt()}x${viewport.height.toInt()} 宽窗下左列轴线居中平衡、主进度全宽突出且音量默认收起',
        (tester) async {
          _setViewport(tester, viewport);
          final runtime = await _mountAndOpenNowPlaying(
            tester,
            chromeStyle: DesktopChromeStyle.macos,
          );

          final leftCol = find.byKey(const Key('np-desktop-left-column'));
          final leftRect = tester.getRect(leftCol);
          expect(leftRect.width, lessThanOrEqualTo(456.5));
          expect(leftRect.width, greaterThan(400.0));

          // 封面居中、大幅释放空间且受尺寸约束保护（音量与队列不再独占左列下方一行）。
          final coverRect = tester.getRect(
            find.byKey(const Key('np-desktop-cover')),
          );
          expect(coverRect.width, lessThanOrEqualTo(432.5));
          expect(coverRect.width, greaterThan(340.0));
          expect(coverRect.left, greaterThanOrEqualTo(leftRect.left));
          expect(coverRect.right, lessThanOrEqualTo(leftRect.right));
          expect(coverRect.center.dx, closeTo(leftRect.center.dx, 1.0));
          expect(coverRect.top, greaterThanOrEqualTo(34.0));

          // 曲目信息与喜欢按钮位于左列内。
          final npPage = find.byKey(const Key('now-playing-page'));
          expect(
            find.descendant(of: npPage, matching: find.text('七里香')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: npPage, matching: find.byTooltip('喜欢')),
            findsOneWidget,
          );

          // 全宽主进度条保持主视觉权重。
          final seekRect = tester.getRect(
            find.byKey(const Key('np-seek-bar-track')),
          );
          expect(seekRect.width, closeTo(leftRect.width, 1.0));
          expect(seekRect.height, closeTo(4.5, 0.2));
          expect(seekRect.center.dx, closeTo(leftRect.center.dx, 1.0));

          // 主播控行视觉居中且左右对称，与封面宽度节奏协调。
          final controlsRect = tester.getRect(
            find.byKey(const Key('np-desktop-controls-row')),
          );
          expect(controlsRect.center.dx, closeTo(leftRect.center.dx, 1.0));
          expect(controlsRect.width, lessThanOrEqualTo(leftRect.width));
          expect(controlsRect.width, inInclusiveRange(292.0, 370.0));

          final playRect = tester.getRect(
            find.byKey(const Key('now-playing-play-pause')),
          );
          expect(playRect.center.dx, closeTo(leftRect.center.dx, 1.0));
          final prevRect = tester.getRect(
            find.descendant(
              of: npPage,
              matching: find.byType(AppleSkipPrevIcon),
            ),
          );
          final nextRect = tester.getRect(
            find.descendant(
              of: npPage,
              matching: find.byType(AppleSkipNextIcon),
            ),
          );
          expect(
            playRect.center.dx - prevRect.center.dx,
            closeTo(nextRect.center.dx - playRect.center.dx, 1.0),
          );

          // 次级工具组集成于顶栏右侧（与左上角收起按钮同行对齐），默认仅显示喇叭与队列图标。
          final closeRect = tester.getRect(
            find.byKey(const Key('np-close-button')),
          );
          final utilityRow = find.byKey(const Key('np-desktop-utility-row'));
          final utilityRect = tester.getRect(utilityRow);
          expect(utilityRect.center.dy, closeTo(closeRect.center.dy, 2.0));
          expect(utilityRect.right, lessThanOrEqualTo(viewport.width));
          expect(utilityRect.left, greaterThan(viewport.width * 0.5));
          expect(utilityRect.width, lessThan(140.0));
          expect(utilityRect.width, greaterThan(60.0));
          expect(
            find.byKey(const Key('np-desktop-volume-button')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('np-desktop-volume-slider')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('np-desktop-mute-button')),
            findsNothing,
          );

          // 顶栏工具组 → 封面 → 主进度 → 播控 纵向次序明确、无重叠且不越出视口。
          expect(utilityRect.bottom, lessThanOrEqualTo(coverRect.top + 8.0));
          expect(coverRect.bottom, lessThan(seekRect.top));
          expect(seekRect.bottom, lessThan(playRect.top));
          expect(playRect.bottom, lessThanOrEqualTo(viewport.height));
          expect(
            utilityRect.contains(
              tester.getCenter(find.byKey(const Key('np-queue-button'))),
            ),
            isTrue,
          );

          expect(tester.takeException(), isNull);
          await _disposeRuntime(tester, runtime);
        },
      );
    }

    testWidgets('展开音量后可悬停/拖拽/静音，主进度拖拽与队列入口交互完整可用', (tester) async {
      _setViewport(tester, const Size(1280, 800));
      final runtime = await _mountAndOpenNowPlaying(
        tester,
        chromeStyle: DesktopChromeStyle.macos,
      );

      // 先点击喇叭图标展开音量滑块。
      await tester.tap(find.byKey(const Key('np-desktop-volume-button')));
      await tester.pumpAndSettle();

      final volumeSlider = find.byKey(const Key('np-desktop-volume-slider'));
      final volumeTrack = find.byKey(const Key('np-desktop-volume-track'));
      final seekTrack = find.byKey(const Key('np-seek-bar-track'));
      expect(volumeSlider, findsOneWidget);
      final sliderRect = tester.getRect(volumeSlider);
      expect(sliderRect.width, closeTo(104.0, 0.1));
      expect(
        sliderRect.width,
        lessThan(tester.getRect(seekTrack).width * 0.35),
      );

      // 悬停音量条：轨道微增粗提亮，但不超过主进度条静息高度与亮度，不争夺视觉重心。
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(1, 1));
      await tester.pump();
      await mouse.moveTo(sliderRect.center);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));

      expect(tester.getSize(volumeTrack).height, closeTo(4.5, 0.2));
      expect(
        tester.getSize(volumeTrack).height,
        lessThanOrEqualTo(tester.getSize(seekTrack).height + 0.1),
      );
      expect(
        tester
            .widget<ColoredBox>(find.byKey(const Key('np-desktop-volume-fill')))
            .color
            .a,
        lessThan(
          tester
              .widget<ColoredBox>(find.byKey(const Key('np-seek-bar-fill')))
              .color
              .a,
        ),
      );

      await mouse.moveTo(const Offset(1, 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(tester.getSize(volumeTrack).height, closeTo(3.0, 0.2));

      final mainTrackColor = _trackColor(
        tester,
        const Key('np-seek-bar-track'),
      );
      final mainFillColor = tester
          .widget<ColoredBox>(find.byKey(const Key('np-seek-bar-fill')))
          .color;
      final volumeTrackColor = _trackColor(
        tester,
        const Key('np-desktop-volume-track'),
      );
      final volumeFillColor = tester
          .widget<ColoredBox>(find.byKey(const Key('np-desktop-volume-fill')))
          .color;
      expect(volumeTrackColor.a, closeTo(0.14, 0.01));
      expect(mainTrackColor.a, closeTo(0.20, 0.01));
      expect(volumeTrackColor.a, lessThan(mainTrackColor.a));
      expect(volumeFillColor.a, closeTo(0.56, 0.01));
      expect(mainFillColor.a, closeTo(0.86, 0.01));
      expect(volumeFillColor.a, lessThan(mainFillColor.a));

      // 点击音量条约 25% 位置。
      await tester.tapAt(
        Offset(sliderRect.left + sliderRect.width * 0.25, sliderRect.center.dy),
      );
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(0.25, 0.04));

      // 向右拖拽音量条。
      await _dragHorizontal(
        tester,
        Offset(sliderRect.left + sliderRect.width * 0.25, sliderRect.center.dy),
        sliderRect.width * 0.50,
      );
      expect(runtime.playback.state.volume, closeTo(0.75, 0.08));
      expect(runtime.playback.state.volume, greaterThan(0.60));

      final volumeBeforeMute = runtime.playback.state.volume;

      // 静音与取消静音。
      await tester.tap(find.byKey(const Key('np-desktop-mute-button')));
      await tester.pump();
      expect(runtime.playback.state.volume, 0.0);
      expect(find.byTooltip('取消静音'), findsOneWidget);

      await tester.tap(find.byKey(const Key('np-desktop-mute-button')));
      await tester.pump();
      expect(runtime.playback.state.volume, closeTo(volumeBeforeMute, 0.01));
      expect(find.byTooltip('静音'), findsOneWidget);

      // 再次点击喇叭按钮收起音量条。
      await tester.tap(find.byKey(const Key('np-desktop-volume-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);

      // 主进度条拖拽 seek 到约 50%。
      final seekBar = find.byKey(const Key('np-seek-bar'));
      final seekRect = tester.getRect(seekBar);
      expect(runtime.playback.state.duration, const Duration(minutes: 4));
      await _dragHorizontal(
        tester,
        Offset(seekRect.left + seekRect.width * 0.2, seekRect.center.dy),
        seekRect.width * 0.30,
      );
      final expectedMs = runtime.playback.state.duration.inMilliseconds * 0.5;
      expect(
        runtime.playback.state.position.inMilliseconds,
        closeTo(expectedMs, 35000),
      );
      expect(
        runtime.playback.state.position,
        greaterThan(const Duration(seconds: 70)),
      );

      // 喜欢按钮保持可用。
      final likeButton = find.descendant(
        of: find.byKey(const Key('now-playing-page')),
        matching: find.byTooltip('喜欢'),
      );
      await tester.tap(likeButton);
      await tester.pump();
      expect(runtime.session.state.isLiked(801), isTrue);
      expect(find.byTooltip('取消喜欢'), findsOneWidget);
      await tester.tap(find.byTooltip('取消喜欢'));
      await tester.pump();
      expect(runtime.session.state.isLiked(801), isFalse);

      // 队列入口位于底部次级工具行且可正常开合队列抽屉。
      await tester.tap(find.byKey(const Key('np-queue-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('queue-drawer-panel')), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    testWidgets('820px 窄桌面与低矮窗口边界无溢出且封面/左列受约束保护', (tester) async {
      // 窄宽低矮桌面窗口：确保左列缩窄与纵向高度保护，展开音量也不溢出。
      _setViewport(tester, const Size(820, 620));
      var runtime = await _mountAndOpenNowPlaying(
        tester,
        chromeStyle: DesktopChromeStyle.macos,
      );

      final leftRect = tester.getRect(
        find.byKey(const Key('np-desktop-left-column')),
      );
      final coverRect = tester.getRect(
        find.byKey(const Key('np-desktop-cover')),
      );
      expect(leftRect.width, lessThan(456.0));
      expect(leftRect.width, greaterThan(300.0));
      expect(coverRect.width, lessThanOrEqualTo(leftRect.width - 10.0));
      expect(coverRect.center.dx, closeTo(leftRect.center.dx, 1.0));
      expect(
        tester.getRect(find.byKey(const Key('np-seek-bar-track'))).width,
        closeTo(leftRect.width, 1.0),
      );
      final closeRect = tester.getRect(
        find.byKey(const Key('np-close-button')),
      );
      final collapsedUtilityRect = tester.getRect(
        find.byKey(const Key('np-desktop-utility-row')),
      );
      expect(collapsedUtilityRect.center.dy, closeTo(closeRect.center.dy, 2.0));

      await tester.tap(find.byKey(const Key('np-desktop-volume-button')));
      await tester.pumpAndSettle();
      final expandedUtilityRect = tester.getRect(
        find.byKey(const Key('np-desktop-utility-row')),
      );
      expect(expandedUtilityRect.center.dy, closeTo(closeRect.center.dy, 2.0));
      expect(expandedUtilityRect.left, greaterThan(closeRect.right));
      expect(expandedUtilityRect.right, lessThanOrEqualTo(820.0));
      expect(
        tester.getRect(find.byKey(const Key('np-desktop-volume-slider'))).width,
        closeTo(104.0, 0.1),
      );
      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);

      // 窄高桌面窗口：封面必须按列宽回缩，避免横向溢出左列。
      _setViewport(tester, const Size(820, 1100));
      runtime = await _mountAndOpenNowPlaying(
        tester,
        chromeStyle: DesktopChromeStyle.macos,
      );
      final tallLeftRect = tester.getRect(
        find.byKey(const Key('np-desktop-left-column')),
      );
      final tallCoverRect = tester.getRect(
        find.byKey(const Key('np-desktop-cover')),
      );
      expect(tallCoverRect.width, lessThanOrEqualTo(tallLeftRect.width - 20.0));
      expect(tallCoverRect.left, greaterThanOrEqualTo(tallLeftRect.left));
      expect(tallCoverRect.right, lessThanOrEqualTo(tallLeftRect.right));
      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);

      // 低矮宽窗：封面按剩余纵向高度回缩，底部工具行仍在视口内。
      _setViewport(tester, const Size(1280, 560));
      runtime = await _mountAndOpenNowPlaying(
        tester,
        chromeStyle: DesktopChromeStyle.macos,
      );
      final utilityRect = tester.getRect(
        find.byKey(const Key('np-desktop-utility-row')),
      );
      expect(utilityRect.bottom, lessThanOrEqualTo(560.0));
      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    testWidgets('移动端竖屏布局与主进度条默认参数保持不受影响', (tester) async {
      _setViewport(tester, const Size(390, 844));
      final runtime = await _mountAndOpenNowPlaying(
        tester,
        chromeStyle: DesktopChromeStyle.none,
        mobile: true,
      );

      expect(find.byKey(const Key('np-desktop-volume-slider')), findsNothing);
      expect(find.byKey(const Key('np-desktop-volume-button')), findsNothing);
      expect(find.byKey(const Key('np-mobile-drag-handle')), findsOneWidget);
      expect(find.byKey(const Key('np-mobile-lyrics-toggle')), findsOneWidget);
      expect(find.byKey(const Key('np-queue-button')), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('np-seek-bar-track'))).height,
        closeTo(4.5, 0.2),
      );
      expect(tester.takeException(), isNull);
      await _disposeRuntime(tester, runtime);
    });

    for (final appearance in const <ThemeAppearance>[
      ThemeAppearance.dark,
      ThemeAppearance.light,
    ]) {
      testWidgets(
        '${appearance.name} 主题下桌面全屏播放页保持沉浸无玻璃，封面/歌词同屏且控制键为纯图标轻圆底',
        (tester) async {
          _setViewport(tester, const Size(1280, 800));
          final runtime = await _mountAndOpenNowPlaying(
            tester,
            chromeStyle: DesktopChromeStyle.macos,
            appearance: appearance,
            lyric: const LyricPayload(
              lines: [
                LyricLine(time: Duration(seconds: 2), text: '窗外的麻雀 在电线杆上多嘴'),
                LyricLine(time: Duration(seconds: 40), text: '你说这一句 很有夏天的感觉'),
              ],
              raw: '',
            ),
          );

          final npPage = find.byKey(const Key('now-playing-page'));
          expect(npPage, findsOneWidget);
          expect(
            Theme.of(tester.element(npPage)).brightness,
            appearance == ThemeAppearance.dark
                ? Brightness.dark
                : Brightness.light,
          );

          // 宽屏桌面同时呈现封面与歌词，均在播放页内。
          expect(find.byKey(const Key('np-desktop-cover')), findsOneWidget);
          expect(
            find.byKey(const Key('np-desktop-left-column')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: npPage,
              matching: find.text('你说这一句 很有夏天的感觉'),
            ),
            findsOneWidget,
          );

          // 播放页严格沉浸无玻璃：不得出现任何一级液态玻璃组件或模糊玻璃背板。
          expect(
            find.descendant(
              of: npPage,
              matching: find.byType(LiquidGlassSurface),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: npPage,
              matching: find.byType(LiquidGlassPillButton),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: npPage,
              matching: find.byType(BackdropFilter),
            ),
            findsNothing,
          );

          // 主播放键保持无底盘纯图标，次级工具键为 36x36 轻透圆底，无大胶囊/玻璃面板包裹。
          final playPause = tester.widget<Material>(
            find.byKey(const Key('now-playing-play-pause')),
          );
          expect(playPause.type, MaterialType.transparency);
          expect(
            find.descendant(of: npPage, matching: find.byType(ApplePlayIcon)),
            findsOneWidget,
          );
          final closeIcon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const Key('np-close-button')),
              matching: find.byType(Icon),
            ),
          );
          expect(closeIcon.color?.a, greaterThanOrEqualTo(0.9));
          expect(closeIcon.shadows, isNotEmpty);
          for (final buttonKey in const <Key>[
            Key('np-close-button'),
            Key('np-desktop-volume-button'),
            Key('np-queue-button'),
          ]) {
            final button = find.byKey(buttonKey);
            expect(button, findsOneWidget);
            expect(tester.getSize(button), const Size(36, 36));
            final material = tester.widget<Material>(
              find.descendant(
                of: button,
                matching: find.byType(Material),
              ).first,
            );
            expect(material.shape, const CircleBorder());
          }

          expect(tester.takeException(), isNull);
          await _disposeRuntime(tester, runtime);
        },
      );
    }

    testWidgets(
      '歌词文本继承主题字体栈（Windows 下保留 Segoe UI 与中文回退，不再丢失 fontFamily）',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        _setViewport(tester, const Size(1280, 800));
        final runtime = await _mountAndOpenNowPlaying(
          tester,
          chromeStyle: DesktopChromeStyle.macos,
          lyric: const LyricPayload(
            lines: [
              LyricLine(time: Duration(seconds: 2), text: '窗外的麻雀 在电线杆上多嘴'),
              LyricLine(
                time: Duration(seconds: 40),
                text: '你说这一句 很有夏天的感觉',
                translation: 'You say this feels just like summer',
              ),
            ],
            raw: '',
          ),
        );

        final activeLine = find.text('你说这一句 很有夏天的感觉');
        expect(activeLine, findsOneWidget);
        final activeStyle = tester
            .widget<AnimatedDefaultTextStyle>(
              find
                  .ancestor(
                    of: activeLine,
                    matching: find.byType(AnimatedDefaultTextStyle),
                  )
                  .first,
            )
            .style;
        expect(activeStyle.fontFamily, 'Segoe UI');
        expect(
          activeStyle.fontFamilyFallback,
          containsAll(<String>['Microsoft YaHei UI', 'Microsoft YaHei']),
        );
        expect(activeStyle.fontSize, greaterThanOrEqualTo(30.0));
        expect(activeStyle.fontWeight, FontWeight.w800);

        final translationLine = find.text('You say this feels just like summer');
        expect(translationLine, findsOneWidget);
        final translationStyle = tester
            .widget<AnimatedDefaultTextStyle>(
              find
                  .ancestor(
                    of: translationLine,
                    matching: find.byType(AnimatedDefaultTextStyle),
                  )
                  .first,
            )
            .style;
        expect(translationStyle.fontFamily, 'Segoe UI');
        expect(
          translationStyle.fontFamilyFallback,
          contains('Microsoft YaHei UI'),
        );

        expect(tester.takeException(), isNull);
        await _disposeRuntime(tester, runtime);
      },
    );
  });
}
