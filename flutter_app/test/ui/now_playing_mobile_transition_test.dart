import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_motion.dart';
import 'package:slim_music/src/ui/widgets/apple_media_icons.dart';
import 'package:slim_music/src/ui/widgets/desktop_window_chrome.dart';
import 'package:slim_music/src/widgets/cover_art.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

const ValueKey<String> _mobileCoverKey = ValueKey<String>('mobile-cover');
const ValueKey<String> _mobileLyricsKey = ValueKey<String>('mobile-lyrics');
const Key _switcherKey = Key('np-mobile-content-switcher');
const Key _headerSlotKey = Key('np-mobile-lyrics-header-slot');
const Key _metaSlotKey = Key('np-mobile-meta-slot');
const Key _toggleKey = Key('np-mobile-lyrics-toggle');
const Key _lyricsHeaderKey = Key('np-mobile-lyrics-header');

final List<int> _kTransparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAABmJLR0QA/wD/AP+gvaeTAAAACXBIWXMAAAsTAAALEwEAmpwYAAAAB3RJTUUH5gMQFwcdLl4wmwAAAAtJREFUCNdjYAACAAAFAAHiJgWbAAAAAElFTkSuQmCC',
);

class _TransitionCoreApi extends FakeCoreApi {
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

class _MotionHttpState {
  final List<Uri> requests = <Uri>[];
  final List<int> body = _kTransparentPng;
}

class _MotionTestHttpOverrides extends HttpOverrides {
  _MotionTestHttpOverrides(this.state);

  final _MotionHttpState state;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _MotionHttpClient(state);
}

class _MotionHttpClient extends Fake implements HttpClient {
  _MotionHttpClient(this.state);

  final _MotionHttpState state;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _MotionHttpRequest(state, url);
}

class _MotionHttpRequest extends Fake implements HttpClientRequest {
  _MotionHttpRequest(this.state, this.uri);

  final _MotionHttpState state;

  @override
  final Uri uri;

  @override
  final _MotionHttpHeaders headers = _MotionHttpHeaders();

  @override
  Future<HttpClientResponse> close() async {
    state.requests.add(uri);
    return _MotionHttpResponse(HttpStatus.ok, state.body);
  }
}

class _MotionHttpHeaders extends Fake implements HttpHeaders {
  final Map<String, List<String>> values = <String, List<String>>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    values.putIfAbsent(name.toLowerCase(), () => <String>[]).add('$value');
  }

  @override
  String? value(String name) {
    final list = values[name.toLowerCase()];
    return (list == null || list.isEmpty) ? null : list.first;
  }

  @override
  List<String>? operator [](String name) => values[name.toLowerCase()];
}

class _MotionHttpResponse extends Fake implements HttpClientResponse {
  _MotionHttpResponse(this.statusCode, this.body);

  @override
  final int statusCode;
  final List<int> body;

  @override
  int get contentLength => body.length;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.decompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(body).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Future<E> drain<E>([E? futureValue]) =>
      Stream<List<int>>.value(body).drain<E>(futureValue);
}

