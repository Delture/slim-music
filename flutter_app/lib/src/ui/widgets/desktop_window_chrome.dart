import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../platform/desktop_bridge.dart';
import '../../theme/slim_theme.dart';

/// 桌面窗口宿主外观类型：区分 macOS 透明标题栏（左侧红绿灯留白）与
/// Windows 无边框标题栏（右侧最小化/最大化/关闭按钮）。
enum DesktopChromeStyle { none, macos, windows }

/// 解析当前生效的桌面窗口装饰风格；仅存在 [DesktopBridge] 时启用，
/// 便于在测试或移动端保持纯净布局。
DesktopChromeStyle resolveDesktopChromeStyle({
  required DesktopBridge? desktopBridge,
  DesktopChromeStyle? override,
}) {
  if (override != null) return override;
  if (desktopBridge == null) return DesktopChromeStyle.none;
  return switch (defaultTargetPlatform) {
    TargetPlatform.macOS => DesktopChromeStyle.macos,
    TargetPlatform.windows => DesktopChromeStyle.windows,
    _ => DesktopChromeStyle.none,
  };
}

/// 桌面顶栏拖拽区：左键按下触发原生窗口拖动，双击切换最大化/还原。
class DesktopDragArea extends StatelessWidget {
  const DesktopDragArea({
    super.key,
    required this.desktopBridge,
    required this.child,
  });

  final DesktopBridge? desktopBridge;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bridge = desktopBridge;
    if (bridge == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => unawaited(
        bridge.startDragging().catchError((Object _) {}),
      ),
      onDoubleTap: () => unawaited(
        bridge.toggleMaximize().catchError((Object _) {}),
      ),
      child: child,
    );
  }
}

/// Windows 无边框窗口右上角克制原生控制按钮组（最小化 / 最大化还原 / 关闭隐藏到托盘）。
class WindowsWindowButtons extends StatefulWidget {
  const WindowsWindowButtons({
    super.key,
    required this.desktopBridge,
  });

  final DesktopBridge desktopBridge;

  @override
  State<WindowsWindowButtons> createState() => _WindowsWindowButtonsState();
}

class _WindowsWindowButtonsState extends State<WindowsWindowButtons> {
  StreamSubscription<bool>? _maxSub;
  bool _maximized = false;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(covariant WindowsWindowButtons oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.desktopBridge, widget.desktopBridge)) {
      unawaited(_maxSub?.cancel());
      _bind();
    }
  }

  void _bind() {
    _maxSub = widget.desktopBridge.maximizedChanges.listen((value) {
      if (!mounted || _maximized == value) return;
      setState(() => _maximized = value);
    });
    unawaited(
      widget.desktopBridge.isMaximized().then((value) {
        if (!mounted || _maximized == value) return;
        setState(() => _maximized = value);
      }).catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    unawaited(_maxSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      key: const Key('windows-window-buttons'),
      mainAxisSize: MainAxisSize.min,
      children: [
        _WinCaptionButton(
          key: const Key('win-btn-minimize'),
          tooltip: '最小化',
          icon: Icons.remove_rounded,
          iconSize: 16,
          foreground: palette.textSecondary,
          hoverForeground: palette.textPrimary,
          hoverBackground: palette.surfaceRaised.withValues(alpha: 0.72),
          onTap: () => unawaited(
            widget.desktopBridge.minimize().catchError((Object _) {}),
          ),
        ),
        const SizedBox(width: 2),
        _WinCaptionButton(
          key: const Key('win-btn-maximize'),
          tooltip: _maximized ? '向下还原' : '最大化',
          icon: _maximized
              ? Icons.filter_none_rounded
              : Icons.crop_square_rounded,
          iconSize: _maximized ? 13 : 15,
          foreground: palette.textSecondary,
          hoverForeground: palette.textPrimary,
          hoverBackground: palette.surfaceRaised.withValues(alpha: 0.72),
          onTap: () => unawaited(
            widget.desktopBridge.toggleMaximize().catchError((Object _) {}),
          ),
        ),
        const SizedBox(width: 2),
        _WinCaptionButton(
          key: const Key('win-btn-close'),
          tooltip: '隐藏到托盘',
          icon: Icons.close_rounded,
          iconSize: 16,
          foreground: palette.textSecondary,
          hoverForeground: Colors.white,
          hoverBackground: const Color(0xFFC42B1C),
          onTap: () => unawaited(
            widget.desktopBridge.hideToTray().catchError((Object _) {}),
          ),
        ),
      ],
    );
  }
}

class _WinCaptionButton extends StatefulWidget {
  const _WinCaptionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.foreground,
    required this.hoverForeground,
    required this.hoverBackground,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final Color foreground;
  final Color hoverForeground;
  final Color hoverBackground;
  final VoidCallback onTap;

  @override
  State<_WinCaptionButton> createState() => _WinCaptionButtonState();
}

class _WinCaptionButtonState extends State<_WinCaptionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            width: 34,
            height: 28,
            decoration: BoxDecoration(
              color: _hovered ? widget.hoverBackground : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hovered ? widget.hoverForeground : widget.foreground,
            ),
          ),
        ),
      ),
    );
  }
}
