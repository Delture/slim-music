import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';
import 'package:slim_music/src/widgets/qr_svg_view.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _UiCoreApi extends FakeCoreApi {
  Profile? mockProfile;
  final Map<int, LyricPayload> neteaseLyrics = {};
  final StreamController<LibraryUpdate> _updates =
      StreamController<LibraryUpdate>.broadcast();

  @override
  Future<Profile?> loadProfile() async => mockProfile;

  @override
  Future<LyricPayload> loadNeteaseLyric(int ncmId) async {
    return neteaseLyrics[ncmId] ?? const LyricPayload(lines: [], raw: '');
  }

  @override
  Stream<LibraryUpdate> get libraryUpdates => _updates.stream;

  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!_updates.isClosed) {
      await _updates.close();
    }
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

Future<AppRuntime> _pumpApp(
  WidgetTester tester, {
  required _UiCoreApi core,
  required FakeLibraryCoreApi libraryCore,
  required FakeAudioBackend backend,
}) async {
  late AppRuntime runtime;
  await tester.pumpWidget(
    SlimMusicBootstrapApp(
      runtimeLoader: () async {
        runtime = await AppRuntime.create(
          core: core,
          libraryCore: libraryCore,
          audioBackend: backend,
          awaitRestore: true,
        );
        return runtime;
      },
    ),
  );
  await tester.pumpAndSettle();
  return runtime;
}

