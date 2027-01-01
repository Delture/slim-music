import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../domain/models.dart';

/// 玻璃渲染模式：自动（支持 Impeller Shader 则真折射，否则清透磨砂降级）/
/// 强制 Liquid Glass（不支持时仍自动安全降级）/ 纯色降级（高对比无障碍或低功耗）。
enum GlassRenderMode { auto, liquidGlass, solid }

/// 液态玻璃材质层级（统一作为浅/深色配方与跨端光学参数选择的语义键）。
enum GlassMaterialTier {
  /// 底部悬浮播放栏长胶囊（L2 核心折射浮层）。
  bar,

  /// 播放队列 / 悬浮弹层大面板（L2 核心折射浮层）。
  panel,

  /// 顶栏返回 / 搜索 / 头像 / 提示等轻胶囊（L2 核心折射浮层）。
  pill,

  /// 沉浸播放页等处的纯图标小按钮 / 轻量微光学控件。
  icon,
}

/// 统一液态玻璃光学与材质配方令牌（单一真源）：
/// - 浅色参考锚点：`#FFFFFF @ ~0.60` 透射染色、`#000000 @ 0.08` 外缘界定线；
/// - 深色参考锚点：`#282828 @ ~0.62` 透射染色、`#FFFFFF @ 0.08` 外缘界定线；
/// - 按 [GlassMaterialTier] 区分 `bar / panel / pill / icon` 的厚度、柔焦、色散与高光层次，
///   供 `LiquidGlassSurface`、`LiquidGlassPillButton` 与 `LiquidGlassIconButton` 共享，
///   消除 Dart 端与 Path 3 / 轻量微光学画笔的硬编码魔数漂移。
@immutable
class GlassRecipe {
  const GlassRecipe({
    required this.tier,
    required this.tint,
    required this.solidFallback,
    required this.rimLight,
    required this.rimDark,
    required this.edgeBorder,
    required this.innerShade,
    required this.warmTint,
    required this.coolTint,
    required this.shadowColor,
    required this.bevelRatio,
    required this.bevelMin,
    required this.bevelMax,
    required this.frost,
    required this.bend,
    required this.dispersion,
    required this.fallbackBlurSigma,
    required this.fallbackBaseAlpha,
    required this.fallbackTopAlpha,
    required this.fallbackMidAlpha,
    required this.fallbackBottomAlpha,
    required this.rimKeyAlpha,
    required this.rimFillAlpha,
  });

  final GlassMaterialTier tier;

  /// 玻璃本体半透染色（浅色 `#FFFFFF @ ~0.60`、深色 `#282828 @ ~0.62`，按层级微调）。
  final Color tint;

  /// 高对比 / 纯色模式实体兜底色。
  final Color solidFallback;

  /// 主镜面高光色（左上受光切边），来自 [SlimPalette.glassRimLight]。
  final Color rimLight;

  /// 次级对比界定色（浅色 `#000@0.08` / 深色 `#fff@0.08`），来自 [SlimPalette.glassRimDark]。
  final Color rimDark;

  /// 极细物理边缘界定线。
  final Color edgeBorder;

  /// 内斜面阴影 / 底右暗折线。
  final Color innerShade;

  /// 暖色边缘色散提示（克制暖杏/陶土折射）。
  final Color warmTint;

  /// 冷色边缘色散提示（克制冷青/天光折射）。
  final Color coolTint;

  /// 柔和外投影基色。
  final Color shadowColor;

  /// 边缘凸透镜折射带宽度占控件高度比例（#62 比例化几何，约 24%~30% × height）。
  final double bevelRatio;
  final double bevelMin;
  final double bevelMax;

  /// 柔焦扩散半径（逻辑像素；较旧配方克制以避免糊掉折射与色散）。
  final double frost;

  /// 边缘折射弯折倍率。
  final double bend;

  /// 棱镜色散强度（0.0 ~ 1.0）。
  final double dispersion;

  /// Path 3 降级高斯模糊 sigma。
  final double fallbackBlurSigma;

  /// Path 3 / 轻量微光学基底层不透明度（对齐参考站 `#fff@~0.60` / `#282828@~0.62`）。
  final double fallbackBaseAlpha;

