import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_theme.dart';
import 'package:slim_music/src/ui/widgets/floating_player_bar.dart';
import 'package:slim_music/src/widgets/liquid_glass_surface.dart';

import '../library/support/fake_library_core_api.dart';
import '../playback/support/fakes.dart';

class _SearchGlassCoreApi extends FakeCoreApi {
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

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.view.resetPadding();
    tester.view.resetViewPadding();
    tester.view.resetViewInsets();
  });
}

void _setSystemInsets(
  WidgetTester tester, {
  double paddingBottom = 0,
  double viewPaddingBottom = 0,
  double viewInsetsBottom = 0,
}) {
  tester.view.padding = FakeViewPadding(bottom: paddingBottom);
  tester.view.viewPadding = FakeViewPadding(bottom: viewPaddingBottom);
  tester.view.viewInsets = FakeViewPadding(bottom: viewInsetsBottom);
}

Future<AppRuntime> _mountShell(
  WidgetTester tester, {
  required _SearchGlassCoreApi core,
  required FakeLibraryCoreApi libraryCore,
}) async {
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

Future<void> _disposeShell(WidgetTester tester, AppRuntime runtime) async {
  await tester.pumpWidget(const SizedBox.shrink());
  unawaited(runtime.dispose());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('Liquid Glass 光学与 Impeller 几何契约', () {
    test('computeImpellerUniforms 按真实全局物理坐标、DPR 与明暗主题打包 uniform', () {
      const surfaceColor = Color(0xFFF5F5F7);
      // 键盘收起状态：390x844 视口下悬浮播放条位于顶部 y=744，高 58。
      final closed = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(14, 744, 362, 58),
        size: const Size(362, 58),
        dpr: 3.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 4.6,
        bend: 1.18,
        dispersion: 0.34,
        interact: 0,
        pointerNorm: const Offset(-0.65, -0.65),
        surfaceColor: surfaceColor,
      );
      expect(closed[0], closeTo(14 * 3.0, 0.001)); // uRect.x
      expect(closed[1], closeTo(744 * 3.0, 0.001)); // uRect.y
      expect(closed[2], closeTo(362 * 3.0, 0.001)); // uRect.w
      expect(closed[3], closeTo(58 * 3.0, 0.001)); // uRect.h
      expect(closed[8], closeTo(29 * 3.0, 0.001)); // uRadius
      expect(closed[9], 0.0); // uDark = light
      expect(closed[10], closeTo(17 * 3.0, 0.001)); // uBevel
      expect(closed[17], closeTo(3.0, 0.001)); // uDpr
      expect(closed[18], 0.0); // uMode = Impeller
      expect(closed[19], closeTo(surfaceColor.r, 0.001));
      expect(closed[20], closeTo(surfaceColor.g, 0.001));
      expect(closed[21], closeTo(surfaceColor.b, 0.001));

      // 键盘弹出 300px 后：播放条立即上移至 y=478（无需等待帧末 rect 滞后）。
      final openDark = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(14, 478, 362, 58),
        size: const Size(362, 58),
        dpr: 3.0,
        radius: 29,
        isDark: true,
        bevel: 17,
        frost: 4.6,
        bend: 1.18,
        dispersion: 0.34,
        interact: 0.45,
        pointerNorm: const Offset(0.2, -0.3),
        surfaceColor: const Color(0xFF1F1F1F),
      );
      expect(openDark[1], closeTo(478 * 3.0, 0.001));
      expect(openDark[9], 1.0); // uDark = dark
      expect(openDark[14], closeTo(0.45, 0.001)); // uInteract
      expect(openDark[15], closeTo(0.2, 0.001)); // uPointer.x
      expect(openDark[16], closeTo(-0.3, 0.001)); // uPointer.y
    });

    test('computeImpellerUniforms 对空 rect 与宽高失步做安全兜底', () {
      final emptyFallback = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: Rect.zero,
        size: const Size(362, 58),
        dpr: 2.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 4.6,
        bend: 1.18,
        dispersion: 0.34,
        interact: 0,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(emptyFallback[0], 0.0);
      expect(emptyFallback[1], 0.0);
      expect(emptyFallback[2], closeTo(362 * 2.0, 0.001));
      expect(emptyFallback[3], closeTo(58 * 2.0, 0.001));

      // 宽高与当前控件尺寸偏差 >1px 时保留左上锚点并按真实尺寸纠正，避免 SDF 越界全白。
      final resized = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(14, 478, 100, 20),
        size: const Size(362, 58),
        dpr: 2.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 4.6,
        bend: 1.18,
        dispersion: 0.34,
        interact: 0,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(resized[0], closeTo(14 * 2.0, 0.001));
      expect(resized[1], closeTo(478 * 2.0, 0.001));
      expect(resized[2], closeTo(362 * 2.0, 0.001));
      expect(resized[3], closeTo(58 * 2.0, 0.001));
    });

    test('liquid_glass.frag 边缘线宽按逻辑像素计算（不随 DPR 放大）且含 GLES Y 翻转', () {
      final source = File('shaders/liquid_glass.frag').readAsStringSync();
      // insideLogical 已除以 px 为逻辑像素，接触暗线 0.95dp / hairline 0.85dp 不得再乘 px。
      expect(source.contains('smoothstep(0.0, 0.95, insideLogical)'), isTrue);
      expect(source.contains('smoothstep(0.0, 0.85, insideLogical)'), isTrue);
      expect(source.contains('0.95 * px, insideLogical'), isFalse);
      expect(source.contains('0.85 * px, insideLogical'), isFalse);
      // Impeller GLES 纹理采样 Y 翻转与反向 smoothstep 消除契约。
      expect(source.contains('#ifdef IMPELLER_TARGET_OPENGLES'), isTrue);
      expect(source.contains('uv.y = 1.0 - uv.y;'), isTrue);
      expect(source.contains('smoothstep(0.15, -1.0'), isFalse);
      expect(source.contains('smoothstep(bevelDepth * 0.85'), isFalse);
      expect(source.contains('smoothstep(0.85, 0.0'), isFalse);
    });

    test('浅色空白画布下兜底磨砂/阴影/镜面边与 glassSolid 不退化成纯白死板', () {
      final lightPalette = SlimPalette.resolve(
        brightness: Brightness.light,
        accent: AccentId.terracotta,
        glassMode: GlassRenderMode.auto,
      );
      final darkPalette = SlimPalette.resolve(
        brightness: Brightness.dark,
        accent: AccentId.terracotta,
        glassMode: GlassRenderMode.auto,
      );

      // 既有单测契约保持不变
      expect(lightPalette.glassTint.a, inInclusiveRange(0.35, 0.48));
      expect(darkPalette.glassTint.a, inInclusiveRange(0.22, 0.34));

      // Light glassSolid 调整为冷灰白 #FAFAFC 而非纯白 #FFFFFF
      expect(lightPalette.glassSolid.toARGB32(), 0xFFFAFAFC);
      expect(lightPalette.glassSolid.toARGB32(), isNot(0xFFFFFFFF));

      // Path 3 浅色兜底基底：冷灰白半透、绝非纯白不透明
      final lightBarTint = LiquidGlassSurface.fallbackBaseTint(
        lightPalette,
        LiquidGlassVariant.bar,
      );
      expect(lightBarTint.r, closeTo(246 / 255, 0.01));
      expect(lightBarTint.g, closeTo(247 / 255, 0.01));
      expect(lightBarTint.b, closeTo(250 / 255, 0.01));
      expect(lightBarTint.a, closeTo(0.62, 0.01));
      expect(lightBarTint.a, lessThan(0.85));

      final darkBarTint = LiquidGlassSurface.fallbackBaseTint(
        darkPalette,
        LiquidGlassVariant.bar,
      );
      expect(darkBarTint.a, closeTo(0.36, 0.01));

      // 浅色顶部白高光渐变压克制，避免叠加空白画布泛白
      final lightAlphas = LiquidGlassSurface.fallbackGradientAlphas(
        lightPalette,
        0,
      );
      expect(lightAlphas[0], closeTo(0.16, 0.001));
      expect(lightAlphas[1], closeTo(0.02, 0.001));
      expect(lightAlphas[2], closeTo(0.08, 0.001));
      expect(lightAlphas[0], lessThan(0.20));

      final darkAlphas = LiquidGlassSurface.fallbackGradientAlphas(
        darkPalette,
        0,
      );
      expect(darkAlphas[0], closeTo(0.08, 0.001));

      // 浅色悬浮影改用冷黑 #191923（主影 0.14 + 贴地影 0.07）
      final lightShadows = LiquidGlassSurface.buildShadowsFor(
        lightPalette,
        LiquidGlassVariant.bar,
      );
      expect(lightShadows, hasLength(2));
      expect(lightShadows.first.color.toARGB32(), 0x24191923);
      expect(lightShadows.first.blurRadius, 24);
      expect(lightShadows.first.offset, const Offset(0, 9));
      expect(lightShadows.last.color.toARGB32(), 0x12191923);
      expect(lightShadows.last.blurRadius, 6);

      final darkShadows = LiquidGlassSurface.buildShadowsFor(
        darkPalette,
        LiquidGlassVariant.bar,
      );
      expect(darkShadows, hasLength(2));
      expect(darkShadows.first.color.a, closeTo(0.36, 0.01));

      // 浅色镜面边：补齐暗色接触线 + 内斜面暗影，白高光峰值收敛
      final lightRim = LiquidGlassSurface.rimPainterSpec(
        isDark: false,
        interactiveLevel: 0,
      );
      expect(lightRim.hairline.toARGB32(), 0x1F18181B);
      expect(lightRim.innerBevel.toARGB32(), 0x0D000000);
      expect(lightRim.keyAlpha, closeTo(0.68, 0.01));
      expect(lightRim.fillAlpha, closeTo(0.38, 0.01));
      expect(lightRim.keyAlpha, lessThan(0.82));

      final darkRim = LiquidGlassSurface.rimPainterSpec(
        isDark: true,
        interactiveLevel: 0,
      );
      expect(darkRim.innerBevel.a, 0.0);
      expect(darkRim.hairline.a, closeTo(0.10, 0.01));
    });
  });

  for (final appearance in const [
    ThemeAppearance.light,
    ThemeAppearance.dark,
  ]) {
    testWidgets('无宿主 Path 3 兜底磨砂在 ${appearance.name} 下使用冷灰白半透而非纯白', (
      tester,
    ) async {
      final palette = SlimPalette.resolve(
        brightness: appearance == ThemeAppearance.light
            ? Brightness.light
            : Brightness.dark,
        accent: AccentId.terracotta,
        glassMode: GlassRenderMode.auto,
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              devicePixelRatio: 3.0,
            ),
            child: Theme(
              data: ThemeData(extensions: [palette]),
              child: const Center(
                child: SizedBox(
                  width: 362,
                  height: 58,
                  child: LiquidGlassSurface(
                    borderRadius: BorderRadius.all(Radius.circular(999)),
                    variant: LiquidGlassVariant.bar,
                    bevel: 17,
                    child: SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surfaceFinder = find.byType(LiquidGlassSurface);
      final outerBox = tester.widget<DecoratedBox>(
        find
            .descendant(of: surfaceFinder, matching: find.byType(DecoratedBox))
            .first,
      );
      final outerDecoration = outerBox.decoration as BoxDecoration;
      expect(
        outerDecoration.boxShadow?.first.color.toARGB32(),
        LiquidGlassSurface.buildShadowsFor(
          palette,
          LiquidGlassVariant.bar,
        ).first.color.toARGB32(),
      );

      final fallbackPaint = tester.widget<CustomPaint>(
        find
            .descendant(
              of: surfaceFinder,
              matching: find.byWidgetPredicate(
                (w) =>
                    w is CustomPaint &&
                    w.foregroundPainter != null &&
                    w.child is DecoratedBox,
              ),
            )
            .first,
      );
      final tintBox = fallbackPaint.child! as DecoratedBox;
      final decoration = tintBox.decoration as BoxDecoration;
      final expectedTint = LiquidGlassSurface.fallbackBaseTint(
        palette,
        LiquidGlassVariant.bar,
      );
      expect(decoration.color, expectedTint);
      expect(decoration.color!.a, lessThan(0.85));
      final gradient = decoration.gradient! as LinearGradient;
      expect(
        gradient.colors.first.a,
        closeTo(
          LiquidGlassSurface.fallbackGradientAlphas(palette, 0).first,
          0.001,
        ),
      );
      if (appearance == ThemeAppearance.light) {
        expect(decoration.color!.toARGB32(), isNot(0xFFFFFFFF));
        expect(gradient.colors.first.a, lessThan(0.20));
      } else {
        expect(decoration.color!.r, lessThan(0.30));
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final appearance in const [
    ThemeAppearance.light,
    ThemeAppearance.dark,
  ]) {
    testWidgets(
      '进入搜索页联动键盘 viewInsets：播放条平滑停靠、背景不收缩、玻璃不回退成纯白（${appearance.name}）',
      (tester) async {
        _setViewport(tester, const Size(390, 844));
        _setSystemInsets(
          tester,
          paddingBottom: 34,
          viewPaddingBottom: 34,
          viewInsetsBottom: 0,
        );

        final track = neteaseTrack(701, title: '晴天');
        final core = _SearchGlassCoreApi()
          ..settings = Settings(themeAppearance: appearance)
          ..session = PlaybackSession(
            queue: [track],
            order: const [0],
            pos: 0,
            currentTime: const Duration(seconds: 12),
            wasPlaying: false,
          );
        final localHit = LocalTrack.fromTrack(
          localTrack('qt', title: '晴天'),
          searchKey: '晴天 qingtian qt 周杰伦 zjl',
          sortKey: 'qingtian',
          artistKeys: const ['周杰伦'],
        );
        final libraryCore = FakeLibraryCoreApi()
          ..localCachedTracks = [localHit]
          ..searchResults = [neteaseTrack(888, title: '七里香')];

        final runtime = await _mountShell(
          tester,
          core: core,
          libraryCore: libraryCore,
        );

        // 工作区 Scaffold 禁用默认 resize，避免键盘弹出时压矮背景图层。
        final workspaceScaffold = tester.widget<Scaffold>(
          find.byType(Scaffold).first,
        );
        expect(workspaceScaffold.resizeToAvoidBottomInset, isFalse);
        expect(
          workspaceScaffold.backgroundColor,
          appearance == ThemeAppearance.light
              ? const Color(0xFFF5F5F7)
              : const Color(0xFF1F1F1F),
        );

        final mobileBar = find.byKey(const Key('mobile-player-bar'));
        expect(mobileBar, findsOneWidget);
        // 首页初始位置：安全区 34 + 8 = 42，底部位于 844 - 42 = 802。
        var barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(802.0, 0.5));
        expect(barRect.height, closeTo(58.0, 0.5));

        // 进入搜索页
        await tester.tap(find.byKey(const Key('topbar-search-pill')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('search-input')), findsOneWidget);
        expect(find.text('本地拼音 + 网易云联合搜索'), findsOneWidget);

        // 首帧后自动聚焦搜索框，模拟 Android 弹出软键盘前的输入聚焦状态。
        final editable = tester.widget<EditableText>(find.byType(EditableText));
        expect(editable.focusNode.hasFocus, isTrue);

        final backdropHostFinder = find.byType(LiquidGlassBackdropHost);
        expect(backdropHostFinder, findsOneWidget);
        final closedRefreshSignal = tester
            .widget<LiquidGlassBackdropHost>(backdropHostFinder)
            .refreshSignal;

        barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(802.0, 0.5));

        // 1) 键盘刚开始弹起（18px < 安全区 34px，且 padding.bottom 降到 0）：
        //    通过 viewPadding 兜底，播放条不下坠跳变。
        _setSystemInsets(
          tester,
          paddingBottom: 0,
          viewPaddingBottom: 34,
          viewInsetsBottom: 18,
        );
        await tester.pump();
        barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(802.0, 0.5));

        // 2) 键盘弹起至半程 150px：播放条平滑悬停键盘上方 8px（844 - 158 = 686）。
        _setSystemInsets(
          tester,
          paddingBottom: 0,
          viewPaddingBottom: 34,
          viewInsetsBottom: 150,
        );
        await tester.pump();
        barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(686.0, 0.5));

        // 3) 键盘完全展开 300px：播放条停靠 844 - 308 = 536（距键盘顶 8px），且不叠加 safeBottom。
        _setSystemInsets(
          tester,
          paddingBottom: 0,
          viewPaddingBottom: 34,
          viewInsetsBottom: 300,
        );
        await tester.pump();

        barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(536.0, 0.5));
        expect(544.0 - barRect.bottom, closeTo(8.0, 0.5));

        // LiquidGlassBackdropHost 保持全屏高度，不随键盘弹出压缩/错位。
        expect(tester.getSize(backdropHostFinder), const Size(390, 844));

        // refreshSignal 明确感知键盘 viewInsets 变化。
        final openRefreshSignal = tester
            .widget<LiquidGlassBackdropHost>(backdropHostFinder)
            .refreshSignal;
        expect(openRefreshSignal, isNot(equals(closedRefreshSignal)));

        // 空态提示位于键盘与悬浮播放条上方，无布局溢出。
        final emptyHintRect = tester.getRect(find.text('本地拼音 + 网易云联合搜索'));
        expect(emptyHintRect.bottom, lessThan(barRect.top));
        expect(tester.takeException(), isNull);

        // 4) 输入关键词展示搜索结果：列表在底部为键盘让出滚动余量。
        await tester.enterText(find.byKey(const Key('search-input')), 'zjl');
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();

        expect(find.text('七里香'), findsOneWidget);
        final searchScroll = tester.widget<CustomScrollView>(
          find.byType(CustomScrollView).last,
        );
        // 结果分支末尾新增与键盘高度一致的底部留白 sliver。
        final lastSliver = searchScroll.slivers.last as SliverToBoxAdapter;
        expect((lastSliver.child as SizedBox).height, closeTo(300.0, 0.5));
        barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(536.0, 0.5));
        expect(tester.takeException(), isNull);

        // 5) 收起键盘：播放条平滑回到安全区上方 42px（802），refreshSignal 回到基线。
        _setSystemInsets(
          tester,
          paddingBottom: 34,
          viewPaddingBottom: 34,
          viewInsetsBottom: 0,
        );
        await tester.pump();
        barRect = tester.getRect(mobileBar);
        expect(barRect.bottom, closeTo(802.0, 0.5));
        expect(
          tester
              .widget<LiquidGlassBackdropHost>(backdropHostFinder)
              .refreshSignal,
          equals(closedRefreshSignal),
        );
        expect(tester.takeException(), isNull);

        // 6) 校验搜索页空态画布上的播放条玻璃材质未退化为纯白/纯色死块。
        final palette = appearance == ThemeAppearance.light
            ? SlimPalette.resolve(
                brightness: Brightness.light,
                accent: AccentId.terracotta,
                glassMode: GlassRenderMode.auto,
              )
            : SlimPalette.resolve(
                brightness: Brightness.dark,
                accent: AccentId.terracotta,
                glassMode: GlassRenderMode.auto,
              );

        final surfaceFinder = find.descendant(
          of: mobileBar,
          matching: find.byType(LiquidGlassSurface),
        );
        final surface = tester.widget<LiquidGlassSurface>(surfaceFinder);
        expect(surface.variant, LiquidGlassVariant.bar);
        expect(surface.modeOverride, isNull);

        // 外层悬浮阴影已更新为可辨层次（浅色冷黑双影 / 深色加深扩散影）
        final outerBox = tester.widget<DecoratedBox>(
          find
              .descendant(
                of: surfaceFinder,
                matching: find.byType(DecoratedBox),
              )
              .first,
        );
        final outerDecoration = outerBox.decoration as BoxDecoration;
        expect(outerDecoration.boxShadow, isNotNull);
        expect(outerDecoration.boxShadow, isNotEmpty);
        expect(
          outerDecoration.boxShadow!.first.color.toARGB32(),
          LiquidGlassSurface.buildShadowsFor(
            palette,
            LiquidGlassVariant.bar,
          ).first.color.toARGB32(),
        );

        // 在无 Impeller 的测试环境下（Path 3 或 Skia Path 2），自动模式绝不落入纯色实体。
        final autoBackend = LiquidGlassSurface.resolveBackend(
          surfaceFinder.evaluate().single,
        );
        expect(autoBackend, isNot(EffectiveGlassBackend.solid));

        // Impeller 可用时（注入 override）解析为 shader 后端。
        final impellerBackend = LiquidGlassSurface.resolveBackend(
          surfaceFinder.evaluate().single,
          shaderSupportedOverride: true,
          programReadyOverride: true,
        );
        expect(impellerBackend, EffectiveGlassBackend.shader);

        // 若处于 Path 3 降级磨砂，则校验其底色/白高光均为冷灰白半透而非纯白块。
        final fallbackPaintFinder = find.descendant(
          of: surfaceFinder,
          matching: find.byWidgetPredicate(
            (w) =>
                w is CustomPaint &&
                w.foregroundPainter != null &&
                w.child is DecoratedBox,
          ),
        );
        if (fallbackPaintFinder.evaluate().isNotEmpty) {
          final customPaint = tester.widget<CustomPaint>(
            fallbackPaintFinder.first,
          );
          final tintBox = customPaint.child! as DecoratedBox;
          final decoration = tintBox.decoration as BoxDecoration;
          final expectedTint = LiquidGlassSurface.fallbackBaseTint(
            palette,
            LiquidGlassVariant.bar,
          );
          expect(decoration.color, expectedTint);
          expect(decoration.color!.a, lessThan(0.85));
          if (appearance == ThemeAppearance.light) {
            expect(decoration.color!.toARGB32() == 0xFFFFFFFF, isFalse);
            final gradient = decoration.gradient! as LinearGradient;
            expect(gradient.colors.first.a, lessThan(0.21));
          }
        }

        await _disposeShell(tester, runtime);
      },
    );
  }

  testWidgets('无安全区时键盘开合仍保持单调间距，不会多出幽灵留白', (tester) async {
    _setViewport(tester, const Size(390, 844));
    _setSystemInsets(tester);

    final core = _SearchGlassCoreApi()
      ..settings = const Settings(themeAppearance: ThemeAppearance.light);
    final runtime = await _mountShell(
      tester,
      core: core,
      libraryCore: FakeLibraryCoreApi(),
    );

    final mobileBar = find.byKey(const Key('mobile-player-bar'));
    expect(tester.getRect(mobileBar).bottom, closeTo(832.0, 0.5));

    await tester.tap(find.byKey(const Key('topbar-search-pill')));
    await tester.pumpAndSettle();

    _setSystemInsets(tester, viewInsetsBottom: 300);
    await tester.pump();
    expect(tester.getRect(mobileBar).bottom, closeTo(536.0, 0.5));

    _setSystemInsets(tester);
    await tester.pump();
    expect(tester.getRect(mobileBar).bottom, closeTo(832.0, 0.5));
    expect(tester.takeException(), isNull);

    await _disposeShell(tester, runtime);
  });

  testWidgets('搜索页键盘展开时点击播放条展开全屏播放页会先收起输入焦点，关闭后状态保持', (tester) async {
    _setViewport(tester, const Size(390, 844));
    _setSystemInsets(
      tester,
      paddingBottom: 34,
      viewPaddingBottom: 34,
      viewInsetsBottom: 0,
    );

    final track = neteaseTrack(702, title: '夜曲');
    final core = _SearchGlassCoreApi()
      ..settings = const Settings(themeAppearance: ThemeAppearance.light)
      ..session = PlaybackSession(
        queue: [track],
        order: const [0],
        pos: 0,
        currentTime: const Duration(seconds: 5),
        wasPlaying: false,
      );

    final runtime = await _mountShell(
      tester,
      core: core,
      libraryCore: FakeLibraryCoreApi(),
    );

    await tester.tap(find.byKey(const Key('topbar-search-pill')));
    await tester.pumpAndSettle();

    _setSystemInsets(
      tester,
      paddingBottom: 0,
      viewPaddingBottom: 34,
      viewInsetsBottom: 300,
    );
    await tester.pump();
    final editable = tester.widget<EditableText>(find.byType(EditableText));
    final searchFocusNode = editable.focusNode;
    expect(searchFocusNode.hasFocus, isTrue);

    // 点击悬浮播放条内容进入全屏播放页
    await tester.tap(
      find.descendant(
        of: find.byType(FloatingPlayerBar),
        matching: find.text('夜曲'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('now-playing-page')), findsOneWidget);
    expect(searchFocusNode.hasFocus, isFalse);
    expect(
      FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EditableText>() ==
          null,
      isTrue,
    );

    // 关闭全屏播放页返回搜索页，播放条仍在键盘上方
    final closeButton = find.byKey(const Key('np-close-button'));
    if (closeButton.evaluate().isNotEmpty) {
      await tester.tap(closeButton);
    } else {
      await tester.tap(find.byKey(const Key('np-mobile-drag-handle')));
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('now-playing-page')), findsNothing);
    expect(
      tester.getRect(find.byKey(const Key('mobile-player-bar'))).bottom,
      closeTo(536.0, 0.5),
    );
    expect(tester.takeException(), isNull);

    await _disposeShell(tester, runtime);
  });

  testWidgets('LiquidGlassBackdropController 消费端挂载与几何刷新通知正常释放', (tester) async {
    final boundaryKey = GlobalKey();
    final controller = LiquidGlassBackdropController(boundaryKey: boundaryKey);
    var notifications = 0;
    controller.addListener(() => notifications++);

    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: const ColoredBox(
          color: Color(0xFFF5F5F7),
          child: SizedBox(width: 120, height: 48),
        ),
      ),
    );
    await tester.pump();

    // 无消费端时不空转
    controller.requestCapture();
    await tester.pump();
    expect(notifications, 0);

    controller.attachConsumer();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(notifications, greaterThanOrEqualTo(1));

    final before = controller.geometryRevision;
    final beforeNotifs = notifications;
    controller.requestCapture(settleFrames: 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(
      notifications > beforeNotifs || controller.geometryRevision > before,
      isTrue,
    );

    controller.detachConsumer();
    controller.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 300));
  });
}
