import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../playback/playback_core.dart';
import '../../playback/playback_state.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/liquid_glass_surface.dart';

/// 底部唯一常驻悬浮播放条：
/// - 桌面端（>= 720px）：选项二紧凑均衡三段式 Liquid Glass 胶囊（680–760px × 56px）；
/// - 移动端（< 720px）：单条迷你悬浮播放条（封面 + 歌名/歌手 + 播放暂停/下一首 + 底部细进度线）。
class FloatingPlayerBar extends StatefulWidget {
  const FloatingPlayerBar({
    super.key,
    required this.runtime,
    required this.queueOpen,
    required this.onToggleQueue,
    required this.onOpenNowPlaying,
    this.enableCoverHero = true,
  });

  final AppRuntime runtime;
  final bool queueOpen;
  final VoidCallback onToggleQueue;
  final VoidCallback onOpenNowPlaying;
  final bool enableCoverHero;

  @override
  State<FloatingPlayerBar> createState() => _FloatingPlayerBarState();
}

class _FloatingPlayerBarState extends State<FloatingPlayerBar> {
  double? _draggingProgress;
  double _lastNonZeroVolume = 0.8;

  void _commitSeek(PlaybackState playback, double ratio) {
    final totalMs = playback.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final target = Duration(
      milliseconds: (totalMs * ratio.clamp(0.0, 1.0)).round(),
    );
    unawaited(widget.runtime.playback.seek(target));
  }

  void _toggleMute(PlaybackState playback) {
    if (playback.volume > 0.001) {
      _lastNonZeroVolume = playback.volume;
      unawaited(widget.runtime.playback.setVolume(0.0));
    } else {
      final restore = _lastNonZeroVolume > 0.05 ? _lastNonZeroVolume : 0.8;
      unawaited(widget.runtime.playback.setVolume(restore));
    }
  }

