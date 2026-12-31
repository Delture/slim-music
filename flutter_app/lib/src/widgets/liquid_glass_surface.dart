import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_motion.dart';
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
/// - macOS / Android（Impeller）：启用自定义 GLSL Fragment Shader（SDF 凸透镜高度场 +
///   Snell 物理折射 + 边缘 RGB 棱镜色散 + 精细镜面高光环边）；
/// - Windows / 其他不支持 `ImageFilter.shader` 的环境：自动降级为高通透清透磨砂 +
///   天光层次渐变 + 同款精密 Specular Rim；
/// - 系统高对比度或用户选择纯色模式：纯色高对比实体表面，零模糊开销。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.padding,
    this.bevel = 15.0,
    this.blurSigma = 14.0,
    this.modeOverride,
    this.tintOverride,
    this.elevated = true,
    this.interactiveLevel = 0.0,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double bevel;
  final double blurSigma;
  final GlassRenderMode? modeOverride;
  final Color? tintOverride;
  final bool elevated;

  /// 交互态光感响应强度：0.0 静息 / ~0.45 悬停 / 1.0 按压。
  final double interactiveLevel;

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
    shader.setFloat(9, widget.interactiveLevel.clamp(0.0, 1.0));
    return ui.ImageFilter.shader(
      shader,
      filterQuality: FilterQuality.medium,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final interact = widget.interactiveLevel.clamp(0.0, 1.0);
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
              color: palette.shadowColor.withValues(
                alpha: palette.isDark ? 0.44 : 0.14,
              ),
              blurRadius: palette.isDark ? 28 : 22,
              spreadRadius: -5,
              offset: const Offset(0, 11),
            ),
            BoxShadow(
              color: palette.shadowColor.withValues(
                alpha: palette.isDark ? 0.22 : 0.06,
              ),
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
                      interactiveLevel: interact,
                      shaderBacked: true,
                    ),
                    child: widget.tintOverride != null
                        ? ColoredBox(color: widget.tintOverride!, child: content)
                        : content,
                  ),
                );
              }
            }

            // 高通透清透磨砂降级路径（Windows 无 Impeller Shader / 测试环境）
            final baseTint = widget.tintOverride ?? palette.glassTint;
            final topSheen = Colors.white.withValues(
              alpha: (palette.isDark ? 0.075 : 0.24) + interact * 0.05,
            );
            final bottomBounce = Colors.white.withValues(
              alpha: (palette.isDark ? 0.025 : 0.10) + interact * 0.03,
            );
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
                  interactiveLevel: interact,
                  shaderBacked: false,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: baseTint,
                    borderRadius: widget.borderRadius,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [topSheen, Colors.transparent, bottomBounce],
                      stops: const [0.0, 0.56, 1.0],
                    ),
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

/// 精细镜面高光环边（Specular Rim）：
/// - 纤细外轮廓线界定玻璃边界；
/// - 主光源（左上）+ 次级反光（右下）沿胶囊/圆角轮廓形成真实环境反射；
/// - 顶部微亮高光唇线 + 柔和内缘立体分层，交互态（悬停/按压）自然提亮。
class _OpticalRimPainter extends CustomPainter {
  const _OpticalRimPainter({
    required this.borderRadius,
    required this.isDark,
    required this.rimLight,
    required this.rimOuter,
    required this.interactiveLevel,
    required this.shaderBacked,
  });

  final BorderRadius borderRadius;
  final bool isDark;
  final Color rimLight;
  final Color rimOuter;
  final double interactiveLevel;
  final bool shaderBacked;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final rect = Offset.zero & size;
    final clampedRadius = math.min(
      borderRadius.topLeft.x,
      math.min(size.width, size.height) * 0.5,
    );
    final effectiveBorderRadius = BorderRadius.circular(clampedRadius);
    final boost = 1.0 + interactiveLevel * 0.32;

    // 1. 极细外轮廓界定边（深色模式加一丝极淡暗边托底，增强浮起感）
    final outerRRect = effectiveBorderRadius.toRRect(rect).deflate(0.4);
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..color = rimOuter.withValues(
        alpha: (rimOuter.a * (shaderBacked ? 0.72 : 0.92)).clamp(0.0, 1.0),
      );
    canvas.drawRRect(outerRRect, outerPaint);

