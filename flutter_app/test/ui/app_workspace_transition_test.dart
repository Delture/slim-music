import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/ui/pages/collection_detail_page.dart';
import 'package:slim_music/src/ui/pages/home_page.dart';
import 'package:slim_music/src/ui/pages/local_library_page.dart';
import 'package:slim_music/src/ui/pages/search_page.dart';
import 'package:slim_music/src/ui/pages/settings_page.dart';
import 'package:slim_music/src/ui/widgets/desktop_window_chrome.dart';
import 'package:slim_music/src/ui/widgets/floating_player_bar.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _TransitionCoreApi extends FakeCoreApi {
  Profile? mockProfile;
  final StreamController<LibraryUpdate> _updates =
      StreamController<LibraryUpdate>.broadcast();

  @override
  Future<Profile?> loadProfile() async => mockProfile;

  @override
  Stream<LibraryUpdate> get libraryUpdates => _updates.stream;

  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!_updates.isClosed) await _updates.close();
  }
}

List<LocalTrack> _localTracks() {
  return [
    LocalTrack.fromTrack(
      Track(
        id: 'local:/music/demo/01.flac',
        source: TrackSource.local,
        title: '测试歌曲 1',
        artists: const ['测试歌手'],
        album: '测试专辑',
        durationMs: 210000,
        path: '/music/demo/01.flac',
        addedMs: 1700000000000,
      ),
      searchKey: '测试歌曲 1 测试歌手 测试专辑',
      sortKey: 'ceshi1',
      artistKeys: const ['测试歌手'],
    ),
  ];
}

