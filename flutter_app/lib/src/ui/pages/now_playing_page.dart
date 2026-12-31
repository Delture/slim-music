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
import '../widgets/desktop_window_chrome.dart';

/// 全屏播放页：
/// 大封面 + 克制沉浸配色背景 + 逐行滚动歌词（含译文，点击行跳转）+ 完整播控 + 悬浮队列抽屉。
/// 桌面宽屏左右分栏；移动端支持封面/歌词点击切换与左右手势切歌。
class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({
    super.key,
    required this.runtime,
    required this.queueOpen,
    required this.onToggleQueue,
    required this.onClose,
    this.desktopChromeStyle = DesktopChromeStyle.none,
  });

  final AppRuntime runtime;
  final bool queueOpen;
  final VoidCallback onToggleQueue;
  final VoidCallback onClose;
  final DesktopChromeStyle desktopChromeStyle;

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  final ScrollController _lyricScroll = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};

  bool _showMobileLyrics = false;
  double? _draggingProgress;
  int _lastActiveLyricIndex = -1;
  String? _lastLyricTrackId;
  bool _userScrollingLyrics = false;
  Timer? _resumeAutoFollowTimer;

  @override
  void dispose() {
    _resumeAutoFollowTimer?.cancel();
    _lyricScroll.dispose();
    super.dispose();
  }

  void _onUserLyricScrollStart() {
    _userScrollingLyrics = true;
    _resumeAutoFollowTimer?.cancel();
  }

  void _onUserLyricScrollEnd() {
    _resumeAutoFollowTimer?.cancel();
    _resumeAutoFollowTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      _userScrollingLyrics = false;
    });
  }

  void _scheduleLyricAlign(
    String? trackId,
    int activeIndex, {
    required bool immediate,
  }) {
    if (activeIndex < 0 || _userScrollingLyrics) return;
    if (!immediate &&
        trackId == _lastLyricTrackId &&
        activeIndex == _lastActiveLyricIndex) {
      return;
    }
    _lastLyricTrackId = trackId;
    _lastActiveLyricIndex = activeIndex;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrollingLyrics) return;
      final ctx = _lineKeys[activeIndex]?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.42,
        duration: immediate
            ? Duration.zero
            : const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _toggleLike(Track track) async {
    final ncmId = track.ncmId;
    if (track.source != TrackSource.netease || ncmId == null) return;
    try {
      await widget.runtime.session.toggleLike(ncmId);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('红心操作失败：$error')),
      );
    }
  }

  void _commitSeek(PlaybackState playback, double ratio) {
    final totalMs = playback.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final target = Duration(
      milliseconds: (totalMs * ratio.clamp(0.0, 1.0)).round(),
    );
    unawaited(widget.runtime.playback.seek(target));
  }

  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge([
      widget.runtime.playback,
      widget.runtime.session,
    ]);

    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final palette = context.palette;
        final playback = widget.runtime.playback.state;
        final session = widget.runtime.session.state;
        final track = playback.current;
        final liked = track != null &&
            track.source == TrackSource.netease &&
            session.isLiked(track.ncmId);

        final lyricLines = (session.displayedLyric?.lines ?? const <LyricLine>[])
            .where((line) => line.text.trim().isNotEmpty)
            .toList(growable: false);
        final activeLyricIdx = findActiveLyricIndex(
          lyricLines,
          playback.position,
        );

        final trackSwitched = track?.id != _lastLyricTrackId;
        if (trackSwitched) {
          _lineKeys.clear();
        }
        _scheduleLyricAlign(
          track?.id,
          activeLyricIdx,
          immediate: trackSwitched,
        );

        final accentGlow = palette.accent.withValues(
          alpha: palette.isDark ? 0.22 : 0.12,
        );
        final secondaryGlow = (palette.isDark
                ? const Color(0xFF34343A)
                : const Color(0xFFE5E5EC))
            .withValues(alpha: 0.55);

        return Material(
          key: const Key('now-playing-page'),
          color: palette.canvas,
          child: Stack(
            children: [
              // 克制沉浸渐变底色（避免大面积模糊开销与刺眼荧光）
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(-0.55, -0.55),
                      radius: 1.35,
                      colors: [accentGlow, secondaryGlow, palette.canvas],
                      stops: const [0.0, 0.45, 1.0],
                    ),
                  ),
                ),
              ),
              SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 820;
                    return Column(
                      children: [
                        // 顶栏：macOS 红绿灯留白 + 收起按钮 + 中间拖拽区 + 播放队列 + Windows 窗口控制
                        Padding(
                          padding: EdgeInsets.fromLTRB(
                            widget.desktopChromeStyle ==
                                    DesktopChromeStyle.macos
                                ? 80
                                : (wide ? 28 : 16),
                            12,
                            widget.desktopChromeStyle ==
                                    DesktopChromeStyle.windows
                                ? 14
                                : (wide ? 28 : 16),
                            12,
                          ),
                          child: Row(
                            children: [
                              LiquidGlassPillButton(
                                tooltip: '收起播放页 (Esc)',
                                onTap: widget.onClose,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      size: 20,
                                      color: palette.textPrimary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '收起',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: DesktopDragArea(
                                  desktopBridge: widget.runtime.desktopBridge,
                                  child: const SizedBox(height: 38),
                                ),
                              ),
                              if (!wide)
                                LiquidGlassPillButton(
                                  tooltip: _showMobileLyrics ? '查看封面' : '查看歌词',
                                  onTap: () => setState(
                                    () =>
                                        _showMobileLyrics = !_showMobileLyrics,
                                  ),
                                  child: Text(
                                    _showMobileLyrics ? '封面' : '歌词',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                ),
                              const SizedBox(width: 8),
                              LiquidGlassPillButton(
                                tooltip: '播放队列',
                                onTap: widget.onToggleQueue,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.queue_music_rounded,
                                      size: 18,
                                      color: widget.queueOpen
                                          ? palette.accent
                                          : palette.textPrimary,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      '${playback.queue.length}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: widget.queueOpen
                                            ? palette.accent
                                            : palette.textPrimary,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (widget.desktopChromeStyle ==
                                      DesktopChromeStyle.windows &&
                                  widget.runtime.desktopBridge != null) ...[
                                const SizedBox(width: 10),
                                WindowsWindowButtons(
                                  desktopBridge: widget.runtime.desktopBridge!,
                                ),
                              ],
                            ],
                          ),
                        ),
                        Expanded(
                          child: wide
                              ? _buildWideBody(
                                  context: context,
                                  constraints: constraints,
                                  playback: playback,
                                  track: track,
                                  liked: liked,
                                  lyricLines: lyricLines,
                                  activeLyricIdx: activeLyricIdx,
                                )
                              : _buildCompactBody(
                                  context: context,
                                  constraints: constraints,
                                  playback: playback,
                                  track: track,
                                  liked: liked,
                                  lyricLines: lyricLines,
                                  activeLyricIdx: activeLyricIdx,
                                ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildWideBody({
    required BuildContext context,
    required BoxConstraints constraints,
    required PlaybackState playback,
    required Track? track,
    required bool liked,
    required List<LyricLine> lyricLines,
    required int activeLyricIdx,
  }) {
    final coverSide = math.min(
      340.0,
      math.max(200.0, constraints.maxHeight * 0.44),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(44, 8, 44, 32),
      child: Row(
        children: [
          // 左侧：大封面 + 曲目信息 + 进度条 + 完整播控
          Expanded(
            flex: 5,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: CoverArt(
                        source: track?.cover,
                        size: coverSide,
                        borderRadius: 20,
                        heroTag: track != null ? 'np-cover-${track.id}' : null,
                        preferLarge: true,
                      ),
                    ),
                    const SizedBox(height: 24),
                    _buildTrackMetaRow(context, track, liked),
                    const SizedBox(height: 16),
                    _buildProgressSection(context, playback),
                    const SizedBox(height: 14),
                    _buildControlsRow(context, playback),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 48),
          // 右侧：沉浸逐行滚动歌词
          Expanded(
            flex: 6,
            child: _buildLyricsPane(
              context: context,
              track: track,
              lines: lyricLines,
              activeIndex: activeLyricIdx,
              centered: false,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactBody({
    required BuildContext context,
    required BoxConstraints constraints,
    required PlaybackState playback,
    required Track? track,
    required bool liked,
    required List<LyricLine> lyricLines,
    required int activeLyricIdx,
  }) {
    final coverSide = math.min(
      290.0,
      math.min(constraints.maxWidth - 64, constraints.maxHeight * 0.36),
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: (details) {
        final v = details.primaryVelocity ?? 0;
        if (playback.queue.isEmpty) return;
        if (v < -320) {
          widget.runtime.playback.next();
        } else if (v > 320) {
          widget.runtime.playback.prev();
        }
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
        child: Column(
          children: [
            Expanded(
              child: AnimatedSwitcher(
                duration: SlimMotion.resolveDuration(
                  context,
                  SlimMotion.standard,
                ),
                switchInCurve: SlimMotion.easeOut,
                switchOutCurve: SlimMotion.exitCurve,
                child: _showMobileLyrics
                    ? _buildLyricsPane(
                        key: const ValueKey('mobile-lyrics'),
                        context: context,
                        track: track,
                        lines: lyricLines,
                        activeIndex: activeLyricIdx,
                        centered: true,
                      )
                    : Center(
                        key: const ValueKey('mobile-cover'),
                        child: GestureDetector(
                          onTap: () => setState(() => _showMobileLyrics = true),
                          child: CoverArt(
                            source: track?.cover,
                            size: math.max(160.0, coverSide),
                            borderRadius: 20,
                            heroTag:
                                track != null ? 'np-cover-${track.id}' : null,
                            preferLarge: true,
                          ),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 16),
            _buildTrackMetaRow(context, track, liked),
            const SizedBox(height: 14),
            _buildProgressSection(context, playback),
            const SizedBox(height: 12),
            _buildControlsRow(context, playback),
          ],
        ),
      ),
    );
  }

  Widget _buildTrackMetaRow(BuildContext context, Track? track, bool liked) {
    final palette = context.palette;
    final artistLine = track == null
        ? '未选择曲目'
        : [
            if (track.artists.isNotEmpty) track.artists.join(' / '),
            if (track.album.isNotEmpty) track.album,
          ].join(' · ');

    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                track == null
                    ? '暂无播放曲目'
                    : (track.title.isEmpty ? '未命名曲目' : track.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                artistLine.isEmpty ? '未知歌手' : artistLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, color: palette.textSecondary),
              ),
            ],
          ),
        ),
        if (track != null && track.source == TrackSource.netease)
          IconButton(
            tooltip: liked ? '取消喜欢' : '喜欢',
            onPressed: () => unawaited(_toggleLike(track)),
            icon: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              color: liked ? palette.accent : palette.textSecondary,
            ),
          ),
      ],
    );
  }

  Widget _buildProgressSection(BuildContext context, PlaybackState playback) {
    final palette = context.palette;
    final durationMs = playback.duration.inMilliseconds;
    final raw = durationMs > 0
        ? (playback.position.inMilliseconds / durationMs).clamp(0.0, 1.0)
        : 0.0;
    final value = _draggingProgress ?? raw;
    final pos = _draggingProgress != null && durationMs > 0
        ? Duration(milliseconds: (durationMs * _draggingProgress!).round())
        : playback.position;

    return Column(
      children: [
        Slider(
          value: value,
          onChangeStart: durationMs > 0
              ? (v) => setState(() => _draggingProgress = v)
              : null,
          onChanged: durationMs > 0
              ? (v) => setState(() => _draggingProgress = v)
              : null,
          onChangeEnd: durationMs > 0
              ? (v) {
                  setState(() => _draggingProgress = null);
                  _commitSeek(playback, v);
                }
              : null,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            children: [
              Text(
                formatTime(pos),
                style: TextStyle(
                  fontSize: 11.5,
                  color: palette.textTertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const Spacer(),
              if (playback.error.isNotEmpty)
                Flexible(
                  child: Text(
                    playback.error,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const Spacer(),
              Text(
                formatTime(playback.duration),
                style: TextStyle(
                  fontSize: 11.5,
                  color: palette.textTertiary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildControlsRow(BuildContext context, PlaybackState playback) {
    final palette = context.palette;
    final hasQueue = playback.queue.isNotEmpty;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton(
          tooltip: playback.shuffle ? '关闭随机播放' : '随机播放',
          onPressed: widget.runtime.playback.toggleShuffle,
          icon: Icon(
            Icons.shuffle_rounded,
            size: 20,
            color: playback.shuffle ? palette.accent : palette.textSecondary,
          ),
        ),
        IconButton(
          tooltip: '上一首',
          onPressed: hasQueue ? widget.runtime.playback.prev : null,
          icon: const Icon(Icons.skip_previous_rounded, size: 30),
        ),
        SlimPressable(
          enabled: hasQueue,
          pressedScale: 0.94,
          child: Material(
            color: hasQueue ? palette.textPrimary : palette.surfaceRaised,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: hasQueue
                  ? () => unawaited(widget.runtime.playback.togglePlay())
                  : null,
              customBorder: const CircleBorder(),
              child: SizedBox(
                width: 56,
                height: 56,
                child: Center(
                  child: SlimPlayIconSwitcher(
                    child: playback.loading || playback.buffering
                        ? SizedBox(
                            key: const ValueKey('loading'),
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              color: hasQueue
                                  ? palette.canvas
                                  : palette.textTertiary,
                            ),
                          )
                        : Icon(
                            playback.playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            key: ValueKey(playback.playing ? 'pause' : 'play'),
                            size: 30,
                            color: hasQueue
                                ? palette.canvas
                                : palette.textTertiary,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: '下一首',
          onPressed: hasQueue ? () => widget.runtime.playback.next() : null,
          icon: const Icon(Icons.skip_next_rounded, size: 30),
        ),
        IconButton(
          tooltip: switch (playback.repeat) {
            RepeatMode.off => '顺序播放',
            RepeatMode.all => '列表循环',
            RepeatMode.one => '单曲循环',
          },
          onPressed: widget.runtime.playback.cycleRepeat,
          icon: Icon(
            playback.repeat == RepeatMode.one
                ? Icons.repeat_one_rounded
                : Icons.repeat_rounded,
            size: 20,
            color: playback.repeat != RepeatMode.off
                ? palette.accent
                : palette.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildLyricsPane({
    Key? key,
    required BuildContext context,
    required Track? track,
    required List<LyricLine> lines,
    required int activeIndex,
    required bool centered,
  }) {
    final palette = context.palette;

    if (track == null || lines.isEmpty) {
      return Center(
        key: key,
        child: Text(
          track == null ? '暂无播放曲目' : '暂无歌词',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w500,
            color: palette.textTertiary,
          ),
        ),
      );
    }

    return NotificationListener<ScrollNotification>(
      key: key,
      onNotification: (notification) {
        if (notification is ScrollStartNotification &&
            notification.dragDetails != null) {
          _onUserLyricScrollStart();
        } else if (notification is ScrollEndNotification) {
          _onUserLyricScrollEnd();
        }
        return false;
      },
      child: ListView.builder(
        controller: _lyricScroll,
        padding: const EdgeInsets.symmetric(vertical: 96, horizontal: 8),
        itemCount: lines.length,
        itemBuilder: (context, index) {
          final line = lines[index];
          final active = index == activeIndex;
          final lineKey = _lineKeys.putIfAbsent(index, GlobalKey.new);

          return Padding(
            key: lineKey,
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: InkWell(
              onTap: () => unawaited(widget.runtime.playback.seek(line.time)),
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Column(
                  crossAxisAlignment: centered
                      ? CrossAxisAlignment.center
                      : CrossAxisAlignment.start,
                  children: [
                    AnimatedDefaultTextStyle(
                      duration: SlimMotion.resolveDuration(
                        context,
                        SlimMotion.micro,
                      ),
                      curve: SlimMotion.easeOut,
                      style: TextStyle(
                        fontSize: active ? 22 : 17,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        height: 1.4,
                        color: active
                            ? palette.textPrimary
                            : palette.textSecondary.withValues(alpha: 0.58),
                      ),
                      child: Text(
                        line.text,
                        textAlign: centered ? TextAlign.center : TextAlign.left,
                      ),
                    ),
                    if (line.translation != null &&
                        line.translation!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        line.translation!,
                        textAlign: centered ? TextAlign.center : TextAlign.left,
                        style: TextStyle(
                          fontSize: active ? 14.5 : 13,
                          height: 1.35,
                          color: active
                              ? palette.textSecondary
                              : palette.textTertiary.withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