  /// Path 3 顶部高光 / 腰部 / 底部过渡透明度。
  final double fallbackTopAlpha;
  final double fallbackMidAlpha;
  final double fallbackBottomAlpha;

  /// 双向衰减镜面高光环边主光 / 回光强度。
  final double rimKeyAlpha;
  final double rimFillAlpha;

  /// 按控件真实高度计算比例化折射带宽度；传入正数 [override] 时保留显式覆盖。
  double resolveBevel(double height, {double override = 0.0}) {
    if (override > 0) return override;
    final safeHeight = height.isFinite && height > 0
        ? height
        : (bevelMin / bevelRatio);
    return (safeHeight * bevelRatio).clamp(bevelMin, bevelMax).toDouble();
  }

  /// 覆盖玻璃本体染色并保持其余光学令牌不变。
  GlassRecipe copyWithTint(Color newTint) {
    return GlassRecipe(
      tier: tier,
      tint: newTint,
      solidFallback: solidFallback,
      rimLight: rimLight,
      rimDark: rimDark,
      edgeBorder: edgeBorder,
      innerShade: innerShade,
      warmTint: warmTint,
      coolTint: coolTint,
      shadowColor: shadowColor,
      bevelRatio: bevelRatio,
      bevelMin: bevelMin,
      bevelMax: bevelMax,
      frost: frost,
      bend: bend,
      dispersion: dispersion,
      fallbackBlurSigma: fallbackBlurSigma,
      fallbackBaseAlpha: fallbackBaseAlpha,
      fallbackTopAlpha: fallbackTopAlpha,
      fallbackMidAlpha: fallbackMidAlpha,
      fallbackBottomAlpha: fallbackBottomAlpha,
      rimKeyAlpha: rimKeyAlpha,
      rimFillAlpha: rimFillAlpha,
    );
  }

  /// 生成混入柔和强调色染色的派生配方（用于更新提示胶囊等强调态轻玻璃，保持通透而非实心盖层）。
  GlassRecipe withAccentTint(Color accent, {double strength = 0.16}) {
    final targetColor = accent.withValues(alpha: tint.a);
    return GlassRecipe(
      tier: tier,
      tint: Color.lerp(tint, targetColor, strength.clamp(0.0, 1.0))!,
      solidFallback: Color.lerp(solidFallback, accent, strength * 0.4)!,
      rimLight: rimLight,
      rimDark: rimDark,
      edgeBorder: Color.lerp(edgeBorder, accent.withValues(alpha: 0.22), strength)!,
      innerShade: innerShade,
      warmTint: warmTint,
      coolTint: coolTint,
      shadowColor: shadowColor,
      bevelRatio: bevelRatio,
      bevelMin: bevelMin,
      bevelMax: bevelMax,
      frost: frost,
      bend: bend,
      dispersion: dispersion,
      fallbackBlurSigma: fallbackBlurSigma,
      fallbackBaseAlpha: fallbackBaseAlpha,
      fallbackTopAlpha: fallbackTopAlpha,
      fallbackMidAlpha: fallbackMidAlpha,
      fallbackBottomAlpha: fallbackBottomAlpha,
      rimKeyAlpha: rimKeyAlpha,
      rimFillAlpha: rimFillAlpha,
    );
  }

  /// 根据 [SlimPalette] 与目标材质层级解析统一玻璃配方。
  factory GlassRecipe.forPalette(SlimPalette palette, GlassMaterialTier tier) {
    return _build(
      isDark: palette.isDark,
      tier: tier,
      solidFallback: palette.glassSolid,
      rimLight: palette.glassRimLight,
      edgeBorder: palette.glassRimDark,
      shadowColor: palette.shadowColor,
    );
  }

  /// 按明暗模式解析标准参考配方（无 [SlimPalette] 上下文时的统一单测/兜底入口）。
  factory GlassRecipe.forBrightness(bool isDark, GlassMaterialTier tier) {
    return _build(
      isDark: isDark,
      tier: tier,
      solidFallback: isDark
          ? const Color(0xFF2B2B2E)
          : const Color(0xFFFAFAFC),
      rimLight: isDark
          ? const Color(0x8AFFFFFF)
          : const Color(0xF5FFFFFF),
      edgeBorder: isDark
          ? const Color(0x14FFFFFF)
          : const Color(0x14000000),
      shadowColor: isDark
          ? const Color(0x59000000)
          : const Color(0x1F000000),
    );
  }

