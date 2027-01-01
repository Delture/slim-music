import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

/// SlimMusic v2 动效规范（遵循 Emil Kowalski 交互动效原则）：
/// - 交互即反馈：微交互 140–180ms，转场 220–260ms，绝不使用拖沓的 400ms+ 装饰动画；
/// - 曲线克制：入场与交互一律使用强 ease-out 或临界阻尼微弹弹簧，禁用 sluggish ease-in；
/// - 退场更利落：退场时长比入场快 ~20%；
/// - 无障碍尊重：自动响应系统 `disableAnimations`。
abstract final class SlimMotion {
  /// 按钮与卡片按压反馈（140ms）。
  static const Duration press = Duration(milliseconds: 140);

  /// 图标切换、悬停与高亮微交互（160ms）。
  static const Duration micro = Duration(milliseconds: 160);

  /// 退场动画：比入场更短促干脆（180ms）。
  static const Duration exit = Duration(milliseconds: 180);

  /// 封面首次加载淡入（180ms）。
  static const Duration imageFade = Duration(milliseconds: 180);

  /// 页面路由与分段指示器切换（230ms）。
  static const Duration standard = Duration(milliseconds: 230);

  /// 全屏播放页与队列抽屉展开（260ms）。
  static const Duration overlay = Duration(milliseconds: 260);

  /// 强 ease-out 曲线（Emil Kowalski 推荐：初段干脆，尾段丝滑落位）。
  static const Curve easeOut = Cubic(0.23, 1.0, 0.32, 1.0);

  /// 抽屉 / 弹层滑入曲线（贴近 Apple 原生 Sheet 手感）。
  static const Curve sheetCurve = Cubic(0.32, 0.72, 0.0, 1.0);

  /// 屏幕内元素位移动效（如分段胶囊指示器滑动）。
  static const Curve easeInOut = Cubic(0.4, 0.0, 0.2, 1.0);

  /// 退场曲线：利落收尾不拖沓。
  static const Curve exitCurve = Cubic(0.25, 1.0, 0.5, 1.0);

  /// 干脆回弹弹簧（接近临界阻尼，无廉价抖动）。
  static const SpringDescription snappySpring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 34.0,
  );

  /// 手势松手回弹弹簧（用于全屏播放页跟手下滑取消回弹）。
  static const SpringDescription sheetSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 32.0,
  );

  /// 系统是否请求减少动态效果。
  static bool reducedMotion(BuildContext context) {
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  /// 按无障碍状态解析有效时长。
  static Duration resolveDuration(BuildContext context, Duration normal) {
    return reducedMotion(context) ? Duration.zero : normal;
  }
}

