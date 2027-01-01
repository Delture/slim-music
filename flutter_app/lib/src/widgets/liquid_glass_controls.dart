import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_motion.dart';
import '../theme/slim_theme.dart';
import 'liquid_glass_surface.dart';

/// 液态玻璃纯图标小控件的几何形状（贴合 Glisse Lens/Switch 清透小胶囊与圆角圆镜）。
enum LiquidGlassControlShape {
  /// 圆角圆形玻璃镜片（沉浸播放页单图标按钮默认）。
  circle,

  /// 两头半圆清透小胶囊（横向组合图标组）。
  pill,
}

/// 组内嵌套作用域：标记子图标按钮已位于 [LiquidGlassIconGroup] 的统一玻璃胶囊之上，
/// 自动切换为 Glisse `[data-within]` 轻量内高光态，避免二次模糊与玻璃叠玻璃。
class _GlassWithinGroupScope extends InheritedWidget {
  const _GlassWithinGroupScope({required this.within, required super.child});

  final bool within;

  static bool maybeOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<_GlassWithinGroupScope>()
            ?.within ??
        false;
  }

  @override
  bool updateShouldNotify(covariant _GlassWithinGroupScope oldWidget) {
    return oldWidget.within != within;
  }
}

/// 可复用的液态玻璃纯图标按钮（面向沉浸播放页 / 悬浮工具栏，不含带字大按钮）。
///
/// 光学特征（对齐 Glisse Lens/Switch 与 `GlassRecipe(GlassMaterialTier.icon)`）：
/// - 清透微折射玻璃底：浅色 `#FFFFFF @ ~0.46` / 深色 `#282828 @ ~0.52`；
/// - 顶左高光切边 + 底右内暗折边 + 冷暖色散微晕（不呈现死白/死灰块）；
/// - 鼠标悬停/按压指针追光与克制微缩放，自动响应系统 `disableAnimations`；
/// - 支持 `Key` / `SizedBox` 固定尺寸 / 完整 `Semantics`（button、enabled、label、
///   value、toggled、expanded 与 onTap）。
///
/// 渲染成本边界：
/// - 默认 [enhanceBackdrop] 为 `false`：走轻量微光学管线（小范围局部柔焦 + 渐变/切边画笔），
///   不注册全屏背景纹理捕获器，避免在密集图标工具栏中重复创建大纹理快照；
/// - 需接入宿主共享真实折射管线时，传入 `enhanceBackdrop: true` 即可复用 [LiquidGlassSurface]；
/// - 嵌套在 [LiquidGlassIconGroup] 内时自动退化为无二次模糊的组内高光态。
class LiquidGlassIconButton extends StatefulWidget {
  const LiquidGlassIconButton({
    super.key,
    this.icon,
    this.child,
    this.tooltip,
    this.semanticLabel,
    this.semanticValue,
    this.toggled,
    this.expanded,
    this.onPressed,
    this.size = 40.0,
    this.iconSize = 20.0,
    this.iconColor,
    this.active = false,
    this.shape = LiquidGlassControlShape.circle,
    this.borderRadius,
    this.enhanceBackdrop = false,
    this.elevated = true,
    this.tintOverride,
  }) : assert(icon != null || child != null, '必须提供 icon 或 child'),
       assert(size > 0, 'size 必须大于 0');

  /// 纯图标数据；与 [child] 二选一（提供自定义矢量图标如播放/暂停图标时用 [child]）。
  final IconData? icon;

  /// 自定义图标组件；与 [icon] 二选一。
  final Widget? child;

  /// 悬停提示文本（同时作为无障碍标签兜底）。
  final String? tooltip;

  /// 显式无障碍语义标签（优先于 [tooltip]）。
  final String? semanticLabel;

  /// 无障碍状态值（如混音/音量状态文本）。
  final String? semanticValue;

  /// 切换型按钮当前状态（如红心、单曲循环激活态）。
  final bool? toggled;

  /// 展开型按钮状态（如播放队列抽屉展开态）。
  final bool? expanded;

  /// 点击回调；为 `null` 时自动禁用交互并降级视觉强度。
  final VoidCallback? onPressed;

  /// 按钮逻辑边长（`circle` 为直径与高度；`pill` 为高度）。
  final double size;

  /// 当通过 [icon] 传入图标时的图标尺寸。
  final double iconSize;

  /// 自定义图标前景色；默认跟随主题主文字色（激活态跟随主题强调色）。
  final Color? iconColor;

  /// 激活/选中高亮态（如已喜欢、混音开启、队列展开），提升玻璃透亮与强调色描边。
  final bool active;

