import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/ui/pages/home_page.dart';
import 'package:slim_music/src/ui/widgets/cover_card.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _Phase4CoreApi extends FakeCoreApi {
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

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<AppRuntime> _mount(
  WidgetTester tester, {
  required _Phase4CoreApi core,
  required FakeLibraryCoreApi libraryCore,
}) async {
  final runtime = await AppRuntime.create(
    core: core,
    libraryCore: libraryCore,
    audioBackend: FakeAudioBackend(),
    awaitRestore: true,
  );
  await tester.pumpWidget(
    SlimMusicShellApp(
      runtime: runtime,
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

List<LocalTrack> _buildManyLocalAlbums(int albumCount) {
  return [
    for (var i = 1; i <= albumCount; i++)
      LocalTrack.fromTrack(
        Track(
          id: 'local:/music/album_$i/song_$i.flac',
          source: TrackSource.local,
          title: '歌曲 $i',
          artists: ['歌手 ${(i % 5) + 1}'],
          album: '本地专辑 ${i.toString().padLeft(2, '0')}',
          durationMs: 210000 + i * 1000,
          path: '/music/album_$i/song_$i.flac',
          addedMs: 1700000000000 + i * 10000,
        ),
        searchKey: '歌曲 $i 歌手 ${(i % 5) + 1} 本地专辑 $i gq$i',
        sortKey: 'gequ_${i.toString().padLeft(2, '0')}',
        artistKeys: ['歌手 ${(i % 5) + 1}'],
      ),
  ];
}

double _relativeLuminance(Color color) {
  double linear(double channel) => channel <= 0.03928
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * linear(color.r) +
      0.7152 * linear(color.g) +
      0.0722 * linear(color.b);
}

double _contrastRatio(Color foreground, Color background) {
  final l1 = _relativeLuminance(foreground);
  final l2 = _relativeLuminance(background);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  group('Phase 4.1 每日推荐卡片比例重构', () {
    for (final size in const [Size(390, 844), Size(360, 780)]) {
      testWidgets('移动端（${size.width.toInt()}px）封面与右侧内容等高齐平，操作按钮单行不折行', (
        tester,
      ) async {
        _setViewport(tester, size);
        final core = _Phase4CoreApi()
          ..mockProfile = const Profile(userId: 1, nickname: '听歌人');
        final libraryCore = FakeLibraryCoreApi()
          ..dailyTracks = [
            neteaseTrack(1, title: '晴天'),
            neteaseTrack(2, title: '七里香'),
            neteaseTrack(3, title: '夜曲'),
          ];
        final runtime = await _mount(
          tester,
          core: core,
          libraryCore: libraryCore,
        );

        final bannerFinder = find.byKey(const Key('daily-recommend-banner'));
        final coverFinder = find.byKey(const Key('daily-recommend-cover'));
        final playBtnFinder = find.byKey(const Key('daily-play-all-btn'));
        final openBtnFinder = find.byKey(const Key('daily-open-list-btn'));

        expect(bannerFinder, findsOneWidget);
        expect(coverFinder, findsOneWidget);
        expect(playBtnFinder, findsOneWidget);
        expect(openBtnFinder, findsOneWidget);

        final bannerRect = tester.getRect(bannerFinder);
        final coverRect = tester.getRect(coverFinder);
        final playRect = tester.getRect(playBtnFinder);
        final openRect = tester.getRect(openBtnFinder);

        // 移动端封面 104x104，且与卡片上下内边距严格对称（无大片留白失衡）
        expect(coverRect.height, closeTo(104.0, 0.5));
        expect(bannerRect.height - coverRect.height, lessThanOrEqualTo(32.0));
        expect(
          (coverRect.top - bannerRect.top) - (bannerRect.bottom - coverRect.bottom),
          inInclusiveRange(-1.5, 1.5),
        );

        // 两个胶囊操作按钮位于同一水平行，不折行撑高卡片
        expect((playRect.top - openRect.top).abs(), lessThanOrEqualTo(1.5));
        expect(openRect.left, greaterThan(playRect.right));

        expect(tester.takeException(), isNull);
        await _dispose(tester, runtime);
      });
    }
  });

  group('Phase 4.1 每日推荐卡片纯灰底样式与对比度', () {
    for (final appearance in const [
      ThemeAppearance.dark,
      ThemeAppearance.light,
    ]) {
      for (final size in const [Size(390, 844), Size(1280, 800)]) {
        final themeLabel = appearance == ThemeAppearance.dark ? '深色' : '浅色';
        testWidgets(
          '$themeLabel主题 ${size.width.toInt()}px 下每日推荐为纯灰底无渐变、对比度清晰且无溢出',
          (tester) async {
            _setViewport(tester, size);
            final core = _Phase4CoreApi()
              ..mockProfile = const Profile(userId: 1, nickname: '听歌人')
              ..settings = Settings(themeAppearance: appearance);
            final libraryCore = FakeLibraryCoreApi()
              ..dailyTracks = [
                neteaseTrack(1, title: '晴天'),
                neteaseTrack(2, title: '七里香'),
                neteaseTrack(3, title: '夜曲'),
              ];
            final runtime = await _mount(
              tester,
              core: core,
              libraryCore: libraryCore,
            );

            final bannerFinder = find.byKey(const Key('daily-recommend-banner'));
            expect(bannerFinder, findsOneWidget);
            final bannerContext = tester.element(bannerFinder);
            final palette = bannerContext.palette;
            final material = tester.widget<Material>(bannerFinder);
            final bg = material.color;

            // 纯灰底：使用 SlimPalette.surfaceRaised 中性灰，明暗主题分别与画布区分
            expect(bg, palette.surfaceRaised);
            expect(bg, isNot(palette.canvas));
            expect(palette.isDark, appearance == ThemeAppearance.dark);
            if (appearance == ThemeAppearance.light) {
              expect(bg, isNot(const Color(0xFFFFFFFF)));
            }
            final channelSpread =
                [bg!.r, bg.g, bg.b].reduce(math.max) -
                [bg.r, bg.g, bg.b].reduce(math.min);
            expect(channelSpread, lessThan(0.05));

            // 卡片背景装饰不含线性/径向/扫描渐变，保留圆角与边框
            final cardContainer = tester.widget<Container>(
              find
                  .descendant(
                    of: bannerFinder,
                    matching: find.byType(Container),
                  )
                  .first,
            );
            final decoration = cardContainer.decoration as BoxDecoration;
            expect(decoration.gradient, isNull);
            expect(decoration.gradient, isNot(isA<LinearGradient>()));
            expect(decoration.gradient, isNot(isA<RadialGradient>()));
            expect(decoration.gradient, isNot(isA<SweepGradient>()));
            expect(decoration.borderRadius, BorderRadius.circular(20));
            expect(decoration.border, isNotNull);

            // 卡片内部所有装饰框均无渐变
            final decoratedBoxes = tester.widgetList<DecoratedBox>(
              find.descendant(
                of: bannerFinder,
                matching: find.byType(DecoratedBox),
              ),
            );
            for (final box in decoratedBoxes) {
              final deco = box.decoration;
              if (deco is BoxDecoration) {
                expect(deco.gradient, isNull);
              }
            }

            // 标题与副标题在纯灰底上满足 WCAG AA 正文对比度（>= 4.5）
            final titleText = tester.widget<Text>(find.text('每日推荐'));
            expect(titleText.style?.color, palette.textPrimary);
            expect(
              _contrastRatio(titleText.style!.color!, bg),
              greaterThanOrEqualTo(4.5),
            );

            final subtitleText = tester.widget<Text>(
              find.text('晴天 · 七里香 · 夜曲'),
            );
            expect(subtitleText.style?.color, palette.textSecondary);
            expect(
              _contrastRatio(subtitleText.style!.color!, bg),
              greaterThanOrEqualTo(4.5),
            );

            // 操作按钮保持主题色可读性
            final theme = Theme.of(bannerContext);
            final playBtn = tester.widget<FilledButton>(
              find.byKey(const Key('daily-play-all-btn')),
            );
            final openBtn = tester.widget<OutlinedButton>(
              find.byKey(const Key('daily-open-list-btn')),
            );
            final playBg =
                playBtn.style?.backgroundColor?.resolve(const <WidgetState>{}) ??
                theme.filledButtonTheme.style?.backgroundColor?.resolve(
                  const <WidgetState>{},
                );
            final playFg =
                playBtn.style?.foregroundColor?.resolve(const <WidgetState>{}) ??
                theme.filledButtonTheme.style?.foregroundColor?.resolve(
                  const <WidgetState>{},
                );
            expect(playBg, palette.accent);
            expect(playFg, palette.onAccent);

            final openFg =
                openBtn.style?.foregroundColor?.resolve(const <WidgetState>{}) ??
                theme.outlinedButtonTheme.style?.foregroundColor?.resolve(
                  const <WidgetState>{},
                );
            expect(openFg, palette.textPrimary);
            expect(_contrastRatio(openFg!, bg), greaterThanOrEqualTo(4.5));

            // 操作按钮位于卡片内且无布局溢出
            final bannerRect = tester.getRect(bannerFinder);
            final playRect = tester.getRect(
              find.byKey(const Key('daily-play-all-btn')),
            );
            final openRect = tester.getRect(
              find.byKey(const Key('daily-open-list-btn')),
            );
            expect(bannerRect.contains(playRect.center), isTrue);
            expect(bannerRect.contains(openRect.center), isTrue);
            expect(tester.takeException(), isNull);

            await _dispose(tester, runtime);
          },
        );
      }
    }

    testWidgets('每日推荐纯灰底卡片未登录自动折叠，已登录点击进入详情页并可返回', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));

      // 未登录时自动折叠，不展示每日推荐卡片
      final loggedOutCore = _Phase4CoreApi()..mockProfile = null;
      final loggedOutRuntime = await _mount(
        tester,
        core: loggedOutCore,
        libraryCore: FakeLibraryCoreApi(),
      );
      expect(find.byKey(const Key('daily-recommend-banner')), findsNothing);
      await _dispose(tester, loggedOutRuntime);

      // 已登录点击每日推荐卡片主体进入详情页，返回后仍保持纯灰底无渐变
      final loggedInCore = _Phase4CoreApi()
        ..mockProfile = const Profile(userId: 1, nickname: '听歌人')
        ..settings = const Settings(themeAppearance: ThemeAppearance.dark);
      final loggedInLibrary = FakeLibraryCoreApi()
        ..dailyTracks = [neteaseTrack(1, title: '晴天')];
      final loggedInRuntime = await _mount(
        tester,
        core: loggedInCore,
        libraryCore: loggedInLibrary,
      );

      final bannerFinder = find.byKey(const Key('daily-recommend-banner'));
      expect(bannerFinder, findsOneWidget);

      await tester.tap(
        find.descendant(of: bannerFinder, matching: find.text('每日推荐')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('topbar-back-button')), findsOneWidget);
      expect(find.text('晴天'), findsOneWidget);

      await tester.tap(find.byKey(const Key('topbar-back-button')));
      await tester.pumpAndSettle();
      expect(bannerFinder, findsOneWidget);
      final bannerContext = tester.element(bannerFinder);
      final palette = bannerContext.palette;
      expect(
        tester.widget<Material>(bannerFinder).color,
        palette.surfaceRaised,
      );
      final returnedCard = tester.widget<Container>(
        find
            .descendant(of: bannerFinder, matching: find.byType(Container))
            .first,
      );
      expect((returnedCard.decoration as BoxDecoration).gradient, isNull);
      expect(tester.takeException(), isNull);

      await _dispose(tester, loggedInRuntime);
    });
  });

  group('Phase 4.2 首页本地音乐方案 A 与专属本地曲库二级页', () {
    testWidgets('首页横向预览严格上限 <= 10 项并展示分类胶囊与查看全部轻卡片', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));
      final tracks = _buildManyLocalAlbums(15);
      final core = _Phase4CoreApi()
        ..settings = const Settings(localFolders: ['/music']);
      final libraryCore = FakeLibraryCoreApi()
        ..localCachedTracks = tracks
        ..scannedTracks = tracks
        ..localPlaylists = [
          LocalPlaylist(
            id: 'lp-1',
            name: '自建收藏',
            tracks: const [],
            updatedAt: 1,
          ),
        ];

      final runtime = await _mount(
        tester,
        core: core,
        libraryCore: libraryCore,
      );

      // 分类胶囊全部可见
      expect(find.byKey(const Key('home-local-category-row')), findsOneWidget);
      expect(find.byKey(const Key('home-local-cat-all')), findsOneWidget);
      expect(find.byKey(const Key('home-local-cat-album')), findsOneWidget);
      expect(find.byKey(const Key('home-local-cat-artist')), findsOneWidget);
      expect(find.byKey(const Key('home-local-cat-folder')), findsOneWidget);
      expect(
        find.byKey(const Key('home-local-cat-localPlaylists')),
        findsOneWidget,
      );

      // 横向精选预览严格截断至 <= 10 项 + 尾部「查看全部」轻卡片
      final railFinder = find.byKey(const Key('home-local-preview-rail'));
      expect(railFinder, findsOneWidget);
      final railList = tester.widget<ListView>(
        find.descendant(of: railFinder, matching: find.byType(ListView)),
      );
      expect(railList.scrollDirection, Axis.horizontal);

      // SliverChildBuilderDelegate 含 separator：10 个预览 + 1 个查看全部 = 11 项 -> childCount = 21
      final delegate =
          railList.childrenDelegate as SliverChildBuilderDelegate;
      expect(
        delegate.estimatedChildCount,
        (HomePage.maxLocalPreviewItems + 1) * 2 - 1,
      );

      // 滚动横向预览末尾，验证第 10 项（index 9）与查看全部轻卡片存在，且不存在第 11 项（index 10）
      final railScrollable = find.descendant(
        of: railFinder,
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('home-local-preview-more-card')),
        240,
        scrollable: railScrollable,
      );
      expect(find.byKey(const Key('home-local-preview-item-9')), findsOneWidget);
      expect(find.byKey(const Key('home-local-preview-item-10')), findsNothing);
      expect(
        find.byKey(const Key('home-local-preview-more-card')),
        findsOneWidget,
      );

      // 点击「查看全部」进入专属本地曲库二级页
      await tester.tap(find.byKey(const Key('home-local-preview-more-card')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('local-library-scroll')), findsOneWidget);
      expect(find.byKey(const Key('local-library-tab-bar')), findsOneWidget);
      expect(find.byKey(const Key('local-library-grid')), findsOneWidget);

      // 切换「全部歌曲」使用真虚拟滚动 SliverList 并支持关键词筛选
      await tester.tap(find.text('全部歌曲'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('local-library-track-list')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('local-library-filter-input')),
        'gq12',
      );
      await tester.pumpAndSettle();
      expect(find.text('歌曲 12'), findsOneWidget);
      expect(find.text('歌曲 1'), findsNothing);

      // 清空筛选后切至「本地歌单」可见已有本地歌单
      await tester.tap(find.byTooltip('清空筛选'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('本地歌单'));
      await tester.pumpAndSettle();
      expect(find.text('自建收藏'), findsOneWidget);

      // Esc 返回首页
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-local-preview-rail')), findsOneWidget);

      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });
  });

  group('Phase 4.3 设置页重排减字与去除目录多余横线', () {
    testWidgets('桌面端居中限宽 <= 720px，本地目录圆角框上方无多余 Divider，已删冗余解释文案', (
      tester,
    ) async {
      _setViewport(tester, const Size(1280, 800));
      final core = _Phase4CoreApi()
        ..settings = const Settings(
          localFolders: ['/Users/delt/Music', '/Users/delt/Lossless'],
        );
      final libraryCore = FakeLibraryCoreApi();

      final runtime = await _mount(
        tester,
        core: core,
        libraryCore: libraryCore,
      );

      await tester.tap(find.byKey(const Key('topbar-avatar-button')));
      await tester.pumpAndSettle();

      // 桌面端内容区居中且限宽 <= 720
      final containerRect = tester.getRect(
        find.byKey(const Key('settings-content-container')),
      );
      expect(containerRect.width, lessThanOrEqualTo(720.5));
      expect(
        (containerRect.center.dx - 640.0).abs(),
        lessThanOrEqualTo(2.0),
      );

      // 本地音乐分组内目录列表上方与目录卡片之间不存在多余 Divider
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings-local-folders-block')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Music'), findsOneWidget);
      expect(find.text('Lossless'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-local-group')),
          matching: find.byType(Divider),
        ),
        findsNothing,
      );

      // 冗余解释性副标题已彻底删除
      expect(find.textContaining('纯中性灰 #1F1F1F'), findsNothing);
      expect(find.textContaining('MD3 色彩角色'), findsNothing);
      expect(find.textContaining('自动增量索引标签与封面'), findsNothing);
      expect(find.textContaining('LRU 自动淘汰'), findsNothing);
      expect(find.textContaining('已自动脱敏凭据'), findsNothing);

      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });

    testWidgets('移动端设置页紧凑无溢出，音质与缓存上限胶囊选择器正常保存', (tester) async {
      _setViewport(tester, const Size(390, 844));
      final core = _Phase4CoreApi()
        ..settings = const Settings(
          quality: AudioQuality.exhigh,
          audioCacheMaxMb: 2048,
        );
      final libraryCore = FakeLibraryCoreApi();

      final runtime = await _mount(
        tester,
        core: core,
        libraryCore: libraryCore,
      );

      await tester.tap(find.byKey(const Key('topbar-avatar-button')));
      await tester.pumpAndSettle();

      // 切换在线音质
      await tester.tap(find.byKey(const Key('settings-quality-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('无损 FLAC').last);
      await tester.pumpAndSettle();
      expect(runtime.session.settings.quality, AudioQuality.lossless);

      // 滚动将「缓存上限」带到悬浮播放栏上方安全交互区并切换为 5 GB
      await tester.drag(find.byType(ListView).first, const Offset(0, -320));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-cache-limit-picker')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('5 GB').last);
      await tester.pumpAndSettle();
      expect(runtime.session.settings.audioCacheMaxMb, 5120);

      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });
  });

  group('首屏与滚动性能回归', () {
    testWidgets('首页歌单墙使用惰性 SliverGrid，不构建屏外卡片且无 shrinkWrap GridView', (
      tester,
    ) async {
      _setViewport(tester, const Size(800, 600));
      final core = _Phase4CoreApi()
        ..mockProfile = const Profile(userId: 1, nickname: '听歌人');
      final libraryCore = FakeLibraryCoreApi()
        ..myPlaylists = [
          for (var i = 1; i <= 60; i++)
            Playlist(
              id: i,
              name: '歌单 ${i.toString().padLeft(2, '0')}',
              trackCount: i,
              isLiked: false,
              owned: true,
              subscribed: false,
              creatorId: 1,
            ),
        ];

      final runtime = await _mount(
        tester,
        core: core,
        libraryCore: libraryCore,
      );

      final scroll = find.byType(CustomScrollView);
      expect(scroll, findsOneWidget);
      expect(find.byKey(const Key('home-playlist-grid')), findsOneWidget);
      expect(find.byType(GridView), findsNothing);

      final builtCount = tester.widgetList(find.byType(CoverCard)).length;
      expect(builtCount, greaterThan(0));
      expect(builtCount, lessThan(60));

      await tester.drag(scroll.first, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(tester.widgetList(find.byType(CoverCard)).length, greaterThan(0));
      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });

    testWidgets('首页首屏滚动内容叠加 MediaQuery.padding.top 以避让悬浮顶栏', (
      tester,
    ) async {
      _setViewport(tester, const Size(800, 700));
      final core = _Phase4CoreApi();
      final libraryCore = FakeLibraryCoreApi();
      final runtime = await AppRuntime.create(
        core: core,
        libraryCore: libraryCore,
        audioBackend: FakeAudioBackend(),
        awaitRestore: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildSlimTheme(
            brightness: Brightness.dark,
            accent: AccentId.terracotta,
          ),
          darkTheme: buildSlimTheme(
            brightness: Brightness.dark,
            accent: AccentId.terracotta,
          ),
          themeMode: ThemeMode.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(padding: const EdgeInsets.only(top: 52)),
            child: child!,
          ),
          home: HomePage(runtime: runtime, onNavigate: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      final headerTop = tester.getTopLeft(find.text('网易云歌单')).dy;
      expect(headerTop, greaterThanOrEqualTo(60.0));
      expect(headerTop, lessThan(80.0));
      expect(tester.takeException(), isNull);
      await _dispose(tester, runtime);
    });
  });
}