/// 通用按压微缩放容器：
/// 通过底层 [Listener] 零延迟捕获指针按下与抬起，不与 [InkWell] 或滚动手势竞争，
/// 抬起时以物理弹簧平滑回弹；开启系统减少动效时自动跳过缩放。
class SlimPressable extends StatefulWidget {
  const SlimPressable({
    super.key,
    required this.child,
    this.pressedScale = 0.965,
    this.enabled = true,
    this.onHoverChanged,
    this.onPressedChanged,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;
  final ValueChanged<bool>? onHoverChanged;
  final ValueChanged<bool>? onPressedChanged;

  @override
  State<SlimPressable> createState() => _SlimPressableState();
}

class _SlimPressableState extends State<SlimPressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _pressed = false;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void didUpdateWidget(covariant SlimPressable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _pressed) {
      _setPressed(false);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _setPressed(bool next) {
    if (_pressed == next) return;
    _pressed = next;
    widget.onPressedChanged?.call(next);

    if (SlimMotion.reducedMotion(context)) {
      _controller.value = 1.0;
      return;
    }

    if (next) {
      _controller.animateTo(
        widget.pressedScale,
        duration: SlimMotion.press,
        curve: SlimMotion.easeOut,
      );
    } else {
      final sim = SpringSimulation(
        SlimMotion.snappySpring,
        _controller.value,
        1.0,
        0.0,
      );
      _controller.animateWith(sim);
    }
  }

  void _setHovered(bool next) {
    if (_hovered == next) return;
    _hovered = next;
    widget.onHoverChanged?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: widget.enabled ? (_) => _setHovered(true) : null,
      onExit: (_) {
        _setHovered(false);
        if (_pressed) _setPressed(false);
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: widget.enabled ? (_) => _setPressed(true) : null,
        onPointerUp: (_) => _setPressed(false),
        onPointerCancel: (_) => _setPressed(false),
        child: ScaleTransition(
          scale: _controller,
          alignment: Alignment.center,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 播放/暂停/加载图标丝滑切换器：带轻缩放淡入，响应无障碍降级。
class SlimPlayIconSwitcher extends StatelessWidget {
  const SlimPlayIconSwitcher({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduced = SlimMotion.reducedMotion(context);
    if (reduced) return child;
    return AnimatedSwitcher(
      duration: SlimMotion.micro,
      reverseDuration: SlimMotion.press,
      switchInCurve: SlimMotion.easeOut,
      switchOutCurve: SlimMotion.exitCurve,
      transitionBuilder: (widget, animation) {
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.76, end: 1.0).animate(animation),
            child: widget,
          ),
        );
      },
      child: child,
    );
  }
}

/// 两头半圆胶囊型分段切换器：带平滑滑动高亮指示器与按压缩放反馈。
/// 适用于 2–4 项单行切换（如本地音乐维度、主题模式、材质模式）。
class SlimSegmentedPill<T> extends StatelessWidget {
  const SlimSegmentedPill({
    super.key,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    this.backgroundColor,
    this.compact = false,
  });

  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelected;
  final Color? backgroundColor;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    assert(values.isNotEmpty, 'SlimSegmentedPill.values 不能为空');
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    final onSurface = theme.colorScheme.onSurface;
    final onSurfaceVariant = theme.colorScheme.onSurfaceVariant;
    final outlineVariant = theme.colorScheme.outlineVariant;
    final trackColor =
        backgroundColor ?? theme.colorScheme.surfaceContainerHigh;
    final pillFill = theme.colorScheme.primaryContainer;
    final duration = SlimMotion.resolveDuration(context, SlimMotion.standard);
    final selectedIndex = values.indexOf(selected).clamp(0, values.length - 1);

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: outlineVariant),
      ),
      child: IntrinsicWidth(
        child: IntrinsicHeight(
          child: Stack(
            children: [
              Positioned.fill(
                child: AnimatedAlign(
                  duration: duration,
                  curve: SlimMotion.easeOut,
                  alignment: Alignment(
                    values.length <= 1
                        ? 0.0
                        : -1.0 + (2.0 * selectedIndex / (values.length - 1)),
                    0.0,
                  ),
                  child: FractionallySizedBox(
                    widthFactor: 1 / values.length,
                    heightFactor: 1.0,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: pillFill,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.42),
                          width: 0.9,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final value in values)
                    Expanded(
                      child: SlimPressable(
                        pressedScale: 0.96,
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            onTap: () => onSelected(value),
                            borderRadius: BorderRadius.circular(999),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: compact ? 11 : 14,
                                vertical: compact ? 5.5 : 6.5,
                              ),
                              child: Center(
                                child: AnimatedDefaultTextStyle(
                                  duration: SlimMotion.resolveDuration(
                                    context,
                                    SlimMotion.micro,
                                  ),
                                  curve: SlimMotion.easeOut,
                                  style: (theme.textTheme.labelMedium ??
                                          const TextStyle(fontSize: 12.5))
                                      .copyWith(
                                        fontSize: 12.5,
                                        fontWeight: value == selected
                                            ? (theme.platform ==
                                                    TargetPlatform.windows
                                                ? FontWeight.w500
                                                : FontWeight.w600)
                                            : FontWeight.w400,
                                        color: value == selected
                                            ? accent
                                            : (theme.brightness == Brightness.dark
                                                ? onSurfaceVariant
                                                : onSurface.withValues(
                                                    alpha: 0.72,
                                                  )),
                                      ),
                                  child: Text(
                                    labelOf(value),
                                    maxLines: 1,
                                    softWrap: false,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