  /// 几何形态：默认圆角圆镜，亦支持清透小胶囊。
  final LiquidGlassControlShape shape;

  /// 自定义圆角（覆盖 [shape] 默认半径）。
  final BorderRadius? borderRadius;

  /// 是否复用 [LiquidGlassSurface] 接入宿主共享背景折射；默认 `false` 以控制小按钮成本。
  final bool enhanceBackdrop;

  /// 是否带克制外投影（对齐 Glisse `--lg-drop`）。
  final bool elevated;

  /// 可选自定义玻璃染色覆盖（仍保留统一切边高光与底暗边）。
  final Color? tintOverride;

  @override
  State<LiquidGlassIconButton> createState() => _LiquidGlassIconButtonState();
}

class _LiquidGlassIconButtonState extends State<LiquidGlassIconButton> {
  bool _hovered = false;
  bool _pressed = false;
  Offset _pointerNorm = const Offset(-0.55, -0.55);

  bool get _enabled => widget.onPressed != null;

  double get _effectiveInteract {
    if (!_enabled) return 0.0;
    final base = _pressed ? 1.0 : (_hovered ? 0.48 : 0.0);
    return widget.active ? math.max(base, 0.36) : base;
  }

  void _updatePointer(Offset localPosition) {
    final size = widget.size;
    if (size <= 1) return;
    final nx = ((localPosition.dx / size) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final ny = ((localPosition.dy / size) * 2.0 - 1.0).clamp(-1.0, 1.0);
    if ((nx - _pointerNorm.dx).abs() > 0.03 ||
        (ny - _pointerNorm.dy).abs() > 0.03) {
      setState(() => _pointerNorm = Offset(nx, ny));
    }
  }

  BorderRadius _resolveRadius() {
    if (widget.borderRadius != null) return widget.borderRadius!;
    return switch (widget.shape) {
      LiquidGlassControlShape.circle => BorderRadius.circular(widget.size * 0.5),
      LiquidGlassControlShape.pill => const BorderRadius.all(
        Radius.circular(999),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final withinGroup = _GlassWithinGroupScope.maybeOf(context);
    final baseRecipe = palette.glassRecipeFor(GlassMaterialTier.icon);
    final tintedRecipe = widget.active
        ? baseRecipe.withAccentTint(palette.accent, strength: 0.24)
        : baseRecipe;
    final recipe = widget.tintOverride != null
        ? tintedRecipe.copyWithTint(widget.tintOverride!)
        : tintedRecipe;

    final effectiveRadius = _resolveRadius();
    final targetLevel = _effectiveInteract;
    final resolvedIconColor = !_enabled
        ? palette.textTertiary.withValues(alpha: 0.52)
        : (widget.iconColor ??
              (widget.active ? palette.accent : palette.textPrimary));

    final Widget iconContent = widget.child ??
        Icon(
          widget.icon!,
          size: widget.iconSize,
          color: resolvedIconColor,
        );

    final shapeBorder = RoundedRectangleBorder(borderRadius: effectiveRadius);

    Widget buildButtonFrame(double level) {
      final Widget glassBody;
      if (withinGroup && !widget.enhanceBackdrop) {
        // Glisse `[data-within]` 嵌套态：不叠第二层 BackdropFilter / 玻璃底，
        // 仅在统一玻璃胶囊内提供克制悬停/激活高亮。
        final highlight = widget.active
            ? Color.alphaBlend(
                palette.accent.withValues(alpha: 0.14 + level * 0.10),
                palette.accentSoft,
              )
            : recipe.rimLight.withValues(alpha: 0.08 + level * 0.24);
        glassBody = SizedBox(
          width: widget.size,
          height: widget.size,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: highlight,
              borderRadius: effectiveRadius,
            ),
            child: Center(child: iconContent),
          ),
        );
      } else if (widget.enhanceBackdrop) {
        glassBody = LiquidGlassSurface(
          borderRadius: effectiveRadius,
          variant: LiquidGlassVariant.pill,
          bevel: recipe.resolveBevel(widget.size),
          elevated: widget.elevated,
          accentTint: widget.active,
          interactiveLevel: level,
          tintOverride: widget.tintOverride,
          trackPointer: false,
          child: SizedBox(
            width: widget.size,
            height: widget.size,
            child: Center(child: iconContent),
          ),
        );
      } else {
        final shadows = widget.elevated
            ? <BoxShadow>[
                BoxShadow(
                  color: recipe.shadowColor.withValues(
                    alpha: (palette.isDark ? 0.26 : 0.11) +
                        level * (palette.isDark ? 0.08 : 0.05),
                  ),
                  blurRadius: 8 + level * 3,
                  spreadRadius: -1.5,
                  offset: Offset(0, 2.5 + level * 0.8),
                ),
              ]
            : const <BoxShadow>[];

        final topAlpha = (recipe.fallbackTopAlpha + level * 0.06).clamp(0.0, 0.55);
        final midAlpha = recipe.fallbackMidAlpha;
        final bottomAlpha = (recipe.fallbackBottomAlpha + level * 0.04).clamp(
          0.0,
          0.45,
        );
        final coolAlpha = (bottomAlpha * 0.72).clamp(0.0, 0.35);
        final edgeBorderWidth = widget.active ? 1.1 : 0.85;

        glassBody = DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: effectiveRadius,
            boxShadow: shadows,
          ),
          child: ClipRRect(
            borderRadius: effectiveRadius,
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(
                sigmaX: recipe.fallbackBlurSigma * 0.42,
                sigmaY: recipe.fallbackBlurSigma * 0.42,
                tileMode: TileMode.clamp,
              ),
              child: CustomPaint(
                foregroundPainter: _MicroGlassLensPainter(
                  borderRadius: effectiveRadius,
                  recipe: recipe,
                  isDark: palette.isDark,
                  interactiveLevel: level,
                  pointerNorm: _pointerNorm,
                  active: widget.active,
                  accent: palette.accent,
                  edgeWidth: edgeBorderWidth,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: recipe.tint,
                    borderRadius: effectiveRadius,
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: effectiveRadius,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        stops: const [0.0, 0.36, 0.72, 1.0],
                        colors: [
                          recipe.rimLight.withValues(alpha: topAlpha),
                          Colors.white.withValues(alpha: midAlpha),
                          recipe.coolTint.withValues(alpha: coolAlpha),
                          Color.lerp(recipe.innerShade, recipe.warmTint, 0.32)!
                              .withValues(alpha: bottomAlpha),
                        ],
                      ),
                    ),
                    child: SizedBox(
                      width: widget.size,
                      height: widget.size,
                      child: Center(child: iconContent),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }

      final interactiveChild = Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: widget.onPressed,
          excludeFromSemantics: true,
          customBorder: shapeBorder,
          // 避免 InkSparkle 高开销长尾闪点影响小按钮流畅度，由玻璃微光学态直接承载反馈。
          splashFactory: NoSplash.splashFactory,
          hoverColor: Colors.transparent,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          focusColor: palette.accentSoft.withValues(alpha: 0.28),
          child: glassBody,
        ),
      );

      return MouseRegion(
        cursor: _enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerHover: _enabled
              ? (event) => _updatePointer(event.localPosition)
              : null,
          onPointerDown: _enabled
              ? (event) => _updatePointer(event.localPosition)
              : null,
          onPointerMove: _enabled
              ? (event) => _updatePointer(event.localPosition)
              : null,
          child: interactiveChild,
        ),
      );
    }

