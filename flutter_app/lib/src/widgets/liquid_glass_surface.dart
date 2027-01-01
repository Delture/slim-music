import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_motion.dart';
import '../theme/slim_theme.dart';

/// 实际生效的光学层渲染后端（供诊断与单测验证）。
enum EffectiveGlassBackend { shader, frostedFallback, solid }

/// Apple Liquid Glass 材质层级预设（对齐 Apple iOS 26 / macOS 26 与参考库实测光学参数）。
enum LiquidGlassVariant {
  /// 底部悬浮播放栏长胶囊：通透微柔焦 + 饱满边缘折射 + 清晰克制 7-tap 光谱色散。
  bar,

  /// 顶栏返回 / 搜索 / 头像小胶囊：轻盈剔透 + 指针追光微高光。
  pill,

  /// 播放队列等悬浮大面板：加深霜化保障列表文字可读性，保留边缘折射与双向镜面高光。
  panel,
}

typedef _GlassOpticsPreset = ({
  double bevel,
  double frost,
  double bend,
  double dispersion,
  double fallbackBlur,
});

_GlassOpticsPreset _presetFor(LiquidGlassVariant variant, double bevelOverride) {
  return switch (variant) {
    LiquidGlassVariant.bar => (
      bevel: bevelOverride > 0 ? bevelOverride : 18.0,
      frost: 4.6,
      bend: 1.18,
      dispersion: 0.34,
      fallbackBlur: 12.0,
    ),
    LiquidGlassVariant.pill => (
      bevel: bevelOverride > 0 ? bevelOverride : 11.0,
      frost: 4.0,
      bend: 1.0,
      dispersion: 0.26,
      fallbackBlur: 10.0,
    ),
    LiquidGlassVariant.panel => (
      bevel: bevelOverride > 0 ? bevelOverride : 16.0,
      frost: 10.5,
      bend: 0.92,
      dispersion: 0.24,
      fallbackBlur: 20.0,
    ),
  };
}

/// 全局共享的 Liquid Glass GLSL 着色器程序缓存。
/// Impeller（macOS / Android）与 Skia（Windows / Linux）均可加载并执行同一份 GLSL。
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

/// Skia 后端（Windows / Linux）下供悬浮 Liquid Glass 共享的实时 GPU 背景快照控制器。
///
/// 原理：
/// - 仅在 `!ui.ImageFilter.isShaderFilterSupported`（非 Impeller）时激活，
///   在 macOS / Android Impeller 上保持零开销；
/// - 通过 `OffsetLayer.toImageSync` 在 GPU 侧直接获取 `RepaintBoundary` 的纹理快照
///   （零 CPU 像素回读），供所有悬浮玻璃控件共享同一张 `ui.Image`；
/// - 滚动、路由切换、窗口尺寸变化与异步封面淡入后自动按帧节流更新，静止后零后台空转。
class LiquidGlassBackdropController extends ChangeNotifier {
  LiquidGlassBackdropController({required this.boundaryKey});

  final GlobalKey boundaryKey;

  ui.Image? _image;
  Size _logicalSize = Size.zero;
  int _geometryRevision = 0;
  int _activeConsumers = 0;
  bool _captureScheduled = false;
  bool _disposed = false;
  Timer? _settleTimer;
  int _settleTicksRemaining = 0;

  ui.Image? get image => _image;
  Size get logicalSize => _logicalSize;
  int get geometryRevision => _geometryRevision;
  bool get hasSnapshot => _image != null && !_logicalSize.isEmpty;

  RenderRepaintBoundary? get boundary {
    final obj = boundaryKey.currentContext?.findRenderObject();
    return obj is RenderRepaintBoundary && obj.attached ? obj : null;
  }

  void attachConsumer() {
    _activeConsumers++;
    if (_activeConsumers == 1) {
      requestCapture(
        settleFrames: ui.ImageFilter.isShaderFilterSupported ? 0 : 4,
      );
    }
  }

  void detachConsumer() {
    if (_activeConsumers > 0) {
      _activeConsumers--;
    }
    if (_activeConsumers == 0) {
      _settleTimer?.cancel();
      _settleTimer = null;
      _settleTicksRemaining = 0;
    }
  }

  /// 标记背景/布局已发生变化并调度一帧内唯一一次同步。
  /// - Skia 后端：调度一次 GPU 背景纹理快照；
  /// - Impeller 后端：不走 `toImageSync`，仅递增 [geometryRevision] 并通知已挂载消费端
  ///   重同步全局几何与重绘（使 `refreshSignal`/`refreshListenable` 在 Android/macOS 上同样生效）。
  /// [settleFrames] > 0 时，会在接下来短时间内追加几次保底同步，
  /// 以便异步淡入的图片、键盘回弹或页面过渡动画平稳映入玻璃。
  void requestCapture({int settleFrames = 0}) {
    if (_disposed || _activeConsumers <= 0) return;
    if (ui.ImageFilter.isShaderFilterSupported) {
      _scheduleGeometryRefresh();
    } else {
      _scheduleFrameCapture();
    }
    if (settleFrames > 0) {
      _settleTicksRemaining = math.max(_settleTicksRemaining, settleFrames);
      _settleTimer ??= Timer.periodic(const Duration(milliseconds: 140), (_) {
        if (_disposed || _activeConsumers <= 0 || _settleTicksRemaining <= 0) {
          _settleTimer?.cancel();
          _settleTimer = null;
          _settleTicksRemaining = 0;
          return;
        }
        _settleTicksRemaining--;
        if (ui.ImageFilter.isShaderFilterSupported) {
          _scheduleGeometryRefresh();
        } else {
          _scheduleFrameCapture();
        }
      });
    }
  }

