import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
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

  /// 播放队列等悬浮大面板：适度霜化保障列表文字可读性，保留边缘折射与双向镜面高光。
  panel,
}

GlassMaterialTier _tierFor(LiquidGlassVariant variant) {
  return switch (variant) {
    LiquidGlassVariant.bar => GlassMaterialTier.bar,
    LiquidGlassVariant.pill => GlassMaterialTier.pill,
    LiquidGlassVariant.panel => GlassMaterialTier.panel,
  };
}

/// 全局共享的 Liquid Glass GLSL 着色器程序缓存。
/// Impeller（macOS / Android）与 Skia（Windows / Linux）均可加载并执行同一份 GLSL。
class LiquidGlassProgram {
  LiquidGlassProgram._();

  static const String assetPath = 'shaders/liquid_glass.frag';
  static ui.FragmentProgram? _program;
  static Future<ui.FragmentProgram?>? _loading;
  static Object? _lastLoadError;
  static int _debugLoadAttempts = 0;

  @visibleForTesting
  static String? debugAssetPathOverride;

  static ui.FragmentProgram? get cached => _program;
  static Object? get lastLoadError => _lastLoadError;

  @visibleForTesting
  static int get debugLoadAttempts => _debugLoadAttempts;

  @visibleForTesting
  static void debugResetForTest() {
    _program = null;
    _loading = null;
    _lastLoadError = null;
    _debugLoadAttempts = 0;
    debugAssetPathOverride = null;
  }

