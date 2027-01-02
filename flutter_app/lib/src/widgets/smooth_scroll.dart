import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 桌面端丝滑物理滚轮平滑滚动控制器：
/// - 拦截离散鼠标滚轮（`pointerScroll`）默认的 `forcePixels` 瞬移，改为临界阻尼弹簧平滑滑动；
/// - 连续拨动滚轮时无缝累加目标位置并保留瞬时速度（C1 连续，无卡顿、无过冲回弹）；
/// - 自动识别并直通高频微步触控板事件、移动端平台及系统 `disableAnimations` 无障碍设置；
/// - 任何拖拽滚动条、点击滚动、触摸手势或程序 `jumpTo`/`animateTo` 会经由原生 `ScrollActivity`
///   机制自动接管并终止滚轮动画，零冲突。
class SlimScrollController extends ScrollController {
  SlimScrollController({
    super.initialScrollOffset,
    super.keepScrollOffset,
    super.debugLabel,
  });

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _SmoothWheelScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

/// 轻量包装器：为无显式 `ScrollController` 的滚动视图自动管理 [SlimScrollController] 生命周期。
class SlimSmoothScrollBuilder extends StatefulWidget {
  const SlimSmoothScrollBuilder({
    super.key,
    required this.builder,
  });

  final Widget Function(BuildContext context, ScrollController controller)
      builder;

  @override
  State<SlimSmoothScrollBuilder> createState() =>
      _SlimSmoothScrollBuilderState();
}

class _SlimSmoothScrollBuilderState extends State<SlimSmoothScrollBuilder> {
  late final SlimScrollController _controller = SlimScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}

class _SmoothWheelScrollPosition extends ScrollPositionWithSingleContext {
  _SmoothWheelScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  /// 临界阻尼弹簧参数：`2 * sqrt(220) ≈ 29.66 <= 30.0`，严格零过冲、约 220ms 顺滑停稳。
  static const SpringDescription _wheelSpring = SpringDescription(
    mass: 1.0,
    stiffness: 220.0,
    damping: 30.0,
  );

  int _lastWheelEventUs = 0;

  bool get _isDesktopPlatform {
    return switch (defaultTargetPlatform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      _ => false,
    };
  }

  bool get _reducedMotion {
    final ctx = context.notificationContext;
    if (ctx == null) return false;
    return MediaQuery.maybeDisableAnimationsOf(ctx) ?? false;
  }

