import 'dart:async';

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
  bool _navForward = true;
  bool _queueOpen = false;
  bool _nowPlayingOpen = false;
  Timer? _silentUpdateTimer;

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

  @override
  void dispose() {
    _silentUpdateTimer?.cancel();
    _silentUpdateTimer = null;
    _nowPlayingController.removeStatusListener(_onOverlayStatusChanged);
    _queueController.removeStatusListener(_onOverlayStatusChanged);
    _nowPlayingCurve.dispose();
    _nowPlayingController.dispose();
    _queueController.dispose();
    super.dispose();
  }

  void _setNowPlayingOpen(bool open) {
    if (_nowPlayingOpen == open) return;
    setState(() {
      _queueOpen = false;
      _nowPlayingOpen = open;
    });
    _animateOverlay(_queueController, false);
    _animateOverlay(_nowPlayingController, open);
  }

  void _setQueueOpen(bool open) {
    if (_queueOpen == open) return;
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
    setState(() {
      if (route is SearchRoute && _current is SearchRoute) return;
      if (route is SettingsRoute && _current is SettingsRoute) return;
      _navForward = true;
      _stack.add(route);
    });
  }

  void _pop() {
    if (!_canPop) return;
    setState(() {
      _navForward = false;
      _stack.removeLast();
    });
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
    final hasInAppBack = _queueOpen || _nowPlayingOpen || _canPop;
    final androidBridge = widget.runtime.androidBridge;
    final chromeStyle = resolveDesktopChromeStyle(
      desktopBridge: widget.runtime.desktopBridge,
      override: widget.desktopChromeOverride,
    );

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
          autofocus: true,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (event) {
              if ((event.buttons & kBackMouseButton) != 0) {
                _handleBackAction();
              }
            },
            child: Scaffold(
              backgroundColor: palette.canvas,
              body: LiquidGlassBackdropHost(
                refreshSignal: (
                  _routeKey(_current),
                  palette.isDark,
                  palette.accentId,
                  palette.glassMode,
                  _nowPlayingOpen,
                  _queueOpen,
                ),
                refreshListenable: _backdropRefreshListenable,
                backdrop: Column(
                  children: [
                    // 桌面端独立顶部窗口标题栏（34px），页面顶栏与内容位于其下方独立排版
                    DesktopTitleBar(
                      chromeStyle: chromeStyle,
                      desktopBridge: widget.runtime.desktopBridge,
                    ),
                    Expanded(
                      child: SafeArea(
                        top: chromeStyle == DesktopChromeStyle.none,
                        bottom: false,
                        child: Column(
                          children: [
                            _TopBar(
                              runtime: widget.runtime,
                              route: _current,
                              canPop: _canPop,
                              hasDesktopTitleBar:
                                  chromeStyle != DesktopChromeStyle.none,
                              onBack: _pop,
                              onOpenSearch: () => _push(const SearchRoute()),
                              onOpenSettings: () =>
                                  _push(const SettingsRoute()),
                            ),
                            Expanded(
                              child: _buildAnimatedCurrentPage(context),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                overlays: [
                  // 底部唯一常驻悬浮播放条（随全屏播放页展开平滑退让）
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
                            child: Opacity(
                              opacity: (1.0 - progress).clamp(0.0, 1.0),
                              child: Transform.translate(
                                offset: Offset(0, progress * 24),
                                child: child,
                              ),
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
                      useBackdropTexture: !_nowPlayingOpen,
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

  Widget _buildAnimatedCurrentPage(BuildContext context) {
    final currentKey = _routeKey(_current);
    final reduced = SlimMotion.reducedMotion(context);
    final page = KeyedSubtree(key: currentKey, child: _buildCurrentPage());
    if (reduced) return page;

    return AnimatedSwitcher(
      duration: SlimMotion.standard,
      reverseDuration: SlimMotion.exit,
      switchInCurve: SlimMotion.easeOut,
      switchOutCurve: SlimMotion.exitCurve,
      layoutBuilder: (currentChild, previousChildren) {
        return Stack(
          fit: StackFit.expand,
          children: [
            ...previousChildren,
            ?currentChild,
          ],
        );
      },
      transitionBuilder: (child, animation) {
        final isEntering = child.key == currentKey;
        final beginOffset = isEntering
            ? Offset(_navForward ? 0.035 : -0.025, 0)
            : Offset(_navForward ? -0.02 : 0.025, 0);
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: beginOffset,
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: page,
    );
  }

  Widget _buildCurrentPage() {
    final route = _current;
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

/// 页面顶栏（位于独立桌面窗口标题栏下方）：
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
        final topPad = hasDesktopTitleBar ? 4.0 : 12.0;
        final compact = width < 520;

        return Padding(
          key: const Key('workspace-top-bar'),
          padding: EdgeInsets.fromLTRB(horizontalPad, topPad, horizontalPad, 10),
          child: SizedBox(
            height: 44,
            child: Row(
              children: [
                if (canPop) ...[
                  LiquidGlassPillButton(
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
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _routeTitle(route),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: canPop
                          ? Theme.of(context).textTheme.titleMedium
                          : Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(fontSize: compact ? 22 : 25),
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
                  LiquidGlassPillButton(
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
                    return LiquidGlassPillButton(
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

/// 顶栏轻量更新提示胶囊：发现新版本时克制提示，点击前往设置页更新或直接关闭。
class _UpdatePromptPill extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SlimPressable(
      pressedScale: 0.96,
      child: Material(
        key: const Key('topbar-update-pill'),
        color: palette.accentSoft,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 34,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: palette.accent.withValues(alpha: 0.32),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: onOpen,
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(999),
                ),
                child: Padding(
                  padding: EdgeInsets.only(
                    left: 11,
                    right: compact ? 6 : 8,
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
                        compact ? '新版本' : '新版本 v$version',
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
                onTap: onDismiss,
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
    );
  }
}