  /// 确保着色器程序已加载。
  ///
  /// 加载失败不再静默永久缓存：记录错误日志并释放进行中的 future，后续再次调用时允许重试。
  static Future<ui.FragmentProgram?> ensureLoaded() {
    final cachedProgram = _program;
    if (cachedProgram != null && debugAssetPathOverride == null) {
      return Future<ui.FragmentProgram?>.value(cachedProgram);
    }
    final inFlight = _loading;
    if (inFlight != null) return inFlight;
    final completer = Completer<ui.FragmentProgram?>();
    final future = completer.future;
    _loading = future;
    unawaited(
      _load().then(
        (program) {
          if (identical(_loading, future)) _loading = null;
          completer.complete(program);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_loading, future)) _loading = null;
          completer.completeError(error, stackTrace);
        },
      ),
    );
    return future;
  }

  static Future<ui.FragmentProgram?> _load() async {
    _debugLoadAttempts++;
    final path = debugAssetPathOverride ?? assetPath;
    try {
      final program = await ui.FragmentProgram.fromAsset(path);
      _program = program;
      _lastLoadError = null;
      return program;
    } catch (error, stackTrace) {
      _lastLoadError = error;
      debugPrint(
        'LiquidGlassProgram: failed to load "$path" (attempt '
        '$_debugLoadAttempts); will allow retry on next ensureLoaded(): $error\n'
        '$stackTrace',
      );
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
/// - 捕获分辨率按 `DPR` 自适应 `(dpr * 0.75).clamp(0.75, 2.0)` 并受最大边长 `2560px` 约束；
/// - 通过宿主共享 `Ticker` + 绘制钩子 `notifyBackdropPainted` + 显式 `markDirty()` 钩子，
///   在滚动、路由/抽屉过渡、异步图片解码与局部状态变化期间逐帧同步，静止后自动停表零空转；
/// - 捕获失败或 `layer` 未就绪时做有界重试并上报一次 warning，不永久放弃。
class LiquidGlassBackdropController extends ChangeNotifier {
  LiquidGlassBackdropController({
    required this.boundaryKey,
    double devicePixelRatio = 1.0,
    this.maxCaptureRetries = 3,
    this.onCaptureWarning,
  }) : _devicePixelRatio = devicePixelRatio.isFinite && devicePixelRatio > 0
           ? devicePixelRatio
           : 1.0;

  final GlobalKey boundaryKey;

  /// 背景快照捕获失败时的最大连续有界重试次数。
  final int maxCaptureRetries;

  /// 可选告警回调（用于诊断上报与单测校验）。
  final void Function(String message)? onCaptureWarning;

  /// 捕获比例下限（相对逻辑像素）。
  static const double minCaptureScale = 0.5;

  /// 捕获比例上限（相对逻辑像素）。
  static const double maxCaptureScale = 1.0;

  /// 单边最大物理像素上限（1440px，相比 2560px 像素量降 ~70%，显著降低 Skia GPU 拷贝开销）。
  static const double maxCaptureEdgePx = 1440.0;

  /// 按逻辑尺寸与 DPR 计算自适应捕获比例：
  /// `base = (dpr * 0.5).clamp(0.5, 1.0)`，并确保最长边不超过 [maxCaptureEdgePx]。
  @visibleForTesting
  static double computeCaptureRatio(Size logicalSize, double devicePixelRatio) {
    final safeDpr = devicePixelRatio.isFinite && devicePixelRatio > 0
        ? devicePixelRatio
        : 1.0;
    final base = (safeDpr * 0.5).clamp(minCaptureScale, maxCaptureScale);
    final longest = math.max(logicalSize.width, logicalSize.height);
    if (!longest.isFinite || longest <= 0) return base.toDouble();
    final edgeCapRatio = maxCaptureEdgePx / longest;
    if (edgeCapRatio >= base) return base.toDouble();
    return edgeCapRatio;
  }

  ui.Image? _image;
  ui.Image? _blurredImage;
  ui.Image? _blurredSourceImage;
  Size _logicalSize = Size.zero;
  int _geometryRevision = 0;
  int _activeConsumers = 0;
  bool _paused = false;
  bool _disposed = false;
  double _devicePixelRatio;
  GlobalKey? _secondaryBoundaryKey;

  Ticker? _ticker;
  bool _tickerActive = false;
  Duration _tickerElapsed = Duration.zero;
  Duration? _settleDeadline;
  int _settleFramesRemaining = 0;

  bool _captureScheduled = false;
  bool _forceNextCapture = false;
  bool _backdropPainted = false;
  int _consecutiveFailures = 0;
  bool _warningReported = false;

  double _lastCaptureRatio = minCaptureScale;
  int _captureCount = 0;
  int _debugWarningCount = 0;
  int _debugRetryAttempts = 0;

  ui.Image? get image => _image;
  Size get logicalSize => _logicalSize;
  int get geometryRevision => _geometryRevision;
  bool get hasSnapshot => _image != null && !_logicalSize.isEmpty;
  double get devicePixelRatio => _devicePixelRatio;
  bool get paused => _paused;

  /// 供 Skia 大面板（如队列抽屉）懒获取的硬件真高斯预模糊背景纹理：
  /// 在当前低分快照上只做一次分离高斯模糊并缓存，直至下一次快照更新，彻底杜绝大半径采样重影。
  ui.Image? get blurredImage {
    final src = _image;
    if (src == null) return null;
    if (_blurredImage != null && identical(_blurredSourceImage, src)) {
      return _blurredImage;
    }
    final w = src.width;
    final h = src.height;
    if (w < 2 || h < 2) return src;
    final prevBlurred = _blurredImage;
    try {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final sigma = (10.0 * _lastCaptureRatio).clamp(4.0, 12.0).toDouble();
      final paint = Paint()
        ..filterQuality = FilterQuality.low
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: sigma,
          sigmaY: sigma,
          tileMode: TileMode.clamp,
        );
      canvas.drawImage(src, Offset.zero, paint);
      final picture = recorder.endRecording();
      final next = picture.toImageSync(w, h);
      picture.dispose();
      _blurredImage = next;
      _blurredSourceImage = src;
      if (prevBlurred != null && !identical(prevBlurred, next)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          prevBlurred.dispose();
        });
      }
      return next;
    } catch (_) {
      return src;
    }
  }

  /// 暂停/恢复 Skia 背景截屏（如全屏播放页完全覆盖且队列抽屉未打开时暂停，零 GPU 浪费）。
  void setPaused(bool value) {
    if (_disposed || _paused == value) return;
    _paused = value;
    if (_paused) {
      _stopTicker();
      _settleDeadline = null;
      _settleFramesRemaining = 0;
      _forceNextCapture = false;
      _backdropPainted = false;
    } else if (_activeConsumers > 0) {
      requestCapture(settleFrames: 1);
    }
  }

  @visibleForTesting
  double get lastCaptureRatio => _lastCaptureRatio;

  @visibleForTesting
  int get captureCount => _captureCount;

  @visibleForTesting
  int get failureAttempts => _debugRetryAttempts;

  @visibleForTesting
  int get warningCount => _debugWarningCount;

  /// 解析当前可捕获的 `RenderRepaintBoundary`：
  /// 若已注册可用的次级背景边界（如 NowPlaying 打开时的氛围背景边界）优先使用，否则回退主边界。
  RenderRepaintBoundary? get boundary {
    for (final key in <GlobalKey?>[_secondaryBoundaryKey, boundaryKey]) {
      if (key == null) continue;
      final obj = key.currentContext?.findRenderObject();
      if (obj is RenderRepaintBoundary && obj.attached) return obj;
    }
    return null;
  }

  /// 更新当前设备像素比；变化且已有消费端时触发一次轻量重捕获。
  void updateDevicePixelRatio(double dpr) {
    if (_disposed || !dpr.isFinite || dpr <= 0) return;
    if ((_devicePixelRatio - dpr).abs() < 0.001) return;
    _devicePixelRatio = dpr;
    if (_activeConsumers > 0) {
      markDirty(settleFrames: 2);
    }
  }

  /// 注册或清除次级背景捕获边界（例如全屏播放页打开时供队列抽屉捕获真实氛围底）。
  void setSecondaryBoundaryKey(GlobalKey? key) {
    if (_disposed || identical(_secondaryBoundaryKey, key)) return;
    _secondaryBoundaryKey = key;
    if (_activeConsumers > 0) {
      markDirty(settleFrames: 2, settleDuration: const Duration(milliseconds: 120));
    }
  }

  /// 绑定来自宿主的共享 `Ticker`，用于过渡动画期间逐帧同步捕获（无过渡时停止，零空转）。
  void bindTicker(Ticker ticker) {
    _ticker = ticker;
    if (_settleFramesRemaining > 0 || _settleDeadline != null) {
      _ensureTickerRunning();
    }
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
      _stopTicker();
      _settleDeadline = null;
      _settleFramesRemaining = 0;
      _forceNextCapture = false;
      _backdropPainted = false;
    }
  }

  /// 显式标记背景内容已脏（如异步封面解码完成、悬停态变化、局部 setState 或外部动画）。
  ///
  /// - Skia 后端：立即排程本帧捕获，并在 [settleDuration] 或 [settleFrames] 窗口内通过共享
  ///   `Ticker` 逐帧同步捕获，窗口结束后自动停表；
  /// - Impeller 后端：不走 `toImageSync` 也不启动定时器，递增 [geometryRevision] 并调度一次
  ///   几何刷新（实际 `uRect` 仍由 `_RenderSyncedShaderBackdrop.paint` 实时计算）。
  void markDirty({int settleFrames = 1, Duration? settleDuration}) {
    if (_disposed || _paused || _activeConsumers <= 0) return;
    if (ui.ImageFilter.isShaderFilterSupported) {
      _scheduleGeometryRefresh();
      return;
    }
    _forceNextCapture = true;
    _scheduleFrameCapture(force: true);
    if (settleFrames > 0 || (settleDuration != null && settleDuration > Duration.zero)) {
      _startSettleWindow(frames: settleFrames, duration: settleDuration);
    }
  }

  /// 标记背景/布局已发生变化并调度同步捕获（保留原接口并扩展可选时长）。
  void requestCapture({int settleFrames = 0, Duration? settleDuration}) {
    if (_disposed || _paused || _activeConsumers <= 0) return;
    if (ui.ImageFilter.isShaderFilterSupported) {
      _scheduleGeometryRefresh();
      return;
    }
    _forceNextCapture = true;
    _scheduleFrameCapture(force: true);
    if (settleFrames > 0 || (settleDuration != null && settleDuration > Duration.zero)) {
      _startSettleWindow(frames: settleFrames, duration: settleDuration);
    }
  }

  /// 由 `_TrackedRepaintBoundary.paint` 在背景子树实际绘制后回调（同一帧 paint 阶段）。
  /// 自动覆盖异步图片解码、淡入过渡、悬停高亮、局部 setState 以及页面路由转场。
  void notifyBackdropPainted() {
    if (_disposed || _paused || _activeConsumers <= 0) return;
    if (ui.ImageFilter.isShaderFilterSupported) return;
    _backdropPainted = true;
    _scheduleFrameCapture(force: false);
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

  void _startSettleWindow({required int frames, Duration? duration}) {
    if (frames > _settleFramesRemaining) {
      _settleFramesRemaining = frames;
    }
    if (_ticker != null) {
      final targetDuration = duration != null && duration > Duration.zero
          ? duration
          : Duration(milliseconds: math.max(16, frames * 16));
      final deadline = _tickerElapsed + targetDuration;
      if (_settleDeadline == null || deadline > _settleDeadline!) {
        _settleDeadline = deadline;
      }
      _ensureTickerRunning();
    }
  }

  void _ensureTickerRunning() {
    final ticker = _ticker;
    if (_disposed || _activeConsumers <= 0 || ticker == null || _tickerActive) {
      return;
    }
    _tickerActive = true;
    ticker.start();
  }

  void _stopTicker() {
    if (!_tickerActive) return;
    _tickerActive = false;
    _ticker?.stop();
    _tickerElapsed = Duration.zero;
  }

  /// 宿主共享 `Ticker` 每帧回调：在过渡窗口内同步排程每帧背景快照。
  void handleTick(Duration elapsed) {
    if (_disposed || _activeConsumers <= 0) {
      _stopTicker();
      return;
    }
    _tickerElapsed = elapsed;
    final deadline = _settleDeadline;
    if (deadline == null || elapsed < deadline) {
      _scheduleFrameCapture(force: true);
      return;
    }
    // 到达结束截止帧：安排最后一次捕获并停止共享 Ticker，恢复零空转。
    _settleDeadline = null;
    _settleFramesRemaining = 0;
    _scheduleFrameCapture(force: true);
    _stopTicker();
  }

  void _scheduleFrameCapture({bool force = false}) {
    if (_disposed) return;
    if (force) _forceNextCapture = true;
    if (_captureScheduled) return;
    _captureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (_disposed || _activeConsumers <= 0) return;
      final forceNow = _forceNextCapture;
      _forceNextCapture = false;
      _captureNow(force: forceNow);
      if (_ticker == null && _settleFramesRemaining > 0) {
        _settleFramesRemaining--;
        if (_settleFramesRemaining > 0) {
          _scheduleFrameCapture(force: true);
        }
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _captureNow({required bool force}) {
    final b = boundary;
    if (b == null || !b.hasSize) {
      _handleTransientBoundaryMiss(
        'backdrop RenderRepaintBoundary not attached or sized',
      );
      return;
    }
    final size = b.size;
    if (size.width < 2 || size.height < 2) return;

    final ratio = computeCaptureRatio(size, _devicePixelRatio);
    final shouldCapture =
        force ||
        _backdropPainted ||
        !hasSnapshot ||
        _logicalSize != size ||
        (_lastCaptureRatio - ratio).abs() > 0.001;
    _backdropPainted = false;
    if (!shouldCapture) return;

    // 动画起始首帧（如 FadeTransition opacity=0 跳过绘制）阶段，子 RepaintBoundary
    // 尚未生成 OffsetLayer，属于瞬态未绘制而非真实异常：静默有界重试，不提前告警。
    // ignore: invalid_use_of_protected_member
    final layer = b.layer;
    if (layer is! OffsetLayer) {
      _handleTransientBoundaryMiss(
        'backdrop layer is ${layer?.runtimeType}, expected OffsetLayer',
      );
      return;
    }

    ui.Image? next;
    try {
      next = layer.toImageSync(
        Offset.zero & size,
        pixelRatio: ratio,
      );
    } catch (error) {
      _handleCaptureFailure(
        'toImageSync failed: $error',
        immediateWarning: true,
      );
      return;
    }

    _consecutiveFailures = 0;
    _warningReported = false;
    _captureCount++;
    _lastCaptureRatio = ratio;

    final prev = _image;
    final prevBlurred = _blurredImage;
    _image = next;
    _blurredImage = null;
    _blurredSourceImage = null;
    _logicalSize = size;
    notifyListeners();

    if (prev != null && !identical(prev, next)) {
      // 延后到下一帧绘制完毕后再释放旧纹理，杜绝光栅线程正在采样时释放
      WidgetsBinding.instance.addPostFrameCallback((_) {
        prev.dispose();
        prevBlurred?.dispose();
      });
    } else if (prevBlurred != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        prevBlurred.dispose();
      });
    }
  }

  /// 边界或图层尚未绘制完成（动画首帧 `layer == null` 或暂未挂载）：
  /// 静默按有界重试等待，仅当重试耗尽仍无法捕获时才上报一次 warning。
  void _handleTransientBoundaryMiss(String reason) {
    _consecutiveFailures++;
    if (_consecutiveFailures <= maxCaptureRetries) {
      _debugRetryAttempts++;
      _scheduleFrameCapture(force: true);
      return;
    }
    _reportWarningOnce(reason);
  }

  void _handleCaptureFailure(
    String reason, {
    bool immediateWarning = false,
  }) {
    _consecutiveFailures++;
    if (immediateWarning) {
      _reportWarningOnce(reason);
    }
    if (_consecutiveFailures <= maxCaptureRetries) {
      _debugRetryAttempts++;
      _scheduleFrameCapture(force: true);
      return;
    }
    _reportWarningOnce(reason);
  }

  void _reportWarningOnce(String reason) {
    if (_warningReported) return;
    _warningReported = true;
    _debugWarningCount++;
    final message = 'LiquidGlassBackdropController warning: $reason';
    debugPrint(message);
    onCaptureWarning?.call(message);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _stopTicker();
    _ticker = null;
    _settleDeadline = null;
    _settleFramesRemaining = 0;
    final img = _image;
    final blurred = _blurredImage;
    _image = null;
    _blurredImage = null;
    _blurredSourceImage = null;
    img?.dispose();
    blurred?.dispose();
    super.dispose();
  }
}

