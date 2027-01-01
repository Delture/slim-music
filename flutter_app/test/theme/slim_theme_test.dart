import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/theme/slim_theme.dart';

const _windowsFallback = <String>[
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Segoe UI Symbol',
  'Segoe UI Emoji',
];

const _macosFallback = <String>['PingFang SC', 'Hiragino Sans GB'];

Map<String, TextStyle?> _textThemeStyles(TextTheme theme) => {
  'displayLarge': theme.displayLarge,
  'displayMedium': theme.displayMedium,
  'displaySmall': theme.displaySmall,
  'headlineLarge': theme.headlineLarge,
  'headlineMedium': theme.headlineMedium,
  'headlineSmall': theme.headlineSmall,
  'titleLarge': theme.titleLarge,
  'titleMedium': theme.titleMedium,
  'titleSmall': theme.titleSmall,
  'bodyLarge': theme.bodyLarge,
  'bodyMedium': theme.bodyMedium,
  'bodySmall': theme.bodySmall,
  'labelLarge': theme.labelLarge,
  'labelMedium': theme.labelMedium,
  'labelSmall': theme.labelSmall,
};

TextStyle? _resolveButtonTextStyle(WidgetStateProperty<TextStyle?>? property) =>
    property?.resolve(const <WidgetState>{});

