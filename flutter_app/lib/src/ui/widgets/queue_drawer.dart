import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../playback/playback_core.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/liquid_glass_surface.dart';
import '../../widgets/smooth_scroll.dart';

/// 悬浮 Liquid Glass 播放队列抽屉：
/// - 桌面宽屏：右侧悬浮圆角玻璃面板；
/// - 移动窄屏：底部弹出圆角玻璃面板；
/// 支持点击切歌、拖拽排序、单曲移除与清空队列。
class QueueDrawer extends StatefulWidget {
  const QueueDrawer({
    super.key,
    required this.runtime,
    required this.onClose,
    required this.bottomInset,
    this.animation = kAlwaysCompleteAnimation,
    this.useBackdropTexture = true,
  });

  final AppRuntime runtime;
  final VoidCallback onClose;
  final double bottomInset;
  final Animation<double> animation;
  final bool useBackdropTexture;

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
            ? const Offset(0.12, 0.0)
            : const Offset(0.0, 0.16);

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
                      alpha: context.palette.isDark ? 0.36 : 0.20,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: isDesktop ? 16 : 8,
              left: isDesktop ? null : 8,
              bottom: widget.bottomInset,
              // 仅对玻璃面板本体做纯位移滑入（Transform/Translate 不产生 SaveLayer），
              // 避免外层 FadeTransition/ScaleTransition 产生嵌套 SaveLayer 破坏 Impeller
              // 局部坐标（impellerDesync）或在 opacity<1 时整块发灰。
              // 内容淡入移到 LiquidGlassSurface 内部，保持玻璃本体留在根 pass。
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: beginOffset,
                  end: Offset.zero,
                ).animate(_curved),
                child: SizedBox(
                  key: const Key('queue-drawer-panel'),
                  width: panelWidth,
                  height: panelHeight,
                  child: LiquidGlassSurface(
                    borderRadius: const BorderRadius.all(
                      Radius.circular(20),
                    ),
                    variant: LiquidGlassVariant.panel,
                    elevated: true,
                    // bevel 由 GlassRecipe(panel) 统一给出，避免硬编码过宽斜面带。
                    useBackdropTexture: widget.useBackdropTexture,
                    child: _QueueDrawerReadabilityVeil(
                      child: RepaintBoundary(
                        child: FadeTransition(
                          opacity: _curved,
                          child: _QueueDrawerBody(
                            runtime: widget.runtime,
                            onClose: widget.onClose,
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

/// 抽屉玻璃内部极轻可读性对比层（位于面板着色器之上、列表内容之下）：
/// 在保留圆角边缘折射与镜面高光的同时降低底层高对比封面/文字穿透，确保队列行清晰可读。
class _QueueDrawerReadabilityVeil extends StatelessWidget {
  const _QueueDrawerReadabilityVeil({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final isDark = context.palette.isDark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: isDark
              ? const <Color>[
                  Color(0x28000000),
                  Color(0x1E000000),
                  Color(0x24000000),
                ]
              : const <Color>[
                  Color(0x2EFFFFFF),
                  Color(0x22FFFFFF),
                  Color(0x28FFFFFF),
                ],
          stops: const <double>[0.0, 0.48, 1.0],
        ),
      ),
      child: child,
    );
  }
}

class _QueueDrawerBody extends StatelessWidget {
  const _QueueDrawerBody({
    required this.runtime,
    required this.onClose,
  });

  final AppRuntime runtime;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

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
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${ordered.length} 首',
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.textTertiary,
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
                      color: palette.textSecondary,
                    ),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: palette.borderSubtle),
            Expanded(
              child: ordered.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.queue_music_rounded,
                            size: 34,
                            color: palette.textTertiary,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            '当前播放队列为空',
                            style: TextStyle(
                              fontSize: 13.5,
                              color: palette.textSecondary,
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
                              ? palette.accentSoft
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            onTap: () => runtime.playback.playQueueIndex(index),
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
                                      padding: const EdgeInsets.only(right: 6),
                                      child: Icon(
                                        Icons.drag_indicator_rounded,
                                        size: 16,
                                        color: palette.textTertiary,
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
                                                : palette.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 1.5),
                                        Text(
                                          artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: palette.textSecondary,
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
                                          color: palette.textTertiary,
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
                                    onPressed: () =>
                                        runtime.playback.removeQueueTrack(index),
                                    icon: Icon(
                                      Icons.close_rounded,
                                      color: palette.textTertiary,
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