/// 向叠层子树暴露共享背景控制器的公开作用域（供顶栏、播放条、队列抽屉等浮层读取）。
class LiquidGlassBackdropScope extends InheritedWidget {
  const LiquidGlassBackdropScope({
    super.key,
    required this.controller,
    required super.child,
  });

  final LiquidGlassBackdropController controller;

  static LiquidGlassBackdropController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<LiquidGlassBackdropScope>()
        ?.controller;
  }

  @override
  bool updateShouldNotify(covariant LiquidGlassBackdropScope oldWidget) {
    return !identical(oldWidget.controller, controller);
  }
}

/// 液态玻璃背景宿主：将底层页面包裹在独立绘制边界中，
/// 仅向浮在页面上方的 [overlays] 暴露背景纹理控制器，彻底避免自我采样死循环。
///
/// 在 macOS / Android（Impeller）上零额外快照开销；
/// 在 Windows / Linux（Skia）上为悬浮播放栏、顶栏胶囊、队列抽屉提供真正的 GPU 实时折射与色散。
class LiquidGlassBackdropHost extends StatefulWidget {
  const LiquidGlassBackdropHost({
    super.key,
    required this.backdrop,
    required this.overlays,
    this.refreshSignal,
    this.refreshListenable,
    this.secondaryBackdropKey,
    this.paused = false,
  });

  final Widget backdrop;
  final List<Widget> overlays;

  /// 外部内容变动标记（如路由键、主题、过渡状态等），变化时触发一次背景同步。
  final Object? refreshSignal;

  /// 外部异步数据流监听（如曲库/会话加载完成后异步触发一次轻量背景同步，不引起整棵树重建）。
  final Listenable? refreshListenable;

  /// 可选次级背景边界键（例如 NowPlaying 打开时将其氛围背景层注册为真实捕获源，
  /// 供队列抽屉在 Skia 下继续捕获真实背景而非退回假模糊）。
  final GlobalKey? secondaryBackdropKey;

  /// 暂停背景截屏（例如全屏非玻璃覆盖层完全遮挡页面时）。
  final bool paused;

  @override
  State<LiquidGlassBackdropHost> createState() =>
      _LiquidGlassBackdropHostState();
}