  void _scheduleGeometryRefresh() {
    if (_disposed || _captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (_disposed || _activeConsumers <= 0) return;
      _geometryRevision++;
      notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _scheduleFrameCapture() {
    if (_disposed || _captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (_disposed || _activeConsumers <= 0) return;
      _captureNow();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _captureNow() {
    final b = boundary;
    if (b == null || !b.hasSize) return;
    final size = b.size;
    if (size.width < 2 || size.height < 2) return;
    if (b.debugNeedsPaint) {
      // 当前帧尚未完成绘制，顺延到下一帧捕获
      _scheduleFrameCapture();
      return;
    }
    // ignore: invalid_use_of_protected_member
    final layer = b.layer;
    if (layer is! OffsetLayer) return;

    // 0.75x 捕获兼顾细腻柔焦质感与超低显存/耗时（1920x1080 仅 ~2.5MB，GPU <0.4ms）
    final captureRatio = 0.75;
    ui.Image? next;
    try {
      next = layer.toImageSync(
        Offset.zero & size,
        pixelRatio: captureRatio,
      );
    } catch (_) {
      return;
    }

    final prev = _image;
    _image = next;
    _logicalSize = size;
    notifyListeners();

    if (prev != null && !identical(prev, next)) {
      // 延后到下一帧绘制完毕后再释放旧纹理，杜绝光栅线程正在采样时释放
      WidgetsBinding.instance.addPostFrameCallback((_) {
        prev.dispose();
      });
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _settleTimer?.cancel();
    _settleTimer = null;
    final img = _image;
    _image = null;
    if (img != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        img.dispose();
      });
    }
    super.dispose();
  }
}

class _LiquidGlassBackdropScope extends InheritedWidget {
  const _LiquidGlassBackdropScope({
    required this.controller,
    required super.child,
  });

  final LiquidGlassBackdropController controller;

  static LiquidGlassBackdropController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_LiquidGlassBackdropScope>()
        ?.controller;
  }

  @override
  bool updateShouldNotify(covariant _LiquidGlassBackdropScope oldWidget) {
    return !identical(oldWidget.controller, controller);
  }
}

/// 液态玻璃背景宿主：将底层页面包裹在独立 `RepaintBoundary` 中，
/// 仅向浮在页面上方的 [overlays] 暴露背景纹理控制器，彻底避免自我采样死循环。
///
/// 在 macOS / Android（Impeller）上零额外快照开销；
/// 在 Windows / Linux（Skia）上为悬浮播放栏、队列抽屉提供真正的 GPU 实时折射与色散。
class LiquidGlassBackdropHost extends StatefulWidget {
  const LiquidGlassBackdropHost({
    super.key,
    required this.backdrop,
    required this.overlays,
    this.refreshSignal,
    this.refreshListenable,
  });

  final Widget backdrop;
  final List<Widget> overlays;

  /// 外部内容变动标记（如路由键、主题等），变化时触发一次背景同步。
  final Object? refreshSignal;

  /// 外部异步数据流监听（如曲库/会话加载完成后异步触发一次轻量背景同步，不引起整棵树重建）。
  final Listenable? refreshListenable;

  @override
  State<LiquidGlassBackdropHost> createState() =>
      _LiquidGlassBackdropHostState();
}

class _LiquidGlassBackdropHostState extends State<LiquidGlassBackdropHost>
    with WidgetsBindingObserver {
  final GlobalKey _boundaryKey = GlobalKey();
  late final LiquidGlassBackdropController _controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = LiquidGlassBackdropController(boundaryKey: _boundaryKey);
    widget.refreshListenable?.addListener(_onExternalRefresh);
  }

  @override
  void didChangeMetrics() {
    _controller.requestCapture(settleFrames: 3);
  }

  @override
  void didUpdateWidget(covariant LiquidGlassBackdropHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.refreshListenable, widget.refreshListenable)) {
      oldWidget.refreshListenable?.removeListener(_onExternalRefresh);
      widget.refreshListenable?.addListener(_onExternalRefresh);
    }
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _controller.requestCapture(settleFrames: 5);
    }
  }

  void _onExternalRefresh() {
    _controller.requestCapture(settleFrames: 4);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.refreshListenable?.removeListener(_onExternalRefresh);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scopedOverlays = [
      for (final overlay in widget.overlays)
        _LiquidGlassBackdropScope(
          controller: _controller,
          child: overlay,
        ),
    ];

    if (ui.ImageFilter.isShaderFilterSupported) {
      return Stack(
        children: [
          widget.backdrop,
          ...scopedOverlays,
        ],
      );
    }

    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (_) {
            _controller.requestCapture();
            return false;
          },
          child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) {
              _controller.requestCapture(settleFrames: 2);
              return false;
            },
            child: SizeChangedLayoutNotifier(
              child: RepaintBoundary(
                key: _boundaryKey,
                child: widget.backdrop,
              ),
            ),
          ),
        ),
        ...scopedOverlays,
      ],
    );
  }
}