    Widget animatedBody;
    if (SlimMotion.reducedMotion(context)) {
      animatedBody = buildButtonFrame(targetLevel);
    } else {
      animatedBody = TweenAnimationBuilder<double>(
        duration: SlimMotion.micro,
        curve: SlimMotion.easeOut,
        tween: Tween<double>(end: targetLevel),
        builder: (context, level, _) => buildButtonFrame(level),
      );
    }

    Widget result = MouseRegion(
      cursor: _enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: SlimPressable(
        enabled: _enabled,
        pressedScale: 0.94,
        onHoverChanged: (v) {
          if (_enabled && _hovered != v) setState(() => _hovered = v);
        },
        onPressedChanged: (v) {
          if (_enabled && _pressed != v) setState(() => _pressed = v);
        },
        child: animatedBody,
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      // 保留 RawTooltip 语义 tooltip，确保 find.byTooltip 与悬停提示均正常工作；
      // 主语义 label 由外层 Semantics 统一提供（未传 semanticLabel 时自动回退到 tooltip）。
      result = Tooltip(
        message: widget.tooltip!,
        child: result,
      );
    }

    return Semantics(
      container: true,
      button: true,
      enabled: _enabled,
      label: widget.semanticLabel ?? widget.tooltip,
      value: widget.semanticValue,
      toggled: widget.toggled ?? (widget.active ? true : null),
      expanded: widget.expanded,
      onTap: _enabled ? widget.onPressed : null,
      child: result,
    );
  }
}