Future<void> _unmountAndClean(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  testWidgets('LiquidGlassSurface 后端决策覆盖 Shader / 降级磨砂 / 纯色与高对比度兜底', (
    tester,
  ) async {
    late EffectiveGlassBackend whenShaderSupported;
    late EffectiveGlassBackend whenWindowsFallback;
    late EffectiveGlassBackend whenSolidMode;
    late EffectiveGlassBackend whenHighContrast;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildSlimTheme(
          brightness: Brightness.dark,
          accent: AccentId.terracotta,
          glassMode: GlassRenderMode.auto,
        ),
        home: Builder(
          builder: (context) {
            whenShaderSupported = LiquidGlassSurface.resolveBackend(
              context,
              shaderSupportedOverride: true,
              programReadyOverride: true,
            );
            whenWindowsFallback = LiquidGlassSurface.resolveBackend(
              context,
              shaderSupportedOverride: false,
              programReadyOverride: true,
            );
            whenSolidMode = LiquidGlassSurface.resolveBackend(
              context,
              modeOverride: GlassRenderMode.solid,
              shaderSupportedOverride: true,
              programReadyOverride: true,
            );
            return MediaQuery(
              data: const MediaQueryData(highContrast: true),
              child: Builder(
                builder: (hcContext) {
                  whenHighContrast = LiquidGlassSurface.resolveBackend(
                    hcContext,
                    shaderSupportedOverride: true,
                    programReadyOverride: true,
                  );
                  return const SizedBox.shrink();
                },
              ),
            );
          },
        ),
      ),
    );

    expect(whenShaderSupported, EffectiveGlassBackend.shader);
    expect(whenWindowsFallback, EffectiveGlassBackend.frostedFallback);
    expect(whenSolidMode, EffectiveGlassBackend.solid);
    expect(whenHighContrast, EffectiveGlassBackend.solid);
  });

  for (final entry in const <(String, Size)>[
    ('宽窗 1280x800', Size(1280, 800)),
    ('窄窗 760x720', Size(760, 720)),
    ('移动 390x844', Size(390, 844)),
  ]) {
    testWidgets('未登录每日推荐自动折叠且空队列无溢出（${entry.$1}）', (tester) async {
      final size = entry.$2;
      _setViewport(tester, size);
      final core = _UiCoreApi()..mockProfile = null;
      final libraryCore = FakeLibraryCoreApi();
      final backend = FakeAudioBackend();

      await _pumpApp(
        tester,
        core: core,
        libraryCore: libraryCore,
        backend: backend,
      );

      expect(find.byKey(const Key('daily-recommend-banner')), findsNothing);
      expect(find.text('登录网易云音乐'), findsOneWidget);

      if (size.width >= 720) {
        final capsuleFinder = find.byKey(const Key('desktop-player-capsule'));
        expect(capsuleFinder, findsOneWidget);
        final rect = tester.getRect(capsuleFinder);
        expect(rect.height, inInclusiveRange(58.0, 60.0));
        expect(rect.width, inInclusiveRange(620.0, 780.0));
        if (size.width >= 1000) {
          expect(rect.width, inInclusiveRange(680.0, 780.0));
        }
      } else {
        expect(find.byKey(const Key('mobile-player-bar')), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await _unmountAndClean(tester);
    });
  }

  testWidgets('长标题边界、已登录主页卡片、本地分组切换与 Esc 返回二级页', (
    tester,
  ) async {
    _setViewport(tester, const Size(1280, 800));
    const longTitle =
        '这是一首标题非常非常长用来测试桌面与窄窗不会发生横向溢出或者按钮顶穿胶囊边缘的曲目名称';
    final track1 = Track(
      id: 'local:/music/album1/song1.flac',
      source: TrackSource.local,
      title: longTitle,
      artists: const ['周杰伦', '特别合作艺人超长名字'],
      album: '叶惠美',
      durationMs: 245000,
      path: '/music/album1/song1.flac',
    );
    final dailyTrack = neteaseTrack(1001, title: '晴天');

    final core = _UiCoreApi()
      ..mockProfile = const Profile(userId: 9, nickname: '听歌人')
      ..settings = const Settings(
        accent: AccentId.terracotta,
        themeAppearance: ThemeAppearance.dark,
        localFolders: ['/music'],
      )
      ..session = PlaybackSession(
        queue: [track1],
        order: const [0],
        pos: 0,
        currentTime: const Duration(seconds: 30),
        wasPlaying: false,
      );
    final libraryCore = FakeLibraryCoreApi()
      ..dailyTracks = [dailyTrack]
      ..myPlaylists = [
        const Playlist(
          id: 501,
          name: '我喜欢的音乐',
          trackCount: 12,
          isLiked: true,
          owned: true,
          subscribed: false,
          creatorId: 9,
        ),
      ]
      ..localCachedTracks = [
        LocalTrack.fromTrack(
          track1,
          searchKey: 'zjl qt 叶惠美 $longTitle',
          sortKey: 'qingtian',
          artistKeys: const ['周杰伦'],
        ),
      ];
    libraryCore.scannedTracks = libraryCore.localCachedTracks;
    final backend = FakeAudioBackend();

    await _pumpApp(
      tester,
      core: core,
      libraryCore: libraryCore,
      backend: backend,
    );

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, const Color(0xFF1F1F1F));

    expect(find.byKey(const Key('daily-recommend-banner')), findsOneWidget);
    expect(find.text('我喜欢的音乐'), findsOneWidget);
    expect(find.text('叶惠美'), findsOneWidget);

    // 点击首页本地音乐分类胶囊「艺人」直接进入本地曲库二级页艺人视图
    await tester.tap(find.text('艺人'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('topbar-back-button')), findsOneWidget);
    expect(find.text('周杰伦'), findsOneWidget);

    // 在本地曲库二级页切到「专辑」并下钻专辑详情页
    await tester.tap(find.text('专辑'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('叶惠美'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('叶惠美'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('topbar-back-button')), findsOneWidget);
    expect(find.text('播放全部'), findsOneWidget);

    // Esc 逐级退回：专辑详情 -> 本地曲库 -> 主页
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('local-library-tab-bar')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('topbar-back-button')), findsNothing);
    expect(find.byKey(const Key('daily-recommend-banner')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmountAndClean(tester);
  });

  testWidgets('联合搜索页支持本地拼音实时匹配与网易云搜索', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    final localHit = LocalTrack.fromTrack(
      localTrack('qt', title: '晴天'),
      searchKey: '晴天 qingtian qt 周杰伦 zjl',
      sortKey: 'qingtian',
      artistKeys: const ['周杰伦'],
    );
    final ncmHit = neteaseTrack(888, title: '七里香');

    final core = _UiCoreApi();
    final libraryCore = FakeLibraryCoreApi()
      ..localCachedTracks = [localHit]
      ..searchResults = [ncmHit];
    final backend = FakeAudioBackend();

    await _pumpApp(
      tester,
      core: core,
      libraryCore: libraryCore,
      backend: backend,
    );

    await tester.tap(find.byKey(const Key('topbar-search-pill')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('search-input')), 'zjl');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('七里香'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmountAndClean(tester);
  });

  testWidgets('设置页明暗主题/强调色/材质模式切换与扫码二维码矢量渲染', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    final core = _UiCoreApi()
      ..settings = const Settings(
        accent: AccentId.red,
        themeAppearance: ThemeAppearance.dark,
      );
    final libraryCore = FakeLibraryCoreApi()
      ..qrKey = const QrKey(
        key: 'demo-key-123',
        svg:
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10" fill="#ffffff"/><path fill="#000000" d="M1 1h2v2h-2zM5 5h3v3h-3z"/></svg>',
      );
    final backend = FakeAudioBackend();

    final runtime = await _pumpApp(
      tester,
      core: core,
      libraryCore: libraryCore,
      backend: backend,
    );

    await tester.tap(find.byKey(const Key('topbar-avatar-button')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('陶土橙'));
    await tester.pumpAndSettle();

    expect(runtime.session.settings.themeAppearance, ThemeAppearance.light);
    expect(runtime.session.settings.accent, AccentId.terracotta);
    final lightScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(lightScaffold.backgroundColor, const Color(0xFFF5F5F7));

    await tester.tap(find.text('纯色模式'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('扫码登录'));
    await tester.pumpAndSettle();
    expect(find.byType(QrSvgView), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(QrSvgView), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmountAndClean(tester);
  });

  testWidgets('队列抽屉切歌/移出与全屏播放页逐行歌词点击 seek', (tester) async {
    _setViewport(tester, const Size(1280, 800));
    final t1 = neteaseTrack(101, title: '第一首');
    final t2 = neteaseTrack(102, title: '第二首');

    final core = _UiCoreApi()
      ..loadSourceHandler = ((id, refresh) async =>
          UrlPlaySource('https://example.com/$id.mp3', fromCache: false))
      ..session = PlaybackSession(
        queue: [t1, t2],
        order: const [0, 1],
        pos: 0,
        currentTime: const Duration(seconds: 1),
        wasPlaying: false,
      );
    core.neteaseLyrics[101] = const LyricPayload(
      lines: [
        LyricLine(
          time: Duration(seconds: 1),
          text: 'First line',
          translation: '第一句译文',
        ),
        LyricLine(
          time: Duration(seconds: 15),
          text: 'Second line',
          translation: '第二句译文',
        ),
      ],
      raw: '[00:01.00]First line\n[00:15.00]Second line',
    );
    final libraryCore = FakeLibraryCoreApi();
    final backend = FakeAudioBackend();

    final runtime = await _pumpApp(
      tester,
      core: core,
      libraryCore: libraryCore,
      backend: backend,
    );

    final coverTap = find.byTooltip('展开全屏播放页');
    expect(coverTap, findsOneWidget);
    await tester.tap(coverTap);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('now-playing-page')), findsOneWidget);
    expect(find.text('First line'), findsOneWidget);
    expect(find.text('第二句译文'), findsOneWidget);

    await tester.tap(find.text('Second line'));
    await tester.pumpAndSettle();
    expect(runtime.playback.state.position, const Duration(seconds: 15));

    await tester.tap(find.byTooltip('播放队列'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('queue-drawer-panel')), findsOneWidget);

    await tester.tap(find.text('第二首'));
    await tester.pumpAndSettle();
    expect(runtime.playback.state.current?.id, t2.id);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('queue-drawer-panel')), findsNothing);
    expect(find.byKey(const Key('now-playing-page')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('now-playing-page')), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmountAndClean(tester);
  });
}