  static GlassRecipe _build({
    required bool isDark,
    required GlassMaterialTier tier,
    required Color solidFallback,
    required Color rimLight,
    required Color edgeBorder,
    required Color shadowColor,
  }) {
    final double baseAlpha;
    final double bevelRatio;
    final double bevelMin;
    final double bevelMax;
    final double frost;
    final double bend;
    final double dispersion;
    final double fallbackBlurSigma;
    final List<double> gradientAlphas;
    final double darkRimKeyAlpha;
    final double lightRimKeyAlpha;
    final double darkRimFillAlpha;
    final double lightRimFillAlpha;

    switch (tier) {
      case GlassMaterialTier.bar:
        baseAlpha = isDark ? 0.62 : 0.60;
        bevelRatio = 0.28;
        bevelMin = 12.0;
        bevelMax = 22.0;
        frost = 3.6;
        bend = 1.16;
        dispersion = 0.34;
        fallbackBlurSigma = 12.0;
        gradientAlphas = isDark
            ? const <double>[0.16, 0.02, 0.08]
            : const <double>[0.24, 0.03, 0.08];
        darkRimKeyAlpha = 0.56;
        lightRimKeyAlpha = 0.74;
        darkRimFillAlpha = 0.28;
        lightRimFillAlpha = 0.40;
      case GlassMaterialTier.panel:
        baseAlpha = isDark ? 0.66 : 0.64;
        bevelRatio = 0.27;
        bevelMin = 12.0;
        bevelMax = 20.0;
        frost = 7.0;
        bend = 0.94;
        dispersion = 0.24;
        fallbackBlurSigma = 16.0;
        gradientAlphas = isDark
            ? const <double>[0.14, 0.02, 0.09]
            : const <double>[0.18, 0.02, 0.07];
        darkRimKeyAlpha = 0.54;
        lightRimKeyAlpha = 0.72;
        darkRimFillAlpha = 0.26;
        lightRimFillAlpha = 0.38;
      case GlassMaterialTier.pill:
        baseAlpha = isDark ? 0.58 : 0.56;
        bevelRatio = 0.28;
        bevelMin = 8.0;
        bevelMax = 14.0;
        frost = 3.2;
        bend = 1.0;
        dispersion = 0.28;
        fallbackBlurSigma = 10.0;
        gradientAlphas = isDark
            ? const <double>[0.18, 0.03, 0.08]
            : const <double>[0.26, 0.03, 0.07];
        darkRimKeyAlpha = 0.52;
        lightRimKeyAlpha = 0.72;
        darkRimFillAlpha = 0.24;
        lightRimFillAlpha = 0.36;
      case GlassMaterialTier.icon:
        baseAlpha = isDark ? 0.52 : 0.46;
        bevelRatio = 0.26;
        bevelMin = 6.0;
        bevelMax = 12.0;
        frost = 2.0;
        bend = 1.12;
        dispersion = 0.32;
        fallbackBlurSigma = 8.0;
        gradientAlphas = isDark
            ? const <double>[0.20, 0.03, 0.10]
            : const <double>[0.30, 0.04, 0.08];
        darkRimKeyAlpha = 0.50;
        lightRimKeyAlpha = 0.70;
        darkRimFillAlpha = 0.22;
        lightRimFillAlpha = 0.34;
    }

    final Color tint;
    if (isDark) {
      // 深色参考锚点 #282828 @ ~0.62（按层级在 0.52..0.66 之间微调）。
      tint = Color.fromRGBO(40, 40, 40, baseAlpha);
    } else {
      // 浅色参考锚点 #FFFFFF @ ~0.60（按层级在 0.46..0.64 之间微调）。
      tint = Color.fromRGBO(255, 255, 255, baseAlpha);
    }

    final Color innerShade = isDark
        ? const Color(0x40000000)
        : const Color(0x1A101218);
    final Color warmTint = isDark
        ? const Color(0x30FFB384)
        : const Color(0x2EFFB384);
    final Color coolTint = isDark
        ? const Color(0x3876B8FF)
        : const Color(0x2E80BAFF);

    return GlassRecipe(
      tier: tier,
      tint: tint,
      solidFallback: solidFallback,
      rimLight: rimLight,
      rimDark: edgeBorder,
      edgeBorder: edgeBorder,
      innerShade: innerShade,
      warmTint: warmTint,
      coolTint: coolTint,
      shadowColor: shadowColor,
      bevelRatio: bevelRatio,
      bevelMin: bevelMin,
      bevelMax: bevelMax,
      frost: frost,
      bend: bend,
      dispersion: dispersion,
      fallbackBlurSigma: fallbackBlurSigma,
      fallbackBaseAlpha: baseAlpha,
      fallbackTopAlpha: gradientAlphas[0],
      fallbackMidAlpha: gradientAlphas[1],
      fallbackBottomAlpha: gradientAlphas[2],
      rimKeyAlpha: isDark ? darkRimKeyAlpha : lightRimKeyAlpha,
      rimFillAlpha: isDark ? darkRimFillAlpha : lightRimFillAlpha,
    );
  }
}