/// 紧凑纯图标液态玻璃小胶囊容器（glisse 风格小胶囊底座，无文字）。
///
/// 将多个纯图标控件（普通图标按钮或 [LiquidGlassIconButton]）包裹在单层轻量微光学玻璃胶囊中：
/// - 仅一次小范围柔焦与切边绘制，避免每个图标各自叠一层 `BackdropFilter`；
/// - 放入 [LiquidGlassIconButton] 时自动感知组内作用域，不叠加二次玻璃与模糊；
/// - 传入 `enhanceBackdrop: true` 时复用 [LiquidGlassSurface] 接入共享真折射采样。
class LiquidGlassIconGroup extends StatelessWidget {
  const LiquidGlassIconGroup({
    super.key,
    required this.children,
    this.height = 40.0,
    this.spacing = 2.0,
    this.padding = const EdgeInsets.symmetric(horizontal: 6),
    this.enhanceBackdrop = false,
    this.elevated = true,
    this.semanticLabel,
  }) : assert(height > 0, 'height 必须大于 0');

  final List<Widget> children;
  final double height;
  final double spacing;
  final EdgeInsetsGeometry padding;
  final bool enhanceBackdrop;
  final bool elevated;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final recipe = palette.glassRecipeFor(GlassMaterialTier.pill);
    const radius = BorderRadius.all(Radius.circular(999));
    final row = _GlassWithinGroupScope(
      within: true,
      child: Padding(
        padding: padding,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) SizedBox(width: spacing),
              children[i],
            ],
          ],
        ),
      ),
    );

    final Widget body;
    if (enhanceBackdrop) {
      body = LiquidGlassSurface(
        borderRadius: radius,
        variant: LiquidGlassVariant.pill,
        elevated: elevated,
        trackPointer: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: Center(widthFactor: 1, heightFactor: 1, child: row),
        ),
      );
    } else {
      final topAlpha = recipe.fallbackTopAlpha;
      final bottomAlpha = recipe.fallbackBottomAlpha;
      final shadows = elevated
          ? <BoxShadow>[
              BoxShadow(
                color: recipe.shadowColor.withValues(
                  alpha: palette.isDark ? 0.24 : 0.10,
                ),
                blurRadius: 8,
                spreadRadius: -1.5,
                offset: const Offset(0, 2),
              ),
            ]
          : const <BoxShadow>[];
      body = DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          boxShadow: shadows,
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: BackdropFilter(
            filter: ui.ImageFilter.blur(
              sigmaX: recipe.fallbackBlurSigma * 0.45,
              sigmaY: recipe.fallbackBlurSigma * 0.45,
              tileMode: TileMode.clamp,
            ),
            child: CustomPaint(
              foregroundPainter: _MicroGlassLensPainter(
                borderRadius: radius,
                recipe: recipe,
                isDark: palette.isDark,
                interactiveLevel: 0.0,
                pointerNorm: const Offset(-0.55, -0.55),
                active: false,
                accent: palette.accent,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: recipe.tint,
                  borderRadius: radius,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      stops: const [0.0, 0.40, 0.76, 1.0],
                      colors: [
                        recipe.rimLight.withValues(alpha: topAlpha),
                        Colors.white.withValues(alpha: recipe.fallbackMidAlpha),
                        recipe.coolTint.withValues(alpha: bottomAlpha * 0.65),
                        recipe.innerShade.withValues(alpha: bottomAlpha),
                      ],
                    ),
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: height),
                    child: Center(widthFactor: 1, heightFactor: 1, child: row),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (semanticLabel != null && semanticLabel!.isNotEmpty) {
      return Semantics(
        container: true,
        label: semanticLabel,
        child: body,
      );
    }
    return body;
  }
}

/// 轻量微光学玻璃镜片画笔（Glisse Lens 风格）：
/// 1. 顶左切边高光弧 + 顶左暖光/底右冷光微色散；
/// 2. 底右内暗折边 + 全周极细界定线；
/// 3. 悬停/按压指针追光与透镜中心微高光（不引入额外全屏模糊或重 Shader 采样）。
class _MicroGlassLensPainter extends CustomPainter {
  const _MicroGlassLensPainter({
    required this.borderRadius,
    required this.recipe,
    required this.isDark,
    required this.interactiveLevel,
    required this.pointerNorm,
    required this.active,
    required this.accent,
    this.edgeWidth = 0.85,
  });

