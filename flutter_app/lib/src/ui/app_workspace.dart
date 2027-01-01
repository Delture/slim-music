import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../bootstrap.dart';
import '../theme/slim_motion.dart';
import '../theme/slim_theme.dart';
import '../widgets/cover_art.dart';
import '../widgets/liquid_glass_surface.dart';
import 'pages/collection_detail_page.dart';
import 'pages/home_page.dart';
import 'pages/local_library_page.dart';
import 'pages/now_playing_page.dart';
import 'pages/search_page.dart';
import 'pages/settings_page.dart';
import 'widgets/desktop_window_chrome.dart';
import 'widgets/floating_player_bar.dart';
import 'widgets/queue_drawer.dart';
import 'workspace_route.dart';

/// 桌面与移动同构工作区壳层：
/// - 取消桌面侧边栏与移动底部 TabBar；
/// - 轻量浮动顶栏（macOS 红绿灯留白 / 桌面拖拽区 / 主页标题或返回胶囊 + 紧凑搜索胶囊 + 头像按钮 + Windows 窗口控制）；
/// - 底部唯一常驻 Liquid Glass 悬浮播放条；
/// - 支持 Esc / 鼠标侧键返回、Space 播放暂停、悬浮队列抽屉与全屏播放页。
class SlimMusicWorkspace extends StatefulWidget {
  const SlimMusicWorkspace({
    super.key,
    required this.runtime,
    required this.glassMode,
    required this.onGlassModeChanged,
    this.desktopChromeOverride,
    this.enableSilentUpdateCheck = true,
  });

  final AppRuntime runtime;
  final GlassRenderMode glassMode;
  final ValueChanged<GlassRenderMode> onGlassModeChanged;
  final DesktopChromeStyle? desktopChromeOverride;
  final bool enableSilentUpdateCheck;

  @override
  State<SlimMusicWorkspace> createState() => _SlimMusicWorkspaceState();
}

