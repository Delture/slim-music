import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_theme.dart';

/// 实际生效的光学层渲染后端（供诊断与单测验证）。
enum EffectiveGlassBackend { shader, frostedFallback, solid }

/// 全局共享的 Liquid Glass GLSL 着色器程序缓存。
class LiquidGlassProgram {
  LiquidGlassProgram._();

  static const String assetPath = 'shaders/liquid_glass.frag';
  static ui.FragmentProgram? _program;
  static Future<ui.FragmentProgram?>? _loading;
  static bool _failed = false;

  static ui.FragmentProgram? get cached => _program;

  static Future<ui.FragmentProgram?> ensureLoaded() {
    if (_program != null) return Future<ui.FragmentProgram?>.value(_program);
    if (_failed) return Future<ui.FragmentProgram?>.value(null);
    return _loading ??= _load();
  }

  static Future<ui.FragmentProgram?> _load() async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      return null;
    }
    try {
      final program = await ui.FragmentProgram.fromAsset(assetPath);
      _program = program;
      return program;
    } catch (_) {
      _failed = true;
      return null;
    }
  }
}

/// 统一 Liquid Glass 光学容器：
/// 仅用于浮动功能控件（底部悬浮播放条、顶栏胶囊、队列抽屉、悬浮弹层），
/// 绝不用于滚动正文与曲目行。
///
/// 三端策略：
/// - macOS / Android（Impeller）：启用自定义 GLSL Fragment Shader 边缘折射 + 高光边；
/// - Windows / 其他不支持 `ImageFilter.shader` 的环境：自动降级为低模糊清透磨砂 + 高光描边；
/// - 系统高对比度或用户选择纯色模式：纯色高对比实体表面，零模糊开销。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(28)),
    this.padding,
    this.bevel = 14.0,
    this.blurSigma = 16.0,
    this.modeOverride,
    this.tintOverride,
    this.elevated = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double bevel;
  final double blurSigma;
  final GlassRenderMode? modeOverride;
  final Color? tintOverride;
  final bool elevated;

  /// 计算当前上下文下的实际渲染后端（便于测试与诊断）。
  static EffectiveGlassBackend resolveBackend(
    BuildContext context, {
    GlassRenderMode? modeOverride,
    bool? shaderSupportedOverride,
    bool? programReadyOverride,
  }) {
    final palette = context.palette;
    final mode = modeOverride ?? palette.glassMode;
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    if (mode == GlassRenderMode.solid || highContrast) {
      return EffectiveGlassBackend.solid;
    }
    final shaderSupported =
        shaderSupportedOverride ?? ui.ImageFilter.isShaderFilterSupported;
    final programReady =
        programReadyOverride ?? (LiquidGlassProgram.cached != null);
    if (shaderSupported && programReady) {
      return EffectiveGlassBackend.shader;
    }
    return EffectiveGlassBackend.frostedFallback;
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
  final GlobalKey _surfaceKey = GlobalKey();
  Rect _globalRect = Rect.zero;
  ui.FragmentShader? _shader;

  @override
  void initState() {
    super.initState();
    if (ui.ImageFilter.isShaderFilterSupported) {
      unawaited(LiquidGlassProgram.ensureLoaded().then((program) {
        if (!mounted || program == null) return;
        setState(() {
          _shader ??= program.fragmentShader();
        });
        _scheduleRectSync();
      }));
    }
  }

  @override
  void didUpdateWidget(covariant LiquidGlassSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shader != null) {
      _scheduleRectSync();
    }
  }

  @override
  void dispose() {
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  void _scheduleRectSync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final render = _surfaceKey.currentContext?.findRenderObject();
      if (render is! RenderBox || !render.hasSize) return;
      final offset = render.localToGlobal(Offset.zero);
      final next = offset & render.size;
      if ((next.left - _globalRect.left).abs() > 0.5 ||
          (next.top - _globalRect.top).abs() > 0.5 ||
          (next.width - _globalRect.width).abs() > 0.5 ||
          (next.height - _globalRect.height).abs() > 0.5) {
        setState(() {
          _globalRect = next;
        });
      }
    });
  }

  double _resolvedCornerRadius(Size size) {
    final maxR = math.min(size.width, size.height) * 0.5;
    final topLeft = widget.borderRadius.topLeft.x;
    return topLeft.clamp(0.0, maxR).toDouble();
  }

  ui.ImageFilter? _buildShaderFilter(
    BuildContext context,
    SlimPalette palette,
    Size size,
  ) {
    final shader = _shader;
    if (shader == null || size.width <= 0 || size.height <= 0) return null;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final rect = _globalRect.isEmpty ? (Offset.zero & size) : _globalRect;
    final radius = _resolvedCornerRadius(size);

    // index 0..1 保留给 Impeller 自动写入 uSize
    shader.setFloat(2, rect.left * dpr);
    shader.setFloat(3, rect.top * dpr);
    shader.setFloat(4, math.max(2.0, rect.width * dpr));
    shader.setFloat(5, math.max(2.0, rect.height * dpr));
    shader.setFloat(6, math.max(1.0, radius * dpr));
    shader.setFloat(7, palette.isDark ? 1.0 : 0.0);
    shader.setFloat(8, widget.bevel * dpr);
    return ui.ImageFilter.shader(
      shader,
      filterQuality: FilterQuality.medium,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final backend = LiquidGlassSurface.resolveBackend(
      context,
      modeOverride: widget.modeOverride,
      programReadyOverride: _shader != null,
    );
    final content = widget.padding != null
        ? Padding(padding: widget.padding!, child: widget.child)
        : widget.child;

    final shadows = widget.elevated
        ? [
            BoxShadow(
              color: palette.shadowColor,
              blurRadius: palette.isDark ? 24 : 20,
              spreadRadius: -4,
              offset: const Offset(0, 10),
            ),
            BoxShadow(
              color: palette.shadowColor.withValues(alpha: palette.isDark ? 0.25 : 0.08),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ]
        : const <BoxShadow>[];

    if (backend == EffectiveGlassBackend.solid) {
      return DecoratedBox(
        key: _surfaceKey,
        decoration: BoxDecoration(
          color: widget.tintOverride ?? palette.glassSolid,
          borderRadius: widget.borderRadius,
          border: Border.all(color: palette.borderStrong),
          boxShadow: shadows,
        ),
        child: ClipRRect(
          borderRadius: widget.borderRadius,
          child: content,
        ),
      );
    }

    return DecoratedBox(
      key: _surfaceKey,
      decoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: widget.borderRadius,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
            final height =
                constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
            if (backend == EffectiveGlassBackend.shader) {
              _scheduleRectSync();
              final shaderFilter = _buildShaderFilter(
                context,
                palette,
                Size(width, height),
              );
              if (shaderFilter != null) {
                return BackdropFilter(
                  filter: shaderFilter,
                  child: CustomPaint(
                    foregroundPainter: _OpticalRimPainter(
                      borderRadius: widget.borderRadius,
                      isDark: palette.isDark,
                      rimLight: palette.glassRimLight,
                      rimOuter: palette.borderSubtle,
                    ),
                    child: widget.tintOverride != null
                        ? ColoredBox(color: widget.tintOverride!, child: content)
                        : content,
                  ),
                );
              }
            }

            // 清透低模糊降级路径（Windows 无 Impeller Shader / 测试环境）
            return BackdropFilter(
              filter: ui.ImageFilter.blur(
                sigmaX: widget.blurSigma,
                sigmaY: widget.blurSigma,
                tileMode: TileMode.clamp,
              ),
              child: CustomPaint(
                foregroundPainter: _OpticalRimPainter(
                  borderRadius: widget.borderRadius,
                  isDark: palette.isDark,
                  rimLight: palette.glassRimLight,
                  rimOuter: palette.borderStrong,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: widget.tintOverride ?? palette.glassTint,
                    borderRadius: widget.borderRadius,
                  ),
                  child: content,
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 精准对角 Fresnel 镜面高光边 + 顶部微亮高光线 + 克制外描边（无彩虹溢出）。
class _OpticalRimPainter extends CustomPainter {
  const _OpticalRimPainter({
    required this.borderRadius,
    required this.isDark,
    required this.rimLight,
    required this.rimOuter,
  });

  final BorderRadius borderRadius;
  final bool isDark;
  final Color rimLight;
  final Color rimOuter;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final rect = Offset.zero & size;
    final rrect = borderRadius.toRRect(rect).deflate(0.5);

    // 1. 克制外描边，界定玻璃体轮廓
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = rimOuter;
    canvas.drawRRect(rrect, outerPaint);

    // 2. 对角 Fresnel 镜面高光（左上与右下高光，其余段平滑淡出）
    final specularRect = borderRadius.toRRect(rect).deflate(1.0);
    final specularPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          rimLight.withValues(alpha: isDark ? 0.34 : 0.85),
          rimLight.withValues(alpha: isDark ? 0.06 : 0.22),
          Colors.transparent,
          rimLight.withValues(alpha: isDark ? 0.05 : 0.18),
          rimLight.withValues(alpha: isDark ? 0.20 : 0.55),
        ],
        stops: const [0.0, 0.22, 0.50, 0.78, 1.0],
      ).createShader(rect);
    canvas.drawRRect(specularRect, specularPaint);

    // 3. 顶部微亮玻璃厚度反光
    final topInset = math.min(size.height * 0.45, borderRadius.topLeft.x * 0.65);
    if (size.width > topInset * 2 + 8) {
      final topLine = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..shader = LinearGradient(
          colors: [
            Colors.transparent,
            Colors.white.withValues(alpha: isDark ? 0.18 : 0.65),
            Colors.transparent,
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(Rect.fromLTWH(topInset, 1, size.width - topInset * 2, 1));
      canvas.drawLine(
        Offset(topInset, 1.2),
        Offset(size.width - topInset, 1.2),
        topLine,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _OpticalRimPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.isDark != isDark ||
        oldDelegate.rimLight != rimLight ||
        oldDelegate.rimOuter != rimOuter;
  }
}

/// 顶栏返回 / 操作用 Liquid Glass 胶囊按钮。
class LiquidGlassPillButton extends StatelessWidget {
  const LiquidGlassPillButton({
    super.key,
    required this.onTap,
    required this.child,
    this.tooltip,
    this.height = 40,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
  });

  final VoidCallback? onTap;
  final Widget child;
  final String? tooltip;
  final double height;
  final EdgeInsetsGeometry padding;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    Widget pill = LiquidGlassSurface(
      borderRadius: borderRadius,
      bevel: 10,
      elevated: false,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: borderRadius,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: padding,
              child: Center(widthFactor: 1, child: child),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) {
      pill = Tooltip(message: tooltip!, child: pill);
    }
    return pill;
  }
}
