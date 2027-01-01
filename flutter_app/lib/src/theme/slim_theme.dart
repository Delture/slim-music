import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../domain/models.dart';

/// 玻璃渲染模式：自动（支持 Impeller Shader 则真折射，否则清透磨砂降级）/
/// 强制 Liquid Glass（不支持时仍自动安全降级）/ 纯色降级（高对比无障碍或低功耗）。
enum GlassRenderMode { auto, liquidGlass, solid }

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
        // Apple iOS 26 实测晶透深色玻璃基底（透亮微灰而非死黑遮盖）
        glassTint: const Color(0x4C34343A),
        glassSolid: const Color(0xFF2B2B2E),
        glassRimLight: const Color(0x8AFFFFFF),
        glassRimDark: const Color(0x28FFFFFF),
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
      // Apple iOS 26 实测晶透浅色玻璃基底
      glassTint: const Color(0x70FFFFFF),
      // 非纯白冷灰白实体兜底：在浅色 #F5F5F7 画布上保持可辨层次与边界
      glassSolid: const Color(0xFFFAFAFC),
      glassRimLight: const Color(0xF5FFFFFF),
      glassRimDark: const Color(0x1F000000),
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