  Future<void> _toggleLike(Track track) async {
    final ncmId = track.ncmId;
    if (track.source != TrackSource.netease || ncmId == null) return;
    try {
      await widget.runtime.session.toggleLike(ncmId);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('操作失败：$error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge([
      widget.runtime.playback,
      widget.runtime.session,
    ]);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final isDesktop = maxWidth >= 720;

        return ListenableBuilder(
          listenable: listenable,
          builder: (context, _) {
            final playback = widget.runtime.playback.state;
            final session = widget.runtime.session.state;
            final track = playback.current;
            final liked = track != null &&
                track.source == TrackSource.netease &&
                session.isLiked(track.ncmId);

            if (isDesktop) {
              return _buildDesktopCapsule(
                context: context,
                maxWidth: maxWidth,
                playback: playback,
                track: track,
                liked: liked,
              );
            }
            return _buildMobileMiniBar(
              context: context,
              playback: playback,
              track: track,
            );
          },
        );
      },
    );
  }

  Widget _buildDesktopCapsule({
    required BuildContext context,
    required double maxWidth,
    required PlaybackState playback,
    required Track? track,
    required bool liked,
  }) {
    final palette = context.palette;
    final hasQueue = playback.queue.isNotEmpty;
    final capsuleWidth = (maxWidth - 32).clamp(580.0, 756.0);
    final showInlineVolumeSlider = capsuleWidth >= 700;

    final durationMs = playback.duration.inMilliseconds;
    final positionMs = playback.position.inMilliseconds;
    final rawProgress = durationMs > 0
        ? (positionMs / durationMs).clamp(0.0, 1.0)
        : 0.0;
    final displayProgress = _draggingProgress ?? rawProgress;
    final displayPos = _draggingProgress != null && durationMs > 0
        ? Duration(milliseconds: (durationMs * _draggingProgress!).round())
        : playback.position;

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: SizedBox(
          key: const Key('desktop-player-capsule'),
          width: capsuleWidth,
          height: 56,
          child: LiquidGlassSurface(
            borderRadius: const BorderRadius.all(Radius.circular(999)),
            bevel: 16,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Material(
              type: MaterialType.transparency,
              child: Row(
                children: [
                // 左段：播控按钮组（随机 / 上一首 / 播放暂停 / 下一首 / 循环）
                _BarIconButton(
                  tooltip: playback.shuffle ? '关闭随机播放' : '随机播放',
                  icon: Icons.shuffle_rounded,
                  size: 16,
                  active: playback.shuffle,
                  onPressed: widget.runtime.playback.toggleShuffle,
                ),
                _BarIconButton(
                  tooltip: '上一首',
                  icon: Icons.skip_previous_rounded,
                  size: 20,
                  onPressed: hasQueue ? widget.runtime.playback.prev : null,
                ),
                _PlayPauseButton(
                  playing: playback.playing,
                  loading: playback.loading || playback.buffering,
                  enabled: hasQueue,
                  onPressed: hasQueue
                      ? () => unawaited(widget.runtime.playback.togglePlay())
                      : null,
                ),
                _BarIconButton(
                  tooltip: '下一首',
                  icon: Icons.skip_next_rounded,
                  size: 20,
                  onPressed: hasQueue
                      ? () => widget.runtime.playback.next()
                      : null,
                ),
                _BarIconButton(
                  tooltip: _repeatTooltip(playback.repeat),
                  icon: playback.repeat == RepeatMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  size: 16,
                  active: playback.repeat != RepeatMode.off,
                  onPressed: widget.runtime.playback.cycleRepeat,
                ),

                const SizedBox(width: 12),

                // 中段：居中圆角封面 + 单行歌名/歌手 + 紧凑进度条
                Expanded(
                  child: Row(
                    children: [
                      Tooltip(
                        message: track == null ? '播放详情' : '展开全屏播放页',
                        child: InkWell(
                          onTap: track == null ? null : widget.onOpenNowPlaying,
                          borderRadius: BorderRadius.circular(8),
                          child: CoverArt(
                            source: track?.cover,
                            size: 38,
                            borderRadius: 7,
                            heroTag: widget.enableCoverHero && track != null
                                ? 'np-cover-${track.id}'
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            InkWell(
                              onTap:
                                  track == null ? null : widget.onOpenNowPlaying,
                              borderRadius: BorderRadius.circular(4),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _trackHeadline(track),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: track == null
                                            ? palette.textTertiary
                                            : palette.textPrimary,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    '${formatTime(displayPos)} / ${formatTime(playback.duration)}',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: palette.textTertiary,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 5),
                            if (playback.error.isNotEmpty)
                              Text(
                                playback.error,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              )
                            else
                              _CompactSeekBar(
                                value: displayProgress,
                                enabled: hasQueue && durationMs > 0,
                                onChangeStart: (v) =>
                                    setState(() => _draggingProgress = v),
                                onChanged: (v) =>
                                    setState(() => _draggingProgress = v),
                                onChangeEnd: (v) {
                                  setState(() => _draggingProgress = null);
                                  _commitSeek(playback, v);
                                },
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(width: 10),

                // 右段：红心 + 播放队列 + 音量控制
                _BarIconButton(
                  tooltip: track?.source == TrackSource.netease
                      ? (liked ? '取消喜欢' : '喜欢')
                      : '仅网易云曲目支持红心',
                  icon: liked
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  size: 17,
                  active: liked,
                  onPressed: track != null &&
                          track.source == TrackSource.netease &&
                          track.ncmId != null
                      ? () => unawaited(_toggleLike(track))
                      : null,
                ),
                _BarIconButton(
                  tooltip: widget.queueOpen ? '收起播放队列' : '播放队列',
                  icon: Icons.queue_music_rounded,
                  size: 18,
                  active: widget.queueOpen,
                  onPressed: widget.onToggleQueue,
                ),
                _BarIconButton(
                  tooltip: playback.volume <= 0.001 ? '取消静音' : '静音',
                  icon: _volumeIcon(playback.volume),
                  size: 17,
                  onPressed: () => _toggleMute(playback),
                ),
                if (showInlineVolumeSlider)
                  SizedBox(
                    width: 66,
                    child: SliderTheme(
                      data: Theme.of(context).sliderTheme.copyWith(
                        trackHeight: 2.5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 4.5,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 10,
                        ),
                      ),
                      child: Slider(
                        value: playback.volume.clamp(0.0, 1.0),
                        onChanged: (v) =>
                            unawaited(widget.runtime.playback.setVolume(v)),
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

  Widget _buildMobileMiniBar({
    required BuildContext context,
    required PlaybackState playback,
    required Track? track,
  }) {
    final palette = context.palette;
    final hasQueue = playback.queue.isNotEmpty;
    final durationMs = playback.duration.inMilliseconds;
    final progress = durationMs > 0
        ? (playback.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          12,
          0,
          12,
          math.max(12, MediaQuery.paddingOf(context).bottom + 6),
        ),
        child: SizedBox(
          key: const Key('mobile-player-bar'),
          height: 60,
          width: double.infinity,
          child: LiquidGlassSurface(
            borderRadius: const BorderRadius.all(Radius.circular(20)),
            bevel: 12,
            child: Stack(
              children: [
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: track == null ? null : widget.onOpenNowPlaying,
                    borderRadius: const BorderRadius.all(Radius.circular(20)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        children: [
                          CoverArt(
                            source: track?.cover,
                            size: 42,
                            borderRadius: 9,
                            heroTag: widget.enableCoverHero && track != null
                                ? 'np-cover-${track.id}'
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  track == null
                                      ? '未在播放'
                                      : (track.title.isEmpty
                                          ? '未命名曲目'
                                          : track.title),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: track == null
                                        ? palette.textTertiary
                                        : palette.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  playback.error.isNotEmpty
                                      ? playback.error
                                      : (track == null
                                          ? '点选任意歌单或本地曲目开始播放'
                                          : (track.artists.isEmpty
                                              ? '未知歌手'
                                              : track.artists.join(' / '))),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: playback.error.isNotEmpty
                                        ? Theme.of(context).colorScheme.error
                                        : palette.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 4),
                          _PlayPauseButton(
                            playing: playback.playing,
                            loading: playback.loading || playback.buffering,
                            enabled: hasQueue,
                            onPressed: hasQueue
                                ? () => unawaited(
                                    widget.runtime.playback.togglePlay(),
                                  )
                                : null,
                          ),
                          _BarIconButton(
                            tooltip: '下一首',
                            icon: Icons.skip_next_rounded,
                            size: 21,
                            onPressed: hasQueue
                                ? () => widget.runtime.playback.next()
                                : null,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // 底部细进度线
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 1.5,
                  child: IgnorePointer(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: SizedBox(
                        height: 2.5,
                        child: LinearProgressIndicator(
                          value: progress,
                          backgroundColor: palette.borderSubtle,
                          valueColor: AlwaysStoppedAnimation(palette.accent),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _trackHeadline(Track? track) {
    if (track == null) return '暂无正在播放的曲目';
    final title = track.title.isEmpty ? '未命名曲目' : track.title;
    if (track.artists.isEmpty) return title;
    return '$title · ${track.artists.join(' / ')}';
  }

  static String _repeatTooltip(RepeatMode mode) => switch (mode) {
    RepeatMode.off => '顺序播放',
    RepeatMode.all => '列表循环',
    RepeatMode.one => '单曲循环',
  };

  static IconData _volumeIcon(double volume) {
    if (volume <= 0.001) return Icons.volume_off_rounded;
    if (volume < 0.45) return Icons.volume_down_rounded;
    return Icons.volume_up_rounded;
  }
}

class _PlayPauseButton extends StatelessWidget {
  const _PlayPauseButton({
    required this.playing,
    required this.loading,
    required this.enabled,
    required this.onPressed,
  });

  final bool playing;
  final bool loading;
  final bool enabled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Tooltip(
      message: playing ? '暂停' : '播放',
      child: SlimPressable(
        enabled: enabled,
        pressedScale: 0.93,
        child: Material(
          color: enabled ? palette.textPrimary : palette.surfaceRaised,
          shape: const CircleBorder(),
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 34,
              height: 34,
              child: Center(
                child: SlimPlayIconSwitcher(
                  child: loading
                      ? SizedBox(
                          key: const ValueKey('loading'),
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color:
                                enabled ? palette.canvas : palette.textTertiary,
                          ),
                        )
                      : Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          key: ValueKey(playing ? 'pause' : 'play'),
                          size: 20,
                          color:
                              enabled ? palette.canvas : palette.textTertiary,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BarIconButton extends StatelessWidget {
  const _BarIconButton({
    required this.tooltip,
    required this.icon,
    required this.size,
    required this.onPressed,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final double size;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final color = onPressed == null
        ? palette.textTertiary.withValues(alpha: 0.45)
        : (active ? palette.accent : palette.textSecondary);
    return Tooltip(
      message: tooltip,
      child: SlimPressable(
        enabled: onPressed != null,
        pressedScale: 0.90,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 30,
              height: 30,
              child: Center(
                child: Icon(icon, size: size, color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 紧凑水平进度条：支持点击与拖拽 seek，悬停不跳动布局。
class _CompactSeekBar extends StatelessWidget {
  const _CompactSeekBar({
    required this.value,
    required this.enabled,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double value;
  final bool enabled;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        double ratioFor(Offset localPos) =>
            width <= 0 ? 0.0 : (localPos.dx / width).clamp(0.0, 1.0);

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: enabled
              ? (details) => onChangeEnd(ratioFor(details.localPosition))
              : null,
          onHorizontalDragStart: enabled
              ? (details) => onChangeStart(ratioFor(details.localPosition))
              : null,
          onHorizontalDragUpdate: enabled
              ? (details) => onChanged(ratioFor(details.localPosition))
              : null,
          onHorizontalDragEnd: enabled ? (_) => onChangeEnd(value) : null,
          child: SizedBox(
            height: 14,
            child: Center(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: SizedBox(
                  height: 3.5,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: palette.borderStrong),
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: value.clamp(0.0, 1.0),
                        child: ColoredBox(
                          color: enabled ? palette.accent : palette.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