class _SlimMusicWorkspaceState extends State<SlimMusicWorkspace>
    with TickerProviderStateMixin {
  final List<WorkspaceRoute> _stack = [const HomeRoute()];
  bool _queueOpen = false;
  bool _nowPlayingOpen = false;
  Timer? _silentUpdateTimer;
  final FocusNode _workspaceFocusNode = FocusNode(
    debugLabel: 'workspace-root',
  );

  WorkspaceRoute? _transitionUnderRoute;
  WorkspaceRoute? _transitionOverRoute;
  bool _transitioning = false;
  Animation<Offset> _underPageOffset = _restAnimation;
  Animation<Offset> _overPageOffset = _restAnimation;

  static const Offset _underPageParallax = Offset(-0.08, 0);
  static const Offset _overPageEnterOffset = Offset(1.0, 0);
  static const AlwaysStoppedAnimation<Offset> _restAnimation =
      AlwaysStoppedAnimation<Offset>(Offset.zero);
  static const AlwaysStoppedAnimation<double> _stillValueAnimation =
      AlwaysStoppedAnimation<double>(0.0);

  late final AnimationController _pageTransitionController;
  late final AnimationController _nowPlayingController;
  late final CurvedAnimation _nowPlayingCurve;
  late final AnimationController _queueController;
  late final Listenable _backdropRefreshListenable;

  WorkspaceRoute get _current => _stack.last;
  bool get _canPop => _stack.length > 1;

  @override
  void initState() {
    super.initState();
    _backdropRefreshListenable = Listenable.merge([
      widget.runtime.library,
      widget.runtime.session,
    ]);
    _pageTransitionController = AnimationController(vsync: this)
      ..addStatusListener(_onPageTransitionStatusChanged);
    _nowPlayingController = AnimationController(
      vsync: this,
      duration: SlimMotion.overlay,
      reverseDuration: SlimMotion.exit,
    )..addStatusListener(_onOverlayStatusChanged);
    _nowPlayingCurve = CurvedAnimation(
      parent: _nowPlayingController,
      curve: SlimMotion.sheetCurve,
      reverseCurve: SlimMotion.exitCurve,
    );
    _queueController = AnimationController(
      vsync: this,
      duration: SlimMotion.overlay,
      reverseDuration: SlimMotion.exit,
    )..addStatusListener(_onOverlayStatusChanged);

    final updater = widget.runtime.updateService;
    if (updater != null && widget.enableSilentUpdateCheck) {
      _silentUpdateTimer = Timer(const Duration(seconds: 4), () {
        if (!mounted) return;
        unawaited(updater.checkUpdate(silent: true));
      });
    }
  }

  void _onOverlayStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.dismissed ||
        status == AnimationStatus.completed) {
      setState(() {});
    }
  }

  void _onPageTransitionStatusChanged(AnimationStatus status) {
    if (!mounted || !_transitioning) return;
    if (status != AnimationStatus.completed) return;
    setState(() {
      _transitioning = false;
      _transitionUnderRoute = null;
      _transitionOverRoute = null;
      _underPageOffset = _restAnimation;
      _overPageOffset = _restAnimation;
    });
  }

  @override
  void dispose() {
    _silentUpdateTimer?.cancel();
    _silentUpdateTimer = null;
    _pageTransitionController.removeStatusListener(
      _onPageTransitionStatusChanged,
    );
    _pageTransitionController.dispose();
    _nowPlayingController.removeStatusListener(_onOverlayStatusChanged);
    _queueController.removeStatusListener(_onOverlayStatusChanged);
    _nowPlayingCurve.dispose();
    _nowPlayingController.dispose();
    _queueController.dispose();
    _workspaceFocusNode.dispose();
    super.dispose();
  }

  /// 仅当焦点位于文本输入框时收回焦点以收起软键盘，
  /// 并将焦点交还工作区根 Focus，避免破坏 Esc / Space 全局快捷键。
  void _dismissTextInputFocus() {
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null) return;
    if (focused.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
      _workspaceFocusNode.requestFocus();
    }
  }

  void _setNowPlayingOpen(bool open) {
    if (_nowPlayingOpen == open) return;
    if (open) {
      _dismissTextInputFocus();
    }
    setState(() {
      _queueOpen = false;
      _nowPlayingOpen = open;
    });
    _animateOverlay(_queueController, false);
    _animateOverlay(_nowPlayingController, open);
  }

  void _setQueueOpen(bool open) {
    if (_queueOpen == open) return;
    if (open) {
      _dismissTextInputFocus();
    }
    setState(() => _queueOpen = open);
    _animateOverlay(_queueController, open);
  }

  void _animateOverlay(AnimationController controller, bool open) {
    final reduced = SlimMotion.reducedMotion(context);
    if (reduced) {
      controller.value = open ? 1.0 : 0.0;
      return;
    }
    if (open) {
      unawaited(controller.forward());
    } else {
      unawaited(controller.reverse());
    }
  }

  void _handleNowPlayingDragUpdate(DragUpdateDetails details, double height) {
    if (!_nowPlayingOpen || height <= 0) return;
    final delta = details.primaryDelta ?? 0;
    final next = (_nowPlayingController.value - delta / (height * 0.55)).clamp(
      0.0,
      1.0,
    );
    _nowPlayingController.value = next;
  }

  void _handleNowPlayingDragEnd(DragEndDetails details) {
    if (!_nowPlayingOpen) return;
    final velocity = details.primaryVelocity ?? 0;
    if (velocity > 520 || _nowPlayingController.value < 0.72) {
      _setNowPlayingOpen(false);
    } else if (SlimMotion.reducedMotion(context)) {
      _nowPlayingController.value = 1.0;
    } else {
      final sim = SpringSimulation(
        SlimMotion.sheetSpring,
        _nowPlayingController.value,
        1.0,
        (-velocity / 800).clamp(-2.0, 2.0),
      );
      unawaited(_nowPlayingController.animateWith(sim));
    }
  }

  void _push(WorkspaceRoute route) {
    if (_routeKey(route) == _routeKey(_current)) return;
    final reduced = SlimMotion.reducedMotion(context);
    final previous = _current;
    setState(() {
      _stack.add(route);
      _startPageTransition(
        under: previous,
        over: route,
        forward: true,
        reducedMotion: reduced,
      );
    });
  }

  void _pop() {
    if (!_canPop) return;
    final reduced = SlimMotion.reducedMotion(context);
    final popped = _stack.last;
    setState(() {
      _stack.removeLast();
      _startPageTransition(
        under: _current,
        over: popped,
        forward: false,
        reducedMotion: reduced,
      );
    });
  }

  void _startPageTransition({
    required WorkspaceRoute under,
    required WorkspaceRoute over,
    required bool forward,
    required bool reducedMotion,
  }) {
    if (reducedMotion) {
      _transitioning = false;
      _transitionUnderRoute = null;
      _transitionOverRoute = null;
      _underPageOffset = _restAnimation;
      _overPageOffset = _restAnimation;
      _pageTransitionController.stop();
      _pageTransitionController.value = 0.0;
      return;
    }

    final curved = CurveTween(
      curve: SlimMotion.sheetCurve,
    ).animate(_pageTransitionController);
    _transitioning = true;
    _transitionUnderRoute = under;
    _transitionOverRoute = over;
    _underPageOffset = forward
        ? Tween<Offset>(
            begin: Offset.zero,
            end: _underPageParallax,
          ).animate(curved)
        : Tween<Offset>(
            begin: _underPageParallax,
            end: Offset.zero,
          ).animate(curved);
    _overPageOffset = forward
        ? Tween<Offset>(
            begin: _overPageEnterOffset,
            end: Offset.zero,
          ).animate(curved)
        : Tween<Offset>(
            begin: Offset.zero,
            end: _overPageEnterOffset,
          ).animate(curved);
    _pageTransitionController.duration =
        forward ? SlimMotion.standard : SlimMotion.exit;
    unawaited(_pageTransitionController.forward(from: 0.0));
  }

  void _handleBackAction() {
    if (_queueOpen) {
      _setQueueOpen(false);
      return;
    }
    if (_nowPlayingOpen) {
      _setNowPlayingOpen(false);
      return;
    }
    if (_canPop) {
      _pop();
    }
  }

  void _handleSpaceKey() {
    final focused = FocusManager.instance.primaryFocus;
    if (focused?.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      return;
    }
    if (widget.runtime.playback.state.queue.isNotEmpty) {
      unawaited(widget.runtime.playback.togglePlay());
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final media = MediaQuery.of(context);
    final hasInAppBack = _queueOpen || _nowPlayingOpen || _canPop;
    final androidBridge = widget.runtime.androidBridge;
    final chromeStyle = resolveDesktopChromeStyle(
      desktopBridge: widget.runtime.desktopBridge,
      override: widget.desktopChromeOverride,
    );
    final hasDesktopTitleBar = chromeStyle != DesktopChromeStyle.none;
    final desktopTitleBarHeight =
        hasDesktopTitleBar ? DesktopTitleBar.height : 0.0;
    // 桌面端由独立 DesktopTitleBar 占顶部 34px；移动端由状态栏占 safeTopInset。
    final safeTopInset = hasDesktopTitleBar ? 0.0 : media.padding.top;
    final topBarTotalHeight = _TopBar.totalHeight(
      hasDesktopTitleBar: hasDesktopTitleBar,
    );
    final topBarZoneHeight = safeTopInset + topBarTotalHeight;

    return PopScope(
      canPop: !hasInAppBack && androidBridge == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (hasInAppBack) {
          _handleBackAction();
        } else if (androidBridge != null) {
          unawaited(androidBridge.moveToBack().catchError((Object _) {}));
        }
      },
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.escape): _handleBackAction,
          const SingleActivator(LogicalKeyboardKey.space): _handleSpaceKey,
        },
        child: Focus(
          focusNode: _workspaceFocusNode,
          autofocus: true,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              if ((event.buttons & kBackMouseButton) != 0) {
                _handleBackAction();
              }
            },
            // 禁用默认 resizeToAvoidBottomInset：确保键盘弹出时背景 RepaintBoundary/全屏
            // 不收缩抖动，由 SearchPage 等输入页与 FloatingPlayerBar 显式消费 viewInsets。
            child: Scaffold(
              backgroundColor: palette.canvas,
              resizeToAvoidBottomInset: false,
              body: LiquidGlassBackdropHost(
                refreshSignal: (
                  _routeKey(_current),
                  palette.isDark,
                  palette.accentId,
                  palette.glassMode,
                  _nowPlayingOpen,
                  _queueOpen,
                  media.viewInsets.bottom,
                  media.viewPadding.bottom,
                  media.padding.bottom,
                  media.padding.top,
                  media.size,
                ),
                refreshListenable: _backdropRefreshListenable,
                backdrop: Column(
                  children: [
                    // 桌面端独立顶部窗口标题栏（34px）；页面区域全高延伸至悬浮顶栏下方
                    DesktopTitleBar(
                      chromeStyle: chromeStyle,
                      desktopBridge: widget.runtime.desktopBridge,
                    ),
                    Expanded(
                      child: Builder(
                        builder: (pageContext) {
                          final pageMedia = MediaQuery.of(pageContext);
                          final exposedTopPadding =
                              safeTopInset + topBarTotalHeight;
                          return MediaQuery(
                            data: pageMedia.copyWith(
                              padding: pageMedia.padding.copyWith(
                                top: math.max(
                                  pageMedia.padding.top,
                                  exposedTopPadding,
                                ),
                              ),
                            ),
                            child: _buildAnimatedCurrentPage(
                              pageContext,
                              topBarZoneHeight: topBarZoneHeight,
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
                overlays: [
                  // 悬浮顶栏：纳入背景捕获与 _LiquidGlassBackdropScope，
                  // 页面内容从玻璃胶囊与标题后方穿过，桌面端仍位于 DesktopTitleBar 下方。
                  Positioned(
                    key: const Key('workspace-top-bar-overlay'),
                    top: desktopTitleBarHeight + safeTopInset,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: _nowPlayingOpen,
                      child: _TopBar(
                        runtime: widget.runtime,
                        route: _current,
                        canPop: _canPop,
                        hasDesktopTitleBar: hasDesktopTitleBar,
                        onBack: _pop,
                        onOpenSearch: () => _push(const SearchRoute()),
                        onOpenSettings: () =>
                            _push(const SettingsRoute()),
                      ),
                    ),
                  ),
                  // 底部唯一常驻悬浮播放条（随全屏播放页展开纯位移退让，避免外层 Opacity SaveLayer）
                  if (!_nowPlayingController.isCompleted)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: AnimatedBuilder(
                        animation: _nowPlayingController,
                        builder: (context, child) {
                          final progress = SlimMotion.easeOut.transform(
                            _nowPlayingController.value,
                          );
                          return IgnorePointer(
                            ignoring: _nowPlayingOpen,
                            child: Transform.translate(
                              offset: Offset(0, progress * 32),
                              child: child,
                            ),
                          );
                        },
                        child: FloatingPlayerBar(
                          runtime: widget.runtime,
                          queueOpen: _queueOpen,
                          enableCoverHero: _nowPlayingController.isDismissed,
                          onToggleQueue: () => _setQueueOpen(!_queueOpen),
                          onOpenNowPlaying: () => _setNowPlayingOpen(true),
                        ),
                      ),
                    ),

                  // 全屏播放页覆盖层（平滑上滑展开 + 跟手下滑收起/回弹）
                  if (!_nowPlayingController.isDismissed)
                    Positioned.fill(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          return GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onVerticalDragUpdate: (d) =>
                                _handleNowPlayingDragUpdate(
                                  d,
                                  constraints.maxHeight,
                                ),
                            onVerticalDragEnd: _handleNowPlayingDragEnd,
                            child: FadeTransition(
                              opacity: _nowPlayingCurve,
                              child: SlideTransition(
                                position: Tween<Offset>(
                                  begin: const Offset(0.0, 0.08),
                                  end: Offset.zero,
                                ).animate(_nowPlayingCurve),
                                child: ScaleTransition(
                                  scale: Tween<double>(
                                    begin: 0.975,
                                    end: 1.0,
                                  ).animate(_nowPlayingCurve),
                                  alignment: Alignment.bottomCenter,
                                  child: NowPlayingPage(
                                    runtime: widget.runtime,
                                    queueOpen: _queueOpen,
                                    desktopChromeStyle: chromeStyle,
                                    onToggleQueue: () =>
                                        _setQueueOpen(!_queueOpen),
                                    onClose: () => _setNowPlayingOpen(false),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),

                  // 悬浮玻璃播放队列抽屉（全局唯一实例，平滑滑入滑出，统一响应 Esc 优先收起）
                  if (!_queueController.isDismissed)
                    QueueDrawer(
                      runtime: widget.runtime,
                      bottomInset: _nowPlayingOpen ? 24 : 88,
                      animation: _queueController,
                      useBackdropTexture: true,
                      onClose: () => _setQueueOpen(false),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Key _routeKey(WorkspaceRoute route) => switch (route) {
    HomeRoute() => const ValueKey('route-home'),
    SearchRoute() => const ValueKey('route-search'),
    SettingsRoute() => const ValueKey('route-settings'),
    DailyDetailRoute() => const ValueKey('route-daily'),
    LocalLibraryRoute() => const ValueKey('route-local-library'),
    NeteasePlaylistDetailRoute(:final playlist) => ValueKey(
      'route-ncm-${playlist.id}',
    ),
    LocalDetailRoute(:final kind, :final groupKey) => ValueKey(
      'route-local-${kind.name}-${groupKey ?? ''}',
    ),
    LocalPlaylistDetailRoute(:final playlistId) => ValueKey(
      'route-local-playlist-$playlistId',
    ),
  };

  Widget _buildAnimatedCurrentPage(
    BuildContext context, {
    required double topBarZoneHeight,
  }) {
    final palette = context.palette;
    final reduced = SlimMotion.reducedMotion(context);
    final underRoute = _transitionUnderRoute;
    final overRoute = _transitionOverRoute;

    if (reduced || !_transitioning || underRoute == null || overRoute == null) {
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.hardEdge,
        children: [
          _buildPageSlot(
            route: _current,
            offset: _restAnimation,
            palette: palette,
            canvasColor: palette.canvas,
            topBarZoneHeight: topBarZoneHeight,
            castLeadingShadow: false,
          ),
        ],
      );
    }

    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.hardEdge,
      children: [
        _buildPageSlot(
          route: underRoute,
          offset: _underPageOffset,
          palette: palette,
          canvasColor: palette.canvas,
          topBarZoneHeight: topBarZoneHeight,
          castLeadingShadow: false,
        ),
        _buildPageSlot(
          route: overRoute,
          offset: _overPageOffset,
          palette: palette,
          canvasColor: palette.canvas,
          topBarZoneHeight: topBarZoneHeight,
          castLeadingShadow: true,
        ),
      ],
    );
  }

  Widget _buildPageSlot({
    required WorkspaceRoute route,
    required Animation<Offset> offset,
    required SlimPalette palette,
    required Color canvasColor,
    required double topBarZoneHeight,
    required bool castLeadingShadow,
  }) {
    return KeyedSubtree(
      key: _routeKey(route),
      child: SlideTransition(
        position: offset,
        child: AnimatedBuilder(
          animation: castLeadingShadow
              ? _pageTransitionController
              : _stillValueAnimation,
          child: ColoredBox(
            color: canvasColor,
            child: _PageAmbientBackdrop(
              runtime: widget.runtime,
              palette: palette,
              topZoneHeight: topBarZoneHeight,
              child: _buildPage(route),
            ),
          ),
          builder: (context, child) {
            if (!castLeadingShadow) {
              return DecoratedBox(
                decoration: const BoxDecoration(),
                child: child,
              );
            }
            final progress = _pageTransitionController.value.clamp(0.0, 1.0);
            final curved = SlimMotion.sheetCurve.transform(progress);
            final factor = math.sin(math.pi * curved).abs();
            final shadowColor = context.palette.shadowColor;
            return DecoratedBox(
              decoration: BoxDecoration(
                boxShadow: factor > 0.001
                    ? [
                        BoxShadow(
                          color: shadowColor.withValues(
                            alpha: (shadowColor.a * factor * 0.85).clamp(
                              0.0,
                              1.0,
                            ),
                          ),
                          offset: const Offset(-4, 0),
                          blurRadius: 18,
                        ),
                      ]
                    : null,
              ),
              child: child,
            );
          },
        ),
      ),
    );
  }

  Widget _buildPage(WorkspaceRoute route) {
    return switch (route) {
      HomeRoute() => HomePage(
        runtime: widget.runtime,
        onNavigate: _push,
      ),
      SearchRoute(:final initialQuery) => SearchPage(
        runtime: widget.runtime,
        initialQuery: initialQuery,
      ),
      SettingsRoute() => SettingsPage(
        runtime: widget.runtime,
        glassMode: widget.glassMode,
        onGlassModeChanged: widget.onGlassModeChanged,
      ),
      LocalLibraryRoute(:final initialTab) => LocalLibraryPage(
        runtime: widget.runtime,
        initialTab: initialTab,
        onNavigate: _push,
      ),
      DailyDetailRoute() ||
      NeteasePlaylistDetailRoute() ||
      LocalDetailRoute() ||
      LocalPlaylistDetailRoute() => CollectionDetailPage(
        runtime: widget.runtime,
        route: route,
        onPop: _pop,
      ),
    };
  }
}

/// 页面顶栏（悬浮于页面之上、纳入液态玻璃背景捕获，桌面端位于独立窗口标题栏下方）：
/// - 主页：左侧主页标题 + 右侧搜索胶囊与头像按钮；
/// - 二级页：左侧返回胶囊 + 当前页标题 + 右侧搜索胶囊与头像按钮。
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.runtime,
    required this.route,
    required this.canPop,
    required this.hasDesktopTitleBar,
    required this.onBack,
    required this.onOpenSearch,
    required this.onOpenSettings,
  });

  static const double _desktopTopPadding = 4.0;
  static const double _mobileTopPadding = 12.0;
  static const double _rowHeight = 44.0;
  static const double _bottomPadding = 10.0;

  /// 顶栏总高度，供工作区向页面注入 `MediaQuery.padding.top` 并与悬浮定位保持单一事实来源。
  static double totalHeight({required bool hasDesktopTitleBar}) {
    final topPad =
        hasDesktopTitleBar ? _desktopTopPadding : _mobileTopPadding;
    return topPad + _rowHeight + _bottomPadding;
  }

  final AppRuntime runtime;
  final WorkspaceRoute route;
  final bool canPop;
  final bool hasDesktopTitleBar;
  final VoidCallback onBack;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final updater = runtime.updateService;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final topPad =
            hasDesktopTitleBar ? _desktopTopPadding : _mobileTopPadding;
        final compact = width < 520;
        final titleShadowColor = palette.isDark
            ? const Color(0x99000000)
            : const Color(0xB3FFFFFF);

        return Padding(
          key: const Key('workspace-top-bar'),
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            topPad,
            horizontalPad,
            _bottomPadding,
          ),
          child: SizedBox(
            height: _rowHeight,
            child: Row(
              children: [
                if (canPop) ...[
                  _TopBarGlassPill(
                    key: const Key('topbar-back-button'),
                    tooltip: '返回 (Esc)',
                    onTap: onBack,
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 14,
                          color: palette.textPrimary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '返回',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: palette.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  // 仅标题视觉悬浮在滚动内容之上，不拦截下方页面的滚动与点按。
                  child: IgnorePointer(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _routeTitle(route),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: (canPop
                                ? Theme.of(context).textTheme.titleMedium
                                : Theme.of(context)
                                    .textTheme
                                    .headlineMedium
                                    ?.copyWith(fontSize: compact ? 22 : 25))
                            ?.copyWith(
                              shadows: [
                                Shadow(
                                  color: titleShadowColor,
                                  blurRadius: 10,
                                ),
                              ],
                            ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                if (updater != null && route is! SettingsRoute)
                  ListenableBuilder(
                    listenable: updater,
                    builder: (context, _) {
                      if (!updater.available || !updater.prompt) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _UpdatePromptPill(
                          version: updater.latestVersion,
                          compact: compact,
                          onOpen: onOpenSettings,
                          onDismiss: updater.dismissPrompt,
                        ),
                      );
                    },
                  ),
                if (route is! SearchRoute) ...[
                  _TopBarGlassPill(
                    key: const Key('topbar-search-pill'),
                    tooltip: '搜索本地与网易云歌曲',
                    onTap: onOpenSearch,
                    height: 38,
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 11 : 14,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.search_rounded,
                          size: 17,
                          color: palette.textSecondary,
                        ),
                        if (!compact) ...[
                          const SizedBox(width: 8),
                          Text(
                            '搜索本地 / 网易云',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.textTertiary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                ListenableBuilder(
                  listenable: runtime.session,
                  builder: (context, _) {
                    final profile = runtime.session.profile;
                    final inSettings = route is SettingsRoute;
                    return _TopBarGlassPill(
                      key: const Key('topbar-avatar-button'),
                      tooltip: profile == null
                          ? '设置（未登录网易云）'
                          : '设置 · ${profile.nickname}',
                      onTap: inSettings ? null : onOpenSettings,
                      height: 38,
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (profile?.avatar != null &&
                              profile!.avatar!.isNotEmpty)
                            CoverArt(
                              source: profile.avatar,
                              size: 28,
                              borderRadius: 14,
                              showBorder: false,
                              placeholderIcon: Icons.person_rounded,
                            )
                          else
                            Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: inSettings
                                    ? palette.accentSoft
                                    : palette.surfaceRaised,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                profile == null
                                    ? Icons.settings_outlined
                                    : Icons.person_rounded,
                                size: 16,
                                color: inSettings
                                    ? palette.accent
                                    : palette.textSecondary,
                              ),
                            ),
                          if (!compact && profile != null) ...[
                            const SizedBox(width: 7),
                            ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: 96,
                              ),
                              child: Text(
                                profile.nickname,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: inSettings
                                      ? palette.accent
                                      : palette.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _routeTitle(WorkspaceRoute route) => switch (route) {
    HomeRoute() => 'SlimMusic',
    DailyDetailRoute() => '每日推荐',
    LocalLibraryRoute() => '本地曲库',
    NeteasePlaylistDetailRoute(:final playlist) => playlist.name,
    LocalDetailRoute(:final initialTitle) => initialTitle ?? '本地音乐',
    LocalPlaylistDetailRoute() => '本地歌单',
    SearchRoute() => '搜索',
    SettingsRoute() => '设置',
  };
}

/// 顶栏悬浮液态玻璃胶囊按钮：
/// 位于 `LiquidGlassBackdropHost.overlays` 与 `_LiquidGlassBackdropScope` 内，
/// 直接复用 `LiquidGlassSurface(variant: pill, elevated: true)` 获得真实背景折射/色散与统一悬浮影。
class _TopBarGlassPill extends StatefulWidget {
  const _TopBarGlassPill({
    super.key,
    required this.onTap,
    required this.child,
    this.tooltip,
    this.height = 38,
    this.padding = const EdgeInsets.symmetric(horizontal: 14),
  });

  final VoidCallback? onTap;
  final Widget child;
  final String? tooltip;
  final double height;
  final EdgeInsetsGeometry padding;

  static const BorderRadius pillBorderRadius = BorderRadius.all(
    Radius.circular(999),
  );

  @override
  State<_TopBarGlassPill> createState() => _TopBarGlassPillState();
}

class _TopBarGlassPillState extends State<_TopBarGlassPill> {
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
            borderRadius: _TopBarGlassPill.pillBorderRadius,
            variant: LiquidGlassVariant.pill,
            elevated: true,
            interactiveLevel: level,
            useBackdropTexture: true,
            child: child!,
          );
        },
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: _TopBarGlassPill.pillBorderRadius,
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

/// 顶栏轻量更新提示胶囊：基于真实液态玻璃承载浅强调色磨砂釉层，点击前往设置页更新或直接关闭。
class _UpdatePromptPill extends StatefulWidget {
  const _UpdatePromptPill({
    required this.version,
    required this.compact,
    required this.onOpen,
    required this.onDismiss,
  });

  final String version;
  final bool compact;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  @override
  State<_UpdatePromptPill> createState() => _UpdatePromptPillState();
}

class _UpdatePromptPillState extends State<_UpdatePromptPill> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final targetInteract = _pressed ? 0.85 : (_hovered ? 0.40 : 0.0);
    final accentGlazeAlpha = palette.isDark ? 0.14 : 0.09;

    return SlimPressable(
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
            key: const Key('topbar-update-pill'),
            borderRadius: const BorderRadius.all(Radius.circular(999)),
            variant: LiquidGlassVariant.pill,
            elevated: true,
            interactiveLevel: level,
            useBackdropTexture: true,
            child: child!,
          );
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.accent.withValues(alpha: accentGlazeAlpha),
            borderRadius: const BorderRadius.all(Radius.circular(999)),
            border: Border.all(
              color: palette.accent.withValues(alpha: 0.30),
              width: 0.8,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SizedBox(
              height: 34,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  InkWell(
                    onTap: widget.onOpen,
                    borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(999),
                    ),
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: 11,
                        right: widget.compact ? 6 : 8,
                        top: 6,
                        bottom: 6,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.system_update_alt_rounded,
                            size: 14,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            widget.compact
                                ? '新版本'
                                : '新版本 v${widget.version}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: palette.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  InkWell(
                    key: const Key('topbar-update-dismiss'),
                    onTap: widget.onDismiss,
                    borderRadius: const BorderRadius.horizontal(
                      right: Radius.circular(999),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 13,
                        color: palette.accent.withValues(alpha: 0.8),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 页面背景环境层：
/// 在不遮挡正文画布的前提下绘制克制的暖陶土/中性环境光晕，
/// 让悬浮在页面上方的顶栏玻璃胶囊、底部播放条与队列抽屉在任何页面都有真实色阶可供折射；
/// 仅监听当前曲目 ID 变化做确定性相位微调，不因播放进度 tick 重建。
class _PageAmbientBackdrop extends StatefulWidget {
  const _PageAmbientBackdrop({
    required this.runtime,
    required this.palette,
    required this.topZoneHeight,
    required this.child,
  });

  final AppRuntime runtime;
  final SlimPalette palette;
  final double topZoneHeight;
  final Widget child;

  @override
  State<_PageAmbientBackdrop> createState() => _PageAmbientBackdropState();
}

class _PageAmbientBackdropState extends State<_PageAmbientBackdrop> {
  String? _trackId;
  int _toneSeed = 0;

  @override
  void initState() {
    super.initState();
    _bindPlayback(widget.runtime);
  }

  @override
  void didUpdateWidget(covariant _PageAmbientBackdrop oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      oldWidget.runtime.playback.removeListener(_onPlaybackChanged);
      _bindPlayback(widget.runtime);
    }
  }

  void _bindPlayback(AppRuntime runtime) {
    _trackId = runtime.playback.state.current?.id;
    _toneSeed = _seedFromTrackId(_trackId);
    runtime.playback.addListener(_onPlaybackChanged);
  }

  void _onPlaybackChanged() {
    final nextId = widget.runtime.playback.state.current?.id;
    if (nextId == _trackId) return;
    _trackId = nextId;
    final nextSeed = _seedFromTrackId(nextId);
    if (nextSeed != _toneSeed && mounted) {
      setState(() => _toneSeed = nextSeed);
    }
  }

  static int _seedFromTrackId(String? trackId) {
    if (trackId == null || trackId.isEmpty) return 0;
    var hash = 2166136261;
    for (final unit in trackId.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    return hash;
  }

  @override
  void dispose() {
    widget.runtime.playback.removeListener(_onPlaybackChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.maybeHighContrastOf(context) ?? false;
    final enabled =
        widget.palette.glassMode != GlassRenderMode.solid && !highContrast;
    return CustomPaint(
      key: const Key('workspace-ambient-backdrop'),
      painter: _WorkspaceAmbientBackdropPainter(
        palette: widget.palette,
        toneSeed: _toneSeed,
        topZoneHeight: widget.topZoneHeight,
        enabled: enabled,
      ),
      child: RepaintBoundary(child: widget.child),
    );
  }
}

/// 工作区克制环境氛围画笔：
/// - 严格保持纯中性灰底 + 暖陶土橙 `#D97757` 体系（无蓝紫渐变、无高饱和花哨图块）；
/// - 在顶栏与底栏背后提供柔和渐变色场，中部保持高纯度中性留白；
/// - 方便玻璃折射带与 7-tap 光谱色散在任意页面（含空列表/纯灰卡片）可见。
class _WorkspaceAmbientBackdropPainter extends CustomPainter {
  const _WorkspaceAmbientBackdropPainter({
    required this.palette,
    required this.toneSeed,
    required this.topZoneHeight,
    required this.enabled,
  });

  final SlimPalette palette;
  final int toneSeed;
  final double topZoneHeight;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size size) {
    if (!enabled || size.width <= 1 || size.height <= 1) return;

    final isDark = palette.isDark;
    final w = size.width;
    final h = size.height;
    final topZone = topZoneHeight.clamp(48.0, math.min(128.0, h * 0.26));

    // 严格限定在暖陶土/杏砂/暖赭中性色域内（零蓝紫），按曲目种子做克制相位微调。
    final anchorTerracotta = Color.lerp(
      palette.accent,
      const Color(0xFFD97757),
      0.55,
    )!;
    final variant = toneSeed & 3;
    final Color warmPrimary;
    final Color warmSecondary;
    final Color warmTertiary;
    switch (variant) {
      case 0:
        warmPrimary = anchorTerracotta;
        warmSecondary = const Color(0xFFE1A173);
        warmTertiary = const Color(0xFFC9876B);
      case 1:
        warmPrimary =
            Color.lerp(anchorTerracotta, const Color(0xFFE08E6D), 0.45)!;
        warmSecondary = const Color(0xFFD9A47E);
        warmTertiary = const Color(0xFFC47D68);
      case 2:
        warmPrimary =
            Color.lerp(anchorTerracotta, const Color(0xFFD48363), 0.45)!;
        warmSecondary = const Color(0xFFE3AD84);
        warmTertiary = const Color(0xFFBC826C);
      default:
        warmPrimary =
            Color.lerp(anchorTerracotta, const Color(0xFFDF8B5E), 0.5)!;
        warmSecondary = const Color(0xFFDAA683);
        warmTertiary = const Color(0xFFC88A72);
    }

    final shiftX = switch (variant) {
      0 => 0.0,
      1 => 0.03,
      2 => -0.025,
      _ => 0.015,
    };

    // 1. 极轻斜向环境洗色：保持画面纯净，同时消除空页大面积死平底。
    final washRect = Offset.zero & size;
    canvas.drawRect(
      washRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            warmPrimary.withValues(alpha: isDark ? 0.085 : 0.055),
            warmSecondary.withValues(alpha: isDark ? 0.025 : 0.018),
            Colors.transparent,
            warmTertiary.withValues(alpha: isDark ? 0.03 : 0.02),
            warmPrimary.withValues(alpha: isDark ? 0.075 : 0.045),
          ],
          stops: const [0.0, 0.22, 0.52, 0.80, 1.0],
        ).createShader(washRect),
    );

    // 2. 顶栏左侧暖陶土环境光晕（主页标题与返回/更新胶囊折射源）。
    _drawRadialGlow(
      canvas,
      size,
      center: Offset(w * (0.14 + shiftX), topZone * 0.42),
      radius: math.max(w * 0.36, 280.0),
      color: warmPrimary,
      peakAlpha: isDark ? 0.24 : 0.19,
      midAlpha: isDark ? 0.10 : 0.075,
    );

    // 3. 顶栏右侧暖砂环境光晕（搜索胶囊与头像胶囊折射源）。
    _drawRadialGlow(
      canvas,
      size,
      center: Offset(w * (0.86 - shiftX), topZone * 0.58),
      radius: math.max(w * 0.32, 260.0),
      color: warmSecondary,
      peakAlpha: isDark ? 0.21 : 0.16,
      midAlpha: isDark ? 0.085 : 0.06,
    );

    // 4. 顶栏区域柔和水平天光带（为顶栏胶囊提供清晰边缘亮度阶跃）。
    final topSheenHeight = math.min(topZone * 1.25, h * 0.26);
    final topSheenRect = Rect.fromLTWH(0, 0, w, topSheenHeight);
    canvas.drawRect(
      topSheenRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.05 : 0.28),
            warmPrimary.withValues(alpha: isDark ? 0.02 : 0.015),
            Colors.transparent,
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(topSheenRect),
    );

    // 5. 底栏左侧光晕（覆盖播放条左侧圆弧与播控组下方）。
    _drawRadialGlow(
      canvas,
      size,
      center: Offset(w * (0.20 + shiftX * 0.6), h - 34),
      radius: math.max(w * 0.36, 280.0),
      color: warmSecondary,
      peakAlpha: isDark ? 0.24 : 0.18,
      midAlpha: isDark ? 0.10 : 0.07,
    );

    // 6. 底栏右侧光晕（覆盖桌面端音量/队列区与移动端下一首下方）。
    _drawRadialGlow(
      canvas,
      size,
      center: Offset(w * (0.82 - shiftX * 0.6), h - 28),
      radius: math.max(w * 0.34, 260.0),
      color: warmPrimary,
      peakAlpha: isDark ? 0.24 : 0.185,
      midAlpha: isDark ? 0.10 : 0.075,
    );

    // 7. 底栏背后横贯长胶囊的暖色地平过渡带（消除底部 112px 平底留白）。
    final bottomBandHeight = math.min(172.0, h * 0.28);
    final bottomBandRect = Rect.fromLTWH(
      0,
      h - bottomBandHeight,
      w,
      bottomBandHeight,
    );
    canvas.drawRect(
      bottomBandRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            warmTertiary.withValues(alpha: isDark ? 0.085 : 0.06),
            warmPrimary.withValues(alpha: isDark ? 0.17 : 0.125),
            anchorTerracotta.withValues(alpha: isDark ? 0.12 : 0.09),
          ],
          stops: const [0.0, 0.42, 0.82, 1.0],
        ).createShader(bottomBandRect),
    );

    final bottomCoreRect = Rect.fromCenter(
      center: Offset(w * 0.5, h - 24),
      width: math.min(w * 0.74, 840.0),
      height: math.min(112.0, h * 0.2),
    );
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = RadialGradient(
          colors: [
            warmPrimary.withValues(alpha: isDark ? 0.16 : 0.11),
            warmSecondary.withValues(alpha: isDark ? 0.06 : 0.04),
            Colors.transparent,
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(bottomCoreRect),
    );
  }

  void _drawRadialGlow(
    Canvas canvas,
    Size size, {
    required Offset center,
    required double radius,
    required Color color,
    required double peakAlpha,
    required double midAlpha,
  }) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: peakAlpha),
            color.withValues(alpha: midAlpha),
            Colors.transparent,
          ],
          stops: const [0.0, 0.48, 1.0],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(covariant _WorkspaceAmbientBackdropPainter oldDelegate) {
    return oldDelegate.enabled != enabled ||
        oldDelegate.toneSeed != toneSeed ||
        (oldDelegate.topZoneHeight - topZoneHeight).abs() > 0.5 ||
        oldDelegate.palette.isDark != palette.isDark ||
        oldDelegate.palette.canvas != palette.canvas ||
        oldDelegate.palette.accent != palette.accent ||
        oldDelegate.palette.accentId != palette.accentId;
  }
}
