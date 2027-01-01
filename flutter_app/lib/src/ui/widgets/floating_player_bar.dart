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
import 'apple_media_icons.dart';

/// 底部唯一常驻悬浮播放条（全面对标 Apple Music 液态玻璃长胶囊规范）：
/// - 桌面端（>= 720px）：高 60px、全圆角长胶囊（自适应宽 680–780px，窄窗安全回缩），
///   无播放键实体圆盘底色，高对比大粗实纯白（深色）/深炭黑（浅色）媒体图标；
/// - 移动端（< 720px）：高 58px、全圆角长胶囊（`BorderRadius.circular(999)`），
///   同心高圆角封面 + 歌名/歌手 + 无底盘大粗实播放/下一首图标 + 贴边纤细进度轨；
/// - 玻璃壳体留在 `LiquidGlassSurface` 根层并由内部 `RepaintBoundary` 隔离播控高频重建；
///   播放进度通过 `PlaybackController.positionListenable` 驱动内部进度/时间区局部刷新，
///   不再触发外层玻璃折射着色器或整条胶囊重绘。
class FloatingPlayerBar extends StatelessWidget {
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

  static const double desktopHeight = 60.0;
  static const double mobileHeight = 58.0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final isDesktop = maxWidth >= 720;
        if (isDesktop) {
          return _buildDesktopCapsule(context, maxWidth);
        }
        return _buildMobileCapsule(context);
      },
    );
  }

  Widget _buildDesktopCapsule(BuildContext context, double maxWidth) {
    final capsuleWidth = (maxWidth - 32).clamp(620.0, 772.0);
    final showInlineVolumeSlider = capsuleWidth >= 716;

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: SizedBox(
          key: const Key('desktop-player-capsule'),
          width: capsuleWidth,
          height: desktopHeight,
          child: LiquidGlassSurface(
            borderRadius: const BorderRadius.all(Radius.circular(999)),
            variant: LiquidGlassVariant.bar,
            elevated: true,
            // bevel 由 GlassRecipe 按控件高度与配方比例自动收敛，不再硬编码宽斜面。
            padding: const EdgeInsets.symmetric(horizontal: 20),
            useBackdropTexture: true,
            child: _BarReadabilityVeil(
              child: RepaintBoundary(
                child: _DesktopPlayerBarContent(
                  runtime: runtime,
                  queueOpen: queueOpen,
                  enableCoverHero: enableCoverHero,
                  showInlineVolumeSlider: showInlineVolumeSlider,
                  onToggleQueue: onToggleQueue,
                  onOpenNowPlaying: onOpenNowPlaying,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileCapsule(BuildContext context) {
    // 联动键盘 viewInsets 与安全区 padding/viewPadding：
    // - 使用 viewPadding 兜底防止键盘展开首帧 padding 归零造成下坠跳变；
    // - 取 max(safeBottom, keyboardInset) 避免两者叠加或与 Scaffold resize 双重扣减；
    // - 键盘收起停靠 max(12, safeBottom + 8)，键盘弹出平滑悬停其上方 8px。
    final media = MediaQuery.of(context);
    final safeBottom = math.max(media.padding.bottom, media.viewPadding.bottom);
    final keyboardInset = media.viewInsets.bottom;
    final bottomOffset = math.max(
      12.0,
      math.max(safeBottom, keyboardInset) + 8.0,
    );

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(14, 0, 14, bottomOffset),
        child: SizedBox(
          key: const Key('mobile-player-bar'),
          height: mobileHeight,
          width: double.infinity,
          child: LiquidGlassSurface(
            borderRadius: const BorderRadius.all(Radius.circular(999)),
            variant: LiquidGlassVariant.bar,
            elevated: true,
            // bevel 由 GlassRecipe 按窄屏条高与配方比例自动收敛。
            useBackdropTexture: true,
            child: _BarReadabilityVeil(
              child: RepaintBoundary(
                child: _MobilePlayerBarContent(
                  runtime: runtime,
                  enableCoverHero: enableCoverHero,
                  onOpenNowPlaying: onOpenNowPlaying,
                ),
              ),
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

/// 播放条内部极轻可读性渐变层（位于玻璃着色器之上、播控内容之下）：
/// 在不遮蔽边缘折射与镜面高光的前提下稳定歌名与时间文本对比度，避免底层封面/文字穿透撞字。
class _BarReadabilityVeil extends StatelessWidget {
  const _BarReadabilityVeil({required this.child});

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
                  Color(0x22000000),
                  Color(0x12000000),
                  Color(0x1E000000),
                ]
              : const <Color>[
                  Color(0x24FFFFFF),
                  Color(0x18FFFFFF),
                  Color(0x20FFFFFF),
                ],
          stops: const <double>[0.0, 0.52, 1.0],
        ),
      ),
      child: child,
    );
  }
}

/// 桌面长胶囊内部播控内容（由内层 RepaintBoundary 隔离，避免进度 tick 重绘外层玻璃）。
class _DesktopPlayerBarContent extends StatefulWidget {
  const _DesktopPlayerBarContent({
    required this.runtime,
    required this.queueOpen,
    required this.enableCoverHero,
    required this.showInlineVolumeSlider,
    required this.onToggleQueue,
    required this.onOpenNowPlaying,
  });

  final AppRuntime runtime;
  final bool queueOpen;
  final bool enableCoverHero;
  final bool showInlineVolumeSlider;
  final VoidCallback onToggleQueue;
  final VoidCallback onOpenNowPlaying;

  @override
  State<_DesktopPlayerBarContent> createState() =>
      _DesktopPlayerBarContentState();
}

class _DesktopPlayerBarContentState extends State<_DesktopPlayerBarContent> {
  double _lastNonZeroVolume = 0.8;
  late Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = Listenable.merge([
      widget.runtime.playback,
      widget.runtime.session,
    ]);
  }

  @override
  void didUpdateWidget(covariant _DesktopPlayerBarContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      _listenable = Listenable.merge([
        widget.runtime.playback,
        widget.runtime.session,
      ]);
    }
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
    return ListenableBuilder(
      listenable: _listenable,
      builder: (context, _) {
        final palette = context.palette;
        final playback = widget.runtime.playback.state;
        final session = widget.runtime.session.state;
        final track = playback.current;
        final hasQueue = playback.queue.isNotEmpty;
        final liked = track != null &&
            track.source == TrackSource.netease &&
            session.isLiked(track.ncmId);

        // Apple Music 高对比前景体系：深色玻璃纯白，浅色玻璃深炭黑
        final primaryInk = palette.isDark ? Colors.white : const Color(0xFF141418);
        final secondaryInk = primaryInk.withValues(
          alpha: palette.isDark ? 0.66 : 0.62,
        );
        final disabledInk = primaryInk.withValues(alpha: 0.30);

        return Material(
          type: MaterialType.transparency,
          child: Row(
            children: [
              // 左段：Apple Music 风格粗实播控组（随机 / 上一首 / 播放暂停 / 下一首 / 循环）
              _CapsuleControlButton(
                tooltip: playback.shuffle ? '关闭随机播放' : '随机播放',
                hitSize: 32,
                onPressed: widget.runtime.playback.toggleShuffle,
                child: Icon(
                  Icons.shuffle_rounded,
                  size: 19,
                  color: playback.shuffle ? palette.accent : secondaryInk,
                ),
              ),
              _CapsuleControlButton(
                tooltip: '上一首',
                hitSize: 36,
                onPressed: hasQueue ? widget.runtime.playback.prev : null,
                child: AppleSkipPrevIcon(
                  size: 22,
                  color: hasQueue ? primaryInk : disabledInk,
                ),
              ),
              _BarePlayPauseButton(
                key: const Key('player-bar-play-pause'),
                playing: playback.playing,
                loading: playback.loading || playback.buffering,
                enabled: hasQueue,
                iconSize: 28,
                hitSize: 40,
                color: hasQueue ? primaryInk : disabledInk,
                onPressed: hasQueue
                    ? () => unawaited(widget.runtime.playback.togglePlay())
                    : null,
              ),
              _CapsuleControlButton(
                tooltip: '下一首',
                hitSize: 36,
                onPressed: hasQueue
                    ? () => widget.runtime.playback.next()
                    : null,
                child: AppleSkipNextIcon(
                  size: 22,
                  color: hasQueue ? primaryInk : disabledInk,
                ),
              ),
              _CapsuleControlButton(
                tooltip: FloatingPlayerBar._repeatTooltip(playback.repeat),
                hitSize: 32,
                onPressed: widget.runtime.playback.cycleRepeat,
                child: Icon(
                  playback.repeat == RepeatMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  size: 19,
                  color: playback.repeat != RepeatMode.off
                      ? palette.accent
                      : secondaryInk,
                ),
              ),

              const SizedBox(width: 12),

              // 中段：圆角封面 + 单行歌名/歌手与等宽时间 + 纤细无球进度轨
              Expanded(
                child: Row(
                  children: [
                    Tooltip(
                      message: track == null ? '播放详情' : '展开全屏播放页',
                      child: InkWell(
                        onTap:
                            track == null ? null : widget.onOpenNowPlaying,
                        borderRadius: BorderRadius.circular(9),
                        child: CoverArt(
                          source: track?.cover,
                          size: 40,
                          borderRadius: 9,
                          heroTag: widget.enableCoverHero && track != null
                              ? 'np-cover-${track.id}'
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DesktopTrackProgress(
                        runtime: widget.runtime,
                        track: track,
                        duration: playback.duration,
                        error: playback.error,
                        enabledSeek: hasQueue,
                        primaryInk: primaryInk,
                        secondaryInk: secondaryInk,
                        onOpenNowPlaying: widget.onOpenNowPlaying,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 10),

              // 右段：红心 + 播放队列 + 音量控制（高对比清晰图标）
              _CapsuleControlButton(
                tooltip: track?.source == TrackSource.netease
                    ? (liked ? '取消喜欢' : '喜欢')
                    : '仅网易云曲目支持红心',
                hitSize: 34,
                onPressed: track != null &&
                        track.source == TrackSource.netease &&
                        track.ncmId != null
                    ? () => unawaited(_toggleLike(track))
                    : null,
                child: Icon(
                  liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  size: 20,
                  color: track != null &&
                          track.source == TrackSource.netease &&
                          track.ncmId != null
                      ? (liked
                          ? palette.accent
                          : primaryInk.withValues(alpha: 0.82))
                      : disabledInk,
                ),
              ),
              _CapsuleControlButton(
                tooltip: widget.queueOpen ? '收起播放队列' : '播放队列',
                hitSize: 34,
                onPressed: widget.onToggleQueue,
                child: Icon(
                  Icons.queue_music_rounded,
                  size: 21,
                  color: widget.queueOpen
                      ? palette.accent
                      : primaryInk.withValues(alpha: 0.88),
                ),
              ),
              _CapsuleControlButton(
                tooltip: playback.volume <= 0.001 ? '取消静音' : '静音',
                hitSize: 34,
                onPressed: () => _toggleMute(playback),
                child: Icon(
                  FloatingPlayerBar._volumeIcon(playback.volume),
                  size: 20,
                  color: primaryInk.withValues(alpha: 0.86),
                ),
              ),
              if (widget.showInlineVolumeSlider)
                SizedBox(
                  width: 62,
                  child: SliderTheme(
                    data: Theme.of(context).sliderTheme.copyWith(
                      trackHeight: 3,
                      activeTrackColor: primaryInk.withValues(alpha: 0.88),
                      inactiveTrackColor: primaryInk.withValues(alpha: 0.22),
                      thumbColor: primaryInk,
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
        );
      },
    );
  }
}

/// 桌面播放条进度与时间区：仅监听 [PlaybackController.positionListenable]，
/// 播放进度 tick 只刷新时间文本与进度条，不触发外层整体或玻璃壳体重建。
class _DesktopTrackProgress extends StatefulWidget {
  const _DesktopTrackProgress({
    required this.runtime,
    required this.track,
    required this.duration,
    required this.error,
    required this.enabledSeek,
    required this.primaryInk,
    required this.secondaryInk,
    required this.onOpenNowPlaying,
  });

  final AppRuntime runtime;
  final Track? track;
  final Duration duration;
  final String error;
  final bool enabledSeek;
  final Color primaryInk;
  final Color secondaryInk;
  final VoidCallback onOpenNowPlaying;

  @override
  State<_DesktopTrackProgress> createState() => _DesktopTrackProgressState();
}

class _DesktopTrackProgressState extends State<_DesktopTrackProgress> {
  double? _draggingProgress;

  @override
  void didUpdateWidget(covariant _DesktopTrackProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track?.id != widget.track?.id) {
      _draggingProgress = null;
    }
  }

  void _commitSeek(double ratio) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final target = Duration(
      milliseconds: (totalMs * ratio.clamp(0.0, 1.0)).round(),
    );
    unawaited(widget.runtime.playback.seek(target));
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final isDark = palette.isDark;
    return ValueListenableBuilder<Duration>(
      valueListenable: widget.runtime.playback.positionListenable,
      builder: (context, tickPosition, _) {
        final durationMs = widget.duration.inMilliseconds;
        final positionMs = tickPosition.inMilliseconds;
        final rawProgress = durationMs > 0
            ? (positionMs / durationMs).clamp(0.0, 1.0)
            : 0.0;
        final displayProgress = _draggingProgress ?? rawProgress;
        final displayPos = _draggingProgress != null && durationMs > 0
            ? Duration(milliseconds: (durationMs * _draggingProgress!).round())
            : tickPosition;

        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: widget.track == null ? null : widget.onOpenNowPlaying,
              borderRadius: BorderRadius.circular(4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      FloatingPlayerBar._trackHeadline(widget.track),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: widget.track == null
                            ? widget.secondaryInk
                            : widget.primaryInk,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${formatTime(displayPos)} / ${formatTime(widget.duration)}',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                      color: widget.secondaryInk,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 5),
            if (widget.error.isNotEmpty)
              Text(
                widget.error,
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
                enabled: widget.enabledSeek && durationMs > 0,
                activeColor: widget.primaryInk.withValues(
                  alpha: isDark ? 0.92 : 0.85,
                ),
                trackColor: widget.primaryInk.withValues(
                  alpha: isDark ? 0.20 : 0.16,
                ),
                onChangeStart: (v) =>
                    setState(() => _draggingProgress = v),
                onChanged: (v) => setState(() => _draggingProgress = v),
                onChangeEnd: (v) {
                  setState(() => _draggingProgress = null);
                  _commitSeek(v);
                },
              ),
          ],
        );
      },
    );
  }
}

/// 移动端长胶囊内部播控内容（由内层 RepaintBoundary 隔离，避免进度 tick 重绘外层玻璃）。
class _MobilePlayerBarContent extends StatelessWidget {
  const _MobilePlayerBarContent({
    required this.runtime,
    required this.enableCoverHero,
    required this.onOpenNowPlaying,
  });

  final AppRuntime runtime;
  final bool enableCoverHero;
  final VoidCallback onOpenNowPlaying;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: runtime.playback,
      builder: (context, _) {
        final palette = context.palette;
        final playback = runtime.playback.state;
        final track = playback.current;
        final hasQueue = playback.queue.isNotEmpty;

        final primaryInk = palette.isDark ? Colors.white : const Color(0xFF141418);
        final secondaryInk = primaryInk.withValues(
          alpha: palette.isDark ? 0.68 : 0.64,
        );
        final disabledInk = primaryInk.withValues(alpha: 0.30);

        return Stack(
          children: [
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: track == null ? null : onOpenNowPlaying,
                borderRadius: const BorderRadius.all(Radius.circular(999)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 10, 0),
                  child: Row(
                    children: [
                      // 21px 同心高圆角封面，严丝合缝贴合 58px 胶囊左侧半圆弧度
                      CoverArt(
                        source: track?.cover,
                        size: 42,
                        borderRadius: 21,
                        heroTag: enableCoverHero && track != null
                            ? 'np-cover-${track.id}'
                            : null,
                      ),
                      const SizedBox(width: 11),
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
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color:
                                    track == null ? secondaryInk : primaryInk,
                              ),
                            ),
                            const SizedBox(height: 1.5),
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
                                fontWeight: FontWeight.w500,
                                color: playback.error.isNotEmpty
                                    ? Theme.of(context).colorScheme.error
                                    : secondaryInk,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      _BarePlayPauseButton(
                        key: const Key('player-bar-play-pause'),
                        playing: playback.playing,
                        loading: playback.loading || playback.buffering,
                        enabled: hasQueue,
                        iconSize: 28,
                        hitSize: 42,
                        color: hasQueue ? primaryInk : disabledInk,
                        onPressed: hasQueue
                            ? () => unawaited(runtime.playback.togglePlay())
                            : null,
                      ),
                      _CapsuleControlButton(
                        tooltip: '下一首',
                        hitSize: 40,
                        onPressed:
                            hasQueue ? () => runtime.playback.next() : null,
                        child: AppleSkipNextIcon(
                          size: 24,
                          color: hasQueue ? primaryInk : disabledInk,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 底部贴边纤细进度轨：严格避开胶囊左右 29px 半圆弧端区；
            // 仅监听 positionListenable，进度 tick 不重建整条胶囊内容。
            Positioned(
              left: 30,
              right: 30,
              bottom: 2.5,
              child: ValueListenableBuilder<Duration>(
                valueListenable: runtime.playback.positionListenable,
                builder: (context, tickPosition, _) {
                  final durationMs =
                      runtime.playback.state.duration.inMilliseconds;
                  final progress = durationMs > 0
                      ? (tickPosition.inMilliseconds / durationMs).clamp(
                          0.0,
                          1.0,
                        )
                      : 0.0;
                  return IgnorePointer(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: SizedBox(
                        height: 2.2,
                        child: LinearProgressIndicator(
                          value: progress,
                          backgroundColor: primaryInk.withValues(
                            alpha: palette.isDark ? 0.14 : 0.12,
                          ),
                          valueColor: AlwaysStoppedAnimation(
                            primaryInk.withValues(
                              alpha: palette.isDark ? 0.85 : 0.78,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 无背景圆盘的 Apple Music 风格播放/暂停主按钮：
/// 静息态完全透明无底盘，仅在悬停/按压时给出轻量柔和圆光与弹性微缩反馈。
class _BarePlayPauseButton extends StatelessWidget {
  const _BarePlayPauseButton({
    super.key,
    required this.playing,
    required this.loading,
    required this.enabled,
    required this.iconSize,
    required this.hitSize,
    required this.color,
    required this.onPressed,
  });

  final bool playing;
  final bool loading;
  final bool enabled;
  final double iconSize;
  final double hitSize;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: playing ? '暂停' : '播放',
      child: SlimPressable(
        enabled: enabled,
        pressedScale: 0.86,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            hoverColor: color.withValues(alpha: 0.10),
            splashColor: color.withValues(alpha: 0.16),
            highlightColor: color.withValues(alpha: 0.12),
            child: SizedBox(
              width: hitSize,
              height: hitSize,
              child: Center(
                child: SlimPlayIconSwitcher(
                  child: loading
                      ? SizedBox(
                          key: const ValueKey('loading'),
                          width: iconSize * 0.72,
                          height: iconSize * 0.72,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: color,
                          ),
                        )
                      : playing
                          ? ApplePauseIcon(
                              key: const ValueKey('pause'),
                              size: iconSize,
                              color: color,
                            )
                          : ApplePlayIcon(
                              key: const ValueKey('play'),
                              size: iconSize,
                              color: color,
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

class _CapsuleControlButton extends StatelessWidget {
  const _CapsuleControlButton({
    required this.tooltip,
    required this.hitSize,
    required this.onPressed,
    required this.child,
  });

  final String tooltip;
  final double hitSize;
  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hoverBase = context.palette.isDark ? Colors.white : Colors.black;
    return Tooltip(
      message: tooltip,
      child: SlimPressable(
        enabled: onPressed != null,
        pressedScale: 0.88,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            hoverColor: hoverBase.withValues(alpha: 0.09),
            splashColor: hoverBase.withValues(alpha: 0.14),
            highlightColor: hoverBase.withValues(alpha: 0.10),
            child: SizedBox(
              width: hitSize,
              height: hitSize,
              child: Center(child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// 紧凑水平进度条（Apple Music 风格纤细无常驻圆球）：支持点击与拖拽 seek，悬停/拖动微增粗高光。
class _CompactSeekBar extends StatefulWidget {
  const _CompactSeekBar({
    required this.value,
    required this.enabled,
    required this.activeColor,
    required this.trackColor,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double value;
  final bool enabled;
  final Color activeColor;
  final Color trackColor;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_CompactSeekBar> createState() => _CompactSeekBarState();
}

class _CompactSeekBarState extends State<_CompactSeekBar> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final emphasized = widget.enabled && (_hovered || _dragging);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          double ratioFor(Offset localPos) =>
              width <= 0 ? 0.0 : (localPos.dx / width).clamp(0.0, 1.0);

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: widget.enabled
                ? (details) => widget.onChangeEnd(ratioFor(details.localPosition))
                : null,
            onHorizontalDragStart: widget.enabled
                ? (details) {
                    setState(() => _dragging = true);
                    widget.onChangeStart(ratioFor(details.localPosition));
                  }
                : null,
            onHorizontalDragUpdate: widget.enabled
                ? (details) => widget.onChanged(ratioFor(details.localPosition))
                : null,
            onHorizontalDragEnd: widget.enabled
                ? (_) {
                    setState(() => _dragging = false);
                    widget.onChangeEnd(widget.value);
                  }
                : null,
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            child: SizedBox(
              height: 14,
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: AnimatedContainer(
                    duration: SlimMotion.resolveDuration(
                      context,
                      SlimMotion.micro,
                    ),
                    curve: SlimMotion.easeOut,
                    height: emphasized ? 5.0 : 3.5,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(color: widget.trackColor),
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: widget.value.clamp(0.0, 1.0),
                          child: ColoredBox(
                            color: widget.enabled
                                ? widget.activeColor
                                : widget.trackColor,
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
      ),
    );
  }
}