class _LiquidGlassBackdropHostState extends State<LiquidGlassBackdropHost>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  final GlobalKey _boundaryKey = GlobalKey();
  late final LiquidGlassBackdropController _controller;
  late final Ticker _sharedTicker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = LiquidGlassBackdropController(
      boundaryKey: _boundaryKey,
    );
    _sharedTicker = createTicker(_controller.handleTick);
    _controller.bindTicker(_sharedTicker);
    if (widget.secondaryBackdropKey != null) {
      _controller.setSecondaryBoundaryKey(widget.secondaryBackdropKey);
    }
    _controller.setPaused(widget.paused);
    widget.refreshListenable?.addListener(_onExternalRefresh);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    _controller.updateDevicePixelRatio(dpr);
  }

  @override
  void didChangeMetrics() {
    _controller.requestCapture(
      settleFrames: 4,
      settleDuration: const Duration(milliseconds: 90),
    );
  }

  @override
  void didUpdateWidget(covariant LiquidGlassBackdropHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.refreshListenable, widget.refreshListenable)) {
      oldWidget.refreshListenable?.removeListener(_onExternalRefresh);
      widget.refreshListenable?.addListener(_onExternalRefresh);
    }
    if (oldWidget.paused != widget.paused) {
      _controller.setPaused(widget.paused);
    }
    if (!identical(
      oldWidget.secondaryBackdropKey,
      widget.secondaryBackdropKey,
    )) {
      _controller.setSecondaryBoundaryKey(widget.secondaryBackdropKey);
    }
    if (oldWidget.refreshSignal != widget.refreshSignal) {
      _controller.requestCapture(
        settleFrames: 2,
        settleDuration: const Duration(milliseconds: 64),
      );
    }
  }

  void _onExternalRefresh() {
    _controller.markDirty(settleFrames: 1);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.refreshListenable?.removeListener(_onExternalRefresh);
    _controller.dispose();
    _sharedTicker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scopedOverlays = [
      for (final overlay in widget.overlays)
        LiquidGlassBackdropScope(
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
              _controller.requestCapture(
                settleFrames: 6,
                settleDuration: const Duration(milliseconds: 120),
              );
              return false;
            },
            child: SizeChangedLayoutNotifier(
              child: _BackdropCaptureBoundary(
                key: _boundaryKey,
                onPainted: _controller.notifyBackdropPainted,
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

/// 具备绘制回调能力的 `RepaintBoundary`：每帧背景子树重绘后立即通知控制器，
/// 覆盖异步图片解码、悬停、局部 setState 与页面路由转场。
class _BackdropCaptureBoundary extends SingleChildRenderObjectWidget {
  const _BackdropCaptureBoundary({
    super.key,
    required this.onPainted,
    required super.child,
  });

  final VoidCallback onPainted;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _TrackedRepaintBoundary(onPainted: onPainted);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _TrackedRepaintBoundary renderObject,
  ) {
    renderObject.onPainted = onPainted;
  }
}

class _TrackedRepaintBoundary extends RenderRepaintBoundary {
  _TrackedRepaintBoundary({required this._onPainted});

  VoidCallback _onPainted;

  set onPainted(VoidCallback value) {
    if (identical(_onPainted, value)) return;
    _onPainted = value;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    _onPainted();
  }
}

/// 统一 Apple Liquid Glass 物理光学容器：
/// 仅用于浮动功能控件（底部悬浮播放条、顶栏胶囊、队列抽屉、悬浮弹层），
/// 绝不用于滚动正文与曲目行。
///
/// 全端光学管线（1:1 复刻 Apple iOS 26 / macOS 26 `.glassEffect()` 与 Glisse / onemorethink）：
/// - macOS / Android（Impeller）：`BackdropFilter(ImageFilter.shader)` 零拷贝直连 GLSL；
/// - Windows / Linux（Skia）：通过 [LiquidGlassBackdropHost] 共享 GPU 背景纹理直连同一份 GLSL，
///   在 `paint()` 阶段同步计算相对背景偏移并按 DPR 自适应捕获纹理，显式使用双线性采样；
/// - 无背景宿主环境（如顶栏内嵌胶囊或无宿主测试）：升级 Path 3 清透磨砂 + 双向衰减镜面切边 +
///   内阴影与冷暖过渡，不呈现死白/死灰块；
/// - 高对比度无障碍或用户选择纯色模式：零模糊高对比实体兜底。
///
/// **Impeller 根 pass 约束（#71）**：
/// Flutter 3.50.1 Impeller 根 pass 下 `FlutterFragCoord()` 为全局物理坐标，`uSize` 由引擎覆写为
/// 整屏背景纹理物理尺寸，`uRect` 由本组件在 `paint()` 内用
/// `MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size)` 同步得出（缩放下宽高一致）。
/// 若导致祖先触发 `SaveLayer`（如 `Opacity(opacity<1)` / `FadeTransition` / `ShaderMask` /
/// `Clip.antiAliasWithSaveLayer`），子 pass 原点将平移为局部坐标而使 `uRect` 与 `FlutterFragCoord()`
/// 失配。因此本组件自身绝不默认包裹 `Fade`/`Opacity`/`Scale`，调用方也应避免在玻璃本体外层包
/// 透明度渐隐层（应仅对内部内容淡入淡出或使用平移变换）。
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
    this.accentTint = false,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;

  /// 自定义边缘折射带宽度（逻辑像素）；传 0 时按 [GlassRecipe] 与控件高度比例自动计算。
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

  /// Skia 后端下是否使用宿主共享背景纹理（仅在玻璃位于捕获边界内部需避免自采样时关闭）。
  final bool useBackdropTexture;

  /// 是否按主题强调色混入柔和染色（如更新提示胶囊），不使用实心色块遮盖玻璃。
  final bool accentTint;

  /// 诊断 Key：标识 Impeller 同步背景层已挂载。
  static const Key impellerBackdropDebugKey = ValueKey(
    'liquid-glass-impeller-backdrop',
  );

  /// 诊断 Key：标识 Skia Path 2 paint-synced 背景层已挂载。
  static const Key skiaBackdropDebugKey = ValueKey('liquid-glass-skia-backdrop');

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

  /// 将 uniform 列表写入 `ui.FragmentShader`（统一 Impeller 与 Skia 槽位映射）。
  ///
  /// 着色器 25-float 契约（与 `liquid_glass.frag` 保持严格一致）：
  /// `[0,1] uSize`, `[2..5] uRect`, `[6..9] uBackdropRect`, `[10] uRadius`,
  /// `[11] uDark`, `[12] uBevel`, `[13] uFrost`, `[14] uBend`, `[15] uDispersion`,
  /// `[16] uInteract`, `[17,18] uPointer`, `[19] uDpr`, `[20] uMode`, `[21..24] uSurfaceRgb`。
  static void applyUniforms(
    ui.FragmentShader shader,
    List<double> values, {
    int startSlot = 0,
  }) {
    for (var i = 0; i < values.length; i++) {
      shader.setFloat(startSlot + i, values[i]);
    }
  }

  /// 计算 Impeller `ImageFilter.shader` 的 uniform 数值（槽位 `[2..24]`，共 23 项）。
  ///
  /// 全局 rect 由 `_RenderSyncedShaderBackdrop.paint` 通过
  /// `MatrixUtils.transformRect(getTransformTo(null), Offset.zero & size)` 计算，
  /// 缩放期保留真实宽高，不再因尺寸比值被强行还原成未缩放尺寸。
  /// 仅当 `globalRect` 为空或非有限值时按控件真实尺寸兜底，避免 SDF 落到画布外侧。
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
    if (!globalRect.isFinite ||
        globalRect.isEmpty ||
        globalRect.width <= 0 ||
        globalRect.height <= 0) {
      resolvedRect = Offset.zero & safeSize;
    } else {
      resolvedRect = globalRect;
    }

    final safeWidth = math.max(2.0, resolvedRect.width * safeDpr);
    final safeHeight = math.max(2.0, resolvedRect.height * safeDpr);
    // 缩放变换期（ScaleTransition / SlimPressable）按真实缩放比同步圆角与折射带物理尺度。
    final scaleX = resolvedRect.width / safeSize.width;
    final scaleY = resolvedRect.height / safeSize.height;
    final rectScale = math.min(scaleX, scaleY).clamp(0.5, 2.0).toDouble();

    return <double>[
      resolvedRect.left * safeDpr, // [2] uRect.x
      resolvedRect.top * safeDpr, // [3] uRect.y
      safeWidth, // [4] uRect.w
      safeHeight, // [5] uRect.h
      0.0, // [6] uBackdropRect.x（Impeller 未使用）
      0.0, // [7] uBackdropRect.y
      1.0, // [8] uBackdropRect.z
      1.0, // [9] uBackdropRect.w
      math.max(1.0, radius * rectScale * safeDpr), // [10] uRadius
      isDark ? 1.0 : 0.0, // [11] uDark
      bevel * rectScale * safeDpr, // [12] uBevel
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

  /// Path 3 基底层半透染色：来自统一 [GlassRecipe] 令牌
  /// （浅色 `#FFFFFF` / 深色 `#282828`，按 pill/bar/panel 递进不透明度；绝非纯白不透明死块）。
  @visibleForTesting
  static Color fallbackBaseTint(
    SlimPalette palette,
    LiquidGlassVariant variant, {
    Color? tintOverride,
    bool accentTint = false,
  }) {
    if (tintOverride != null) return tintOverride;
    final tier = _tierFor(variant);
    final recipe = palette.glassRecipeFor(tier);
    final resolved = accentTint ? recipe.withAccentTint(palette.accent) : recipe;
    return resolved.tint;
  }

  /// Path 3 降级磨砂顶部高光 / 腰部 / 底部冷暖过渡透明度（来自 [GlassRecipe]）。
  @visibleForTesting
  static List<double> fallbackGradientAlphas(
    SlimPalette palette,
    double interact, {
    LiquidGlassVariant variant = LiquidGlassVariant.bar,
  }) {
    final recipe = palette.glassRecipeFor(_tierFor(variant));
    return <double>[
      (recipe.fallbackTopAlpha + interact * 0.05).clamp(0.0, 0.55),
      recipe.fallbackMidAlpha,
      (recipe.fallbackBottomAlpha + interact * 0.03).clamp(0.0, 0.40),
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
              ? Colors.black.withValues(alpha: 0.28)
              : const Color(0x18191923),
          blurRadius: 12,
          spreadRadius: -1,
          offset: const Offset(0, 4),
        ),
      ],
    };
  }

  /// 在 paint 阶段按当前全局变换实时计算控件真实屏幕边界（处理 `ScaleTransition` / `SlimPresable`）。
  @visibleForTesting
  static Rect computeImpellerGlobalRect(Matrix4? transform, Size size) {
    final localRect = Offset.zero & size;
    if (transform == null) return localRect;
    try {
      final transformed = MatrixUtils.transformRect(transform, localRect);
      if (!transformed.isFinite || transformed.isEmpty) return localRect;
      return transformed;
    } catch (_) {
      return localRect;
    }
  }

  /// 在 paint 阶段同步计算叠层玻璃相对背景捕获边界的逻辑偏移（消除 post-frame 滞后）。
  @visibleForTesting
  static Offset computeBackdropRelativeOffset({
    required Matrix4? selfGlobalTransform,
    required Matrix4? boundaryGlobalTransform,
  }) {
    if (selfGlobalTransform == null) return Offset.zero;
    if (boundaryGlobalTransform == null) {
      return MatrixUtils.transformPoint(selfGlobalTransform, Offset.zero);
    }
    final invBoundary = Matrix4.tryInvert(boundaryGlobalTransform);
    if (invBoundary != null) {
      final relative = invBoundary.multiplied(selfGlobalTransform);
      return MatrixUtils.transformPoint(relative, Offset.zero);
    }
    return MatrixUtils.transformPoint(
      selfGlobalTransform,
      Offset.zero,
    ) - MatrixUtils.transformPoint(boundaryGlobalTransform, Offset.zero);
  }

  /// 按控件真实布局尺寸解析圆角半径（避免宽松约束下用 constraints 推导导致半径归零）。
  @visibleForTesting
  static double resolvedCornerRadius(Size size, BorderRadius radius) {
    if (size.width <= 0 || size.height <= 0) return 0.0;
    final maxR = math.min(size.width, size.height) * 0.5;
    return radius.topLeft.x.clamp(0.0, maxR).toDouble();
  }

  /// 按指针事件局部坐标与真实布局尺寸归一化到 `[-1, 1]` 区间（宽/高无效时返回 null）。
  @visibleForTesting
  static Offset? normalizePointer(Offset localPosition, Size size) {
    if (size.width <= 1 || size.height <= 1) return null;
    final nx = ((localPosition.dx / size.width) * 2.0 - 1.0).clamp(-1.0, 1.0);
    final ny = ((localPosition.dy / size.height) * 2.0 - 1.0).clamp(-1.0, 1.0);
    return Offset(nx.toDouble(), ny.toDouble());
  }

  /// 读取同步背景 RenderObject 在最近一次 `paint()` 中解析的真实几何与指针状态（供诊断与回归测试）。
  @visibleForTesting
  static Map<String, Object?> debugInspectBackdrop(RenderObject renderObject) {
    if (renderObject is _RenderSyncedSkiaBackdrop) {
      return <String, Object?>{
        'path': 'skia',
        'size': renderObject.size,
        'radius': renderObject._lastPaintedRadius,
        'bevel': renderObject._lastPaintedBevel,
        'offsetInBackdrop': renderObject._lastPaintOffsetInBackdrop,
        'pointerNorm': renderObject._interaction.pointerNorm,
        'interact': renderObject._interaction.interact,
      };
    }
    if (renderObject is _RenderSyncedShaderBackdrop) {
      return <String, Object?>{
        'path': 'impeller',
        'size': renderObject.size,
        'radius': renderObject._lastPaintedRadius,
        'bevel': renderObject._lastPaintedBevel,
        'globalRect': renderObject._lastPaintedGlobalRect,
        'pointerNorm': renderObject._interaction.pointerNorm,
        'interact': renderObject._interaction.interact,
      };
    }
    return const <String, Object?>{};
  }

  /// 由 [GlassRecipe] 生成镜面高光环边绘制规格（供静态契约与画师共用）。
  static ({
    Color hairline,
    Color innerBevel,
    double keyAlpha,
    double midAlpha,
    double fillAlpha,
    double innerGlowKeyAlpha,
    double innerGlowFillAlpha,
  })
  rimSpecForRecipe(
    GlassRecipe recipe, {
    required bool isDark,
    required double interactiveLevel,
  }) {
    return (
      hairline: recipe.edgeBorder,
      innerBevel: isDark ? Colors.transparent : recipe.innerShade,
      keyAlpha: (recipe.rimKeyAlpha + interactiveLevel * 0.10).clamp(0.0, 0.95),
      midAlpha: (0.05 + interactiveLevel * 0.02).clamp(0.0, 0.40),
      fillAlpha: (recipe.rimFillAlpha + interactiveLevel * 0.09).clamp(0.0, 0.85),
      innerGlowKeyAlpha: ((isDark ? 0.12 : 0.22) + interactiveLevel * 0.08)
          .clamp(0.0, 0.60),
      innerGlowFillAlpha: ((isDark ? 0.07 : 0.11) + interactiveLevel * 0.05)
          .clamp(0.0, 0.50),
    );
  }

  /// 镜面高光环边绘制规格：基于 [GlassRecipe] 的 `#000@0.08` / `#fff@0.08` 边线、
  /// 顶左高光、内斜面暗影与底右冷暖过渡。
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
    SlimPalette? palette,
    LiquidGlassVariant variant = LiquidGlassVariant.bar,
    bool accentTint = false,
  }) {
    final tier = _tierFor(variant);
    final GlassRecipe recipe;
    if (palette != null) {
      final base = palette.glassRecipeFor(tier);
      recipe = accentTint ? base.withAccentTint(palette.accent) : base;
    } else {
      recipe = GlassRecipe.forBrightness(isDark, tier);
    }
    return rimSpecForRecipe(
      recipe,
      isDark: isDark,
      interactiveLevel: interactiveLevel,
    );
  }

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

