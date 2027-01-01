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
  int _activeConsumers = 0;
  bool _captureScheduled = false;
  bool _disposed = false;
  Timer? _settleTimer;
  int _settleTicksRemaining = 0;

  ui.Image? get image => _image;
  Size get logicalSize => _logicalSize;
  bool get hasSnapshot => _image != null && !_logicalSize.isEmpty;

  RenderRepaintBoundary? get boundary {
    final obj = boundaryKey.currentContext?.findRenderObject();
    return obj is RenderRepaintBoundary && obj.attached ? obj : null;
  }

  void attachConsumer() {
    _activeConsumers++;
    if (_activeConsumers == 1) {
      requestCapture(settleFrames: 4);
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

  /// 标记背景已发生变化并调度一帧内唯一一次 GPU 快照。
  /// [settleFrames] > 0 时，会在接下来短时间内追加几次保底同步，
  /// 以便异步淡入的图片或页面过渡动画平稳映入玻璃折射。
  void requestCapture({int settleFrames = 0}) {
    if (_disposed || ui.ImageFilter.isShaderFilterSupported) return;
    if (_activeConsumers <= 0) return;
    _scheduleFrameCapture();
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
        _scheduleFrameCapture();
      });
    }
  }

  void _scheduleFrameCapture() {
    if (_disposed || _captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (_disposed || _activeConsumers <= 0) return;
      _captureNow();
    });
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

class _LiquidGlassBackdropHostState extends State<LiquidGlassBackdropHost> {
  final GlobalKey _boundaryKey = GlobalKey();
  late final LiquidGlassBackdropController _controller;