/// 统一 Apple Liquid Glass 物理光学容器：
/// 仅用于浮动功能控件（底部悬浮播放条、顶栏胶囊、队列抽屉、悬浮弹层），
/// 绝不用于滚动正文与曲目行。
///
/// 全端光学管线（1:1 复刻 Apple iOS 26 / macOS 26 `.glassEffect()`）：
/// - macOS / Android（Impeller）：`BackdropFilter(ImageFilter.shader)` 零拷贝直连 GLSL；
/// - Windows / Linux（Skia）：通过 `LiquidGlassBackdropHost` 共享 GPU 背景纹理直连同一份 GLSL，
///   实现同等真凸透镜折射 + 7-tap 连续光谱色散 + Apple 亮度曲线 + 双向镜面高光环边 + 鼠标追光；
/// - 无背景宿主环境（如顶栏内嵌胶囊或无宿主测试）：自动采用同款 Apple 清透磨砂 +
///   精确双向衰减 1.3px Specular Rim + 7px 柔光内晕 + 指针追光；
/// - 高对比度无障碍或用户选择纯色模式：零模糊高对比实体兜底。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.padding,
    this.bevel = 0.0,
    this.blurSigma = 14.0,
    this.variant = LiquidGlassVariant.bar,
    this.modeOverride,
    this.tintOverride,
    this.elevated = true,
    this.interactiveLevel = 0.0,
    this.trackPointer = true,
    this.useBackdropTexture = true,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;

  /// 自定义边缘折射带宽度（逻辑像素）；传 0 时采用 [variant] 预设。
  final double bevel;
  final double blurSigma;
  final LiquidGlassVariant variant;
  final GlassRenderMode? modeOverride;
  final Color? tintOverride;
  final bool elevated;

  /// 外部交互光感响应强度：0.0 静息 / ~0.45 悬停 / 1.0 按压。
  final double interactiveLevel;

  /// 是否自动响应鼠标悬停位置与按压，驱动 Apple 风格指针追光。
  final bool trackPointer;

  /// Skia 后端下是否使用宿主共享背景纹理（当浮层覆盖在独立全屏层之上时可关闭以避免穿透采样）。
  final bool useBackdropTexture;

  /// 计算当前上下文下的实际渲染后端（保持测试与诊断契约稳定）。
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

  /// 计算 Impeller `ImageFilter.shader` 的 uniform 数值（下标 [2..24]）。
  ///
  /// 全局几何 rect 失步/为空时按控件真实尺寸兜底，避免 SDF 落在画布外侧触发整块高光过曝。
  /// 该纯函数供 Impeller 渲染管线与单测共用，不依赖真机 Impeller 引擎即可校验坐标/主题/DPR 契约。
  @visibleForTesting
  static List<double> computeImpellerUniforms({
    required Rect globalRect,
    required Size size,
    required double dpr,
    required double radius,
    required bool isDark,
    required double bevel,
    required double frost,
    required double bend,
    required double dispersion,
    required double interact,
    required Offset pointerNorm,
    required Color surfaceColor,
  }) {
    final safeDpr = dpr > 0 ? dpr : 1.0;
    final safeSize = Size(
      math.max(2.0, size.width),
      math.max(2.0, size.height),
    );
    final Rect resolvedRect;
    if (globalRect.isEmpty) {
      resolvedRect = Offset.zero & safeSize;
    } else if ((globalRect.width - safeSize.width).abs() > 1.0 ||
        (globalRect.height - safeSize.height).abs() > 1.0) {
      resolvedRect = Rect.fromLTWH(
        globalRect.left,
        globalRect.top,
        safeSize.width,
        safeSize.height,
      );
    } else {
      resolvedRect = globalRect;
    }

    final safeWidth = math.max(2.0, resolvedRect.width * safeDpr);
    final safeHeight = math.max(2.0, resolvedRect.height * safeDpr);

    return <double>[
      resolvedRect.left * safeDpr, // [2] uRect.x
      resolvedRect.top * safeDpr, // [3] uRect.y
      safeWidth, // [4] uRect.w
      safeHeight, // [5] uRect.h
      0.0, // [6] uBackdropRect.x（Impeller 未使用）
      0.0, // [7] uBackdropRect.y
      1.0, // [8] uBackdropRect.z
      1.0, // [9] uBackdropRect.w
      math.max(1.0, radius * safeDpr), // [10] uRadius
      isDark ? 1.0 : 0.0, // [11] uDark
      bevel * safeDpr, // [12] uBevel
      frost, // [13] uFrost
      bend, // [14] uBend
      dispersion, // [15] uDispersion
      interact, // [16] uInteract
      pointerNorm.dx, // [17] uPointer.x
      pointerNorm.dy, // [18] uPointer.y
      safeDpr, // [19] uDpr
      0.0, // [20] uMode = 0.0 (Impeller ImageFilter)
      surfaceColor.r, // [21] uSurfaceRgb.r
      surfaceColor.g, // [22] uSurfaceRgb.g
      surfaceColor.b, // [23] uSurfaceRgb.b
      0.0, // [24] uSurfaceRgb.a
    ];
  }

  /// 无 Shader 降级磨砂（Path 3）的基底半透色：浅色采用冷灰白半透而非死白。
  @visibleForTesting
  static Color fallbackBaseTint(
    SlimPalette palette,
    LiquidGlassVariant variant, {
    Color? tintOverride,
  }) {
    if (tintOverride != null) return tintOverride;
    if (palette.isDark) {
      return Color.fromRGBO(
        52,
        52,
        58,
        variant == LiquidGlassVariant.panel ? 0.56 : 0.36,
      );
    }
    return Color.fromRGBO(
      246,
      247,
      250,
      variant == LiquidGlassVariant.panel ? 0.68 : 0.62,
    );
  }

  /// 无 Shader 降级磨砂（Path 3）顶部/腰部/底部白高光渐变透明度。
  @visibleForTesting
  static List<double> fallbackGradientAlphas(
    SlimPalette palette,
    double interact,
  ) {
    if (palette.isDark) {
      return <double>[
        0.08 + interact * 0.045,
        0.015,
        0.035 + interact * 0.025,
      ];
    }
    return <double>[
      0.16 + interact * 0.035,
      0.02,
      0.08 + interact * 0.020,
    ];
  }

  /// 悬浮阴影规格（对齐 onemorethink floating y:8 σ:24 α:0.12 与 Glisse --lg-shadow:#1919231f）。
  @visibleForTesting
  static List<BoxShadow> buildShadowsFor(
    SlimPalette palette,
    LiquidGlassVariant variant, {
    bool elevated = true,
  }) {
    if (!elevated) return const <BoxShadow>[];
    final isDark = palette.isDark;
    return switch (variant) {
      LiquidGlassVariant.bar => [
        BoxShadow(
          color: isDark
              ? Colors.black.withValues(alpha: 0.36)
              : const Color(0x24191923),
          blurRadius: isDark ? 32 : 24,
          spreadRadius: -3,
          offset: const Offset(0, 9),
        ),
        BoxShadow(
          color: isDark
              ? Colors.black.withValues(alpha: 0.18)
              : const Color(0x12191923),
          blurRadius: isDark ? 8 : 6,
          offset: const Offset(0, 2),
        ),
      ],
      LiquidGlassVariant.panel => [
        BoxShadow(
          color: isDark
              ? Colors.black.withValues(alpha: 0.42)
              : const Color(0x24191923),
          blurRadius: isDark ? 36 : 34,
          spreadRadius: -6,
          offset: const Offset(0, 14),
        ),
        BoxShadow(
          color: isDark
              ? Colors.black.withValues(alpha: 0.20)
              : const Color(0x14191923),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
      LiquidGlassVariant.pill => [
        BoxShadow(
          color: isDark
              ? Colors.black.withValues(alpha: 0.18)
              : const Color(0x14191923),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    };
  }

  /// 镜面高光环边绘制规格（浅色补齐冷炭接触线与内斜面暗影，避免空白画布发白）。
  @visibleForTesting
  static ({
    Color hairline,
    Color innerBevel,
    double keyAlpha,
    double midAlpha,
    double fillAlpha,
    double innerGlowKeyAlpha,
    double innerGlowFillAlpha,
  })
  rimPainterSpec({
    required bool isDark,
    required double interactiveLevel,
  }) {
    final boost = 1.0 + interactiveLevel * 0.36;
    return (
      hairline: isDark
          ? Colors.white.withValues(alpha: 0.10)
          : const Color(0x1F18181B),
      innerBevel: isDark ? Colors.transparent : const Color(0x0D000000),
      keyAlpha: ((isDark ? 0.42 : 0.68) * boost).clamp(0.0, 0.95),
      midAlpha: ((isDark ? 0.04 : 0.06) * boost).clamp(0.0, 0.4),
      fillAlpha: ((isDark ? 0.24 : 0.38) * boost).clamp(0.0, 0.85),
      innerGlowKeyAlpha: ((isDark ? 0.11 : 0.20) * boost).clamp(0.0, 0.6),
      innerGlowFillAlpha: ((isDark ? 0.06 : 0.10) * boost).clamp(0.0, 0.5),
    );
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface>
    with WidgetsBindingObserver {
  final GlobalKey _surfaceKey = GlobalKey();
  Rect _globalRect = Rect.zero;
  Offset _offsetInBackdrop = Offset.zero;
  ui.FragmentShader? _shader;
  LiquidGlassBackdropController? _backdropController;
  bool _hovered = false;
  bool _pressed = false;
  Offset _pointerNorm = const Offset(-0.65, -0.65);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(LiquidGlassProgram.ensureLoaded().then((program) {
      if (!mounted || program == null) return;
      setState(() {
        _shader ??= program.fragmentShader();
      });
      _scheduleGeometrySync();
    }));
  }

  @override
  void didChangeMetrics() {
    _scheduleGeometrySync();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBackdropSubscription();
    _scheduleGeometrySync();
  }

  void _syncBackdropSubscription() {
    final nextController = widget.useBackdropTexture
        ? _LiquidGlassBackdropScope.maybeOf(context)
        : null;
    if (!identical(nextController, _backdropController)) {
      _backdropController?.removeListener(_onBackdropUpdated);
      _backdropController?.detachConsumer();
      _backdropController = nextController;
      _backdropController?.addListener(_onBackdropUpdated);
      _backdropController?.attachConsumer();
      _scheduleGeometrySync();
    }
  }

  @override
  void didUpdateWidget(covariant LiquidGlassSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.useBackdropTexture != widget.useBackdropTexture) {
      _syncBackdropSubscription();
    }
    if (_shader != null) {
      _scheduleGeometrySync();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _backdropController?.removeListener(_onBackdropUpdated);
    _backdropController?.detachConsumer();
    _backdropController = null;
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  void _onBackdropUpdated() {
    if (!mounted) return;
    // Impeller 路径在 paint 阶段实时计算全局 rect，无需因几何刷新通知重建子树。
    if (ui.ImageFilter.isShaderFilterSupported) return;
    _syncGeometryNow(notifyIfChanged: false);
    setState(() {});
  }

  void _scheduleGeometrySync() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncGeometryNow(notifyIfChanged: true);
    });
  }

  void _syncGeometryNow({required bool notifyIfChanged}) {
    final render = _surfaceKey.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.hasSize) return;
    final globalOffset = render.localToGlobal(Offset.zero);
    final nextGlobal = globalOffset & render.size;

    var nextRel = _offsetInBackdrop;
    final boundary = _backdropController?.boundary;
    if (boundary != null && boundary.hasSize) {
      try {
        nextRel = render.localToGlobal(Offset.zero, ancestor: boundary);
      } catch (_) {
        nextRel = globalOffset;
      }
    }

    final changed =
        (nextGlobal.left - _globalRect.left).abs() > 0.5 ||
        (nextGlobal.top - _globalRect.top).abs() > 0.5 ||
        (nextGlobal.width - _globalRect.width).abs() > 0.5 ||
        (nextGlobal.height - _globalRect.height).abs() > 0.5 ||
        (nextRel.dx - _offsetInBackdrop.dx).abs() > 0.5 ||
        (nextRel.dy - _offsetInBackdrop.dy).abs() > 0.5;
    if (changed) {
      _globalRect = nextGlobal;
      _offsetInBackdrop = nextRel;
      if (notifyIfChanged && mounted) {
        setState(() {});
      }
    }
  }

  double _resolvedCornerRadius(Size size) {
    final maxR = math.min(size.width, size.height) * 0.5;
    final topLeft = widget.borderRadius.topLeft.x;
    return topLeft.clamp(0.0, maxR).toDouble();
  }

  double get _effectiveInteract {
    final local = _pressed ? 0.92 : (_hovered ? 0.42 : 0.0);
    return math.max(widget.interactiveLevel.clamp(0.0, 1.0), local);
  }

  void _updatePointer(Offset localPos, Size size) {
    if (!widget.trackPointer || size.width <= 1 || size.height <= 1) return;
    final nx = ((localPos.dx / size.width) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final ny = ((localPos.dy / size.height) * 2.0 - 1.0).clamp(-1.0, 1.0);
    if ((nx - _pointerNorm.dx).abs() > 0.02 ||
        (ny - _pointerNorm.dy).abs() > 0.02) {
      setState(() => _pointerNorm = Offset(nx, ny));
    }
  }

  /// 为 Skia `Canvas.drawRRect` 配置全部 uniform（uMode = 1.0，采样实时背景快照）。
  ui.FragmentShader? _configureSkiaBackdropShader(
    SlimPalette palette,
    Size size,
    ui.Image backdropImage,
    Size backdropLogicalSize,
    double interact,
  ) {
    final shader = _shader;
    if (shader == null ||
        size.width <= 0 ||
        size.height <= 0 ||
        backdropLogicalSize.width < 2 ||
        backdropLogicalSize.height < 2) {
      return null;
    }
    final radius = _resolvedCornerRadius(size);
    final preset = _presetFor(widget.variant, widget.bevel);
    final surfaceColor = palette.canvas;

    shader.setFloat(0, size.width);
    shader.setFloat(1, size.height);
    shader.setFloat(2, 0.0);
    shader.setFloat(3, 0.0);
    shader.setFloat(4, math.max(2.0, size.width));
    shader.setFloat(5, math.max(2.0, size.height));
    shader.setFloat(6, _offsetInBackdrop.dx);
    shader.setFloat(7, _offsetInBackdrop.dy);
    shader.setFloat(8, backdropLogicalSize.width);
    shader.setFloat(9, backdropLogicalSize.height);
    shader.setFloat(10, math.max(1.0, radius));
    shader.setFloat(11, palette.isDark ? 1.0 : 0.0);
    shader.setFloat(12, preset.bevel);
    shader.setFloat(13, preset.frost);
    shader.setFloat(14, preset.bend);
    shader.setFloat(15, preset.dispersion);
    shader.setFloat(16, interact);
    shader.setFloat(17, _pointerNorm.dx);
    shader.setFloat(18, _pointerNorm.dy);
    shader.setFloat(19, 1.0); // Skia 局部坐标即逻辑像素
    shader.setFloat(20, 1.0); // uMode = 1.0 (Skia Backdrop Texture)
    shader.setFloat(21, surfaceColor.r);
    shader.setFloat(22, surfaceColor.g);
    shader.setFloat(23, surfaceColor.b);
    shader.setFloat(24, 0.0);
    shader.setImageSampler(0, backdropImage);
    return shader;
  }

  List<BoxShadow> _buildShadows(SlimPalette palette) {
    return LiquidGlassSurface.buildShadowsFor(
      palette,
      widget.variant,
      elevated: widget.elevated,
    );
  }

  Widget _wrapPointerTracking(Widget child, Size size) {
    if (!widget.trackPointer) return child;
    return MouseRegion(
      onEnter: (e) {
        if (!_hovered) setState(() => _hovered = true);
        _updatePointer(e.localPosition, size);
      },
      onHover: (e) => _updatePointer(e.localPosition, size),
      onExit: (_) {
        if (_hovered || _pressed) {
          setState(() {
            _hovered = false;
            _pressed = false;
          });
        }
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          if (!_pressed) setState(() => _pressed = true);
          _updatePointer(e.localPosition, size);
        },
        onPointerUp: (_) {
          if (_pressed) setState(() => _pressed = false);
        },
        onPointerCancel: (_) {
          if (_pressed) setState(() => _pressed = false);
        },
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final interact = _effectiveInteract;
    final backend = LiquidGlassSurface.resolveBackend(
      context,
      modeOverride: widget.modeOverride,
      programReadyOverride: _shader != null,
    );
    final content = widget.padding != null
        ? Padding(padding: widget.padding!, child: widget.child)
        : widget.child;
    final shadows = _buildShadows(palette);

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
            final width =
                constraints.hasBoundedWidth ? constraints.maxWidth : 0.0;
            final height =
                constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
            final size = Size(width, height);

            // 路径 1：Impeller（macOS / Android）原生 ImageFilter.shader 零拷贝直连 GLSL
            // 使用 `_SyncedShaderBackdrop` 在 paint 时按真实 `localToGlobal` 同步 rect uniform，
            // 彻底消除键盘/布局变化引起的一帧滞后与 `uRect` 失步过曝。
            if (backend == EffectiveGlassBackend.shader && _shader != null) {
              _scheduleGeometrySync();
              final preset = _presetFor(widget.variant, widget.bevel);
              final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
              final radius = _resolvedCornerRadius(size);
              return _wrapPointerTracking(
                _SyncedShaderBackdrop(
                  shader: _shader!,
                  dark: palette.isDark,
                  surfaceColor: palette.canvas,
                  dpr: dpr,
                  radius: radius,
                  bevel: preset.bevel,
                  frost: preset.frost,
                  bend: preset.bend,
                  dispersion: preset.dispersion,
                  interact: interact,
                  pointerNorm: _pointerNorm,
                  child: widget.tintOverride != null
                      ? ColoredBox(
                          color: widget.tintOverride!,
                          child: content,
                        )
                      : content,
                ),
                size,
              );
            }

            // 路径 2：Windows / Linux Skia 真 GPU FragmentShader（采样共享实时背景纹理）
            final backdropImg = _backdropController?.image;
            final backdropSize = _backdropController?.logicalSize ?? Size.zero;
            if (_shader != null &&
                backdropImg != null &&
                width > 0 &&
                height > 0) {
              _scheduleGeometrySync();
              final skiaShader = _configureSkiaBackdropShader(
                palette,
                size,
                backdropImg,
                backdropSize,
                interact,
              );
              if (skiaShader != null) {
                return _wrapPointerTracking(
                  CustomPaint(
                    painter: _SkiaLiquidGlassPainter(
                      shader: skiaShader,
                      borderRadius: widget.borderRadius,
                    ),
                    child: widget.tintOverride != null
                        ? ColoredBox(
                            color: widget.tintOverride!,
                            child: content,
                          )
                        : content,
                  ),
                  size,
                );
              }
            }

            // 路径 3：无背景宿主场景（如顶栏内嵌胶囊按钮 / 单元测试环境）
            // 同样采用 Apple iOS 26 实测晶透色调 + 精准双向衰减 1.3px Specular Rim + 指针追光
            final preset = _presetFor(widget.variant, widget.bevel);
            final blurSigma =
                widget.blurSigma > 0 ? preset.fallbackBlur : 0.0;
            final baseTint = LiquidGlassSurface.fallbackBaseTint(
              palette,
              widget.variant,
              tintOverride: widget.tintOverride,
            );
            final gradientAlphas =
                LiquidGlassSurface.fallbackGradientAlphas(palette, interact);

            return _wrapPointerTracking(
              BackdropFilter(
                filter: ui.ImageFilter.blur(
                  sigmaX: blurSigma,
                  sigmaY: blurSigma,
                  tileMode: TileMode.clamp,
                ),
                child: CustomPaint(
                  foregroundPainter: _AppleSpecularRimPainter(
                    borderRadius: widget.borderRadius,
                    isDark: palette.isDark,
                    interactiveLevel: interact,
                    pointerNorm: _pointerNorm,
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: baseTint,
                      borderRadius: widget.borderRadius,
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Colors.white.withValues(alpha: gradientAlphas[0]),
                          Colors.white.withValues(alpha: gradientAlphas[1]),
                          Colors.white.withValues(alpha: gradientAlphas[2]),
                        ],
                        stops: const [0.0, 0.54, 1.0],
                      ),
                    ),
                    child: content,
                  ),
                ),
              ),
              size,
            );
          },
        ),
      ),
    );
  }
}