/// 轻量指针交互态通知器：鼠标悬停/移动/按压仅触发玻璃渲染层重绘，绝不触发外层 `setState()` 重建子业务树。
class _GlassInteractionNotifier extends ChangeNotifier {
  double _interact = 0.0;
  Offset _pointerNorm = const Offset(-0.65, -0.65);

  double get interact => _interact;
  Offset get pointerNorm => _pointerNorm;

  void update({double? interact, Offset? pointerNorm}) {
    var changed = false;
    if (interact != null && (interact - _interact).abs() > 0.001) {
      _interact = interact;
      changed = true;
    }
    if (pointerNorm != null &&
        ((pointerNorm.dx - _pointerNorm.dx).abs() > 0.02 ||
            (pointerNorm.dy - _pointerNorm.dy).abs() > 0.02)) {
      _pointerNorm = pointerNorm;
      changed = true;
    }
    if (changed) notifyListeners();
  }
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface>
    with WidgetsBindingObserver {
  final GlobalKey _shaderBackdropKey = GlobalKey();
  final GlobalKey _pointerRegionKey = GlobalKey();
  final _GlassInteractionNotifier _interaction = _GlassInteractionNotifier();
  ui.FragmentShader? _shader;
  LiquidGlassBackdropController? _backdropController;
  Timer? _programRetryTimer;
  bool _hovered = false;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _interaction.update(interact: _effectiveInteract);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadProgram(attempt: 0));
  }

  Future<void> _loadProgram({required int attempt}) async {
    final program = await LiquidGlassProgram.ensureLoaded();
    if (!mounted) return;
    if (program == null) {
      // 加载失败不再永久放弃：进行有限次延迟重试；后续外部重触发也会重新加载。
      if (attempt < 2) {
        _programRetryTimer?.cancel();
        _programRetryTimer = Timer(const Duration(milliseconds: 600), () {
          if (!mounted || _shader != null) return;
          unawaited(_loadProgram(attempt: attempt + 1));
        });
      }
      return;
    }
    if (_shader == null) {
      setState(() {
        _shader = program.fragmentShader();
      });
    }
  }

  @override
  void didChangeMetrics() {
    _backdropController?.requestCapture(settleFrames: 3);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncBackdropSubscription();
  }

  void _syncBackdropSubscription() {
    final nextController = widget.useBackdropTexture
        ? LiquidGlassBackdropScope.maybeOf(context)
        : null;
    if (!identical(nextController, _backdropController)) {
      _backdropController?.removeListener(_onBackdropUpdated);
      _backdropController?.detachConsumer();
      _backdropController = nextController;
      _backdropController?.addListener(_onBackdropUpdated);
      _backdropController?.attachConsumer();
    }
  }

  @override
  void didUpdateWidget(covariant LiquidGlassSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.useBackdropTexture != widget.useBackdropTexture) {
      _syncBackdropSubscription();
    }
    if (oldWidget.interactiveLevel != widget.interactiveLevel) {
      _interaction.update(interact: _effectiveInteract);
    }
  }

  @override
  void dispose() {
    _programRetryTimer?.cancel();
    _programRetryTimer = null;
    WidgetsBinding.instance.removeObserver(this);
    _backdropController?.removeListener(_onBackdropUpdated);
    _backdropController?.detachConsumer();
    _backdropController = null;
    _interaction.dispose();
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  void _onBackdropUpdated() {
    if (!mounted) return;
    if (ui.ImageFilter.isShaderFilterSupported) {
      // Impeller：只标记 Path 1 RenderObject 重绘，paint 内用 getTransformTo 实时刷新 uRect。
      final render = _shaderBackdropKey.currentContext?.findRenderObject();
      if (render is _RenderSyncedShaderBackdrop) {
        render.markNeedsPaint();
      }
      return;
    }
    // Skia：接收新快照并刷新 Path 2 RenderProxyBox（相对偏移在 paint 内同步计算）。
    setState(() {});
  }

  double get _effectiveInteract {
    final local = _pressed ? 0.92 : (_hovered ? 0.42 : 0.0);
    return math.max(widget.interactiveLevel.clamp(0.0, 1.0), local);
  }

  Size _currentPointerTargetSize() {
    final render = _pointerRegionKey.currentContext?.findRenderObject();
    if (render is RenderBox && render.hasSize) return render.size;
    return Size.zero;
  }

  void _updatePointer(Offset localPos, Size size) {
    if (!widget.trackPointer) return;
    final next = LiquidGlassSurface.normalizePointer(localPos, size);
    if (next == null) return;
    _interaction.update(pointerNorm: next);
  }

  void _handlePointerPosition(Offset localPosition) {
    _updatePointer(localPosition, _currentPointerTargetSize());
  }

  List<BoxShadow> _buildShadows(SlimPalette palette) {
    return LiquidGlassSurface.buildShadowsFor(
      palette,
      widget.variant,
      elevated: widget.elevated,
    );
  }

  Widget _wrapPointerTracking(Widget child) {
    if (!widget.trackPointer) return child;
    return MouseRegion(
      key: _pointerRegionKey,
      onEnter: (e) {
        _hovered = true;
        _interaction.update(interact: _effectiveInteract);
        _handlePointerPosition(e.localPosition);
      },
      onHover: (e) => _handlePointerPosition(e.localPosition),
      onExit: (_) {
        if (_hovered || _pressed) {
          _hovered = false;
          _pressed = false;
          _interaction.update(interact: _effectiveInteract);
        }
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (e) {
          _pressed = true;
          _interaction.update(interact: _effectiveInteract);
          _handlePointerPosition(e.localPosition);
        },
        onPointerUp: (_) {
          if (_pressed) {
            _pressed = false;
            _interaction.update(interact: _effectiveInteract);
          }
        },
        onPointerCancel: (_) {
          if (_pressed) {
            _pressed = false;
            _interaction.update(interact: _effectiveInteract);
          }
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
    final tier = _tierFor(widget.variant);
    final baseRecipe = palette.glassRecipeFor(tier);
    final activeRecipe = widget.accentTint
        ? baseRecipe.withAccentTint(palette.accent)
        : baseRecipe;

    if (backend == EffectiveGlassBackend.solid) {
      final solidColor =
          widget.tintOverride ??
          (widget.accentTint
              ? Color.lerp(palette.glassSolid, palette.accent, 0.22)!
              : palette.glassSolid);
      return DecoratedBox(
        decoration: BoxDecoration(
          color: solidColor,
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

    final Widget body;
    // 路径 1：Impeller（macOS / Android）原生 ImageFilter.shader 零拷贝直连 GLSL
    // 面板级（panel）先由引擎独立 BackdropFilter(blur) 硬件分离高斯预模糊，零重影且零坐标偏移。
    if (backend == EffectiveGlassBackend.shader && _shader != null) {
      Widget shaderLayer = KeyedSubtree(
        key: LiquidGlassSurface.impellerBackdropDebugKey,
        child: _SyncedShaderBackdrop(
          key: _shaderBackdropKey,
          shader: _shader!,
          dark: palette.isDark,
          surfaceColor: palette.canvas,
          dpr: MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0,
          borderRadius: widget.borderRadius,
          recipe: activeRecipe,
          bevelOverride: widget.bevel,
          frost: activeRecipe.frost,
          bend: activeRecipe.bend,
          dispersion: activeRecipe.dispersion,
          interaction: _interaction,
          child: widget.tintOverride != null
              ? ColoredBox(
                  color: widget.tintOverride!,
                  child: content,
                )
              : content,
        ),
      );
      if (widget.variant == LiquidGlassVariant.panel && activeRecipe.frost >= 6.0) {
        shaderLayer = BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: activeRecipe.frost,
            sigmaY: activeRecipe.frost,
            tileMode: TileMode.clamp,
          ),
          child: shaderLayer,
        );
      }
      body = _wrapPointerTracking(shaderLayer);
    } else {
      // 路径 2：Windows / Linux Skia 真 GPU FragmentShader（采样共享实时背景纹理）
      // 面板级（panel）复用懒生成的真高斯预模糊纹理，确保长列表高可读且零重影。
      final usePreBlurred =
          widget.variant == LiquidGlassVariant.panel && activeRecipe.frost >= 6.0;
      final backdropImg = usePreBlurred
          ? _backdropController?.blurredImage
          : _backdropController?.image;
      final backdropSize = _backdropController?.logicalSize ?? Size.zero;
      if (_shader != null &&
          backdropImg != null &&
          backdropSize.width >= 2 &&
          backdropSize.height >= 2) {
        body = _wrapPointerTracking(
          _SyncedSkiaBackdrop(
            key: LiquidGlassSurface.skiaBackdropDebugKey,
            shader: _shader!,
            controller: _backdropController,
            backdropImage: backdropImg,
            backdropLogicalSize: backdropSize,
            isDark: palette.isDark,
            surfaceColor: palette.canvas,
            borderRadius: widget.borderRadius,
            recipe: activeRecipe,
            bevelOverride: widget.bevel,
            frost: activeRecipe.frost,
            bend: activeRecipe.bend,
            dispersion: activeRecipe.dispersion,
            interaction: _interaction,
            child: widget.tintOverride != null
                ? ColoredBox(
                    color: widget.tintOverride!,
                    child: content,
                  )
                : content,
          ),
        );
      } else {
        // 路径 3：无背景宿主场景 / 降级兜底
        final blurSigma =
            widget.blurSigma > 0 ? activeRecipe.fallbackBlurSigma : 0.0;
        final baseTint = LiquidGlassSurface.fallbackBaseTint(
          palette,
          widget.variant,
          tintOverride: widget.tintOverride,
          accentTint: widget.accentTint,
        );
        final gradientAlphas = LiquidGlassSurface.fallbackGradientAlphas(
          palette,
          interact,
          variant: widget.variant,
        );

        body = _wrapPointerTracking(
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
                interaction: _interaction,
                recipe: activeRecipe,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: baseTint,
                  borderRadius: widget.borderRadius,
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: widget.borderRadius,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        activeRecipe.rimLight.withValues(
                          alpha: gradientAlphas[0],
                        ),
                        Colors.white.withValues(alpha: gradientAlphas[1]),
                        Colors.white.withValues(alpha: gradientAlphas[2]),
                      ],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                  child: content,
                ),
              ),
            ),
          ),
        );
      }
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: widget.borderRadius,
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: widget.borderRadius,
        child: body,
      ),
    );
  }
}