Track _coverTrack(int id, String title) {
  return Track(
    id: 'ncm:$id',
    source: TrackSource.netease,
    title: title,
    artists: const ['周杰伦'],
    album: '叶惠美',
    durationMs: 240000,
    cover: 'https://example.com/motion-cover.jpg',
    path: null,
    ncmId: id,
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int rounds = 6}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<AppRuntime> _mountMobileNowPlaying(
  WidgetTester tester, {
  required _TransitionCoreApi core,
  required String openTitle,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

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

  await tester.tap(find.text(openTitle));
  await tester.pumpAndSettle();
  await _pumpFrames(tester);
  return runtime;
}

Future<void> _disposeShell(WidgetTester tester, AppRuntime runtime) async {
  await tester.pumpWidget(const SizedBox.shrink());
  unawaited(runtime.dispose());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  late HttpOverrides? previousOverrides;
  late _MotionHttpState httpState;

  setUp(() {
    previousOverrides = HttpOverrides.current;
    httpState = _MotionHttpState();
    HttpOverrides.global = _MotionTestHttpOverrides(httpState);
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
  });

  tearDown(() {
    HttpOverrides.global = previousOverrides;
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
  });

  testWidgets('移动端封面与歌词切换存在平滑转场，中间帧双视图共存且状态不重建', (
    tester,
  ) async {
    final track = _coverTrack(901, '动效测试曲');
    final core = _TransitionCoreApi()
      ..session = PlaybackSession(
        queue: [track],
        order: const [0],
        pos: 0,
        currentTime: const Duration(seconds: 6),
        wasPlaying: false,
      );
    core.lyrics[901] = const LyricPayload(
      lines: [
        LyricLine(
          time: Duration(seconds: 2),
          text: '故事的小黄花',
          translation: 'The little yellow flower of the story',
        ),
        LyricLine(
          time: Duration(seconds: 15),
          text: '从出生那年就飘着',
          translation: 'Has been floating since the year I was born',
        ),
        LyricLine(time: Duration(seconds: 30), text: '童年的荡秋千'),
        LyricLine(time: Duration(seconds: 45), text: '随记忆一直晃到现在'),
        LyricLine(time: Duration(seconds: 60), text: '吹着前奏望着天空'),
        LyricLine(time: Duration(seconds: 75), text: '我想起花瓣试着掉落'),
        LyricLine(time: Duration(seconds: 90), text: '为你翘课的那一天'),
        LyricLine(time: Duration(seconds: 105), text: '花落的那一天'),
        LyricLine(time: Duration(seconds: 120), text: '教室的那一间'),
        LyricLine(time: Duration(seconds: 135), text: '我怎么看不见'),
      ],
      raw: '',
    );

    final runtime = await _mountMobileNowPlaying(
      tester,
      core: core,
      openTitle: '动效测试曲',
    );

    expect(find.byKey(const Key('now-playing-page')), findsOneWidget);
    final switcherFinder = find.byKey(_switcherKey);
    expect(switcherFinder, findsOneWidget);
    final initialSwitcherState = tester.state(switcherFinder);

    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsNothing);
    expect(tester.getSize(find.byKey(_headerSlotKey)).height, 0);
    final coverModeMetaHeight = tester.getSize(find.byKey(_metaSlotKey)).height;
    expect(coverModeMetaHeight, greaterThan(40));
    expect(
      find.descendant(
        of: find.byKey(_mobileCoverKey),
        matching: find.byIcon(Icons.music_note_rounded),
      ),
      findsNothing,
    );
    expect(httpState.requests, isNotEmpty);
    final initialRequests = httpState.requests.length;
    final initialPosition = runtime.playback.state.position;

    double stageOpacity(ValueKey<String> key) {
      final fades = find.ancestor(
        of: find.byKey(key),
        matching: find.byType(FadeTransition),
      );
      expect(fades, findsWidgets);
      return tester.widget<FadeTransition>(fades.first).opacity.value;
    }

    // 切换到歌词：逐段采样验证严格串行 Fade-Through，全程任意帧封面与歌词绝不同时可见（零重叠）
    await tester.tap(find.byKey(_toggleKey));
    await tester.pump();

    double slotOpacity(Key slotKey) {
      final fades = find.descendant(
        of: find.byKey(slotKey),
        matching: find.byType(FadeTransition),
      );
      if (fades.evaluate().isEmpty) return 0.0;
      return tester.widget<FadeTransition>(fades.first).opacity.value;
    }

    // 前半程（约 25%）：封面与底部曲目信息退场中，歌词与顶部歌词条严格为 0（绝不重叠）
    await tester.pump(
      Duration(milliseconds: (SlimMotion.standard.inMilliseconds * 0.25).round()),
    );
    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);
    final coverFadeEarly = stageOpacity(_mobileCoverKey);
    final lyricsFadeEarly = stageOpacity(_mobileLyricsKey);
    expect(coverFadeEarly, greaterThan(0.0));
    expect(coverFadeEarly, lessThan(1.0));
    expect(lyricsFadeEarly, 0.0);
    expect(slotOpacity(_metaSlotKey), greaterThan(0.0));
    expect(slotOpacity(_headerSlotKey), 0.0);
    expect(coverFadeEarly * lyricsFadeEarly, 0.0);

    // 后半程（约 72%）：封面与底部曲目信息已彻底退至 0，歌词与顶部歌词条平滑浮现（绝不重叠）
    await tester.pump(
      Duration(milliseconds: (SlimMotion.standard.inMilliseconds * 0.47).round()),
    );
    final coverFadeLate = stageOpacity(_mobileCoverKey);
    final lyricsFadeLate = stageOpacity(_mobileLyricsKey);
    expect(coverFadeLate, 0.0);
    expect(lyricsFadeLate, greaterThan(0.0));
    expect(lyricsFadeLate, lessThan(1.0));
    expect(slotOpacity(_metaSlotKey), 0.0);
    expect(slotOpacity(_headerSlotKey), greaterThan(0.0));
    expect(coverFadeLate * lyricsFadeLate, 0.0);
    expect(identical(initialSwitcherState, tester.state(switcherFinder)), isTrue);

    // 动画结束：仅保留歌词视图，顶部紧凑歌词条完全显现、底部曲目信息卸载收起为 0
    await tester.pumpAndSettle();
    expect(find.byKey(_mobileCoverKey), findsNothing);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);
    expect(find.text('故事的小黄花'), findsOneWidget);
    final settledHeaderHeight = tester
        .getSize(find.byKey(_headerSlotKey))
        .height;
    expect(settledHeaderHeight, greaterThan(0.0));
    expect(tester.getSize(find.byKey(_metaSlotKey)).height, 0);
    expect(identical(initialSwitcherState, tester.state(switcherFinder)), isTrue);
    final requestsAfterLyrics = httpState.requests.length;
    expect(requestsAfterLyrics, greaterThanOrEqualTo(initialRequests));

    // 歌词视图滚动正常，且播放状态未被重建或改变
    final lyricsList = find.byKey(const Key('now-playing-lyrics-list'));
    expect(lyricsList, findsOneWidget);
    await tester.drag(lyricsList, const Offset(0, -160));
    await tester.pumpAndSettle();
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: lyricsList, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.pixels, greaterThan(0));
    expect(runtime.playback.state.current?.id, track.id);
    expect(runtime.playback.state.position, initialPosition);

    // 点击顶部紧凑歌词条切回封面：同样遵循严格串行 Fade-Through，全程任意帧绝不重叠
    await tester.tap(find.byKey(_lyricsHeaderKey));
    await tester.pump();
    await tester.pump(
      Duration(milliseconds: (SlimMotion.standard.inMilliseconds * 0.25).round()),
    );

    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);
    final backLyricsEarly = stageOpacity(_mobileLyricsKey);
    final backCoverEarly = stageOpacity(_mobileCoverKey);
    expect(backLyricsEarly, greaterThan(0.0));
    expect(backLyricsEarly, lessThan(1.0));
    expect(backCoverEarly, 0.0);
    expect(backLyricsEarly * backCoverEarly, 0.0);

    await tester.pump(
      Duration(milliseconds: (SlimMotion.standard.inMilliseconds * 0.47).round()),
    );
    final backLyricsLate = stageOpacity(_mobileLyricsKey);
    final backCoverLate = stageOpacity(_mobileCoverKey);
    expect(backLyricsLate, 0.0);
    expect(backCoverLate, greaterThan(0.0));
    expect(backCoverLate, lessThan(1.0));
    expect(backLyricsLate * backCoverLate, 0.0);

    await tester.pumpAndSettle();
    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsNothing);
    expect(tester.getSize(find.byKey(_headerSlotKey)).height, 0);
    expect(
      tester.getSize(find.byKey(_metaSlotKey)).height,
      closeTo(coverModeMetaHeight, 0.5),
    );
    expect(identical(initialSwitcherState, tester.state(switcherFinder)), isTrue);
    // 已加载封面命中图片缓存，切回时不重复发起请求、不闪烁占位
    expect(httpState.requests.length, requestsAfterLyrics);
    expect(
      find.descendant(
        of: find.byKey(_mobileCoverKey),
        matching: find.byIcon(Icons.music_note_rounded),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('now-playing-page')),
        matching: find.byType(CoverArt),
      ),
      findsOneWidget,
    );
    expect(runtime.playback.state.current?.id, track.id);
    expect(runtime.playback.state.position, initialPosition);
    expect(tester.takeException(), isNull);

    await _disposeShell(tester, runtime);
  });

  testWidgets('点击封面切入歌词、歌词跳转与快速连续切换均正常', (tester) async {
    final track = _coverTrack(902, '快速切换曲');
    final core = _TransitionCoreApi()
      ..session = PlaybackSession(
        queue: [track],
        order: const [0],
        pos: 0,
        currentTime: const Duration(seconds: 4),
        wasPlaying: false,
      );
    core.lyrics[902] = const LyricPayload(
      lines: [
        LyricLine(time: Duration(seconds: 2), text: '第一句歌词'),
        LyricLine(time: Duration(seconds: 18), text: '第二句歌词'),
      ],
      raw: '',
    );

    final runtime = await _mountMobileNowPlaying(
      tester,
      core: core,
      openTitle: '快速切换曲',
    );

    // 点击封面进入歌词视图，中间帧双视图共存
    await tester.tap(find.byKey(_mobileCoverKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byKey(_mobileCoverKey), findsNothing);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);

    // 歌词逐行点击 seek 仍保持可用
    await tester.tap(find.text('第二句歌词'));
    await tester.pumpAndSettle();
    expect(runtime.playback.state.position, const Duration(seconds: 18));

    // 在退场动画尚未结束时连续切换，验证不会出现重复 GlobalKey 等异常
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.byKey(_toggleKey));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);
    expect(find.byKey(_mobileCoverKey), findsNothing);
    expect(tester.takeException(), isNull);

    await _disposeShell(tester, runtime);
  });

  testWidgets('系统开启减少动效时封面与歌词切换立即完成', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final track = _coverTrack(903, '减动效曲');
    final core = _TransitionCoreApi()
      ..session = PlaybackSession(
        queue: [track],
        order: const [0],
        pos: 0,
        currentTime: const Duration(seconds: 3),
        wasPlaying: false,
      );
    core.lyrics[903] = const LyricPayload(
      lines: [LyricLine(time: Duration(seconds: 1), text: '静态切换歌词')],
      raw: '',
    );

    final runtime = await _mountMobileNowPlaying(
      tester,
      core: core,
      openTitle: '减动效曲',
    );

    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsNothing);

    await tester.tap(find.byKey(_toggleKey));
    await tester.pump();
    expect(find.byKey(_mobileCoverKey), findsNothing);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);
    expect(tester.getSize(find.byKey(_headerSlotKey)).height, greaterThan(40));
    expect(tester.getSize(find.byKey(_metaSlotKey)).height, 0);

    await tester.tap(find.byKey(_lyricsHeaderKey));
    await tester.pump();
    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(find.byKey(_mobileLyricsKey), findsNothing);
    expect(tester.getSize(find.byKey(_headerSlotKey)).height, 0);
    expect(tester.getSize(find.byKey(_metaSlotKey)).height, greaterThan(40));
    expect(tester.takeException(), isNull);

    await _disposeShell(tester, runtime);
  });

  testWidgets('切封面↔歌词期间主舞台高度恒定、不重复下载封面且长歌词自动定位当前行', (
    tester,
  ) async {
    final track = _coverTrack(904, '长歌词定位曲');
    final core = _TransitionCoreApi()
      ..session = PlaybackSession(
        queue: [track],
        order: const [0],
        pos: 0,
        currentTime: const Duration(seconds: 82),
        wasPlaying: false,
      );
    core.lyrics[904] = LyricPayload(
      lines: [
        for (var i = 0; i < 30; i++)
          LyricLine(
            time: Duration(seconds: i * 4),
            text: '第${i + 1}行性能压测中文歌词',
            translation: i.isEven ? 'Translation line ${i + 1}' : null,
          ),
      ],
      raw: '',
    );

    final runtime = await _mountMobileNowPlaying(
      tester,
      core: core,
      openTitle: '长歌词定位曲',
    );

    final stageFinder = find.byKey(const ValueKey<String>('np-mobile-stage'));
    expect(stageFinder, findsOneWidget);
    final coverStageHeight = tester.getSize(stageFinder).height;
    expect(coverStageHeight, greaterThan(200));

    // 打开播放页后封面与氛围层收敛到缩略图/大图两档（最多 2 次请求）
    expect(httpState.requests, isNotEmpty);
    final requestsAtCover = httpState.requests.length;
    expect(requestsAtCover, lessThanOrEqualTo(2));

    await tester.tap(find.byKey(_toggleKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getSize(stageFinder).height, coverStageHeight);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getSize(stageFinder).height, coverStageHeight);
    await tester.pumpAndSettle();
    expect(tester.getSize(stageFinder).height, coverStageHeight);
    expect(find.byKey(_mobileLyricsKey), findsOneWidget);
    expect(find.byKey(_mobileCoverKey), findsNothing);
    // 歌词页复用同一封面缩略图档位，不再重复发起网络请求
    expect(httpState.requests.length, requestsAtCover);

    // 82s 对应第 21 行：长歌词列表自动定位到中部而非停在顶部
    final lyricsList = find.byKey(const Key('now-playing-lyrics-list'));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: lyricsList, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.pixels, greaterThan(0));
    expect(find.text('第21行性能压测中文歌词'), findsOneWidget);

    await tester.tap(find.byKey(_lyricsHeaderKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getSize(stageFinder).height, coverStageHeight);
    await tester.pumpAndSettle();
    expect(tester.getSize(stageFinder).height, coverStageHeight);
    expect(find.byKey(_mobileCoverKey), findsOneWidget);
    expect(httpState.requests.length, requestsAtCover);
    expect(tester.takeException(), isNull);

    await _disposeShell(tester, runtime);
  });

  for (final appearance in const <ThemeAppearance>[
    ThemeAppearance.dark,
    ThemeAppearance.light,
  ]) {
    testWidgets(
      '${appearance.name} 主题下移动端播放页保持沉浸无玻璃，封面/歌词态与纯图标轻圆底控制键',
      (tester) async {
        final track = _coverTrack(905, '沉浸无玻璃曲');
        final core = _TransitionCoreApi()
          ..settings = Settings(themeAppearance: appearance)
          ..session = PlaybackSession(
            queue: [track],
            order: const [0],
            pos: 0,
            currentTime: const Duration(seconds: 6),
            wasPlaying: false,
          );
        core.lyrics[905] = const LyricPayload(
          lines: [
            LyricLine(time: Duration(seconds: 2), text: '沉浸歌词第一句'),
            LyricLine(time: Duration(seconds: 18), text: '沉浸歌词第二句'),
          ],
          raw: '',
        );

        final runtime = await _mountMobileNowPlaying(
          tester,
          core: core,
          openTitle: '沉浸无玻璃曲',
        );

        final npPage = find.byKey(const Key('now-playing-page'));
        expect(npPage, findsOneWidget);
        expect(
          Theme.of(tester.element(npPage)).brightness,
          appearance == ThemeAppearance.dark
              ? Brightness.dark
              : Brightness.light,
        );

        void expectImmersiveNoGlass(String phase) {
          expect(
            find.descendant(
              of: npPage,
              matching: find.byType(LiquidGlassSurface),
            ),
            findsNothing,
            reason: '$phase: 播放页不得包含 LiquidGlassSurface',
          );
          expect(
            find.descendant(
              of: npPage,
              matching: find.byType(LiquidGlassPillButton),
            ),
            findsNothing,
            reason: '$phase: 播放页不得包含 LiquidGlassPillButton',
          );
          expect(
            find.descendant(
              of: npPage,
              matching: find.byType(BackdropFilter),
            ),
            findsNothing,
            reason: '$phase: 播放页不得包含玻璃背板模糊层',
          );
        }

        // 封面态
        expect(find.byKey(_mobileCoverKey), findsOneWidget);
        expectImmersiveNoGlass('移动封面态');
        for (final buttonKey in const <Key>[
          Key('np-mobile-lyrics-toggle'),
          Key('np-queue-button'),
        ]) {
          final button = find.byKey(buttonKey);
          expect(button, findsOneWidget);
          expect(tester.getSize(button), const Size(40, 40));
          final material = tester.widget<Material>(
            find.descendant(
              of: button,
              matching: find.byType(Material),
            ).first,
          );
          expect(material.shape, const CircleBorder());
        }
        final playPause = tester.widget<Material>(
          find.byKey(const Key('now-playing-play-pause')),
        );
        expect(playPause.type, MaterialType.transparency);
        expect(
          find.descendant(of: npPage, matching: find.byType(ApplePlayIcon)),
          findsOneWidget,
        );

        // 歌词态
        await tester.tap(find.byKey(_toggleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(_mobileLyricsKey), findsOneWidget);
        expect(find.text('沉浸歌词第一句'), findsOneWidget);
        expectImmersiveNoGlass('移动歌词态');
        final lyricsToggle = find.byKey(_toggleKey);
        expect(tester.getSize(lyricsToggle), const Size(40, 40));
        final lyricsToggleMaterial = tester.widget<Material>(
          find.descendant(
            of: lyricsToggle,
            matching: find.byType(Material),
          ).first,
        );
        expect(lyricsToggleMaterial.shape, const CircleBorder());
        expect(tester.takeException(), isNull);

        await _disposeShell(tester, runtime);
      },
    );
  }
}