class _SyncedShaderBackdrop extends SingleChildRenderObjectWidget {
  const _SyncedShaderBackdrop({
    required this.shader,
    required this.dark,
    required this.surfaceColor,
    required this.dpr,
    required this.radius,
    required this.bevel,
    required this.frost,
    required this.bend,
    required this.dispersion,
    required this.interact,
    required this.pointerNorm,
    required super.child,
  });

  final ui.FragmentShader shader;
  final bool dark;
  final Color surfaceColor;
  final double dpr;
  final double radius;
  final double bevel;
  final double frost;
  final double bend;
  final double dispersion;
  final double interact;
  final Offset pointerNorm;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSyncedShaderBackdrop(
      shader: shader,
      dark: dark,
      surfaceColor: surfaceColor,
      dpr: dpr,
      radius: radius,
      bevel: bevel,
      frost: frost,
      bend: bend,
      dispersion: dispersion,
      interact: interact,
      pointerNorm: pointerNorm,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSyncedShaderBackdrop renderObject,
  ) {
    renderObject
      ..shader = shader
      ..dark = dark
      ..surfaceColor = surfaceColor
      ..dpr = dpr
      ..radius = radius
      ..bevel = bevel
      ..frost = frost
      ..bend = bend
      ..dispersion = dispersion
      ..interact = interact
      ..pointerNorm = pointerNorm;
  }
}