class _SyncedShaderBackdrop extends SingleChildRenderObjectWidget {
  const _SyncedShaderBackdrop({
    super.key,
    required this.shader,
    required this.dark,
    required this.surfaceColor,
    required this.dpr,
    required this.borderRadius,
    required this.recipe,
    required this.bevelOverride,
    required this.frost,
    required this.bend,
    required this.dispersion,
    required this.interaction,
    required super.child,
  });

  final ui.FragmentShader shader;
  final bool dark;
  final Color surfaceColor;
  final double dpr;
  final BorderRadius borderRadius;
  final GlassRecipe recipe;
  final double bevelOverride;
  final double frost;
  final double bend;
  final double dispersion;
  final _GlassInteractionNotifier interaction;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSyncedShaderBackdrop(
      shader: shader,
      dark: dark,
      surfaceColor: surfaceColor,
      dpr: dpr,
      borderRadius: borderRadius,
      recipe: recipe,
      bevelOverride: bevelOverride,
      frost: frost,
      bend: bend,
      dispersion: dispersion,
      interaction: interaction,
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
      ..borderRadius = borderRadius
      ..recipe = recipe
      ..bevelOverride = bevelOverride
      ..frost = frost
      ..bend = bend
      ..dispersion = dispersion
      ..interaction = interaction;
  }
}

/// 在 paint 阶段实时计算全局物理 rect 并同步 Impeller Shader uniform。
class _RenderSyncedShaderBackdrop extends RenderProxyBox {
  _RenderSyncedShaderBackdrop({
    required this._shader,
    required this._dark,
    required this._surfaceColor,
    required this._dpr,
    required this._borderRadius,
    required this._recipe,
    required this._bevelOverride,
    required this._frost,
    required this._bend,
    required this._dispersion,
    required this._interaction,
  });