void main() {
  group('buildSlimTheme Windows 平台字体栈', () {
    for (final brightness in Brightness.values) {
      test('${brightness.name} 主题全部文本样式使用 Segoe UI 与中文 fallback', () {
        final theme = buildSlimTheme(
          brightness: brightness,
          accent: AccentId.red,
          platform: TargetPlatform.windows,
        );
        expect(theme.platform, TargetPlatform.windows);

        final entries = _textThemeStyles(theme.textTheme);
        for (final entry in entries.entries) {
          final style = entry.value;
          expect(style, isNotNull, reason: entry.key);
          expect(style!.fontFamily, 'Segoe UI', reason: entry.key);
          expect(style.fontFamilyFallback, _windowsFallback, reason: entry.key);
        }

        final componentStyles = <String, TextStyle?>{
          'tooltip': theme.tooltipTheme.textStyle,
          'filledButton': _resolveButtonTextStyle(theme.filledButtonTheme.style?.textStyle),
          'outlinedButton': _resolveButtonTextStyle(
            theme.outlinedButtonTheme.style?.textStyle,
          ),
          'textButton': _resolveButtonTextStyle(theme.textButtonTheme.style?.textStyle),
          'inputHint': theme.inputDecorationTheme.hintStyle,
          'popupMenu': theme.popupMenuTheme.textStyle,
          'snackBar': theme.snackBarTheme.contentTextStyle,
        };
        for (final entry in componentStyles.entries) {
          final style = entry.value;
          expect(style, isNotNull, reason: entry.key);
          expect(style!.fontFamily, 'Segoe UI', reason: entry.key);
          expect(style.fontFamilyFallback, _windowsFallback, reason: entry.key);
        }
      });
    }
  });

  group('buildSlimTheme macOS 平台字体栈', () {
    for (final brightness in Brightness.values) {
      test('${brightness.name} 主题保留系统主字体并追加中文 fallback', () {
        final theme = buildSlimTheme(
          brightness: brightness,
          accent: AccentId.red,
          platform: TargetPlatform.macOS,
        );
        expect(theme.platform, TargetPlatform.macOS);
        final typography = Typography.material2021(platform: TargetPlatform.macOS);
        final baseTheme = brightness == Brightness.dark
            ? typography.white
            : typography.black;
        final baseEntries = _textThemeStyles(baseTheme);
        final entries = _textThemeStyles(theme.textTheme);

        for (final entry in entries.entries) {
          final style = entry.value;
          expect(style, isNotNull, reason: entry.key);
          expect(
            style!.fontFamily,
            baseEntries[entry.key]?.fontFamily,
            reason: entry.key,
          );
          expect(style.fontFamily, isNot('Roboto'), reason: entry.key);
          expect(style.fontFamilyFallback, _macosFallback, reason: entry.key);
        }

        final componentStyles = <String, TextStyle?>{
          'tooltip': theme.tooltipTheme.textStyle,
          'filledButton': _resolveButtonTextStyle(theme.filledButtonTheme.style?.textStyle),
          'outlinedButton': _resolveButtonTextStyle(
            theme.outlinedButtonTheme.style?.textStyle,
          ),
          'textButton': _resolveButtonTextStyle(theme.textButtonTheme.style?.textStyle),
          'inputHint': theme.inputDecorationTheme.hintStyle,
          'popupMenu': theme.popupMenuTheme.textStyle,
          'snackBar': theme.snackBarTheme.contentTextStyle,
        };
        for (final entry in componentStyles.entries) {
          final style = entry.value;
          expect(style, isNotNull, reason: entry.key);
          expect(
            style!.fontFamily,
            baseEntries['labelLarge']?.fontFamily,
            reason: entry.key,
          );
          expect(style.fontFamily, isNotNull, reason: entry.key);
          expect(style.fontFamilyFallback, _macosFallback, reason: entry.key);
        }
      });
    }
  });

  group('buildSlimTheme Android 平台字体栈', () {
    test('保持平台原生默认排版且不附加 Windows/macOS fallback', () {
      final theme = buildSlimTheme(
        brightness: Brightness.light,
        accent: AccentId.red,
        platform: TargetPlatform.android,
      );
      expect(theme.platform, TargetPlatform.android);
      final baseEntries = _textThemeStyles(
        Typography.material2021(platform: TargetPlatform.android).black,
      );

      for (final entry in _textThemeStyles(theme.textTheme).entries) {
        final style = entry.value;
        expect(style, isNotNull, reason: entry.key);
        expect(
          style!.fontFamily,
          baseEntries[entry.key]?.fontFamily,
          reason: entry.key,
        );
        expect(style.fontFamilyFallback, isNot(_windowsFallback), reason: entry.key);
        expect(style.fontFamilyFallback, isNot(_macosFallback), reason: entry.key);
      }

      final resolvedFamily = baseEntries['labelLarge']?.fontFamily;
      expect(resolvedFamily, 'Roboto');
      expect(theme.tooltipTheme.textStyle?.fontFamily, resolvedFamily);
      expect(theme.tooltipTheme.textStyle?.fontFamilyFallback, isNull);
      expect(theme.popupMenuTheme.textStyle?.fontFamily, resolvedFamily);
      expect(theme.popupMenuTheme.textStyle?.fontFamilyFallback, isNull);
      expect(theme.snackBarTheme.contentTextStyle?.fontFamily, resolvedFamily);
      expect(theme.snackBarTheme.contentTextStyle?.fontFamilyFallback, isNull);
      expect(theme.inputDecorationTheme.hintStyle?.fontFamily, resolvedFamily);
      expect(theme.inputDecorationTheme.hintStyle?.fontFamilyFallback, isNull);
      for (final property in <WidgetStateProperty<TextStyle?>?>[
        theme.filledButtonTheme.style?.textStyle,
        theme.outlinedButtonTheme.style?.textStyle,
        theme.textButtonTheme.style?.textStyle,
        theme.elevatedButtonTheme.style?.textStyle,
      ]) {
        final style = _resolveButtonTextStyle(property);
        expect(style, isNotNull);
        expect(style!.fontFamily, resolvedFamily);
        expect(style.fontFamilyFallback, isNull);
      }
    });
  });

  group('Windows 与 macOS 平台小字号字重校准', () {
    test('Windows 避免 w600 暴力跳档微软雅黑 Bold，macOS 保持 w600', () {
      final winTheme = buildSlimTheme(
        brightness: Brightness.dark,
        accent: AccentId.red,
        platform: TargetPlatform.windows,
      );
      final macTheme = buildSlimTheme(
        brightness: Brightness.dark,
        accent: AccentId.red,
        platform: TargetPlatform.macOS,
      );
      final winPalette = winTheme.extension<SlimPalette>()!;
      final macPalette = macTheme.extension<SlimPalette>()!;

      expect(winPalette.isWindowsPlatform, isTrue);
      expect(winPalette.uiTitleWeight, FontWeight.w500);
      expect(winPalette.uiButtonWeight, FontWeight.w500);
      expect(winTheme.textTheme.titleMedium?.fontWeight, FontWeight.w500);

      expect(macPalette.isWindowsPlatform, isFalse);
      expect(macPalette.uiTitleWeight, FontWeight.w600);
      expect(macPalette.uiButtonWeight, FontWeight.w600);
      expect(macTheme.textTheme.titleMedium?.fontWeight, FontWeight.w600);
    });
  });
}
