import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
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
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Liquid Glass 光学与 Impeller 几何契约', () {
    test('computeImpellerUniforms 按真实全局物理坐标、DPR 与明暗主题打包 23 项统一 uniform [2..24]', () {
      const surfaceColor = Color(0xFFF5F5F7);
      // 键盘收起状态：390x844 视口下悬浮播放条位于顶部 y=744，高 58。
      final closed = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(14, 744, 362, 58),
        size: const Size(362, 58),
        dpr: 3.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 7.2,
        bend: 0.86,
        dispersion: 0.20,
        interact: 0,
        pointerNorm: const Offset(-0.65, -0.65),
        surfaceColor: surfaceColor,
      );
      expect(closed, hasLength(23));
      expect(closed[0], closeTo(14 * 3.0, 0.001)); // [2] uRect.x
      expect(closed[1], closeTo(744 * 3.0, 0.001)); // [3] uRect.y
      expect(closed[2], closeTo(362 * 3.0, 0.001)); // [4] uRect.w
      expect(closed[3], closeTo(58 * 3.0, 0.001)); // [5] uRect.h
      expect(closed[4], 0.0); // [6] uBackdropRect.x
      expect(closed[5], 0.0); // [7] uBackdropRect.y
      expect(closed[6], 1.0); // [8] uBackdropRect.z
      expect(closed[7], 1.0); // [9] uBackdropRect.w
      expect(closed[8], closeTo(29 * 3.0, 0.001)); // [10] uRadius
      expect(closed[9], 0.0); // [11] uDark = light
      expect(closed[10], closeTo(17 * 3.0, 0.001)); // [12] uBevel
      expect(closed[11], closeTo(7.2, 0.001)); // [13] uFrost
      expect(closed[12], closeTo(0.86, 0.001)); // [14] uBend
      expect(closed[13], closeTo(0.20, 0.001)); // [15] uDispersion
      expect(closed[14], closeTo(0.0, 0.001)); // [16] uInteract
      expect(closed[15], closeTo(-0.65, 0.001)); // [17] uPointer.x
      expect(closed[16], closeTo(-0.65, 0.001)); // [18] uPointer.y
      expect(closed[17], closeTo(3.0, 0.001)); // [19] uDpr
      expect(closed[18], 0.0); // [20] uMode = Impeller
      expect(closed[19], closeTo(surfaceColor.r, 0.001)); // [21] uSurfaceRgb.r
      expect(closed[20], closeTo(surfaceColor.g, 0.001)); // [22] uSurfaceRgb.g
      expect(closed[21], closeTo(surfaceColor.b, 0.001)); // [23] uSurfaceRgb.b
      expect(closed[22], 0.0); // [24] uSurfaceRgb.a

      // 键盘弹出 300px 后：播放条立即上移至 y=478（无需等待帧末 rect 滞后）。
      final openDark = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(14, 478, 362, 58),
        size: const Size(362, 58),
        dpr: 3.0,
        radius: 29,
        isDark: true,
        bevel: 17,
        frost: 7.2,
        bend: 0.86,
        dispersion: 0.20,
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

    test('computeImpellerUniforms 空 rect 安全兜底，缩放期保留真实 globalRect 并同步缩放圆角/折射带', () {
      final emptyFallback = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: Rect.zero,
        size: const Size(362, 58),
        dpr: 2.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 3.6,
        bend: 1.16,
        dispersion: 0.34,
        interact: 0,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(emptyFallback[0], 0.0);
      expect(emptyFallback[1], 0.0);
      expect(emptyFallback[2], closeTo(362 * 2.0, 0.001));
      expect(emptyFallback[3], closeTo(58 * 2.0, 0.001));

      final nonFinite = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(0, 0, double.nan, 58),
        size: const Size(362, 58),
        dpr: 2.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 3.6,
        bend: 1.16,
        dispersion: 0.34,
        interact: 0,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(nonFinite[2], closeTo(362 * 2.0, 0.001));
      expect(nonFinite[3], closeTo(58 * 2.0, 0.001));

      // #71：ScaleTransition / SlimPressable 缩放期保留矩阵变换后的真实宽高，
      // 不再强行覆盖回未缩放的 size，并同步缩放圆角与折射带物理尺度。
      final scaleTransform = Matrix4.diagonal3Values(0.96, 0.96, 1.0)
        ..setTranslationRaw(14.0, 744.0, 0.0);
      final scaledGlobalRect = LiquidGlassSurface.computeImpellerGlobalRect(
        scaleTransform,
        const Size(362, 58),
      );
      expect(scaledGlobalRect.left, closeTo(14.0, 0.001));
      expect(scaledGlobalRect.top, closeTo(744.0, 0.001));
      expect(scaledGlobalRect.width, closeTo(362 * 0.96, 0.001));
      expect(scaledGlobalRect.height, closeTo(58 * 0.96, 0.001));

      final scaledUniforms = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: scaledGlobalRect,
        size: const Size(362, 58),
        dpr: 3.0,
        radius: 29,
        isDark: false,
        bevel: 17,
        frost: 3.6,
        bend: 1.16,
        dispersion: 0.34,
        interact: 0.45,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(scaledUniforms[2], closeTo(362 * 0.96 * 3.0, 0.001));
      expect(scaledUniforms[3], closeTo(58 * 0.96 * 3.0, 0.001));
      expect(scaledUniforms[8], closeTo(29 * 0.96 * 3.0, 0.001));
      expect(scaledUniforms[10], closeTo(17 * 0.96 * 3.0, 0.001));

      // 中心缩放矩阵（绕本地中心 (181, 29) 缩放 0.9）：几何中心不变，宽高等比缩放。
      final centerScale = Matrix4.diagonal3Values(0.9, 0.9, 1.0)
        ..setTranslationRaw(18.1, 2.9, 0.0);
      final centerRect = LiquidGlassSurface.computeImpellerGlobalRect(
        centerScale,
        const Size(362, 58),
      );
      expect(centerRect.width, closeTo(362 * 0.9, 0.001));
      expect(centerRect.height, closeTo(58 * 0.9, 0.001));
      expect(centerRect.center.dx, closeTo(181, 0.001));
      expect(centerRect.center.dy, closeTo(29, 0.001));

      // 退化奇异矩阵时安全回退到局部尺寸，避免 NaN/零矩形落入 SDF 外侧。
      final fallback = LiquidGlassSurface.computeImpellerGlobalRect(
        Matrix4.diagonal3Values(0.0, 0.0, 1.0),
        const Size(100, 40),
      );
      expect(fallback, const Rect.fromLTWH(0, 0, 100, 40));

      // Skia Path 2：paint 阶段同步解算相对背景边界偏移。
      final selfTransform = Matrix4.identity()..setTranslationRaw(120.0, 520.0, 0.0);
      final boundaryTransform = Matrix4.identity()..setTranslationRaw(0.0, 34.0, 0.0);
      expect(
        LiquidGlassSurface.computeBackdropRelativeOffset(
          selfGlobalTransform: selfTransform,
          boundaryGlobalTransform: boundaryTransform,
        ),
        const Offset(120.0, 486.0),
      );
    });

    test('liquid_glass.frag 边缘线宽按逻辑像素计算且无无条件 GLES Y 翻转（#71）', () {
      bool hasUnconditionalGlesFlip(String source) {
        if (!source.contains('uv.y = 1.0 - uv.y;')) return false;
        return !source.contains(
          '!defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)',
        );
      }

      // 断言逻辑自检：旧无条件翻转判为 true；移除或仅旧版宏守卫判为 false。
      expect(
        hasUnconditionalGlesFlip(
          '#ifdef IMPELLER_TARGET_OPENGLES\nuv.y = 1.0 - uv.y;\n#endif',
        ),
        isTrue,
      );
      expect(
        hasUnconditionalGlesFlip(
          '#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)\nuv.y = 1.0 - uv.y;\n#endif',
        ),
        isFalse,
      );
      expect(hasUnconditionalGlesFlip('vec2 uv = pos;'), isFalse);

      final source = File('shaders/liquid_glass.frag').readAsStringSync();
      expect(source.contains('uniform vec2 uSize;'), isTrue);
      expect(source.contains('uniform vec4 uRect;'), isTrue);
      // insideLogical 已除以 px 为逻辑像素，接触暗线（0.95dp 等）不得再乘 px 随 DPR 放大。
      expect(source.contains('float insideLogical = inside / px;'), isTrue);
      expect(source.contains('smoothstep(0.0, 0.95, insideLogical)'), isTrue);
      expect(source.contains('0.95 * px, insideLogical'), isFalse);
      expect(source.contains('0.85 * px, insideLogical'), isFalse);
      // #71：Flutter 3.50.1 Impeller GLES 离屏 FBO 与 Metal/Vulkan 方向一致，
      // 不得无条件执行 uv.y = 1.0 - uv.y 双重翻转（应移除或仅限旧版宏守护）。
      expect(
        hasUnconditionalGlesFlip(source),
        isFalse,
        reason: 'Impeller GLES 不得无条件执行 uv.y = 1.0 - uv.y（见 #71）',
      );
      expect(source.contains('smoothstep(0.15, -1.0'), isFalse);
      expect(source.contains('smoothstep(bevelDepth * 0.85'), isFalse);
      expect(source.contains('smoothstep(0.85, 0.0'), isFalse);
    });

    test('GlassRecipe 统一配方令牌与 Path 3 兜底/阴影/镜面边不退化成死白或死灰', () {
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

      // 统一界定线锚点：#000@0.08（浅色）/ #fff@0.08（深色）
      expect(lightPalette.glassRimDark.toARGB32(), 0x14000000);
      expect(darkPalette.glassRimDark.toARGB32(), 0x14FFFFFF);

      // Light glassSolid 调整为冷灰白 #FAFAFC 而非纯白 #FFFFFF
      expect(lightPalette.glassSolid.toARGB32(), 0xFFFAFAFC);
      expect(lightPalette.glassSolid.toARGB32(), isNot(0xFFFFFFFF));

      // GlassRecipe 统一配方参考锚点：浅 #fff / 深 #282828，按层级递进不透明度与柔焦
      final lightBarRecipe = lightPalette.glassRecipeFor(GlassMaterialTier.bar);
      expect(lightBarRecipe.tier, GlassMaterialTier.bar);
      expect(lightBarRecipe.tint.r, closeTo(1.0, 0.005));
      expect(lightBarRecipe.tint.g, closeTo(1.0, 0.005));
      expect(lightBarRecipe.tint.b, closeTo(1.0, 0.005));
      expect(lightBarRecipe.tint.a, closeTo(0.45, 0.01));
      expect(lightBarRecipe.edgeBorder.toARGB32(), 0x14000000);
      expect(lightBarRecipe.rimLight, lightPalette.glassRimLight);

      final darkBarRecipe = darkPalette.glassRecipeFor(GlassMaterialTier.bar);
      expect(darkBarRecipe.tint.r, closeTo(40 / 255, 0.005));
      expect(darkBarRecipe.tint.g, closeTo(40 / 255, 0.005));
      expect(darkBarRecipe.tint.b, closeTo(40 / 255, 0.005));
      expect(darkBarRecipe.tint.a, closeTo(0.52, 0.01));
      expect(darkBarRecipe.edgeBorder.toARGB32(), 0x14FFFFFF);

      // 三个材质层级（bar/panel/pill）令牌独立分层且可比例化计算 bevel
      final tiers = GlassMaterialTier.values;
      expect(tiers, hasLength(3));
      expect(
        tiers
            .map((t) => lightPalette.glassRecipeFor(t).tint.a)
            .toSet(),
        hasLength(3),
      );
      expect(
        tiers
            .map((t) => darkPalette.glassRecipeFor(t).tint.a)
            .toSet(),
        hasLength(3),
      );
      expect(lightBarRecipe.resolveBevel(58), closeTo(58 * 0.18, 0.001));
      expect(
        lightBarRecipe.resolveBevel(200),
        closeTo(lightBarRecipe.bevelMax, 0.001),
      );
      expect(lightBarRecipe.resolveBevel(58, override: 17), closeTo(17, 0.001));

      final lightPillRecipe = lightPalette.glassRecipeFor(
        GlassMaterialTier.pill,
      );
      final lightPanelRecipe = lightPalette.glassRecipeFor(
        GlassMaterialTier.panel,
      );
      // 新配方分层：panel 高可读柔焦（16）> bar（7.2）> pill（5.2），收敛弯折与色散
      expect(lightPanelRecipe.frost, closeTo(16.0, 0.001));
      expect(lightBarRecipe.frost, closeTo(7.2, 0.001));
      expect(lightPillRecipe.frost, closeTo(5.2, 0.001));
      expect(lightPillRecipe.bend, closeTo(0.86, 0.001));
      expect(lightBarRecipe.bend, closeTo(0.86, 0.001));
      expect(lightPanelRecipe.bend, closeTo(0.80, 0.001));
      expect(lightPillRecipe.dispersion, closeTo(0.20, 0.001));
      expect(lightBarRecipe.dispersion, closeTo(0.20, 0.001));
      expect(lightPanelRecipe.dispersion, closeTo(0.16, 0.001));
      expect(lightPillRecipe.resolveBevel(38), closeTo(38 * 0.25, 0.001));
      expect(lightPanelRecipe.resolveBevel(540), closeTo(16.0, 0.001));
      expect(lightPanelRecipe.tint.a, closeTo(0.56, 0.01));
      expect(lightPillRecipe.tint.a, closeTo(0.39, 0.01));
      expect(
        darkPalette.glassRecipeFor(GlassMaterialTier.panel).tint.a,
        closeTo(0.61, 0.01),
      );
      expect(
        darkPalette.glassRecipeFor(GlassMaterialTier.pill).tint.a,
        closeTo(0.46, 0.01),
      );
      expect(
        lightPanelRecipe.frost,
        greaterThan(lightBarRecipe.frost),
      );
      expect(
        lightPillRecipe.frost,
        lessThan(lightBarRecipe.frost),
      );

      // Path 3 基底层半透染色：与配方 tint 保持一致观感
      final lightBarTint = LiquidGlassSurface.fallbackBaseTint(
        lightPalette,
        LiquidGlassVariant.bar,
      );
      expect(lightBarTint.r, closeTo(1.0, 0.01));
      expect(lightBarTint.g, closeTo(1.0, 0.01));
      expect(lightBarTint.b, closeTo(1.0, 0.01));
      expect(lightBarTint.a, closeTo(0.45, 0.01));
      expect(lightBarTint.a, lessThan(0.85));

      final darkBarTint = LiquidGlassSurface.fallbackBaseTint(
        darkPalette,
        LiquidGlassVariant.bar,
      );
      expect(darkBarTint.r, closeTo(40 / 255, 0.01));
      expect(darkBarTint.a, closeTo(0.52, 0.01));

      final accentTint = LiquidGlassSurface.fallbackBaseTint(
        lightPalette,
        LiquidGlassVariant.pill,
        accentTint: true,
      );
      expect(
        accentTint,
        isNot(lightPalette.glassRecipeFor(GlassMaterialTier.pill).tint),
      );
      expect(accentTint.a, closeTo(0.39, 0.01));

      // 顶部白高光渐变随高可读本体染色同步收敛，避免叠加泛白
      final lightAlphas = LiquidGlassSurface.fallbackGradientAlphas(
        lightPalette,
        0,
      );
      expect(lightAlphas[0], closeTo(0.20, 0.001));
      expect(lightAlphas[1], closeTo(0.02, 0.001));
      expect(lightAlphas[2], closeTo(0.07, 0.001));
      expect(lightAlphas[0], lessThan(0.32));

      final darkAlphas = LiquidGlassSurface.fallbackGradientAlphas(
        darkPalette,
        0,
      );
      expect(darkAlphas[0], closeTo(0.14, 0.001));
      expect(darkAlphas[1], closeTo(0.02, 0.001));
      expect(darkAlphas[2], closeTo(0.08, 0.001));

      // 浅色悬浮影改用冷黑 #191923（主影 0.14 + 贴地影 0.07）；elevated=false 关闭投影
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
      expect(
        LiquidGlassSurface.buildShadowsFor(
          lightPalette,
          LiquidGlassVariant.bar,
          elevated: false,
        ),
        isEmpty,
      );

      final darkShadows = LiquidGlassSurface.buildShadowsFor(
        darkPalette,
        LiquidGlassVariant.bar,
      );
      expect(darkShadows, hasLength(2));
      expect(darkShadows.first.color.a, closeTo(0.36, 0.01));

      // 镜面边由 GlassRecipe 驱动：浅色 #000@0.08 边线 + 内斜面暗影；深色 #fff@0.08 边线
      final lightRim = LiquidGlassSurface.rimPainterSpec(
        isDark: false,
        interactiveLevel: 0,
        palette: lightPalette,
      );
      expect(lightRim.hairline.toARGB32(), 0x14000000);
      expect(lightRim.innerBevel.toARGB32(), 0x1A101218);
      expect(lightRim.keyAlpha, closeTo(0.74, 0.01));
      expect(lightRim.fillAlpha, closeTo(0.40, 0.01));
      expect(lightRim.keyAlpha, lessThan(0.85));

      final darkRim = LiquidGlassSurface.rimPainterSpec(
        isDark: true,
        interactiveLevel: 0,
        palette: darkPalette,
      );
      expect(darkRim.innerBevel.a, 0.0);
      expect(darkRim.hairline.toARGB32(), 0x14FFFFFF);
      expect(darkRim.hairline.a, closeTo(0.08, 0.005));
      expect(darkRim.keyAlpha, closeTo(0.56, 0.01));
      expect(darkRim.fillAlpha, closeTo(0.28, 0.01));
    });

    test('宽松约束下按真实 RenderBox 尺寸解析圆角/折射带与指针归一化（#98 P1-1）', () {
      final pillRecipe = GlassRecipe.forBrightness(
        false,
        GlassMaterialTier.pill,
      );
      const pillBorderRadius = BorderRadius.all(Radius.circular(999));

      // 旧 LayoutBuilder 在 Row 宽松约束（maxWidth=infinity, maxHeight=42）下误得
      // Size(0, 42)，导致半径归零、uRadius 被夹到 1.0 且指针追踪早退。
      expect(
        LiquidGlassSurface.resolvedCornerRadius(Size.zero, pillBorderRadius),
        0.0,
      );

      // 真实 RenderBox.size(102x38)：胶囊圆角=19、bevel=9.5，uRadius 正确放大到物理像素。
      const actualSize = Size(102, 38);
      final radius = LiquidGlassSurface.resolvedCornerRadius(
        actualSize,
        pillBorderRadius,
      );
      final bevel = pillRecipe.resolveBevel(actualSize.height);
      expect(radius, closeTo(19.0, 0.001));
      expect(bevel, closeTo(9.5, 0.001));

      final uniforms = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(331, 10, 102, 38),
        size: actualSize,
        dpr: 2.0,
        radius: radius,
        isDark: false,
        bevel: bevel,
        frost: pillRecipe.frost,
        bend: pillRecipe.bend,
        dispersion: pillRecipe.dispersion,
        interact: 0.0,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(uniforms[8], closeTo(38.0, 0.001)); // [10] uRadius = 19 * 2
      expect(uniforms[10], closeTo(19.0, 0.001)); // [12] uBevel = 9.5 * 2

      // 旧 Bug 对照：Size(0, 42) 会把 uRadius 夹到 1.0。
      final legacyZeroWidthRadius = LiquidGlassSurface.resolvedCornerRadius(
        const Size(0, 42),
        pillBorderRadius,
      );
      final legacyUniforms = LiquidGlassSurface.computeImpellerUniforms(
        globalRect: const Rect.fromLTWH(331, 10, 0, 42),
        size: const Size(0, 42),
        dpr: 2.0,
        radius: legacyZeroWidthRadius,
        isDark: false,
        bevel: 10.0,
        frost: pillRecipe.frost,
        bend: pillRecipe.bend,
        dispersion: pillRecipe.dispersion,
        interact: 0.0,
        pointerNorm: Offset.zero,
        surfaceColor: const Color(0xFFF5F5F7),
      );
      expect(legacyUniforms[8], 1.0);

      // 指针归一化基于实际 RenderBox.size：中心为 (0,0)，右/下为 (1,1)，零宽早退返回 null。
      expect(
        LiquidGlassSurface.normalizePointer(const Offset(0, 0), actualSize),
        const Offset(-1, -1),
      );
      expect(
        LiquidGlassSurface.normalizePointer(const Offset(51, 19), actualSize),
        const Offset(0, 0),
      );
      expect(
        LiquidGlassSurface.normalizePointer(const Offset(102, 38), actualSize),
        const Offset(1, 1),
      );
      expect(
        LiquidGlassSurface.normalizePointer(
          const Offset(10, 10),
          const Size(0, 38),
        ),
        isNull,
      );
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
      final tintDecoration = tintBox.decoration as BoxDecoration;
      final expectedTint = LiquidGlassSurface.fallbackBaseTint(
        palette,
        LiquidGlassVariant.bar,
      );
      expect(tintDecoration.color, expectedTint);
      expect(tintDecoration.color!.a, lessThan(0.85));
      expect(tintDecoration.gradient, isNull);

      final gradientBox = tintBox.child! as DecoratedBox;
      final gradientDecoration = gradientBox.decoration as BoxDecoration;
      final gradient = gradientDecoration.gradient! as LinearGradient;
      expect(gradient.colors, hasLength(4));
      expect(
        gradient.colors.first.a,
        closeTo(
          LiquidGlassSurface.fallbackGradientAlphas(palette, 0).first,
          0.001,
        ),
      );
      if (appearance == ThemeAppearance.light) {
        expect(tintDecoration.color!.toARGB32(), isNot(0xFFFFFFFF));
        expect(gradient.colors.first.a, lessThan(0.32));
      } else {
        expect(tintDecoration.color!.r, lessThan(0.30));
      }
      // #71：LiquidGlassSurface 自身不默认包 Fade/Opacity/Scale，避免引入嵌套 SaveLayer。
      expect(
        find.descendant(
          of: surfaceFinder,
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: surfaceFinder, matching: find.byType(Opacity)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: surfaceFinder,
          matching: find.byType(ScaleTransition),
        ),
        findsNothing,
      );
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
        final skiaPath2Finder = find.descendant(
          of: surfaceFinder,
          matching: find.byKey(LiquidGlassSurface.skiaBackdropDebugKey),
        );
        if (fallbackPaintFinder.evaluate().isNotEmpty) {
          final customPaint = tester.widget<CustomPaint>(
            fallbackPaintFinder.first,
          );
          final tintBox = customPaint.child! as DecoratedBox;
          final tintDecoration = tintBox.decoration as BoxDecoration;
          final expectedTint = LiquidGlassSurface.fallbackBaseTint(
            palette,
            LiquidGlassVariant.bar,
          );
          expect(tintDecoration.color, expectedTint);
          expect(tintDecoration.color!.a, lessThan(0.85));
          expect(tintDecoration.gradient, isNull);
          final gradientBox = tintBox.child! as DecoratedBox;
          final gradientDecoration = gradientBox.decoration as BoxDecoration;
          final gradient = gradientDecoration.gradient! as LinearGradient;
          expect(gradient.colors, hasLength(4));
          if (appearance == ThemeAppearance.light) {
            expect(tintDecoration.color!.toARGB32() == 0xFFFFFFFF, isFalse);
            expect(gradient.colors.first.a, lessThan(0.32));
          }
        }
        if (skiaPath2Finder.evaluate().isNotEmpty) {
          // Skia Path 2 挂载时不再叠加 Path 3 BackdropFilter / 磨砂降级层。
          expect(fallbackPaintFinder, findsNothing);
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

  group('LiquidGlassProgram 加载重试与 Skia Path 2 捕获契约（#69）', () {
    test('LiquidGlassProgram 加载失败记录错误并允许后续重试，成功后可安全复用缓存', () async {
      addTearDown(() async {
        LiquidGlassProgram.debugResetForTest();
        await LiquidGlassProgram.ensureLoaded();
      });

      LiquidGlassProgram.debugResetForTest();
      expect(LiquidGlassProgram.cached, isNull);

      // 首次加载失败：不永久锁死，记录错误并允许再次尝试。
      LiquidGlassProgram.debugAssetPathOverride = 'shaders/__missing_glass__.frag';
      final first = await LiquidGlassProgram.ensureLoaded();
      expect(first, isNull);
      expect(LiquidGlassProgram.cached, isNull);
      expect(LiquidGlassProgram.lastLoadError, isNotNull);
      expect(LiquidGlassProgram.debugLoadAttempts, 1);

      final second = await LiquidGlassProgram.ensureLoaded();
      expect(second, isNull);
      expect(LiquidGlassProgram.debugLoadAttempts, 2);
      expect(LiquidGlassProgram.lastLoadError, isNotNull);

      // 恢复正确路径后下一次调用即可成功并缓存。
      LiquidGlassProgram.debugAssetPathOverride = null;
      final recovered = await LiquidGlassProgram.ensureLoaded();
      expect(recovered, isNotNull);
      expect(LiquidGlassProgram.cached, isNotNull);
      expect(LiquidGlassProgram.lastLoadError, isNull);
      expect(LiquidGlassProgram.debugLoadAttempts, 3);

      // 已缓存后再次调用直接复用，不再重复解析资产。
      final reused = await LiquidGlassProgram.ensureLoaded();
      expect(identical(reused, recovered), isTrue);
      expect(LiquidGlassProgram.debugLoadAttempts, 3);
    });

    test('LiquidGlassBackdropController.computeCaptureRatio 按 DPR 自适应并受 2560px 最大边约束', () {
      const phone = Size(390, 844);
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, 1.0),
        closeTo(0.75, 0.0001),
      );
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, 1.25),
        closeTo(0.9375, 0.0001),
      );
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, 1.5),
        closeTo(1.125, 0.0001),
      );
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, 2.0),
        closeTo(1.5, 0.0001),
      );
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, 3.0),
        closeTo(2.0, 0.0001),
      );
      // 非法 DPR 安全回退为 1.0。
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, 0.0),
        closeTo(0.75, 0.0001),
      );
      expect(
        LiquidGlassBackdropController.computeCaptureRatio(phone, double.nan),
        closeTo(0.75, 0.0001),
      );

      // 4K 逻辑尺寸 + 2.0 DPR：按 2560px 最长边预算自动限制比例。
      const desktop4k = Size(3840, 2160);
      final ratio4k =
          LiquidGlassBackdropController.computeCaptureRatio(desktop4k, 2.0);
      expect(ratio4k, closeTo(2560 / 3840, 0.0001));
      expect(3840 * ratio4k, closeTo(2560, 0.01));

      // 2560×1440 逻辑尺寸 + 1.5 DPR：1.125 超出预算，收敛到 1.0。
      final ratio1440 = LiquidGlassBackdropController.computeCaptureRatio(
        const Size(2560, 1440),
        1.5,
      );
      expect(ratio1440, closeTo(1.0, 0.0001));
      expect(2560 * ratio1440, lessThanOrEqualTo(2560.0));
    });

    testWidgets('LiquidGlassBackdropController 捕获失败时有界重试并仅上报一次 warning，恢复后重置', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      final warnings = <String>[];
      final controller = LiquidGlassBackdropController(
        boundaryKey: boundaryKey,
        maxCaptureRetries: 2,
        onCaptureWarning: warnings.add,
      );
      addTearDown(() {
        controller.dispose();
      });

      // 初始无挂载边界：重试窗口内静默重试，耗尽后有界停止并仅上报一次 warning。
      controller.attachConsumer();
      await tester.pump();
      expect(controller.warningCount, 0);
      expect(warnings, isEmpty);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.warningCount, 1);
      expect(warnings, hasLength(1));
      expect(controller.failureAttempts, lessThanOrEqualTo(2));
      expect(controller.hasSnapshot, isFalse);

      // 边界恢复挂载后重试可成功捕获并清零失败/告警状态。
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: const ColoredBox(
              color: Color(0xFF3A7BD5),
              child: SizedBox(width: 160, height: 64),
            ),
          ),
        ),
      );
      await tester.pump();
      controller.requestCapture();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(controller.hasSnapshot, isTrue);
      expect(controller.captureCount, greaterThanOrEqualTo(1));
      expect(controller.logicalSize, const Size(160, 64));

      // 再次卸载边界触发失败：新的失败段耗尽重试后会再次上报一次 warning（而非永久静音）。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      controller.requestCapture();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.warningCount, 2);

      controller.detachConsumer();
    });

    testWidgets('动画首帧边界 layer 为空时静默重试不提前告警，绘制后成功捕获（#98 P1-3）', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      final opacity = ValueNotifier<double>(0.0);
      final warnings = <String>[];
      final controller = LiquidGlassBackdropController(
        boundaryKey: boundaryKey,
        maxCaptureRetries: 3,
        onCaptureWarning: warnings.add,
      );
      addTearDown(() {
        controller.dispose();
        opacity.dispose();
      });

      await tester.pumpWidget(
        Center(
          child: ValueListenableBuilder<double>(
            valueListenable: opacity,
            builder: (_, value, child) => Opacity(opacity: value, child: child),
            child: RepaintBoundary(
              key: boundaryKey,
              child: const ColoredBox(
                color: Color(0xFF3A7BD5),
                child: SizedBox(width: 160, height: 64),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final boundary =
          boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      // ignore: invalid_use_of_protected_member
      expect(boundary.layer, isNull); // opacity=0 跳过子绘制，复现动画首帧空 layer。

      controller.attachConsumer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      // 仍处于静默重试窗口内：不应提前上报 warning。
      expect(controller.failureAttempts, greaterThanOrEqualTo(1));
      expect(controller.warningCount, 0);
      expect(warnings, isEmpty);
      expect(controller.hasSnapshot, isFalse);

      // 动画进入绘制帧：layer 就绪后下一次重试即成功捕获，全程零告警。
      opacity.value = 1.0;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.hasSnapshot, isTrue);
      expect(controller.captureCount, greaterThanOrEqualTo(1));
      expect(controller.warningCount, 0);
      expect(warnings, isEmpty);

      controller.detachConsumer();
    });

    testWidgets('LiquidGlassBackdropHost Skia Path 2 捕获背景、响应重绘与 secondaryBackdropKey 切换', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // 确保 shader 已加载，走真实 Skia Path 2 (_SyncedSkiaBackdrop)。
      await tester.runAsync(() => LiquidGlassProgram.ensureLoaded());
      expect(LiquidGlassProgram.cached, isNotNull);

      final secondaryKey = GlobalKey();
      final backdropNotifier = ValueNotifier<int>(0);
      var useSecondary = false;
      late StateSetter setHostState;

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            devicePixelRatio: 2.0,
          ),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Theme(
              data: buildSlimTheme(
                brightness: Brightness.light,
                accent: AccentId.terracotta,
              ),
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return LiquidGlassBackdropHost(
                    refreshListenable: backdropNotifier,
                    secondaryBackdropKey: useSecondary ? secondaryKey : null,
                    backdrop: ValueListenableBuilder<int>(
                      valueListenable: backdropNotifier,
                      builder: (_, count, _) => ColoredBox(
                        color: count.isEven
                            ? const Color(0xFF3A7BD5)
                            : const Color(0xFFD56A3A),
                        child: const SizedBox.expand(),
                      ),
                    ),
                    overlays: [
                      Positioned(
                        left: 14,
                        right: 14,
                        bottom: 16,
                        height: 58,
                        child: LiquidGlassSurface(
                          variant: LiquidGlassVariant.bar,
                          child: const SizedBox.expand(),
                        ),
                      ),
                      if (useSecondary)
                        Positioned(
                          left: 0,
                          top: 0,
                          width: 200,
                          height: 120,
                          child: RepaintBoundary(
                            key: secondaryKey,
                            child: const ColoredBox(
                              color: Color(0xFF22AA66),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );

      // 等待初始挂载 + 共享 Ticker 稳定窗口捕获。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 80));

      final scopeFinder = find.byType(LiquidGlassBackdropScope);
      expect(scopeFinder, findsOneWidget);
      final controller =
          tester.widget<LiquidGlassBackdropScope>(scopeFinder).controller;

      expect(controller.hasSnapshot, isTrue);
      expect(controller.captureCount, greaterThanOrEqualTo(1));
      expect(controller.logicalSize, const Size(390, 844));
      expect(controller.lastCaptureRatio, closeTo(1.5, 0.001));
      expect(
        find.byKey(LiquidGlassSurface.skiaBackdropDebugKey),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(LiquidGlassSurface),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );

      // 背景子树重绘（如异步封面解码/悬停/局部 setState）：通过绘制边界钩子自动同步捕获。
      final beforePaintHook = controller.captureCount;
      backdropNotifier.value = 1;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(controller.captureCount, greaterThan(beforePaintHook));

      // 显式 markDirty() 钩子驱动同步捕获。
      final beforeMarkDirty = controller.captureCount;
      controller.markDirty();
      await tester.pump();
      expect(controller.captureCount, greaterThan(beforeMarkDirty));

      // 注入次级背景边界（模拟 NowPlaying 打开时 QueueDrawer 捕获真实氛围背景）。
      setHostState(() => useSecondary = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 80));
      expect(controller.logicalSize, const Size(200, 120));

      // 移除次级边界后自动回退主背景边界。
      setHostState(() => useSecondary = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 80));
      expect(controller.logicalSize, const Size(390, 844));

      backdropNotifier.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Row 宽松约束下的顶栏胶囊走真实 Skia Path 2 且圆角/bevel/指针追光正确（#98 P1-1）', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(780, 1688);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.runAsync(() => LiquidGlassProgram.ensureLoaded());
      expect(LiquidGlassProgram.cached, isNotNull);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            devicePixelRatio: 2.0,
          ),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Theme(
              data: buildSlimTheme(
                brightness: Brightness.light,
                accent: AccentId.terracotta,
              ),
              child: LiquidGlassBackdropHost(
                backdrop: const ColoredBox(
                  color: Color(0xFF3A7BD5),
                  child: SizedBox.expand(),
                ),
                overlays: [
                  Positioned(
                    left: 16,
                    right: 16,
                    top: 12,
                    child: SizedBox(
                      height: 42,
                      // 与 _TopBar 一致：Row 对非 Expanded 子项给 maxWidth=infinity，
                      // 且行高 42px 大于胶囊自身 38px。
                      child: Row(
                        children: [
                          LiquidGlassPillButton(
                            key: const Key('row-pill'),
                            onTap: () {},
                            height: 38,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            child: const Text('搜索本地 / 网易云'),
                          ),
                          const Expanded(child: SizedBox()),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump(const Duration(milliseconds: 80));

      final pillFinder = find.byKey(const Key('row-pill'));
      expect(pillFinder, findsOneWidget);
      final skiaFinder = find.descendant(
        of: pillFinder,
        matching: find.byKey(LiquidGlassSurface.skiaBackdropDebugKey),
      );
      // 宽松约束下必须走真实 Path 2，绝不能因 LayoutBuilder 约束推导 width=0 掉回 Path 3。
      expect(skiaFinder, findsOneWidget);
      expect(
        find.descendant(of: pillFinder, matching: find.byType(BackdropFilter)),
        findsNothing,
      );

      final render = tester.renderObject<RenderBox>(skiaFinder);
      expect(render.size.height, closeTo(38.0, 0.01));
      expect(render.size.width, greaterThan(80.0));

      final diag = LiquidGlassSurface.debugInspectBackdrop(render);
      expect(diag['path'], 'skia');
      expect(diag['radius'], closeTo(19.0, 0.01));
      expect(diag['bevel'], closeTo(9.5, 0.01)); // pill: 38 * 0.25

      // 鼠标悬停到胶囊中心与右侧：指针归一化应基于真实 RenderBox.size（约 (0,0) 与 (>0.9, ~0)），
      // 而非旧 LayoutBuilder 的 Size(0, 42) 早退成死指针。
      final rect = tester.getRect(pillFinder);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(2, 200));
      try {
        await tester.pump();
        await mouse.moveTo(rect.center);
        await tester.pump();
        final centerDiag = LiquidGlassSurface.debugInspectBackdrop(
          tester.renderObject<RenderBox>(skiaFinder),
        );
        final centerPointer = centerDiag['pointerNorm']! as Offset;
        expect(centerPointer.dx, closeTo(0.0, 0.05));
        expect(centerPointer.dy, closeTo(0.0, 0.05));
        expect(centerDiag['interact']! as double, greaterThan(0.3));

        await mouse.moveTo(Offset(rect.right - 2, rect.center.dy));
        await tester.pump();
        final rightDiag = LiquidGlassSurface.debugInspectBackdrop(
          tester.renderObject<RenderBox>(skiaFinder),
        );
        final rightPointer = rightDiag['pointerNorm']! as Offset;
        expect(rightPointer.dx, greaterThan(0.9));
        expect(rightPointer.dy, closeTo(0.0, 0.08));
      } finally {
        await mouse.removePointer();
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });
  });
}