/// SlimMusic v2 MD3 × Liquid Glass 语义色板扩展。
@immutable
class SlimPalette extends ThemeExtension<SlimPalette> {
  const SlimPalette({
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceHover,
    required this.borderSubtle,
    required this.borderStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.accent,
    required this.accentSoft,
    required this.onAccent,
    required this.glassTint,
    required this.glassSolid,
    required this.glassRimLight,
    required this.glassRimDark,
    required this.shadowColor,
    required this.accentId,
    required this.glassMode,
    this.isWindowsPlatform = false,
  });

  final Color canvas;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceHover;
  final Color borderSubtle;
  final Color borderStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color accent;
  final Color accentSoft;
  final Color onAccent;
  final Color glassTint;
  final Color glassSolid;
  final Color glassRimLight;
  final Color glassRimDark;
  final Color shadowColor;
  final AccentId accentId;
  final GlassRenderMode glassMode;
  final bool isWindowsPlatform;

  bool get isDark => ThemeData.estimateBrightnessForColor(canvas) == Brightness.dark;

  /// 解析指定层级的统一液态玻璃配方令牌（统一收口 `glassTint/glassRimLight/glassRimDark`
  /// 与浅/深色参考色 `#fff@~0.60` / `#282828@~0.62` + 边 `#000@0.08` / `#fff@0.08`）。
  GlassRecipe glassRecipeFor(GlassMaterialTier tier) =>
      GlassRecipe.forPalette(this, tier);

  /// Windows 下 `Microsoft YaHei UI` 无 600 Semibold 字重，12–15px 小号标题写 `w600`
  /// 会暴力跳档到过粗发闷的 700 Bold；因此 Windows 小号 UI 标题统一用 `w500` 保持清秀锐利，
  /// macOS（PingFang SC 原生 600）与移动端保持 `w600`。
  FontWeight get uiTitleWeight =>
      isWindowsPlatform ? FontWeight.w500 : FontWeight.w600;

  /// 紧凑胶囊按钮字重（避免 Windows 下部分按钮暴力加粗、部分按钮偏细的割裂感）。
  FontWeight get uiButtonWeight =>
      isWindowsPlatform ? FontWeight.w500 : FontWeight.w600;

  static Color accentSeed(AccentId accent) => switch (accent) {
    AccentId.red => const Color(0xFFEC4141),
    AccentId.terracotta => const Color(0xFFD97757),
  };

  static String accentLabel(AccentId accent) => switch (accent) {
    AccentId.red => '网易云红',
    AccentId.terracotta => '陶土橙',
  };

  static String themeLabel(ThemeAppearance appearance) => switch (appearance) {
    ThemeAppearance.system => '跟随系统',
    ThemeAppearance.light => '浅色',
    ThemeAppearance.dark => '深色',
  };

  static String glassModeLabel(GlassRenderMode mode) => switch (mode) {
    GlassRenderMode.auto => '自动',
    GlassRenderMode.liquidGlass => 'Liquid Glass',
    GlassRenderMode.solid => '纯色模式',
  };