/// 在 paint 阶段实时计算 `localToGlobal(Offset.zero)` 并同步 Impeller Shader uniform，
/// 再以新快照的 `ImageFilter.shader` 推入 `BackdropFilterLayer`，避免键盘/布局变化时一帧滞后。
class _RenderSyncedShaderBackdrop extends RenderProxyBox {
  _RenderSyncedShaderBackdrop({
    required this._shader,
    required this._dark,
    required this._surfaceColor,
    required this._dpr,
    required this._radius,
    required this._bevel,
    required this._frost,
    required this._bend,
    required this._dispersion,
    required this._interact,
    required this._pointerNorm,
  });

  ui.FragmentShader _shader;
  bool _dark;
  Color _surfaceColor;
  double _dpr;
  double _radius;
  double _bevel;
  double _frost;
  double _bend;
  double _dispersion;
  double _interact;
  Offset _pointerNorm;
  Rect _lastPaintedGlobalRect = Rect.zero;

  BackdropFilterLayer? get _backdropLayer => layer as BackdropFilterLayer?;
  set _backdropLayer(BackdropFilterLayer? value) => layer = value;

  set shader(ui.FragmentShader value) {
    if (identical(_shader, value)) return;
    _shader = value;
    markNeedsPaint();
  }

  set dark(bool value) {
    if (_dark == value) return;
    _dark = value;
    markNeedsPaint();
  }