  final BorderRadius borderRadius;
  final GlassRecipe recipe;
  final bool isDark;
  final double interactiveLevel;
  final Offset pointerNorm;
  final bool active;
  final Color accent;
  final double edgeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final rect = Offset.zero & size;
    final maxR = math.min(size.width, size.height) * 0.5;
    final clampedR = borderRadius.topLeft.x.clamp(0.0, maxR).toDouble();
    final effRadius = BorderRadius.circular(clampedR);
    final rrect = effRadius.toRRect(rect);

    // 1. 透镜顶层微高光（模拟凸面弯折中心透亮区）
    final lensCenter = Offset(
      size.width * (0.42 - interactiveLevel * 0.06 * pointerNorm.dx),
      size.height * (0.34 - interactiveLevel * 0.06 * pointerNorm.dy),
    );
    final lensGlow = Paint()
      ..shader = RadialGradient(
        colors: [
          (active ? accent : recipe.rimLight).withValues(
            alpha: (active ? 0.22 : 0.17) + interactiveLevel * 0.10,
          ),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: lensCenter,
          radius: math.max(size.width, size.height) * 0.62,
        ),
      );
    canvas.drawRRect(rrect, lensGlow);

    // 2. 指针追光（悬停/按压高光朝光标方向聚拢）
    if (interactiveLevel > 0.01) {
      final cx = (pointerNorm.dx * 0.5 + 0.5) * size.width;
      final cy = (pointerNorm.dy * 0.5 + 0.5) * size.height;
      final glowPaint = Paint()
        ..shader = RadialGradient(
          colors: [
            Colors.white.withValues(
              alpha: (isDark ? 0.18 : 0.30) * interactiveLevel,
            ),
            Colors.transparent,
          ],
        ).createShader(
          Rect.fromCircle(
            center: Offset(cx, cy),
            radius: math.max(size.width, size.height) * 0.72,
          ),
        );
      canvas.drawRRect(rrect, glowPaint);
    }

    // 3. 冷暖过渡微晕：顶左暖光 + 底右冷光折射带
    final warmPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          recipe.warmTint.withValues(
            alpha: (isDark ? 0.30 : 0.26) + interactiveLevel * 0.08,
          ),
          Colors.transparent,
          Colors.transparent,
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(1.5), warmPaint);

    final coolPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.transparent,
          Colors.transparent,
          recipe.coolTint.withValues(
            alpha: (isDark ? 0.34 : 0.24) + interactiveLevel * 0.08,
          ),
        ],
        stops: const [0.0, 0.55, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(1.25), coolPaint);

    // 4. 底右内暗折边（深色加深厚度，浅色为冷炭内斜面暗影）
    final innerShadePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.transparent,
          Colors.transparent,
          recipe.innerShade.withValues(
            alpha: (isDark ? 0.42 : 0.22) * (1.0 + interactiveLevel * 0.25),
          ),
        ],
        stops: const [0.0, 0.48, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(1.35), innerShadePaint);

    // 5. 顶左锐利镜面高光切边（主光左上强、右下自然渐隐）
    final keyAlpha = (recipe.rimKeyAlpha + interactiveLevel * 0.12).clamp(
      0.0,
      0.95,
    );
    final specularPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25 + interactiveLevel * 0.2
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          recipe.rimLight.withValues(alpha: keyAlpha),
          recipe.rimLight.withValues(alpha: keyAlpha * 0.42),
          Colors.transparent,
          recipe.coolTint.withValues(alpha: keyAlpha * 0.22),
          recipe.rimLight.withValues(alpha: recipe.rimFillAlpha),
        ],
        stops: const [0.0, 0.20, 0.50, 0.78, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(0.72), specularPaint);

    // 6. 极细全周界定线（#000@0.08 / #fff@0.08，激活时轻带强调色）
    final edgeColor = active
        ? Color.lerp(recipe.edgeBorder, accent, 0.45)!.withValues(
            alpha: (recipe.edgeBorder.a + 0.14).clamp(0.0, 0.5),
          )
        : recipe.edgeBorder.withValues(
            alpha: (recipe.edgeBorder.a + interactiveLevel * 0.06).clamp(
              0.0,
              0.35,
            ),
          );
    final hairlinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = edgeWidth
      ..color = edgeColor;
    canvas.drawRRect(rrect.deflate(0.4), hairlinePaint);
  }

  @override
  bool shouldRepaint(covariant _MicroGlassLensPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.recipe != recipe ||
        oldDelegate.isDark != isDark ||
        oldDelegate.interactiveLevel != interactiveLevel ||
        oldDelegate.pointerNorm != pointerNorm ||
        oldDelegate.active != active ||
        oldDelegate.accent != accent ||
        oldDelegate.edgeWidth != edgeWidth;
  }
}