  static SlimPalette resolve({
    required Brightness brightness,
    required AccentId accent,
    required GlassRenderMode glassMode,
    bool isWindowsPlatform = false,
  }) {
    final seed = accentSeed(accent);
    if (brightness == Brightness.dark) {
      final accentOnDark = accent == AccentId.red
          ? const Color(0xFFF05454)
          : const Color(0xFFD97757);
      return SlimPalette(
        canvas: const Color(0xFF1F1F1F),
        surface: const Color(0xFF262628),
        surfaceRaised: const Color(0xFF2E2E31),
        surfaceHover: const Color(0xFF343438),
        borderSubtle: const Color(0x14FFFFFF),
        borderStrong: const Color(0x26FFFFFF),
        textPrimary: const Color(0xFFF2F2F4),
        textSecondary: const Color(0xFFA4A4AC),
        textTertiary: const Color(0xFF74747C),
        accent: accentOnDark,
        accentSoft: accentOnDark.withValues(alpha: 0.16),
        onAccent: const Color(0xFFFFFFFF),
        // Apple iOS 26 / Glisse / onemorethink 晶透深色玻璃基底锚点：
        // glassTint 保留基础半透层（兼容既有语义），glassRimLight/Dark 为统一高光与边线锚点。
        glassTint: const Color(0x4C34343A),
        glassSolid: const Color(0xFF2B2B2E),
        glassRimLight: const Color(0x8AFFFFFF),
        glassRimDark: const Color(0x14FFFFFF),
        shadowColor: const Color(0x59000000),
        accentId: accent,
        glassMode: glassMode,
        isWindowsPlatform: isWindowsPlatform,
      );
    }

    return SlimPalette(
      canvas: const Color(0xFFF5F5F7),
      surface: const Color(0xFFFFFFFF),
      surfaceRaised: const Color(0xFFECECF0),
      surfaceHover: const Color(0xFFE4E4EA),
      borderSubtle: const Color(0x12000000),
      borderStrong: const Color(0x22000000),
      textPrimary: const Color(0xFF18181B),
      textSecondary: const Color(0xFF606068),
      textTertiary: const Color(0xFF8B8B94),
      accent: seed,
      accentSoft: seed.withValues(alpha: 0.12),
      onAccent: const Color(0xFFFFFFFF),
      // Apple iOS 26 / Glisse / onemorethink 晶透浅色玻璃基底锚点：
      // glassTint 保留基础半透层，glassRimLight 为主高光，glassRimDark 为 #000@0.08 边线锚点。
      glassTint: const Color(0x70FFFFFF),
      // 非纯白冷灰白实体兜底：在浅色 #F5F5F7 画布上保持可辨层次与边界
      glassSolid: const Color(0xFFFAFAFC),
      glassRimLight: const Color(0xF5FFFFFF),
      glassRimDark: const Color(0x14000000),
      shadowColor: const Color(0x1F000000),
      accentId: accent,
      glassMode: glassMode,
      isWindowsPlatform: isWindowsPlatform,
    );
  }

  @override
  SlimPalette copyWith({
    Color? canvas,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceHover,
    Color? borderSubtle,
    Color? borderStrong,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? accent,
    Color? accentSoft,
    Color? onAccent,
    Color? glassTint,
    Color? glassSolid,
    Color? glassRimLight,
    Color? glassRimDark,
    Color? shadowColor,
    AccentId? accentId,
    GlassRenderMode? glassMode,
    bool? isWindowsPlatform,
  }) {
    return SlimPalette(
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      surfaceHover: surfaceHover ?? this.surfaceHover,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      borderStrong: borderStrong ?? this.borderStrong,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
      glassTint: glassTint ?? this.glassTint,
      glassSolid: glassSolid ?? this.glassSolid,
      glassRimLight: glassRimLight ?? this.glassRimLight,
      glassRimDark: glassRimDark ?? this.glassRimDark,
      shadowColor: shadowColor ?? this.shadowColor,
      accentId: accentId ?? this.accentId,
      glassMode: glassMode ?? this.glassMode,
      isWindowsPlatform: isWindowsPlatform ?? this.isWindowsPlatform,
    );
  }