Future<AppRuntime> _mount(
  WidgetTester tester, {
  required _TransitionCoreApi core,
  required FakeLibraryCoreApi libraryCore,
  DesktopChromeStyle? chromeOverride,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.resetPadding();
    tester.view.resetViewPadding();
  });

  final runtime = await AppRuntime.create(
    core: core,
    libraryCore: libraryCore,
    audioBackend: FakeAudioBackend(),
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

Future<void> _dispose(WidgetTester tester, AppRuntime runtime) async {
  await tester.pumpWidget(const SizedBox.shrink());
  unawaited(runtime.dispose());
  await tester.pump(const Duration(seconds: 1));
}

/// 收集页面根节点与槽位 [KeyedSubtree] 之间的所有转场包装层（从内向外）。
List<Widget> _slotWrappers(
  WidgetTester tester,
  Finder pageFinder,
  Key routeKey,
) {
  final wrappers = <Widget>[];
  tester.element(pageFinder).visitAncestorElements((element) {
    final widget = element.widget;
    if (widget.key == routeKey) return false;
    wrappers.add(widget);
    return true;
  });
  return wrappers;
}

/// 断言槽位包装层全不透明、无半透明淡入淡出，并返回当前 SlideTransition 位移。
Offset _expectOpaqueSlotAndGetOffset(
  WidgetTester tester, {
  required Key routeKey,
  required Type pageType,
  required SlimPalette palette,
}) {
  final slotFinder = find.byKey(routeKey);
  expect(slotFinder, findsOneWidget);
  final pageFinder = find.descendant(
    of: slotFinder,
    matching: find.byType(pageType),
  );
  expect(pageFinder, findsOneWidget);

  final wrappers = _slotWrappers(tester, pageFinder, routeKey);
  expect(
    wrappers.whereType<FadeTransition>(),
    isEmpty,
    reason: '$routeKey 转场槽位不得夹带 FadeTransition 半透明叠化',
  );
  expect(
    wrappers.whereType<Opacity>(),
    isEmpty,
    reason: '$routeKey 转场槽位不得夹带 Opacity 半透明叠化',
  );

  final coloredBoxes = wrappers.whereType<ColoredBox>();
  expect(
    coloredBoxes,
    isNotEmpty,
    reason: '$routeKey 转场槽位必须由 ColoredBox 提供不透明画布底色',
  );
  final canvasColor = coloredBoxes.first.color;
  expect(canvasColor.a, 1.0, reason: '$routeKey 页面底色必须完全不透明');
  expect(
    canvasColor.toARGB32(),
    palette.canvas.toARGB32(),
    reason: '$routeKey 页面底色必须匹配 palette.canvas',
  );

  final slides = wrappers.whereType<SlideTransition>();
  expect(slides, isNotEmpty);
  return slides.first.position.value;
}

Stack _pageStack(WidgetTester tester, Finder pageFinder) {
  return tester.widget<Stack>(
    find.ancestor(of: pageFinder, matching: find.byType(Stack)).first,
  );
}

void main() {
  testWidgets('进入设置页：中间帧旧页在下且均为不透明画布、新页自右覆盖滑入无叠影', (tester) async {
    final core = _TransitionCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '转场测试');
    final runtime = await _mount(
      tester,
      core: core,
      libraryCore: FakeLibraryCoreApi(),
    );
    final palette = tester.element(find.byType(HomePage)).palette;

    await tester.tap(find.byKey(const Key('topbar-avatar-button')));
    await tester.pump(); // 转场首帧

    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(SettingsPage), findsOneWidget);

    final stack = _pageStack(tester, find.byType(HomePage));
    expect(stack.children.length, 2);
    expect(stack.children[0].key, const ValueKey('route-home'));
    expect(stack.children[1].key, const ValueKey('route-settings'));

    final startHomeDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-home'),
      pageType: HomePage,
      palette: palette,
    ).dx;
    final startSettingsDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-settings'),
      pageType: SettingsPage,
      palette: palette,
    ).dx;

    // 首帧：新页位于视口右侧外，旧页仍在原位。
    expect(startHomeDx, closeTo(0.0, 1e-6));
    expect(startSettingsDx, closeTo(1.0, 1e-6));

    // 中间帧（80ms / 230ms）：新页自右向左覆盖滑入，旧页轻微向左退让；
    // 两页均为不透明底色，无 FadeTransition/Opacity 半透明叠字。
    await tester.pump(const Duration(milliseconds: 80));
    final midHomeDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-home'),
      pageType: HomePage,
      palette: palette,
    ).dx;
    final midSettingsDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-settings'),
      pageType: SettingsPage,
      palette: palette,
    ).dx;

    expect(midSettingsDx, inExclusiveRange(0.0, 1.0));
    expect(midHomeDx, inExclusiveRange(-0.08, 0.0));
    // 不透明覆盖无露底空隙：上层新页左边缘始终位于下层旧页右边缘之内。
    expect(midSettingsDx, lessThanOrEqualTo(1.0 + midHomeDx));

    // 动画结束：旧页卸载，仅保留设置页。
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-settings'),
        pageType: SettingsPage,
        palette: palette,
      ),
      Offset.zero,
    );

    expect(tester.takeException(), isNull);
    await _dispose(tester, runtime);
  });

  testWidgets('返回首页：设置页向右滑出、首页自左滑回且无半透明叠影，并按 exit 时长结束', (tester) async {
    final core = _TransitionCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '转场测试');
    final runtime = await _mount(
      tester,
      core: core,
      libraryCore: FakeLibraryCoreApi(),
    );

    await tester.tap(find.byKey(const Key('topbar-avatar-button')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(HomePage), findsNothing);

    final palette = tester.element(find.byType(SettingsPage)).palette;

    await tester.tap(find.byKey(const Key('topbar-back-button')));
    await tester.pump(); // 返回转场首帧

    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(SettingsPage), findsOneWidget);

    // 返回时层级仍为返回页在下、离开的设置页在上，两页均为不透明画布。
    final stack = _pageStack(tester, find.byType(SettingsPage));
    expect(stack.children.length, 2);
    expect(stack.children[0].key, const ValueKey('route-home'));
    expect(stack.children[1].key, const ValueKey('route-settings'));

    final startHomeDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-home'),
      pageType: HomePage,
      palette: palette,
    ).dx;
    final startSettingsDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-settings'),
      pageType: SettingsPage,
      palette: palette,
    ).dx;

    expect(startSettingsDx, closeTo(0.0, 1e-6));
    expect(startHomeDx, closeTo(-0.08, 1e-6));

    // 中间帧（60ms / 180ms）：设置页向右退出，首页从左侧滑回原点。
    await tester.pump(const Duration(milliseconds: 60));
    final midHomeDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-home'),
      pageType: HomePage,
      palette: palette,
    ).dx;
    final midSettingsDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-settings'),
      pageType: SettingsPage,
      palette: palette,
    ).dx;

    expect(midSettingsDx, inExclusiveRange(0.0, 1.0));
    expect(midHomeDx, inExclusiveRange(-0.08, 0.0));
    expect(midHomeDx, greaterThan(startHomeDx));
    expect(midSettingsDx, lessThanOrEqualTo(1.0 + midHomeDx));

    // 累计 190ms > SlimMotion.exit(180ms) 且 < SlimMotion.standard(230ms)：
    // 退场已结束，旧设置页移除，仅保留首页在原点。
    await tester.pump(const Duration(milliseconds: 130));
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-home'),
        pageType: HomePage,
        palette: palette,
      ),
      Offset.zero,
    );

    expect(tester.takeException(), isNull);
    await _dispose(tester, runtime);
  });

  testWidgets('多级路由前进与逐级返回：方向严格绑定每次切换而非首次构建缓存', (tester) async {
    final core = _TransitionCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '多级转场');
    final runtime = await _mount(
      tester,
      core: core,
      libraryCore: FakeLibraryCoreApi(),
    );
    final palette = tester.element(find.byType(HomePage)).palette;

    // 1. Home -> Settings（前进）
    await tester.tap(find.byKey(const Key('topbar-avatar-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-home'),
        pageType: HomePage,
        palette: palette,
      ).dx,
      lessThan(0.0),
    );
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-settings'),
        pageType: SettingsPage,
        palette: palette,
      ).dx,
      greaterThan(0.0),
    );
    await tester.pumpAndSettle();

    // 2. Settings -> Search（二级页继续前进：Settings 必须向左退让而非沿用首次进入缓存向右）
    await tester.tap(find.byKey(const Key('topbar-search-pill')));
    await tester.pump();
    final pushStack = _pageStack(tester, find.byType(SearchPage));
    expect(pushStack.children.length, 2);
    expect(pushStack.children[0].key, const ValueKey('route-settings'));
    expect(pushStack.children[1].key, const ValueKey('route-search'));

    await tester.pump(const Duration(milliseconds: 80));
    final settingsUnderDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-settings'),
      pageType: SettingsPage,
      palette: palette,
    ).dx;
    final searchOverDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-search'),
      pageType: SearchPage,
      palette: palette,
    ).dx;
    expect(settingsUnderDx, inExclusiveRange(-0.08, 0.0));
    expect(searchOverDx, inExclusiveRange(0.0, 1.0));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);

    // 3. Search -> Settings（后退一级：Search 向右退出，Settings 自左回归）
    await tester.tap(find.byKey(const Key('topbar-back-button')));
    await tester.pump();
    final popSearchToSettingsStack = _pageStack(
      tester,
      find.byType(SearchPage),
    );
    expect(popSearchToSettingsStack.children.length, 2);
    expect(
      popSearchToSettingsStack.children[0].key,
      const ValueKey('route-settings'),
    );
    expect(
      popSearchToSettingsStack.children[1].key,
      const ValueKey('route-search'),
    );

    await tester.pump(const Duration(milliseconds: 60));
    final settingsReturnDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-settings'),
      pageType: SettingsPage,
      palette: palette,
    ).dx;
    final searchExitDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-search'),
      pageType: SearchPage,
      palette: palette,
    ).dx;
    expect(settingsReturnDx, inExclusiveRange(-0.08, 0.0));
    expect(searchExitDx, inExclusiveRange(0.0, 1.0));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(SearchPage), findsNothing);

    // 4. Settings -> Home（返回首页）
    await tester.tap(find.byKey(const Key('topbar-back-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-home'),
        pageType: HomePage,
        palette: palette,
      ).dx,
      inExclusiveRange(-0.08, 0.0),
    );
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-settings'),
        pageType: SettingsPage,
        palette: palette,
      ).dx,
      inExclusiveRange(0.0, 1.0),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);

    expect(tester.takeException(), isNull);
    await _dispose(tester, runtime);
  });

  testWidgets('本地曲库二级页：覆盖式转场同样不透明且进出方向正确', (tester) async {
    final tracks = _localTracks();
    final core = _TransitionCoreApi()
      ..settings = const Settings(localFolders: ['/music']);
    final libraryCore = FakeLibraryCoreApi()
      ..localCachedTracks = tracks
      ..scannedTracks = tracks;
    final runtime = await _mount(tester, core: core, libraryCore: libraryCore);
    final palette = tester.element(find.byType(HomePage)).palette;

    // 进入本地曲库二级页（点击首页分类胶囊）
    final categoryPill = find.byKey(const Key('home-local-cat-all'));
    expect(categoryPill, findsOneWidget);
    await tester.tap(categoryPill);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(LocalLibraryPage), findsOneWidget);
    final homeUnderDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-home'),
      pageType: HomePage,
      palette: palette,
    ).dx;
    final libraryOverDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-local-library'),
      pageType: LocalLibraryPage,
      palette: palette,
    ).dx;
    expect(homeUnderDx, inExclusiveRange(-0.08, 0.0));
    expect(libraryOverDx, inExclusiveRange(0.0, 1.0));
    await tester.pumpAndSettle();

    // 从本地曲库返回首页
    await tester.tap(find.byKey(const Key('topbar-back-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-home'),
        pageType: HomePage,
        palette: palette,
      ).dx,
      inExclusiveRange(-0.08, 0.0),
    );
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-local-library'),
        pageType: LocalLibraryPage,
        palette: palette,
      ).dx,
      inExclusiveRange(0.0, 1.0),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LocalLibraryPage), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);

    expect(tester.takeException(), isNull);
    await _dispose(tester, runtime);
  });

  testWidgets('每日推荐歌单详情页：覆盖式转场不透明且进出方向正确', (tester) async {
    final core = _TransitionCoreApi()
      ..mockProfile = const Profile(userId: 1, nickname: '听歌人');
    final libraryCore = FakeLibraryCoreApi()
      ..dailyTracks = [neteaseTrack(101, title: '每日曲目')];
    final runtime = await _mount(tester, core: core, libraryCore: libraryCore);
    final palette = tester.element(find.byType(HomePage)).palette;

    // 进入每日推荐歌单详情页（CollectionDetailPage）
    await tester.tap(find.byKey(const Key('daily-open-list-btn')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(CollectionDetailPage), findsOneWidget);
    final homeUnderDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-home'),
      pageType: HomePage,
      palette: palette,
    ).dx;
    final detailOverDx = _expectOpaqueSlotAndGetOffset(
      tester,
      routeKey: const ValueKey('route-daily'),
      pageType: CollectionDetailPage,
      palette: palette,
    ).dx;
    expect(homeUnderDx, inExclusiveRange(-0.08, 0.0));
    expect(detailOverDx, inExclusiveRange(0.0, 1.0));
    await tester.pumpAndSettle();

    // 歌单详情返回首页
    await tester.tap(find.byKey(const Key('topbar-back-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-home'),
        pageType: HomePage,
        palette: palette,
      ).dx,
      inExclusiveRange(-0.08, 0.0),
    );
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-daily'),
        pageType: CollectionDetailPage,
        palette: palette,
      ).dx,
      inExclusiveRange(0.0, 1.0),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CollectionDetailPage), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);

    expect(tester.takeException(), isNull);
    await _dispose(tester, runtime);
  });

  testWidgets('reduceMotion 开启时页面切换立即完成且保持不透明画布，无过渡重叠', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final core = _TransitionCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '减动效');
    final runtime = await _mount(
      tester,
      core: core,
      libraryCore: FakeLibraryCoreApi(),
    );
    final palette = tester.element(find.byType(HomePage)).palette;

    await tester.tap(find.byKey(const Key('topbar-avatar-button')));
    await tester.pump();

    expect(find.byType(HomePage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-settings'),
        pageType: SettingsPage,
        palette: palette,
      ),
      Offset.zero,
    );

    await tester.tap(find.byKey(const Key('topbar-back-button')));
    await tester.pump();

    expect(find.byType(SettingsPage), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);
    expect(
      _expectOpaqueSlotAndGetOffset(
        tester,
        routeKey: const ValueKey('route-home'),
        pageType: HomePage,
        palette: palette,
      ),
      Offset.zero,
    );

    expect(tester.takeException(), isNull);
    await _dispose(tester, runtime);
  });

  group('液态玻璃顶栏叠层、氛围底与无 SaveLayer 回归', () {
    List<Widget> ancestorsOf(
      WidgetTester tester,
      Finder finder, {
      required Type stopAt,
    }) {
      final ancestors = <Widget>[];
      tester.element(finder).visitAncestorElements((element) {
        final widget = element.widget;
        if (widget.runtimeType == stopAt) return false;
        ancestors.add(widget);
        return true;
      });
      return ancestors;
    }

    testWidgets('桌面端：顶栏移入 overlays 并纳入背景捕获，页面区域延伸至顶栏下方且暴露 MediaQuery.padding.top = 58', (
      tester,
    ) async {
      final core = _TransitionCoreApi();
      final runtime = await _mount(
        tester,
        core: core,
        libraryCore: FakeLibraryCoreApi(),
        chromeOverride: DesktopChromeStyle.macos,
      );

      final host = tester.widget<LiquidGlassBackdropHost>(
        find.byType(LiquidGlassBackdropHost),
      );
      expect(
        host.overlays.any(
          (w) => w.key == const Key('workspace-top-bar-overlay'),
        ),
        isTrue,
        reason: '顶栏必须位于 LiquidGlassBackdropHost.overlays 内以进入背景捕获作用域',
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('route-home')),
          matching: find.byKey(const Key('workspace-top-bar')),
        ),
        findsNothing,
        reason: '顶栏不得继续留在 backdrop 页面列内',
      );

      final titleBarRect = tester.getRect(
        find.byKey(const Key('desktop-title-bar')),
      );
      final overlayRect = tester.getRect(
        find.byKey(const Key('workspace-top-bar-overlay')),
      );
      final homeRect = tester.getRect(
        find.byKey(const ValueKey('route-home')),
      );
      expect(overlayRect.top, greaterThanOrEqualTo(titleBarRect.bottom));
      expect(
        homeRect.top,
        closeTo(titleBarRect.bottom, 0.5),
        reason: '页面区域必须延伸至悬浮顶栏下方，使滚动内容可穿过玻璃被折射',
      );
      expect(
        MediaQuery.paddingOf(tester.element(find.byType(HomePage))).top,
        closeTo(58.0, 0.5),
        reason: '桌面端页面应通过 MediaQuery.padding.top 获知悬浮顶栏高度 58px',
      );

      // 环境氛围底位于页面槽位不透明画布之上、页面正文之下。
      final ambientFinder = find.byKey(const Key('workspace-ambient-backdrop'));
      expect(ambientFinder, findsOneWidget);
      final ambientWidget = tester.widget<CustomPaint>(ambientFinder);
      expect(ambientWidget.painter, isNotNull);
      expect(
        find.descendant(of: ambientFinder, matching: find.byType(HomePage)),
        findsOneWidget,
      );

      // 顶栏胶囊使用真实 LiquidGlassSurface(variant: pill, elevated: true)。
      final searchSurface = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byKey(const Key('topbar-search-pill')),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(searchSurface.variant, LiquidGlassVariant.pill);
      expect(searchSurface.elevated, isTrue);
      expect(searchSurface.useBackdropTexture, isTrue);

      final avatarSurface = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byKey(const Key('topbar-avatar-button')),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(avatarSurface.variant, LiquidGlassVariant.pill);
      expect(avatarSurface.elevated, isTrue);

      // 顶栏标题区域包在 IgnorePointer 内，不吞掉下方页面的点按与滚动。
      final titleFinder = find.descendant(
        of: find.byKey(const Key('workspace-top-bar')),
        matching: find.text('SlimMusic'),
      );
      expect(titleFinder, findsOneWidget);
      expect(
        ancestorsOf(
          tester,
          titleFinder,
          stopAt: LiquidGlassBackdropHost,
        ).whereType<IgnorePointer>(),
        isNotEmpty,
      );

      // 二级页返回胶囊同样走 LiquidGlassSurface(variant: pill, elevated: true)。
      await tester.tap(find.byKey(const Key('topbar-avatar-button')));
      await tester.pumpAndSettle();
      final backSurface = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byKey(const Key('topbar-back-button')),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(backSurface.variant, LiquidGlassVariant.pill);
      expect(backSurface.elevated, isTrue);

      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });

    testWidgets('移动端：顶栏悬浮于状态栏下方并暴露 状态栏 + 66，播放条开合期间无外层 Opacity/FadeTransition', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 44);
      tester.view.viewPadding = const FakeViewPadding(top: 44);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetPadding();
        tester.view.resetViewPadding();
      });

      final track = neteaseTrack(501, title: '半岛铁盒');
      final core = _TransitionCoreApi()
        ..session = PlaybackSession(
          queue: [track],
          order: const [0],
          pos: 0,
          currentTime: Duration.zero,
          wasPlaying: false,
        );
      final runtime = await AppRuntime.create(
        core: core,
        libraryCore: FakeLibraryCoreApi(),
        audioBackend: FakeAudioBackend(),
        awaitRestore: true,
      );
      await tester.pumpWidget(
        SlimMusicShellApp(
          runtime: runtime,
          desktopChromeOverride: DesktopChromeStyle.none,
          enableSilentUpdateCheck: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getRect(find.byKey(const Key('workspace-top-bar-overlay'))).top,
        closeTo(44.0, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('route-home'))).top,
        closeTo(0.0, 0.5),
      );
      expect(
        MediaQuery.paddingOf(tester.element(find.byType(HomePage))).top,
        closeTo(44.0 + 66.0, 0.5),
        reason: '移动端页面 MediaQuery.padding.top 应为状态栏安全区 + 顶栏高度 66px',
      );

      // 播放条玻璃壳体留在根 pass，内容由内层 RepaintBoundary 隔离。
      final barSurface = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: find.byType(FloatingPlayerBar),
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(barSurface.variant, LiquidGlassVariant.bar);
      expect(barSurface.elevated, isTrue);
      expect(barSurface.useBackdropTexture, isTrue);
      expect(
        find.descendant(
          of: find.byType(FloatingPlayerBar),
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );

      // 展开全屏播放页过渡中间帧：播放条只做 Transform.translate，绝不能包 Opacity/FadeTransition。
      await tester.tap(find.text('半岛铁盒'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final openAncestors = ancestorsOf(
        tester,
        find.byType(FloatingPlayerBar),
        stopAt: LiquidGlassBackdropHost,
      );
      expect(openAncestors.whereType<Opacity>(), isEmpty);
      expect(openAncestors.whereType<FadeTransition>(), isEmpty);
      expect(openAncestors.whereType<Transform>(), isNotEmpty);

      // 收起全屏播放页过渡中间帧同样无外层透明包裹。
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('np-mobile-drag-handle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final closeAncestors = ancestorsOf(
        tester,
        find.byType(FloatingPlayerBar),
        stopAt: LiquidGlassBackdropHost,
      );
      expect(closeAncestors.whereType<Opacity>(), isEmpty);
      expect(closeAncestors.whereType<FadeTransition>(), isEmpty);
      expect(closeAncestors.whereType<Transform>(), isNotEmpty);

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });

    testWidgets('队列抽屉：玻璃面板无外层 FadeTransition/ScaleTransition/Opacity，且 NowPlaying 打开时仍保持 useBackdropTexture', (
      tester,
    ) async {
      final track = neteaseTrack(502, title: '晴天');
      final core = _TransitionCoreApi()
        ..session = PlaybackSession(
          queue: [track],
          order: const [0],
          pos: 0,
          currentTime: const Duration(seconds: 12),
          wasPlaying: false,
        );
      final runtime = await _mount(
        tester,
        core: core,
        libraryCore: FakeLibraryCoreApi(),
        chromeOverride: DesktopChromeStyle.macos,
      );

      await tester.tap(find.byTooltip('播放队列'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final panelFinder = find.byKey(const Key('queue-drawer-panel'));
      expect(panelFinder, findsOneWidget);
      final surfaceFinder = find.descendant(
        of: panelFinder,
        matching: find.byType(LiquidGlassSurface),
      );
      final surface = tester.widget<LiquidGlassSurface>(surfaceFinder);
      expect(surface.variant, LiquidGlassVariant.panel);
      expect(surface.elevated, isTrue);
      expect(surface.useBackdropTexture, isTrue);

      final panelAncestors = ancestorsOf(
        tester,
        surfaceFinder,
        stopAt: LiquidGlassBackdropHost,
      );
      expect(
        panelAncestors.whereType<FadeTransition>(),
        isEmpty,
        reason: 'QueueDrawer 不得在 LiquidGlassSurface 外层包裹 FadeTransition（避免嵌套 SaveLayer）',
      );
      expect(
        panelAncestors.whereType<Opacity>(),
        isEmpty,
        reason: 'QueueDrawer 不得在 LiquidGlassSurface 外层包裹 Opacity',
      );
      expect(
        panelAncestors.whereType<ScaleTransition>(),
        isEmpty,
        reason: 'QueueDrawer 不得在 LiquidGlassSurface 外层包裹 ScaleTransition',
      );
      expect(panelAncestors.whereType<SlideTransition>(), isNotEmpty);
      // 内容淡入保留在玻璃内部。
      expect(
        find.descendant(of: panelFinder, matching: find.byType(FadeTransition)),
        findsOneWidget,
      );

      // 点击空白遮罩关闭抽屉并展开全屏播放页，再从 NowPlaying 打开队列抽屉。
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(120, 400));
      await tester.pumpAndSettle();
      expect(panelFinder, findsNothing);

      await tester.tap(find.byTooltip('展开全屏播放页'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('now-playing-page')), findsOneWidget);

      await tester.tap(find.byKey(const Key('np-queue-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(panelFinder, findsOneWidget);

      final npQueueSurface = tester.widget<LiquidGlassSurface>(
        find.descendant(
          of: panelFinder,
          matching: find.byType(LiquidGlassSurface),
        ),
      );
      expect(
        npQueueSurface.useBackdropTexture,
        isTrue,
        reason: '全屏播放页打开时队列抽屉仍应保持真实背景纹理捕获，不退化为假磨砂',
      );
      final npPanelAncestors = ancestorsOf(
        tester,
        find.descendant(
          of: panelFinder,
          matching: find.byType(LiquidGlassSurface),
        ),
        stopAt: LiquidGlassBackdropHost,
      );
      expect(npPanelAncestors.whereType<FadeTransition>(), isEmpty);
      expect(npPanelAncestors.whereType<ScaleTransition>(), isEmpty);
      expect(npPanelAncestors.whereType<Opacity>(), isEmpty);

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });
  });
}
