import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/ui/pages/home_page.dart';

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
}