  @override
  SlimPalette lerp(ThemeExtension<SlimPalette>? other, double t) {
    if (other is! SlimPalette) return this;
    return SlimPalette(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      surfaceHover: Color.lerp(surfaceHover, other.surfaceHover, t)!,
      borderSubtle: Color.lerp(borderSubtle, other.borderSubtle, t)!,
      borderStrong: Color.lerp(borderStrong, other.borderStrong, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      glassTint: Color.lerp(glassTint, other.glassTint, t)!,
      glassSolid: Color.lerp(glassSolid, other.glassSolid, t)!,
      glassRimLight: Color.lerp(glassRimLight, other.glassRimLight, t)!,
      glassRimDark: Color.lerp(glassRimDark, other.glassRimDark, t)!,
      shadowColor: Color.lerp(shadowColor, other.shadowColor, t)!,
      accentId: t < 0.5 ? accentId : other.accentId,
      glassMode: t < 0.5 ? glassMode : other.glassMode,
      isWindowsPlatform:
          t < 0.5 ? isWindowsPlatform : other.isWindowsPlatform,
    );
  }
}

extension SlimPaletteContext on BuildContext {
  SlimPalette get palette {
    final ext = Theme.of(this).extension<SlimPalette>();
    assert(ext != null, 'SlimPalette 未挂载到当前 ThemeData');
    return ext!;
  }
}

ThemeMode themeModeFor(ThemeAppearance appearance) => switch (appearance) {
  ThemeAppearance.system => ThemeMode.system,
  ThemeAppearance.light => ThemeMode.light,
  ThemeAppearance.dark => ThemeMode.dark,
};

/// 构建 SlimMusic v2 主题：纯中性灰画布 + 强调色 MD3 色彩角色 + 克制圆角与排版。
ThemeData buildSlimTheme({
  required Brightness brightness,
  required AccentId accent,
  GlassRenderMode glassMode = GlassRenderMode.auto,
  TargetPlatform? platform,
}) {
  final resolvedPlatform = platform ?? defaultTargetPlatform;
  final (String?, List<String>?) platformFonts = switch (resolvedPlatform) {
    TargetPlatform.windows => (
      'Segoe UI',
      const <String>[
        'Microsoft YaHei UI',
        'Microsoft YaHei',
        'Segoe UI Symbol',
        'Segoe UI Emoji',
      ],
    ),
    TargetPlatform.macOS => (
      null,
      const <String>['PingFang SC', 'Hiragino Sans GB'],
    ),
    _ => (null, null),
  };
  final fontFamily = platformFonts.$1;
  final fontFamilyFallback = platformFonts.$2;

  final isWindows = resolvedPlatform == TargetPlatform.windows;
  final palette = SlimPalette.resolve(
    brightness: brightness,
    accent: accent,
    glassMode: glassMode,
    isWindowsPlatform: isWindows,
  );
  final uiWeight = palette.uiTitleWeight;
  final buttonWeight = palette.uiButtonWeight;
  final baseScheme = ColorScheme.fromSeed(
    seedColor: SlimPalette.accentSeed(accent),
    brightness: brightness,
  );
  final colorScheme = baseScheme.copyWith(
    primary: palette.accent,
    onPrimary: palette.onAccent,
    primaryContainer: palette.accentSoft,
    onPrimaryContainer: palette.accent,
    secondary: palette.accent,
    onSecondary: palette.onAccent,
    surface: palette.canvas,
    surfaceContainerLowest: palette.canvas,
    surfaceContainerLow: palette.surface,
    surfaceContainer: palette.surface,
    surfaceContainerHigh: palette.surfaceRaised,
    surfaceContainerHighest: palette.surfaceHover,
    onSurface: palette.textPrimary,
    onSurfaceVariant: palette.textSecondary,
    outline: palette.borderStrong,
    outlineVariant: palette.borderSubtle,
  );

  final typography = Typography.material2021(platform: resolvedPlatform);
  final baseText = brightness == Brightness.dark
      ? typography.white
      : typography.black;

  final textTheme = baseText.copyWith(
    headlineMedium: baseText.headlineMedium?.copyWith(
      fontSize: 26,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.4,
      color: palette.textPrimary,
      height: 1.2,
    ),
    titleLarge: baseText.titleLarge?.copyWith(
      fontSize: 20,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.25,
      color: palette.textPrimary,
      height: 1.25,
    ),
    titleMedium: baseText.titleMedium?.copyWith(
      fontSize: 15,
      fontWeight: uiWeight,
      letterSpacing: -0.1,
      color: palette.textPrimary,
      height: 1.3,
    ),
    bodyLarge: baseText.bodyLarge?.copyWith(
      fontSize: 14,
      fontWeight: FontWeight.w500,
      color: palette.textPrimary,
      height: 1.35,
    ),
    bodyMedium: baseText.bodyMedium?.copyWith(
      fontSize: 13.5,
      fontWeight: FontWeight.w400,
      color: palette.textPrimary,
      height: 1.4,
    ),
    bodySmall: baseText.bodySmall?.copyWith(
      fontSize: 12,
      fontWeight: FontWeight.w400,
      color: palette.textSecondary,
      height: 1.35,
    ),
    labelMedium: baseText.labelMedium?.copyWith(
      fontSize: 12,
      fontWeight: uiWeight,
      letterSpacing: 0.1,
      color: palette.textSecondary,
    ),
    labelSmall: baseText.labelSmall?.copyWith(
      fontSize: 11,
      fontWeight: FontWeight.w500,
      color: palette.textTertiary,
    ),
  ).apply(fontFamily: fontFamily, fontFamilyFallback: fontFamilyFallback);

  return ThemeData(
    useMaterial3: true,
    platform: resolvedPlatform,
    brightness: brightness,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: palette.canvas,
    canvasColor: palette.canvas,
    cardColor: palette.surface,
    dividerColor: palette.borderSubtle,
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
    textTheme: textTheme,
    splashFactory: InkSparkle.splashFactory,
    hoverColor: palette.surfaceHover.withValues(alpha: 0.55),
    focusColor: palette.accentSoft,
    highlightColor: palette.accentSoft.withValues(alpha: 0.5),
    iconTheme: IconThemeData(color: palette.textPrimary, size: 20),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 450),
      decoration: BoxDecoration(
        color: brightness == Brightness.dark
            ? const Color(0xFF333338)
            : const Color(0xFF1F1F23),
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: TextStyle(
        color: const Color(0xFFF5F5F7),
        fontSize: 12,
        fontWeight: FontWeight.w500,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: palette.accent,
        foregroundColor: palette.onAccent,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        shape: const StadiumBorder(),
        textStyle: TextStyle(
          fontSize: 13.5,
          fontWeight: buttonWeight,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.textPrimary,
        side: BorderSide(color: palette.borderStrong),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: const StadiumBorder(),
        textStyle: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w500,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: palette.accent,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        shape: const StadiumBorder(),
        textStyle: TextStyle(
          fontSize: 13,
          fontWeight: buttonWeight,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: palette.surfaceRaised,
        foregroundColor: palette.textPrimary,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        shape: const StadiumBorder(),
        textStyle: TextStyle(
          fontSize: 13,
          fontWeight: buttonWeight,
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide(color: palette.borderSubtle),
      backgroundColor: palette.surfaceRaised,
      selectedColor: palette.accentSoft,
      labelStyle: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
        color: palette.textPrimary,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.surfaceRaised,
      isDense: true,
      hintStyle: TextStyle(
        color: palette.textTertiary,
        fontSize: 13.5,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(999),
        borderSide: BorderSide(color: palette.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(999),
        borderSide: BorderSide(color: palette.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(999),
        borderSide: BorderSide(color: palette.accent, width: 1.4),
      ),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 3,
      activeTrackColor: palette.accent,
      inactiveTrackColor: palette.borderStrong,
      thumbColor: palette.textPrimary,
      overlayColor: palette.accentSoft,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: palette.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: palette.borderSubtle),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: palette.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 10,
      shadowColor: palette.shadowColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.borderStrong),
      ),
      textStyle: TextStyle(
        color: palette.textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: palette.glassSolid,
      contentTextStyle: TextStyle(
        color: palette.textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w500,
        fontFamily: fontFamily,
        fontFamilyFallback: fontFamilyFallback,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.borderStrong),
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(5),
      radius: const Radius.circular(99),
      thumbColor: WidgetStatePropertyAll(palette.borderStrong),
    ),
    extensions: [palette],
  );
}
