import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../playback/playback_core.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/smooth_scroll.dart';

/// 原生实体质感播放队列抽屉（遵循 Apple HIG：大面积内容列表面板不使用液态玻璃，
/// 避免背景折射错位与阅读干扰，确保高对比度清晰可读与 120fps 丝滑开合）：
/// - 桌面宽屏：右侧悬浮圆角面板；
/// - 移动窄屏：底部弹出圆角面板；
/// - 在全屏深色沉浸播放页上打开时，通过 [onDarkBackdrop] 自动适配深色沉浸表面；
/// 支持点击切歌、拖拽排序、单曲移除与清空队列。
class QueueDrawer extends StatefulWidget {
  const QueueDrawer({
    super.key,
    required this.runtime,
    required this.onClose,
    required this.bottomInset,
    this.animation = kAlwaysCompleteAnimation,
    this.onDarkBackdrop = false,
  });

  final AppRuntime runtime;
  final VoidCallback onClose;
  final double bottomInset;
  final Animation<double> animation;

  /// 是否覆盖于全屏沉浸深色播放页之上（为 true 时强制采用深色沉浸表面，避免浅色主题下弹出突兀白块）。
  final bool onDarkBackdrop;

  @override
  State<QueueDrawer> createState() => _QueueDrawerState();
}

class _QueueDrawerState extends State<QueueDrawer> {
  late CurvedAnimation _curved;
  late CurvedAnimation _scrimOpacity;

  @override
  void initState() {
    super.initState();
    _bindCurves(widget.animation);
  }