  set surfaceColor(Color value) {
    if (_surfaceColor == value) return;
    _surfaceColor = value;
    markNeedsPaint();
  }

  set dpr(double value) {
    if (_dpr == value) return;
    _dpr = value;
    markNeedsPaint();
  }

  set radius(double value) {
    if (_radius == value) return;
    _radius = value;
    markNeedsPaint();
  }

  set bevel(double value) {
    if (_bevel == value) return;
    _bevel = value;
    markNeedsPaint();
  }

  set frost(double value) {
    if (_frost == value) return;
    _frost = value;
    markNeedsPaint();
  }

  set bend(double value) {
    if (_bend == value) return;
    _bend = value;
    markNeedsPaint();
  }

  set dispersion(double value) {
    if (_dispersion == value) return;
    _dispersion = value;
    markNeedsPaint();
  }

  set interact(double value) {
    if (_interact == value) return;
    _interact = value;
    markNeedsPaint();
  }

  set pointerNorm(Offset value) {
    if (_pointerNorm == value) return;
    _pointerNorm = value;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      _backdropLayer = null;
      return;
    }
    if (size.isEmpty) {
      super.paint(context, offset);
      return;
    }

    Rect globalRect;
    try {
      globalRect = localToGlobal(Offset.zero) & size;
    } catch (_) {
      globalRect = Rect.zero;
    }
    _lastPaintedGlobalRect = globalRect;