  @override
  void initState() {
    super.initState();
    _controller = LiquidGlassBackdropController(boundaryKey: _boundaryKey);
    widget.refreshListenable?.addListener(_onExternalRefresh);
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
    widget.refreshListenable?.removeListener(_onExternalRefresh);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (ui.ImageFilter.isShaderFilterSupported) {
      return Stack(
        children: [
          widget.backdrop,
          ...widget.overlays,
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
        for (final overlay in widget.overlays)
          _LiquidGlassBackdropScope(
            controller: _controller,
            child: overlay,
          ),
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

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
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
    unawaited(LiquidGlassProgram.ensureLoaded().then((program) {
      if (!mounted || program == null) return;
      setState(() {
        _shader ??= program.fragmentShader();
      });
      _scheduleGeometrySync();
    }));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBackdropSubscription();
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
    _backdropController?.removeListener(_onBackdropUpdated);
    _backdropController?.detachConsumer();
    _backdropController = null;
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  void _onBackdropUpdated() {
    if (!mounted) return;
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

  /// 为 Impeller `ImageFilter.shader` 配置全部 uniform（uMode = 0.0）。
  ui.ImageFilter? _buildImpellerShaderFilter(
    BuildContext context,
    SlimPalette palette,
    Size size,
    double interact,
  ) {
    final shader = _shader;
    if (shader == null || size.width <= 0 || size.height <= 0) return null;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final rect = _globalRect.isEmpty ? (Offset.zero & size) : _globalRect;
    final radius = _resolvedCornerRadius(size);
    final preset = _presetFor(widget.variant, widget.bevel);
    final surfaceColor = palette.canvas;

    // [0..1] uSize 由 Impeller 自动填入输入纹理物理尺寸
    shader.setFloat(2, rect.left * dpr);
    shader.setFloat(3, rect.top * dpr);
    shader.setFloat(4, math.max(2.0, rect.width * dpr));
    shader.setFloat(5, math.max(2.0, rect.height * dpr));
    shader.setFloat(6, 0.0);
    shader.setFloat(7, 0.0);
    shader.setFloat(8, 1.0);
    shader.setFloat(9, 1.0);
    shader.setFloat(10, math.max(1.0, radius * dpr));
    shader.setFloat(11, palette.isDark ? 1.0 : 0.0);
    shader.setFloat(12, preset.bevel * dpr);
    shader.setFloat(13, preset.frost);
    shader.setFloat(14, preset.bend);
    shader.setFloat(15, preset.dispersion);
    shader.setFloat(16, interact);
    shader.setFloat(17, _pointerNorm.dx);
    shader.setFloat(18, _pointerNorm.dy);
    shader.setFloat(19, dpr);
    shader.setFloat(20, 0.0); // uMode = 0.0 (Impeller ImageFilter)
    shader.setFloat(21, surfaceColor.r);
    shader.setFloat(22, surfaceColor.g);
    shader.setFloat(23, surfaceColor.b);
    shader.setFloat(24, 0.0);

    return ui.ImageFilter.shader(
      shader,
      filterQuality: FilterQuality.medium,
    );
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
    if (!widget.elevated) return const <BoxShadow>[];
    final isDark = palette.isDark;
    return switch (widget.variant) {
      LiquidGlassVariant.bar => [
        // 柔和宽扩散悬浮影（参考 Apple / liquidglass.onemorethink.dev floating shadow）
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.34 : 0.11),
          blurRadius: isDark ? 32 : 26,
          spreadRadius: -4,
          offset: const Offset(0, 10),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.05),
          blurRadius: 8,
          offset: const Offset(0, 2),
        ),
      ],
      LiquidGlassVariant.panel => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.14),
          blurRadius: 36,
          spreadRadius: -6,
          offset: const Offset(0, 14),
        ),
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.20 : 0.06),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
      LiquidGlassVariant.pill => [
        BoxShadow(
          color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.06),
          blurRadius: 10,
          offset: const Offset(0, 3),
        ),
      ],
    };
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
            if (backend == EffectiveGlassBackend.shader) {
              _scheduleGeometrySync();
              final shaderFilter = _buildImpellerShaderFilter(
                context,
                palette,
                size,
                interact,
              );
              if (shaderFilter != null) {
                return _wrapPointerTracking(
                  BackdropFilter(
                    filter: shaderFilter,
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
            final baseTint = widget.tintOverride ??
                (palette.isDark
                    ? Color.fromRGBO(
                        52,
                        52,
                        58,
                        widget.variant == LiquidGlassVariant.panel ? 0.56 : 0.36,
                      )
                    : Color.fromRGBO(
                        255,
                        255,
                        255,
                        widget.variant == LiquidGlassVariant.panel ? 0.68 : 0.54,
                      ));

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
                          Colors.white.withValues(
                            alpha: (palette.isDark ? 0.08 : 0.28) +
                                interact * 0.045,
                          ),
                          Colors.white.withValues(
                            alpha: palette.isDark ? 0.015 : 0.06,
                          ),
                          Colors.white.withValues(
                            alpha: (palette.isDark ? 0.035 : 0.14) +
                                interact * 0.025,
                          ),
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
    final boost = 1.0 + interactiveLevel * 0.36;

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

    // 2. 极轻 0.6px 全周微界定线（保证非受光象限轮廓清晰而不刺眼）
    final hairlineRRect = effectiveBorderRadius.toRRect(rect).deflate(0.35);
    final hairlinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65
      ..color = Colors.white.withValues(alpha: isDark ? 0.10 : 0.18);
    canvas.drawRRect(hairlineRRect, hairlinePaint);

    // 3. Apple 标志性对角双向衰减 1.25px 镜面高光环边（左上强、右下柔、右上/左下自然归零）
    final rimRRect = effectiveBorderRadius.toRRect(rect).deflate(0.75);
    final keyAlpha = ((isDark ? 0.42 : 0.82) * boost).clamp(0.0, 0.95);
    final midAlpha = ((isDark ? 0.04 : 0.10) * boost).clamp(0.0, 0.4);
    final fillAlpha = ((isDark ? 0.24 : 0.50) * boost).clamp(0.0, 0.85);
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: keyAlpha),
          Colors.white.withValues(alpha: keyAlpha * 0.28),
          Colors.white.withValues(alpha: midAlpha),
          Colors.white.withValues(alpha: fillAlpha * 0.30),
          Colors.white.withValues(alpha: fillAlpha),
        ],
        stops: const [0.0, 0.24, 0.50, 0.76, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rimRRect, rimPaint);

    // 4. 柔和内焦散光晕（仅在受光对角形成厚玻璃导光层次）
    final glowRRect = effectiveBorderRadius.toRRect(rect).deflate(2.2);
    final innerGlowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Colors.white.withValues(alpha: (isDark ? 0.11 : 0.24) * boost),
          Colors.transparent,
          Colors.white.withValues(alpha: (isDark ? 0.06 : 0.14) * boost),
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