    // 2. 锐利对角 Fresnel 镜面高光环边（左上主高光 + 右下次级反光）
    final specularRRect = effectiveBorderRadius.toRRect(rect).deflate(0.95);
    final primaryAlpha = ((isDark ? 0.44 : 0.90) * boost).clamp(0.0, 1.0);
    final shoulderAlpha = ((isDark ? 0.11 : 0.30) * boost).clamp(0.0, 1.0);
    final secondaryAlpha = ((isDark ? 0.24 : 0.62) * boost).clamp(0.0, 1.0);
    final specularPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          rimLight.withValues(alpha: primaryAlpha),
          rimLight.withValues(alpha: shoulderAlpha),
          rimLight.withValues(alpha: isDark ? 0.03 : 0.08),
          rimLight.withValues(alpha: shoulderAlpha * 0.8),
          rimLight.withValues(alpha: secondaryAlpha),
        ],
        stops: const [0.0, 0.22, 0.50, 0.78, 1.0],
      ).createShader(rect);
    canvas.drawRRect(specularRRect, specularPaint);

    // 3. 顶部纤细玻璃切边高光线
    final topInset = math.min(size.height * 0.46, clampedRadius * 0.68);
    if (size.width > topInset * 2 + 8) {
      final lipAlpha = ((isDark ? 0.26 : 0.78) * boost).clamp(0.0, 1.0);
      final topLine = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..shader = LinearGradient(
          colors: [
            Colors.transparent,
            Colors.white.withValues(alpha: lipAlpha),
            Colors.transparent,
          ],
          stops: const [0.0, 0.5, 1.0],
        ).createShader(Rect.fromLTWH(topInset, 1, size.width - topInset * 2, 1));
      canvas.drawLine(
        Offset(topInset, 1.05),
        Offset(size.width - topInset, 1.05),
        topLine,
      );
    }

    // 4. 内侧极柔暗影层次（仅在降级磨砂路径补充凸面景深，Shader 路径已内建）
    if (!shaderBacked && size.height >= 24) {
      final innerShadowRRect = effectiveBorderRadius.toRRect(rect).deflate(2.0);
      final innerShadePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.black.withValues(alpha: isDark ? 0.14 : 0.04),
          ],
          stops: const [0.55, 1.0],
        ).createShader(rect);
      canvas.drawRRect(innerShadowRRect, innerShadePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _OpticalRimPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.isDark != isDark ||
        oldDelegate.rimLight != rimLight ||
        oldDelegate.rimOuter != rimOuter ||
        oldDelegate.interactiveLevel != interactiveLevel ||
        oldDelegate.shaderBacked != shaderBacked;
  }
}

/// 顶栏返回 / 操作用 Liquid Glass 两头半圆胶囊按钮：
/// 内置悬停/按压镜面高光增强与 Emil Kowalski 弹性微缩放反馈。
class LiquidGlassPillButton extends StatefulWidget {
  const LiquidGlassPillButton({
    super.key,
    required this.onTap,
    required this.child,
    this.tooltip,
    this.height = 40,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
  });

  final VoidCallback? onTap;
  final Widget child;
  final String? tooltip;
  final double height;
  final EdgeInsetsGeometry padding;
  final BorderRadius borderRadius;

  @override
  State<LiquidGlassPillButton> createState() => _LiquidGlassPillButtonState();
}

class _LiquidGlassPillButtonState extends State<LiquidGlassPillButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final targetInteract = !enabled
        ? 0.0
        : (_pressed ? 1.0 : (_hovered ? 0.45 : 0.0));

    Widget pill = SlimPressable(
      enabled: enabled,
      pressedScale: 0.96,
      onHoverChanged: (v) {
        if (_hovered != v) setState(() => _hovered = v);
      },
      onPressedChanged: (v) {
        if (_pressed != v) setState(() => _pressed = v);
      },
      child: TweenAnimationBuilder<double>(
        duration: SlimMotion.resolveDuration(context, SlimMotion.micro),
        curve: SlimMotion.easeOut,
        tween: Tween<double>(end: targetInteract),
        builder: (context, level, child) {
          return LiquidGlassSurface(
            borderRadius: widget.borderRadius,
            bevel: 11,
            elevated: false,
            interactiveLevel: level,
            child: child!,
          );
        },
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: widget.borderRadius,
            child: SizedBox(
              height: widget.height,
              child: Padding(
                padding: widget.padding,
                child: Center(widthFactor: 1, child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip != null) {
      pill = Tooltip(message: widget.tooltip!, child: pill);
    }
    return pill;
  }
}