  @override
  void pointerScroll(double delta) {
    // 惯性取消信号（delta == 0）：立即停住当前滚轮平滑活动。
    if (delta == 0.0) {
      if (activity is _SmoothWheelScrollActivity) {
        goBallistic(0.0);
      } else {
        super.pointerScroll(0.0);
      }
      return;
    }

    if (!hasContentDimensions || !_isDesktopPlatform || _reducedMotion) {
      super.pointerScroll(delta);
      return;
    }

    // 区分高精度触控板微步事件（高频 <24ms 且单步 <14px）：原生已足够丝滑，直接直通避免粘滞。
    final nowUs = DateTime.now().microsecondsSinceEpoch;
    final elapsedUs = _lastWheelEventUs == 0 ? 1000000 : (nowUs - _lastWheelEventUs);
    _lastWheelEventUs = nowUs;
    final currentActivity = activity;
    final isContinuingSmooth = currentActivity is _SmoothWheelScrollActivity;
    if (!isContinuingSmooth && delta.abs() < 14.0 && elapsedUs < 24000) {
      super.pointerScroll(delta);
      return;
    }

    final baseOffset = isContinuingSmooth ? currentActivity.target : pixels;
    final target = (baseOffset + delta).clamp(minScrollExtent, maxScrollExtent);
    if ((target - pixels).abs() < 0.5) {
      if (isContinuingSmooth) {
        goBallistic(0.0);
      }
      return;
    }

    // 保留当前瞬时速度，让连续快滚顺畅加速衔接；若用户反向滚轮则清零反向残余速度确保跟手。
    final rawVelocity = isContinuingSmooth ? currentActivity.velocity : 0.0;
    final desiredSign = (target - pixels).sign;
    final initialVelocity =
        rawVelocity.sign == desiredSign ? rawVelocity : 0.0;

    updateUserScrollDirection(
      -delta > 0.0 ? ScrollDirection.forward : ScrollDirection.reverse,
    );

    if (isContinuingSmooth) {
      currentActivity.retarget(
        from: pixels,
        to: target,
        velocity: initialVelocity,
      );
    } else {
      beginActivity(
        _SmoothWheelScrollActivity(
          this,
          from: pixels,
          to: target,
          velocity: initialVelocity,
          spring: _wheelSpring,
          vsync: context.vsync,
        ),
      );
    }
  }
}

/// 由临界阻尼弹簧驱动的平滑滚轮 `ScrollActivity`：
/// 支持运行中无缝 `retarget`，无需销毁重建 `AnimationController`，零抖动零断层。
class _SmoothWheelScrollActivity extends ScrollActivity {
  _SmoothWheelScrollActivity(
    this._position, {
    required double from,
    required double to,
    required double velocity,
    required SpringDescription spring,
    required TickerProvider vsync,
  })  : _target = to,
        _spring = spring, // ignore: prefer_initializing_formals
        super(_position) {
    _controller = AnimationController.unbounded(
      value: from,
      debugLabel: 'SlimSmoothWheel',
      vsync: vsync,
    )
      ..addListener(_tick)
      ..addStatusListener(_onStatus);
    _startSimulation(from: from, to: to, velocity: velocity);
  }

  final _SmoothWheelScrollPosition _position;
  final SpringDescription _spring;
  late final AnimationController _controller;
  double _target;
  bool _retargeting = false;

  double get target => _target;

  void retarget({
    required double from,
    required double to,
    required double velocity,
  }) {
    _target = to;
    _retargeting = true;
    try {
      _startSimulation(from: from, to: to, velocity: velocity);
    } finally {
      _retargeting = false;
    }
  }

  void _startSimulation({
    required double from,
    required double to,
    required double velocity,
  }) {
    final simulation = SpringSimulation(
      _spring,
      from,
      to,
      velocity,
      tolerance: const Tolerance(distance: 0.5, velocity: 5.0),
    );
    _controller.animateWith(simulation);
  }

  void _tick() {
    final nextValue = _controller.value;
    if (!nextValue.isFinite) return;
    final overscroll = delegate.setPixels(nextValue);
    if (overscroll.abs() > 0.01) {
      _target = _position.pixels;
      _retargeting = true;
      try {
        _controller.stop();
      } finally {
        _retargeting = false;
      }
      delegate.goBallistic(0.0);
    }
  }

  void _onStatus(AnimationStatus status) {
    if (_retargeting) return;
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      final finalPos = _target.clamp(
        _position.minScrollExtent,
        _position.maxScrollExtent,
      );
      if ((_position.pixels - finalPos).abs() > 0.01) {
        delegate.setPixels(finalPos);
      }
      delegate.goBallistic(0.0);
    }
  }

  @override
  void dispatchOverscrollNotification(
    ScrollMetrics metrics,
    BuildContext context,
    double overscroll,
  ) {
    OverscrollNotification(
      metrics: metrics,
      context: context,
      overscroll: overscroll,
      velocity: velocity,
    ).dispatch(context);
  }

  @override
  bool get shouldIgnorePointer => false;

  @override
  bool get isScrolling => true;

  @override
  double get velocity => _controller.velocity;

  @override
  void dispose() {
    _controller.removeListener(_tick);
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }
}

/// 便捷工具：计算临界阻尼或自定义速度限制（供测试校验常量）。
double clampSmoothScrollDelta(double delta, double maxStep) {
  if (!delta.isFinite) return 0.0;
  return math.max(-maxStep, math.min(maxStep, delta));
}
