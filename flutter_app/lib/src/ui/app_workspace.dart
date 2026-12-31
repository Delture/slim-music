import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../bootstrap.dart';
import '../theme/slim_theme.dart';
import '../widgets/cover_art.dart';
import '../widgets/liquid_glass_surface.dart';
import 'pages/collection_detail_page.dart';
import 'pages/home_page.dart';
import 'pages/now_playing_page.dart';
import 'pages/search_page.dart';
import 'pages/settings_page.dart';
import 'widgets/floating_player_bar.dart';
import 'widgets/queue_drawer.dart';
import 'workspace_route.dart';

/// 桌面与移动同构工作区壳层：
/// - 取消桌面侧边栏与移动底部 TabBar；
/// - 轻量浮动顶栏（主页标题/返回胶囊 + 紧凑搜索胶囊 + 用户头像按钮）；
/// - 底部唯一常驻 Liquid Glass 悬浮播放条；
/// - 支持 Esc / 鼠标侧键返回、Space 播放暂停、悬浮队列抽屉与全屏播放页。
class SlimMusicWorkspace extends StatefulWidget {
  const SlimMusicWorkspace({
    super.key,
    required this.runtime,
    required this.glassMode,
    required this.onGlassModeChanged,
  });

  final AppRuntime runtime;
  final GlassRenderMode glassMode;
  final ValueChanged<GlassRenderMode> onGlassModeChanged;

  @override
  State<SlimMusicWorkspace> createState() => _SlimMusicWorkspaceState();
}

class _SlimMusicWorkspaceState extends State<SlimMusicWorkspace> {
  final List<WorkspaceRoute> _stack = [const HomeRoute()];
  bool _queueOpen = false;
  bool _nowPlayingOpen = false;

  WorkspaceRoute get _current => _stack.last;
  bool get _canPop => _stack.length > 1;

  void _push(WorkspaceRoute route) {
    setState(() {
      if (route is SearchRoute && _current is SearchRoute) return;
      if (route is SettingsRoute && _current is SettingsRoute) return;
      _stack.add(route);
    });
  }

  void _pop() {
    if (!_canPop) return;
    setState(() {
      _stack.removeLast();
    });
  }

  void _handleBackAction() {
    if (_queueOpen) {
      setState(() => _queueOpen = false);
      return;
    }
    if (_nowPlayingOpen) {
      setState(() => _nowPlayingOpen = false);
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
              body: Stack(
                children: [
                  SafeArea(
                    bottom: false,
                    child: Column(
                      children: [
                        _TopBar(
                          runtime: widget.runtime,
                          route: _current,
                          canPop: _canPop,
                          onBack: _pop,
                          onOpenSearch: () => _push(const SearchRoute()),
                          onOpenSettings: () => _push(const SettingsRoute()),
                        ),
                        Expanded(
                          child: _buildCurrentPage(),
                        ),
                      ],
                    ),
                  ),

                  // 底部唯一常驻悬浮播放条
                  if (!_nowPlayingOpen)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: FloatingPlayerBar(
                        runtime: widget.runtime,
                        queueOpen: _queueOpen,
                        onToggleQueue: () =>
                            setState(() => _queueOpen = !_queueOpen),
                        onOpenNowPlaying: () => setState(() {
                          _queueOpen = false;
                          _nowPlayingOpen = true;
                        }),
                      ),
                    ),

                  // 全屏播放页覆盖层
                  if (_nowPlayingOpen)
                    Positioned.fill(
                      child: NowPlayingPage(
                        runtime: widget.runtime,
                        queueOpen: _queueOpen,
                        onToggleQueue: () =>
                            setState(() => _queueOpen = !_queueOpen),
                        onClose: () => setState(() {
                          _queueOpen = false;
                          _nowPlayingOpen = false;
                        }),
                      ),
                    ),

                  // 悬浮玻璃播放队列抽屉（全局唯一实例，统一响应 Esc 优先收起）
                  if (_queueOpen)
                    QueueDrawer(
                      runtime: widget.runtime,
                      bottomInset: _nowPlayingOpen ? 20 : 84,
                      onClose: () => setState(() => _queueOpen = false),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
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

/// 顶栏（轻量浮动 / 通栏）：
/// - 主页：左侧主页标题 + 右侧搜索胶囊与头像按钮；
/// - 二级页：左侧返回胶囊 + 当前页标题 + 右侧搜索胶囊与头像按钮。
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.runtime,
    required this.route,
    required this.canPop,
    required this.onBack,
    required this.onOpenSearch,
    required this.onOpenSettings,
  });

  final AppRuntime runtime;
  final WorkspaceRoute route;
  final bool canPop;
  final VoidCallback onBack;
  final VoidCallback onOpenSearch;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final compact = width < 520;

        return Padding(
          padding: EdgeInsets.fromLTRB(horizontalPad, 12, horizontalPad, 10),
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
                  child: Text(
                    _routeTitle(route),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: canPop
                        ? Theme.of(context).textTheme.titleMedium
                        : Theme.of(context).textTheme.headlineMedium?.copyWith(
                            fontSize: compact ? 22 : 25,
                          ),
                  ),
                ),
                const SizedBox(width: 12),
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
                              constraints: const BoxConstraints(maxWidth: 96),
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
    NeteasePlaylistDetailRoute(:final playlist) => playlist.name,
    LocalDetailRoute(:final initialTitle) => initialTitle ?? '本地音乐',
    LocalPlaylistDetailRoute() => '本地歌单',
    SearchRoute() => '搜索',
    SettingsRoute() => '设置',
  };
}
