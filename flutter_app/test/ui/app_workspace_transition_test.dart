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
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final runtime = await AppRuntime.create(
    core: core,
    libraryCore: libraryCore,
    audioBackend: FakeAudioBackend(),
    awaitRestore: true,
  );
  await tester.pumpWidget(
    SlimMusicShellApp(runtime: runtime, enableSilentUpdateCheck: false),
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
}