    final uniforms = LiquidGlassSurface.computeImpellerUniforms(
      globalRect: globalRect,
      size: size,
      dpr: _dpr,
      radius: _radius,
      isDark: _dark,
      bevel: _bevel,
      frost: _frost,
      bend: _bend,
      dispersion: _dispersion,
      interact: _interact,
      pointerNorm: _pointerNorm,
      surfaceColor: _surfaceColor,
    );
    for (var i = 0; i < uniforms.length; i++) {
      _shader.setFloat(i + 2, uniforms[i]);
    }

    final filter = ui.ImageFilter.shader(
      _shader,
      filterQuality: FilterQuality.medium,
    );
    final backdropLayer = _backdropLayer ??= BackdropFilterLayer();
    backdropLayer.filter = filter;
    backdropLayer.blendMode = BlendMode.srcOver;
    assert(() {
      backdropLayer.debugCreator = debugCreator;
      return true;
    }());
    context.pushLayer(backdropLayer, super.paint, offset);
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(FlagProperty('dark', value: _dark, ifTrue: 'dark'));
    properties.add(DoubleProperty('dpr', _dpr));
    properties.add(DiagnosticsProperty<Rect>('lastPaintedGlobalRect', _lastPaintedGlobalRect));
  }
}

class _SkiaLiquidGlassPainter extends CustomPainter {
  const _SkiaLiquidGlassPainter({
    required this.shader,
    required this.borderRadius,
  });