  @override
  void didUpdateWidget(covariant QueueDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.animation, widget.animation)) {
      _curved.dispose();
      _scrimOpacity.dispose();
      _bindCurves(widget.animation);
    }
  }

  void _bindCurves(Animation<double> parent) {
    _curved = CurvedAnimation(
      parent: parent,
      curve: SlimMotion.sheetCurve,
      reverseCurve: SlimMotion.exitCurve,
    );
    _scrimOpacity = CurvedAnimation(
      parent: parent,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
  }

  @override
  void dispose() {
    _curved.dispose();
    _scrimOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final useDarkSurface = widget.onDarkBackdrop || palette.isDark;
    final surfaceColor = widget.onDarkBackdrop
        ? const Color(0xFF1E1E24)
        : (palette.isDark ? const Color(0xFF232326) : const Color(0xFFF9F9FB));
    final borderColor = useDarkSurface
        ? Colors.white.withValues(alpha: 0.11)
        : Colors.black.withValues(alpha: 0.08);
    final shadows = useDarkSurface
        ? <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.48),
              blurRadius: 36,
              spreadRadius: -4,
              offset: const Offset(0, 14),
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.24),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ]
        : const <BoxShadow>[
            BoxShadow(
              color: Color(0x22191923),
              blurRadius: 32,
              spreadRadius: -4,
              offset: Offset(0, 12),
            ),
            BoxShadow(
              color: Color(0x12191923),
              blurRadius: 8,
              offset: Offset(0, 2),
            ),
          ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 720;
        final panelWidth = isDesktop
            ? math.min(368.0, constraints.maxWidth - 32)
            : constraints.maxWidth - 16;
        final panelHeight = isDesktop
            ? math.min(
                540.0,
                math.max(260.0, constraints.maxHeight - widget.bottomInset - 88),
              )
            : math.min(440.0, constraints.maxHeight * 0.68);
        final beginOffset = isDesktop
            ? const Offset(0.10, 0.0)
            : const Offset(0.0, 0.14);

        return Stack(
          children: [
            // 点击空白遮罩收起抽屉
            Positioned.fill(
              child: FadeTransition(
                opacity: _scrimOpacity,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onClose,
                  child: ColoredBox(
                    color: Colors.black.withValues(
                      alpha: useDarkSurface ? 0.40 : 0.22,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: isDesktop ? 16 : 8,
              left: isDesktop ? null : 8,
              bottom: widget.bottomInset,
              child: FadeTransition(
                opacity: _curved,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: beginOffset,
                    end: Offset.zero,
                  ).animate(_curved),
                  child: RepaintBoundary(
                    child: SizedBox(
                      key: const Key('queue-drawer-panel'),
                      width: panelWidth,
                      height: panelHeight,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: surfaceColor,
                          borderRadius: const BorderRadius.all(
                            Radius.circular(20),
                          ),
                          border: Border.all(color: borderColor, width: 1.0),
                          boxShadow: shadows,
                        ),
                        child: ClipRRect(
                          borderRadius: const BorderRadius.all(
                            Radius.circular(20),
                          ),
                          child: Material(
                            type: MaterialType.transparency,
                            child: _QueueDrawerBody(
                              runtime: widget.runtime,
                              onClose: widget.onClose,
                              useDarkSurface: useDarkSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _QueueDrawerBody extends StatelessWidget {
  const _QueueDrawerBody({
    required this.runtime,
    required this.onClose,
    required this.useDarkSurface,
  });

  final AppRuntime runtime;
  final VoidCallback onClose;
  final bool useDarkSurface;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final textPrimary =
        useDarkSurface ? const Color(0xFFF3F3F6) : palette.textPrimary;
    final textSecondary = useDarkSurface
        ? Colors.white.withValues(alpha: 0.66)
        : palette.textSecondary;
    final textTertiary = useDarkSurface
        ? Colors.white.withValues(alpha: 0.44)
        : palette.textTertiary;
    final dividerColor = useDarkSurface
        ? Colors.white.withValues(alpha: 0.08)
        : palette.borderSubtle;
    final activeRowBg = useDarkSurface
        ? palette.accent.withValues(alpha: 0.16)
        : palette.accentSoft;

    return ListenableBuilder(
      listenable: runtime.playback,
      builder: (context, _) {
        final playback = runtime.playback.state;
        final ordered = <Track>[
          for (final qi in playback.order)
            if (qi >= 0 && qi < playback.queue.length) playback.queue[qi],
        ];

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
              child: Row(
                children: [
                  Text(
                    '播放队列',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${ordered.length} 首',
                    style: TextStyle(
                      fontSize: 12,
                      color: textTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  if (ordered.isNotEmpty)
                    TextButton(
                      onPressed: () => runtime.playback.playList(const []),
                      child: const Text('清空'),
                    ),
                  IconButton(
                    tooltip: '关闭队列',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: textSecondary,
                    ),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: dividerColor),
            Expanded(
              child: ordered.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.queue_music_rounded,
                            size: 34,
                            color: textTertiary,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '当前播放队列为空',
                            style: TextStyle(
                              fontSize: 13.5,
                              color: textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                  : SlimSmoothScrollBuilder(
                      builder: (context, queueScrollController) =>
                          ReorderableListView.builder(
                        scrollController: queueScrollController,
                        buildDefaultDragHandles: false,
                        itemExtent: 56,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        itemCount: ordered.length,
                        onReorderItem: (oldIndex, newIndex) {
                          runtime.playback.moveQueueTrack(oldIndex, newIndex);
                        },
                        itemBuilder: (context, index) {
                          final track = ordered[index];
                          final isCurrent = index == playback.pos;
                          final artist = track.artists.isEmpty
                              ? '未知歌手'
                              : track.artists.join(' / ');
                          return Material(
                            key: ValueKey('queue-$index-${track.id}'),
                            color: isCurrent
                                ? activeRowBg
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(10),
                            child: InkWell(
                              onTap: () =>
                                  runtime.playback.playQueueIndex(index),
                              borderRadius: BorderRadius.circular(10),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    ReorderableDragStartListener(
                                      index: index,
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.only(right: 6),
                                        child: Icon(
                                          Icons.drag_indicator_rounded,
                                          size: 16,
                                          color: textTertiary,
                                        ),
                                      ),
                                    ),
                                    CoverArt(
                                      source: track.cover,
                                      size: 36,
                                      borderRadius: 6,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            track.title.isEmpty
                                                ? '未命名曲目'
                                                : track.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w600
                                                  : FontWeight.w500,
                                              color: isCurrent
                                                  ? palette.accent
                                                  : textPrimary,
                                            ),
                                          ),
                                          const SizedBox(height: 1.5),
                                          Text(
                                            artist,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (track.durationMs > 0)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          left: 6,
                                          right: 2,
                                        ),
                                        child: Text(
                                          formatTime(
                                            Duration(
                                              milliseconds: track.durationMs,
                                            ),
                                          ),
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: textTertiary,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                      ),
                                    IconButton(
                                      tooltip: '移出队列',
                                      visualDensity: VisualDensity.compact,
                                      iconSize: 16,
                                      onPressed: () => runtime.playback
                                          .removeQueueTrack(index),
                                      icon: Icon(
                                        Icons.close_rounded,
                                        color: textTertiary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}