  ui.FragmentShader _shader;
  bool _dark;
  Color _surfaceColor;
  double _dpr;
  BorderRadius _borderRadius;
  GlassRecipe _recipe;
  double _bevelOverride;
  double _frost;
  double _bend;
  double _dispersion;
  _GlassInteractionNotifier _interaction;
  Rect _lastPaintedGlobalRect = Rect.zero;
  double _lastPaintedRadius = 0.0;
  double _lastPaintedBevel = 0.0;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _interaction.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _interaction.removeListener(markNeedsPaint);
    super.detach();
  }

  @visibleForTesting
  Rect get debugLastPaintedGlobalRect => _lastPaintedGlobalRect;

  @visibleForTesting
  double get debugLastPaintedRadius => _lastPaintedRadius;

  @visibleForTesting
  double get debugLastPaintedBevel => _lastPaintedBevel;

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

  set borderRadius(BorderRadius value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  set recipe(GlassRecipe value) {
    if (_recipe == value) return;
    _recipe = value;
    markNeedsPaint();
  }

  set bevelOverride(double value) {
    if (_bevelOverride == value) return;
    _bevelOverride = value;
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

  set interaction(_GlassInteractionNotifier value) {
    if (identical(_interaction, value)) return;
    if (attached) {
      _interaction.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _interaction = value;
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

    final radius = LiquidGlassSurface.resolvedCornerRadius(size, _borderRadius);
    final effectiveBevel = _recipe.resolveBevel(
      size.height,
      override: _bevelOverride,
    );
    _lastPaintedRadius = radius;
    _lastPaintedBevel = effectiveBevel;

    Rect globalRect;
    try {
      globalRect = LiquidGlassSurface.computeImpellerGlobalRect(
        getTransformTo(null),
        size,
      );
    } catch (_) {
      globalRect = Offset.zero & size;
    }
    _lastPaintedGlobalRect = globalRect;

    final uniforms = LiquidGlassSurface.computeImpellerUniforms(
      globalRect: globalRect,
      size: size,
      dpr: _dpr,
      radius: radius,
      isDark: _dark,
      bevel: effectiveBevel,
      frost: _frost,
      bend: _bend,
      dispersion: _dispersion,
      interact: _interaction.interact,
      pointerNorm: _interaction.pointerNorm,
      surfaceColor: _surfaceColor,
    );
    // [0, 1] uSize 在 Impeller runtime_effect_filter_contents 中会被自动覆写为整屏纹理尺寸，
    // 此处同时写入控件物理尺寸兜底，确保全部 25 个 float 槽位均被初始化。
    _shader.setFloat(0, size.width * _dpr);
    _shader.setFloat(1, size.height * _dpr);
    LiquidGlassSurface.applyUniforms(_shader, uniforms, startSlot: 2);

    final filter = ui.ImageFilter.shader(
      _shader,
      filterQuality: FilterQuality.low,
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
    properties.add(DoubleProperty('lastPaintedRadius', _lastPaintedRadius));
    properties.add(DoubleProperty('lastPaintedBevel', _lastPaintedBevel));
    properties.add(
      DiagnosticsProperty<Rect>('lastPaintedGlobalRect', _lastPaintedGlobalRect),
    );
  }
}

class _SyncedSkiaBackdrop extends SingleChildRenderObjectWidget {
  const _SyncedSkiaBackdrop({
    super.key,
    required this.shader,
    required this.controller,
    required this.backdropImage,
    required this.backdropLogicalSize,
    required this.isDark,
    required this.surfaceColor,
    required this.borderRadius,
    required this.recipe,
    required this.bevelOverride,
    required this.frost,
    required this.bend,
    required this.dispersion,
    required this.interaction,
    required super.child,
  });

  final ui.FragmentShader shader;
  final LiquidGlassBackdropController? controller;
  final ui.Image backdropImage;
  final Size backdropLogicalSize;
  final bool isDark;
  final Color surfaceColor;
  final BorderRadius borderRadius;
  final GlassRecipe recipe;
  final double bevelOverride;
  final double frost;
  final double bend;
  final double dispersion;
  final _GlassInteractionNotifier interaction;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderSyncedSkiaBackdrop(
      shader: shader,
      controller: controller,
      backdropImage: backdropImage,
      backdropLogicalSize: backdropLogicalSize,
      isDark: isDark,
      surfaceColor: surfaceColor,
      borderRadius: borderRadius,
      recipe: recipe,
      bevelOverride: bevelOverride,
      frost: frost,
      bend: bend,
      dispersion: dispersion,
      interaction: interaction,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSyncedSkiaBackdrop renderObject,
  ) {
    renderObject
      ..shader = shader
      ..controller = controller
      ..backdropImage = backdropImage
      ..backdropLogicalSize = backdropLogicalSize
      ..isDark = isDark
      ..surfaceColor = surfaceColor
      ..borderRadius = borderRadius
      ..recipe = recipe
      ..bevelOverride = bevelOverride
      ..frost = frost
      ..bend = bend
      ..dispersion = dispersion
      ..interaction = interaction;
  }
}

/// Skia Path 2 的 paint-synced `RenderProxyBox`。
class _RenderSyncedSkiaBackdrop extends RenderProxyBox {
  _RenderSyncedSkiaBackdrop({
    required this._shader,
    required this._controller,
    required this._backdropImage,
    required this._backdropLogicalSize,
    required this._isDark,
    required this._surfaceColor,
    required this._borderRadius,
    required this._recipe,
    required this._bevelOverride,
    required this._frost,
    required this._bend,
    required this._dispersion,
    required this._interaction,
  });

  ui.FragmentShader _shader;
  LiquidGlassBackdropController? _controller;
  ui.Image _backdropImage;
  Size _backdropLogicalSize;
  bool _isDark;
  Color _surfaceColor;
  BorderRadius _borderRadius;
  GlassRecipe _recipe;
  double _bevelOverride;
  double _frost;
  double _bend;
  double _dispersion;
  _GlassInteractionNotifier _interaction;
  Offset _lastPaintOffsetInBackdrop = Offset.zero;
  double _lastPaintedRadius = 0.0;
  double _lastPaintedBevel = 0.0;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _interaction.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _interaction.removeListener(markNeedsPaint);
    super.detach();
  }

  @visibleForTesting
  Offset get debugLastPaintOffsetInBackdrop => _lastPaintOffsetInBackdrop;

  @visibleForTesting
  double get debugLastPaintedRadius => _lastPaintedRadius;

  @visibleForTesting
  double get debugLastPaintedBevel => _lastPaintedBevel;

  set shader(ui.FragmentShader value) {
    if (identical(_shader, value)) return;
    _shader = value;
    markNeedsPaint();
  }

  set controller(LiquidGlassBackdropController? value) {
    if (identical(_controller, value)) return;
    _controller = value;
    markNeedsPaint();
  }

  set backdropImage(ui.Image value) {
    if (identical(_backdropImage, value)) return;
    _backdropImage = value;
    markNeedsPaint();
  }

  set backdropLogicalSize(Size value) {
    if (_backdropLogicalSize == value) return;
    _backdropLogicalSize = value;
    markNeedsPaint();
  }

  set isDark(bool value) {
    if (_isDark == value) return;
    _isDark = value;
    markNeedsPaint();
  }

  set surfaceColor(Color value) {
    if (_surfaceColor == value) return;
    _surfaceColor = value;
    markNeedsPaint();
  }

  set borderRadius(BorderRadius value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  set recipe(GlassRecipe value) {
    if (_recipe == value) return;
    _recipe = value;
    markNeedsPaint();
  }

  set bevelOverride(double value) {
    if (_bevelOverride == value) return;
    _bevelOverride = value;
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

  set interaction(_GlassInteractionNotifier value) {
    if (identical(_interaction, value)) return;
    if (attached) {
      _interaction.removeListener(markNeedsPaint);
      value.addListener(markNeedsPaint);
    }
    _interaction = value;
    markNeedsPaint();
  }

  Offset _resolveOffsetInBackdrop() {
    final boundary = _controller?.boundary;
    if (boundary == null || !boundary.attached) return Offset.zero;
    try {
      return LiquidGlassSurface.computeBackdropRelativeOffset(
        selfGlobalTransform: getTransformTo(null),
        boundaryGlobalTransform: boundary.getTransformTo(null),
      );
    } catch (_) {
      try {
        return localToGlobal(Offset.zero) - boundary.localToGlobal(Offset.zero);
      } catch (_) {
        return Offset.zero;
      }
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty ||
        _backdropLogicalSize.width < 2 ||
        _backdropLogicalSize.height < 2) {
      super.paint(context, offset);
      return;
    }

    final radius = LiquidGlassSurface.resolvedCornerRadius(size, _borderRadius);
    final effectiveBevel = _recipe.resolveBevel(
      size.height,
      override: _bevelOverride,
    );
    _lastPaintedRadius = radius;
    _lastPaintedBevel = effectiveBevel;

    final relOffset = _resolveOffsetInBackdrop();
    _lastPaintOffsetInBackdrop = relOffset;

    final uniforms = <double>[
      size.width, // [0] uSize.x
      size.height, // [1] uSize.y
      0.0, // [2] uRect.x
      0.0, // [3] uRect.y
      math.max(2.0, size.width), // [4] uRect.w
      math.max(2.0, size.height), // [5] uRect.h
      relOffset.dx, // [6] uBackdropRect.x
      relOffset.dy, // [7] uBackdropRect.y
      _backdropLogicalSize.width, // [8] uBackdropRect.z
      _backdropLogicalSize.height, // [9] uBackdropRect.w
      math.max(1.0, radius), // [10] uRadius
      _isDark ? 1.0 : 0.0, // [11] uDark
      effectiveBevel, // [12] uBevel
      _frost, // [13] uFrost
      _bend, // [14] uBend
      _dispersion, // [15] uDispersion
      _interaction.interact, // [16] uInteract
      _interaction.pointerNorm.dx, // [17] uPointer.x
      _interaction.pointerNorm.dy, // [18] uPointer.y
      1.0, // [19] uDpr（Skia 局部坐标即逻辑像素）
      1.0, // [20] uMode = 1.0 (Skia Backdrop Texture)
      _surfaceColor.r, // [21] uSurfaceRgb.r
      _surfaceColor.g, // [22] uSurfaceRgb.g
      _surfaceColor.b, // [23] uSurfaceRgb.b
      0.0, // [24] uSurfaceRgb.a
    ];
    LiquidGlassSurface.applyUniforms(_shader, uniforms, startSlot: 0);
    _shader.setImageSampler(
      0,
      _backdropImage,
      filterQuality: FilterQuality.low,
    );

    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final paint = Paint()
      ..shader = _shader
      ..isAntiAlias = true;
    // 与 RenderCustomPaint 一致：将画布平移到当前局部原点后以 (0,0,size) 绘制，
    // 保证 Skia FragmentShader 的局部 FlutterFragCoord() 严格落在 [0..uSize] 内。
    final canvas = context.canvas;
    canvas.save();
    if (offset != Offset.zero) {
      canvas.translate(offset.dx, offset.dy);
    }
    canvas.drawRRect(rrect, paint);
    canvas.restore();

    super.paint(context, offset);
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(FlagProperty('dark', value: _isDark, ifTrue: 'dark'));
    properties.add(DoubleProperty('lastPaintedRadius', _lastPaintedRadius));
    properties.add(DoubleProperty('lastPaintedBevel', _lastPaintedBevel));
    properties.add(
      DiagnosticsProperty<Offset>(
        'lastPaintOffsetInBackdrop',
        _lastPaintOffsetInBackdrop,
      ),
    );
  }
}

/// Glisse / Apple iOS 26 双向衰减镜面刃口高光环边（用于 Path 3 无背景纹理兜底）：
/// 精简为 1.25px 锐利对角高光 + 极细 0.6px 物理界定线 + 指针柔光，零脏黑内折线。
class _AppleSpecularRimPainter extends CustomPainter {
  _AppleSpecularRimPainter({
    required this.borderRadius,
    required this.isDark,
    required this.interaction,
    required this.recipe,
  }) : super(repaint: interaction);

  final BorderRadius borderRadius;
  final bool isDark;
  final _GlassInteractionNotifier interaction;
  final GlassRecipe recipe;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;
    final interactiveLevel = interaction.interact;
    final pointerNorm = interaction.pointerNorm;
    final rect = Offset.zero & size;
    final maxR = math.min(size.width, size.height) * 0.5;
    final clampedRadius = borderRadius.topLeft.x.clamp(0.0, maxR).toDouble();
    final effectiveBorderRadius = BorderRadius.circular(clampedRadius);
    final rrect = effectiveBorderRadius.toRRect(rect);

    // 1. 悬停/按压指针局部柔光
    if (interactiveLevel > 0.01) {
      final cx = (pointerNorm.dx * 0.5 + 0.5) * size.width;
      final cy = (pointerNorm.dy * 0.5 + 0.5) * size.height;
      final glowRadius = math.max(size.width, size.height) * 0.52;
      final glowPaint = Paint()
        ..shader = RadialGradient(
          colors: [
            Colors.white.withValues(
              alpha: (isDark ? 0.11 : 0.18) * interactiveLevel,
            ),
            Colors.transparent,
          ],
        ).createShader(
          Rect.fromCircle(center: Offset(cx, cy), radius: glowRadius),
        );
      canvas.drawRRect(rrect, glowPaint);
    }

    // 2. Glisse --lg-edge 极细全周物理界定线（浅色 #000@0.07、深色 #fff@0.08）
    final spec = LiquidGlassSurface.rimSpecForRecipe(
      recipe,
      isDark: isDark,
      interactiveLevel: interactiveLevel,
    );
    final hairlineRRect = rrect.deflate(0.35);
    final hairlinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65
      ..color = Color.lerp(
        recipe.edgeBorder,
        Colors.white.withValues(alpha: 0.20),
        interactiveLevel * 0.35,
      )!;
    canvas.drawRRect(hairlineRRect, hairlinePaint);

    // 3. Glisse / iOS 26 对角双向衰减 1.25px 镜面刃口高光（左上强、右下柔、右上/左下熄灭）
    final rimRRect = rrect.deflate(0.65);
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          recipe.rimLight.withValues(alpha: spec.keyAlpha),
          recipe.rimLight.withValues(alpha: spec.keyAlpha * 0.28),
          Colors.white.withValues(alpha: spec.midAlpha),
          recipe.rimLight.withValues(alpha: spec.fillAlpha * 0.28),
          recipe.rimLight.withValues(alpha: spec.fillAlpha),
        ],
        stops: const [0.0, 0.24, 0.50, 0.76, 1.0],
      ).createShader(rect);
    canvas.drawRRect(rimRRect, rimPaint);
  }

  @override
  bool shouldRepaint(covariant _AppleSpecularRimPainter oldDelegate) {
    return oldDelegate.borderRadius != borderRadius ||
        oldDelegate.isDark != isDark ||
        !identical(oldDelegate.interaction, interaction) ||
        oldDelegate.recipe != recipe;
  }
}

/// 顶栏返回 / 操作用 Liquid Glass 两头半圆胶囊按钮：
/// 内置悬停/按压指针追光增强、弹性微缩放反馈与可配置轻悬浮投影。
class LiquidGlassPillButton extends StatefulWidget {
  const LiquidGlassPillButton({
    super.key,
    required this.onTap,
    required this.child,
    this.tooltip,
    this.height = 40,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
    this.borderRadius = const BorderRadius.all(Radius.circular(999)),
    this.elevated = true,
    this.useBackdropTexture = true,
    this.bevel = 0.0,
    this.accentTint = false,
    this.variant = LiquidGlassVariant.pill,
    this.modeOverride,
    this.tintOverride,
  });

  final VoidCallback? onTap;
  final Widget child;
  final String? tooltip;
  final double height;
  final EdgeInsetsGeometry padding;
  final BorderRadius borderRadius;
  final bool elevated;
  final bool useBackdropTexture;
  final double bevel;
  final bool accentTint;
  final LiquidGlassVariant variant;
  final GlassRenderMode? modeOverride;
  final Color? tintOverride;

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
            variant: widget.variant,
            elevated: widget.elevated,
            useBackdropTexture: widget.useBackdropTexture,
            bevel: widget.bevel,
            accentTint: widget.accentTint,
            modeOverride: widget.modeOverride,
            tintOverride: widget.tintOverride,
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