  final ui.FragmentShader shader;
  final BorderRadius borderRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final rect = Offset.zero & size;
    final maxR = math.min(size.width, size.height) * 0.5;
    final clampedR = borderRadius.topLeft.x.clamp(0.0, maxR).toDouble();
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(clampedR));
    final paint = Paint()
      ..shader = shader
      ..isAntiAlias = true;
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _SkiaLiquidGlassPainter oldDelegate) => true;
}

/// Apple iOS 26.1 / macOS 26 双向衰减镜面高光环边（用于无背景纹理宿主的内嵌胶囊）：
/// - 主光左上 (-45°) + 次级回光右下 (+135°)，右上与左下自然熄灭，彻底消除死白硬描边；
/// - 1.25px 锐利镜面边 + 5px 柔和内光晕 + 0.6px 极克制微界定线 + 鼠标悬停柔光。
class _AppleSpecularRimPainter extends CustomPainter {
  const _AppleSpecularRimPainter({
    required this.borderRadius,
    required this.isDark,
    required this.interactiveLevel,
    required this.pointerNorm,
  });

  final BorderRadius borderRadius;
  final bool isDark;
  final double interactiveLevel;
  final Offset pointerNorm;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final rect = Offset.zero & size;
    final clampedRadius = math.min(
      borderRadius.topLeft.x,
      math.min(size.width, size.height) * 0.5,
    );
    final effectiveBorderRadius = BorderRadius.circular(clampedRadius);

    // 1. 悬停/按压指针局部柔光
    if (interactiveLevel > 0.01) {
      final cx = (pointerNorm.dx * 0.5 + 0.5) * size.width;
      final cy = (pointerNorm.dy * 0.5 + 0.5) * size.height;
      final glowRadius = math.max(size.width, size.height) * 0.58;
      final glowPaint = Paint()
        ..shader = RadialGradient(
          colors: [
            Colors.white.withValues(
              alpha: (isDark ? 0.11 : 0.22) * interactiveLevel,
            ),
            Colors.transparent,
          ],
        ).createShader(
          Rect.fromCircle(center: Offset(cx, cy), radius: glowRadius),
        );
      canvas.drawRRect(effectiveBorderRadius.toRRect(rect), glowPaint);
    }

    // 2. 浅色内斜面暗影（对齐 Glisse --lg-field-shade / --lg-field-inner，在浅底增加玻璃厚度层次）
    final spec = LiquidGlassSurface.rimPainterSpec(
      isDark: isDark,
      interactiveLevel: interactiveLevel,
    );
    if (spec.innerBevel.a > 0.001) {
      final bevelRRect = effectiveBorderRadius.toRRect(rect).deflate(1.4);
      final bevelPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..color = spec.innerBevel;
      canvas.drawRRect(bevelRRect, bevelPaint);
    }

    // 3. 极轻 0.6px 全周微界定线（浅色为冷炭暗线、深色为克制白线，对齐 Glisse --lg-edge）
    final hairlineRRect = effectiveBorderRadius.toRRect(rect).deflate(0.35);
    final hairlinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65
      ..color = spec.hairline;
    canvas.drawRRect(hairlineRRect, hairlinePaint);

    // 4. Apple 标志性对角双向衰减 1.25px 镜面高光环边（左上强、右下柔、右上/左下自然归零）
    final rimRRect = effectiveBorderRadius.toRRect(rect).deflate(0.75);
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: spec.keyAlpha),
          Colors.white.withValues(alpha: spec.keyAlpha * 0.28),
          Colors.white.withValues(alpha: spec.midAlpha),
          Colors.white.withValues(alpha: spec.fillAlpha * 0.30),
          Colors.white.withValues(alpha: spec.fillAlpha),
        ],
        stops: const [0.0, 0.24, 0.50, 0.76, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rimRRect, rimPaint);

    // 5. 柔和内焦散光晕（仅在受光对角形成厚玻璃导光层次）
    final glowRRect = effectiveBorderRadius.toRRect(rect).deflate(2.2);
    final innerGlowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: spec.innerGlowKeyAlpha),
          Colors.transparent,
          Colors.white.withValues(alpha: spec.innerGlowFillAlpha),
        ],
        stops: const [0.0, 0.50, 1.0],
      ).createShader(rect);
    canvas.drawRRect(glowRRect, innerGlowPaint);
  }

  @override
  bool shouldRepaint(covariant _AppleSpecularRimPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.isDark != isDark ||
        oldDelegate.interactiveLevel != interactiveLevel ||
        oldDelegate.pointerNorm != pointerNorm;
  }
}

/// 顶栏返回 / 操作用 Liquid Glass 两头半圆胶囊按钮：
/// 内置悬停/按压指针追光增强与弹性微缩放反馈。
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
    final targetInteract =
        !enabled ? 0.0 : (_pressed ? 1.0 : (_hovered ? 0.45 : 0.0));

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
            variant: LiquidGlassVariant.pill,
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
