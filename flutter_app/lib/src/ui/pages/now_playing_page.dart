import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart'
    show BoxParentData, PaintingContext, RenderBox, RenderShiftedBox;
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../playback/playback_core.dart';
import '../../playback/playback_state.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../widgets/apple_media_icons.dart';
import '../widgets/desktop_window_chrome.dart';

/// 沉浸全屏播放页（对标 Apple Music）：
/// - 桌面端独立顶部 [DesktopTitleBar] 分层，页面内容全部位于标题栏下方；
/// - 彻底移除顶部带文字的大液态玻璃按钮（桌面极简纯图标收起 + 底部紧凑居中次级工具行，
///   移动顶部极细下滑把手 + 底部三键纯图标工具栏）；
/// - 桌面左列按统一中轴线重排：居中封面、曲目信息与喜欢按钮、全宽主进度条、居中对称播控行，
///   以及默认仅显示单喇叭图标 + 队列按钮的紧凑次级工具行（点击喇叭平滑展开细轨音量条与静音键）；
/// - 封面低分辨率大半径平滑流光氛围背景（消除同心圆色带 banding）；
/// - 无实体圆盘的大粗实纯白播放/暂停图标 + Apple Music 风格纤细无常驻圆球进度轨；
/// - 大号粗体紧凑歌词 + 距离景深渐隐 + 上下边缘平滑遮罩。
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
  static const ValueKey<String> _mobileCoverStageKey = ValueKey<String>(
    'mobile-cover',
  );
  static const ValueKey<String> _mobileLyricsStageKey = ValueKey<String>(
    'mobile-lyrics',
  );

  late Listenable _pageListenable;
  final ValueNotifier<bool> _showMobileLyrics = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _desktopVolumeExpanded = ValueNotifier<bool>(
    false,
  );
  late final Widget Function(Widget, Animation<double>)
  _mobileStageTransitionBuilder = _buildMobileStageTransition;
  double _lastNonZeroVolume = 0.8;
  LyricPayload? _cachedLyricPayload;
  List<LyricLine> _cachedLyricLines = const <LyricLine>[];

  @override
  void initState() {
    super.initState();
    _pageListenable = _buildPageListenable();
  }

  Listenable _buildPageListenable() => Listenable.merge([
    widget.runtime.playback,
    widget.runtime.session,
  ]);

  @override
  void didUpdateWidget(covariant NowPlayingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      _pageListenable = _buildPageListenable();
    }
  }

  @override
  void dispose() {
    _showMobileLyrics.dispose();
    _desktopVolumeExpanded.dispose();
    super.dispose();
  }

  void _setMobileLyricsVisible(bool show) {
    if (_showMobileLyrics.value == show) return;
    _showMobileLyrics.value = show;
  }

  List<LyricLine> _visibleLyricLines(LyricPayload? payload) {
    if (payload == null) return const <LyricLine>[];
    if (identical(payload, _cachedLyricPayload)) return _cachedLyricLines;
    _cachedLyricPayload = payload;
    _cachedLyricLines = payload.lines
        .where((line) => line.text.trim().isNotEmpty)
        .toList(growable: false);
    return _cachedLyricLines;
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

  void _toggleMute(PlaybackState playback) {
    if (playback.volume > 0.001) {
      _lastNonZeroVolume = playback.volume;
      unawaited(widget.runtime.playback.setVolume(0.0));
    } else {
      final restore = _lastNonZeroVolume > 0.05 ? _lastNonZeroVolume : 0.8;
      unawaited(widget.runtime.playback.setVolume(restore));
    }
  }

  void _setVolume(double value) {
    final clamped = value.clamp(0.0, 1.0);
    if (clamped > 0.001) {
      _lastNonZeroVolume = clamped;
    }
    unawaited(widget.runtime.playback.setVolume(clamped));
  }

  void _toggleDesktopVolumePopover() {
    _desktopVolumeExpanded.value = !_desktopVolumeExpanded.value;
  }

  Widget _buildMobileStageTransition(
    Widget child,
    Animation<double> animation,
  ) {
    final enteringLyrics = child.key == _mobileLyricsStageKey;
    return _MobileStageTransition(
      animation: animation,
      slideBegin: enteringLyrics
          ? const Offset(0, 0.024)
          : const Offset(0, -0.018),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasDesktopTitleBar =
        widget.desktopChromeStyle != DesktopChromeStyle.none;

    return Material(
      key: const Key('now-playing-page'),
      color: const Color(0xFF121216),
      child: Stack(
        children: [
          // 封面流光氛围背景（延伸至标题栏底部，消除色带 banding）；
          // 独立订阅当前曲目封面，不随播放/进度通知整页重建。
          Positioned.fill(
            child: RepaintBoundary(
              child: _AmbientCoverLayer(
                key: const Key('now-playing-ambient-backdrop'),
                runtime: widget.runtime,
              ),
            ),
          ),
          Column(
            children: [
              // 桌面独立窗口标题栏（macOS 红绿灯 / Windows 三金刚 + 全宽拖拽），浮于流光背景之上
              DesktopTitleBar(
                chromeStyle: widget.desktopChromeStyle,
                desktopBridge: widget.runtime.desktopBridge,
                onDarkBackdrop: true,
              ),
              Expanded(
                child: SafeArea(
                  top: !hasDesktopTitleBar,
                  bottom: true,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final wide = constraints.maxWidth >= 820;
                      return ListenableBuilder(
                        listenable: _pageListenable,
                        builder: (context, _) {
                          final playback = widget.runtime.playback.state;
                          final session = widget.runtime.session.state;
                          final track = playback.current;
                          final liked = track != null &&
                              track.source == TrackSource.netease &&
                              session.isLiked(track.ncmId);
                          final lyricLines =
                              _visibleLyricLines(session.displayedLyric);
                          if (wide) {
                            return _buildWideLayout(
                              context: context,
                              constraints: constraints,
                              playback: playback,
                              track: track,
                              liked: liked,
                              lyricLines: lyricLines,
                            );
                          }
                          return _buildCompactLayout(
                            context: context,
                            constraints: constraints,
                            playback: playback,
                            track: track,
                            liked: liked,
                            lyricLines: lyricLines,
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWideLayout({
    required BuildContext context,
    required BoxConstraints constraints,
    required PlaybackState playback,
    required Track? track,
    required bool liked,
    required List<LyricLine> lyricLines,
  }) {
    final maxWidth = constraints.maxWidth;
    final maxHeight = constraints.maxHeight;
    final horizontalPad = maxWidth < 1040 ? 32.0 : 48.0;
    final columnGap = maxWidth < 1040 ? 36.0 : 52.0;
    final rowContentWidth = math.max(
      0.0,
      maxWidth - horizontalPad * 2 - columnGap,
    );
    final leftColumnMaxWidth = rowContentWidth * 5 / 11;
    final columnWidth = math.min(424.0, leftColumnMaxWidth);

    // 预留封面下方曲目信息、全宽主进度条、居中播控行与紧凑次级工具行的纵向空间（约 276px），
    // 并扣除顶部收起栏（44px）与内容上下内边距（32px），保证窄高/低矮窗口与 0 尺寸边界下均无溢出。
    final contentHeight = math.max(0.0, maxHeight - 76.0);
    const reservedBelowCover = 276.0;
    final maxCoverByWidth = math.max(0.0, columnWidth - 32.0);
    final maxCoverByHeight = contentHeight <= 0
        ? 0.0
        : math.max(
            0.0,
            math.min(
              contentHeight * 0.48,
              contentHeight - reservedBelowCover,
            ),
          );
    final coverSide = math.min(
      336.0,
      math.min(maxCoverByWidth, maxCoverByHeight),
    );
    final coverScale = playback.playing ? 1.0 : 0.95;
    // 播控行视觉居中且对称，宽度与封面呼应又兼顾 820px 窄窗间距，避免五键拉满列宽显得松散。
    final controlsWidth = math.min(
      columnWidth,
      math.max(
        292.0,
        math.min(coverSide + 24.0, 352.0),
      ),
    );

    return Column(
      children: [
        // 位于 DesktopTitleBar 下方的极简无框纯图标收起入口（无“收起”文字，无队列数字大胶囊）
        Padding(
          padding: const EdgeInsets.fromLTRB(26, 6, 26, 2),
          child: Row(
            children: [
              _ImmersiveIconButton(
                key: const Key('np-close-button'),
                tooltip: '收起播放页 (Esc)',
                hitSize: 36,
                onPressed: widget.onClose,
                child: Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 26,
                  color: Colors.white.withValues(alpha: 0.94),
                  shadows: [
                    Shadow(
                      color: Colors.black.withValues(alpha: 0.38),
                      blurRadius: 8,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
              const Spacer(),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              horizontalPad,
              4,
              horizontalPad,
              28,
            ),
            child: Row(
              children: [
                // 左侧：大封面 + 曲目信息 + 全宽主进度条 + 居中对称播控 + 紧凑居中次级工具行
                Expanded(
                  flex: 5,
                  child: Center(
                    child: ConstrainedBox(
                      key: const Key('np-desktop-left-column'),
                      constraints: const BoxConstraints(maxWidth: 424),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Center(
                            child: AnimatedScale(
                              scale: SlimMotion.reducedMotion(context)
                                  ? 1.0
                                  : coverScale,
                              duration: SlimMotion.resolveDuration(
                                context,
                                SlimMotion.standard,
                              ),
                              curve: SlimMotion.easeOut,
                              child: RepaintBoundary(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(18),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: playback.playing
                                              ? 0.44
                                              : 0.28,
                                        ),
                                        blurRadius: playback.playing
                                            ? 38
                                            : 22,
                                        spreadRadius: -6,
                                        offset: Offset(
                                          0,
                                          playback.playing ? 18 : 10,
                                        ),
                                      ),
                                    ],
                                  ),
                                  child: CoverArt(
                                    key: const Key('np-desktop-cover'),
                                    source: track?.cover,
                                    size: coverSide,
                                    borderRadius: 18,
                                    showBorder: false,
                                    heroTag: track != null
                                        ? 'np-cover-${track.id}'
                                        : null,
                                    preferLarge: true,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 26),
                          _buildTrackMetaRow(
                            context,
                            track,
                            liked,
                            showLikeButton: true,
                          ),
                          const SizedBox(height: 20),
                          _buildProgressSection(context, playback),
                          const SizedBox(height: 18),
                          Center(
                            child: SizedBox(
                              key: const Key('np-desktop-controls-row'),
                              width: controlsWidth,
                              child: _buildControlsRow(context, playback),
                            ),
                          ),
                          const SizedBox(height: 14),
                          _buildDesktopUtilityRow(context, playback),
                        ],
                      ),
                    ),
                  ),
                ),
                SizedBox(width: columnGap),
                // 右侧：Apple Music 风格大号粗体沉浸歌词
                Expanded(
                  flex: 6,
                  child: _NowPlayingLyricsPane(
                    runtime: widget.runtime,
                    trackId: track?.id,
                    lines: lyricLines,
                    centered: false,
                    wide: true,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCompactLayout({
    required BuildContext context,
    required BoxConstraints constraints,
    required PlaybackState playback,
    required Track? track,
    required bool liked,
    required List<LyricLine> lyricLines,
  }) {
    final coverSide = math.min(
      310.0,
      math.min(constraints.maxWidth - 56, constraints.maxHeight * 0.39),
    );
    final coverScale = playback.playing ? 1.0 : 0.94;
    final canLike = track != null &&
        track.source == TrackSource.netease &&
        track.ncmId != null;
    final reducedMotion = SlimMotion.reducedMotion(context);
    final stageDuration = SlimMotion.resolveDuration(
      context,
      SlimMotion.standard,
    );
    final stageExitDuration = SlimMotion.resolveDuration(
      context,
      SlimMotion.exit,
    );

    final coverStageChild = Center(
      key: _mobileCoverStageKey,
      child: GestureDetector(
        onTap: () => _setMobileLyricsVisible(true),
        child: AnimatedScale(
          scale: reducedMotion ? 1.0 : coverScale,
          duration: stageDuration,
          curve: SlimMotion.easeOut,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: playback.playing ? 0.44 : 0.28,
                  ),
                  blurRadius: playback.playing ? 34 : 20,
                  spreadRadius: -6,
                  offset: Offset(
                    0,
                    playback.playing ? 16 : 9,
                  ),
                ),
              ],
            ),
            child: CoverArt(
              source: track?.cover,
              size: math.max(168.0, coverSide),
              borderRadius: 18,
              showBorder: false,
              heroTag: track != null ? 'np-cover-${track.id}' : null,
              preferLarge: true,
            ),
          ),
        ),
      ),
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
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 18),
        child: Column(
          children: [
            // 移动端顶部极细居中下滑把手（点击或下滑均可跟手收起）
            Padding(
              key: const ValueKey('np-mobile-handle-slot'),
              padding: const EdgeInsets.only(top: 6, bottom: 10),
              child: Tooltip(
                message: '收起播放页',
                child: InkWell(
                  key: const Key('np-mobile-drag-handle'),
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(999),
                  splashFactory: NoSplash.splashFactory,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 6,
                    ),
                    child: Container(
                      width: 38,
                      height: 4.5,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.36),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // 封面 / 歌词主舞台：固定 Expanded 高度 + 叠层滑动槽位，切换期间舞台高度恒定、
            // 不挤压主舞台子树布局（避免 547→502→557 高度震荡与逐帧重排）。
            Expanded(
              key: const ValueKey('np-mobile-stage'),
              child: ValueListenableBuilder<bool>(
                valueListenable: _showMobileLyrics,
                builder: (context, showLyrics, _) {
                  final stageChild = showLyrics
                      ? _NowPlayingLyricsPane(
                          key: _mobileLyricsStageKey,
                          runtime: widget.runtime,
                          trackId: track?.id,
                          lines: lyricLines,
                          centered: false,
                          wide: false,
                        )
                      : coverStageChild;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: reducedMotion
                              ? KeyedSubtree(
                                  key: const ValueKey(
                                    'np-mobile-stage-content',
                                  ),
                                  child: stageChild,
                                )
                              : AnimatedSwitcher(
                                  key: const Key('np-mobile-content-switcher'),
                                  duration: stageDuration,
                                  reverseDuration: stageExitDuration,
                                  switchInCurve: SlimMotion.easeOut,
                                  switchOutCurve: SlimMotion.exitCurve,
                                  transitionBuilder:
                                      _mobileStageTransitionBuilder,
                                  child: stageChild,
                                ),
                        ),
                      ),
                      // 歌词视图下顶部紧凑曲目条：叠放于舞台上沿，独立重绘/重排边界，不挤占舞台高度
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: Align(
                            alignment: Alignment.topLeft,
                            child: _MobileRevealSlot(
                              key: const Key('np-mobile-lyrics-header-slot'),
                              visible: showLyrics,
                              alignment: Alignment.topLeft,
                              slideBegin: const Offset(0, -0.12),
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: _buildCompactLyricsHeader(
                                  context,
                                  track,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // 封面视图下曲目信息：叠放于舞台下沿，独立重绘/重排边界，收起完成后卸载
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: Align(
                            alignment: Alignment.bottomLeft,
                            child: _MobileRevealSlot(
                              key: const Key('np-mobile-meta-slot'),
                              visible: !showLyrics,
                              alignment: Alignment.bottomLeft,
                              slideBegin: const Offset(0, 0.12),
                              child: Padding(
                                padding: const EdgeInsets.only(top: 16),
                                child: _buildTrackMetaRow(
                                  context,
                                  track,
                                  liked,
                                  showLikeButton: false,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            _buildProgressSection(context, playback),
            const SizedBox(height: 12),
            _buildControlsRow(context, playback),
            const SizedBox(height: 14),
            // 移动端底部极简纯图标工具栏（歌词切换 / 红心 / 播放队列，无大文字胶囊）
            RepaintBoundary(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: _showMobileLyrics,
                    builder: (context, showLyrics, _) {
                      return _ImmersiveIconButton(
                        key: const Key('np-mobile-lyrics-toggle'),
                        tooltip: showLyrics ? '查看封面' : '查看歌词',
                        hitSize: 40,
                        active: showLyrics,
                        onPressed: () => _setMobileLyricsVisible(!showLyrics),
                        child: Icon(
                          Icons.lyrics_rounded,
                          size: 21,
                          color: showLyrics
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.64),
                        ),
                      );
                    },
                  ),
                  _ImmersiveIconButton(
                    tooltip: canLike
                        ? (liked ? '取消喜欢' : '喜欢')
                        : '仅网易云曲目支持红心',
                    hitSize: 40,
                    onPressed: canLike
                        ? () => unawaited(_toggleLike(track))
                        : null,
                    child: Icon(
                      liked
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      size: 21,
                      color: !canLike
                          ? Colors.white.withValues(alpha: 0.24)
                          : (liked
                              ? context.palette.accent
                              : Colors.white.withValues(alpha: 0.68)),
                    ),
                  ),
                  _ImmersiveIconButton(
                    key: const Key('np-queue-button'),
                    tooltip: '播放队列',
                    hitSize: 40,
                    active: widget.queueOpen,
                    onPressed: widget.onToggleQueue,
                    child: Icon(
                      Icons.queue_music_rounded,
                      size: 22,
                      color: widget.queueOpen
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.68),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactLyricsHeader(BuildContext context, Track? track) {
    final artistLine = track == null
        ? '未选择曲目'
        : (track.artists.isEmpty ? '未知歌手' : track.artists.join(' / '));
    return GestureDetector(
      key: const Key('np-mobile-lyrics-header'),
      onTap: () => _setMobileLyricsVisible(false),
      behavior: HitTestBehavior.opaque,
      child: Row(
        children: [
          CoverArt(
            source: track?.cover,
            size: 46,
            borderRadius: 10,
            showBorder: false,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track == null
                      ? '暂无播放曲目'
                      : (track.title.isEmpty ? '未命名曲目' : track.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  artistLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.64),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrackMetaRow(
    BuildContext context,
    Track? track,
    bool liked, {
    required bool showLikeButton,
  }) {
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
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                track == null
                    ? '暂无播放曲目'
                    : (track.title.isEmpty ? '未命名曲目' : track.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  color: Colors.white,
                  height: 1.22,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                artistLine.isEmpty ? '未知歌手' : artistLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                  color: Colors.white.withValues(alpha: 0.66),
                  height: 1.25,
                ),
              ),
            ],
          ),
        ),
        if (showLikeButton &&
            track != null &&
            track.source == TrackSource.netease)
          _ImmersiveIconButton(
            tooltip: liked ? '取消喜欢' : '喜欢',
            hitSize: 38,
            onPressed: () => unawaited(_toggleLike(track)),
            child: Icon(
              liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
              size: 22,
              color: liked
                  ? palette.accent
                  : Colors.white.withValues(alpha: 0.78),
            ),
          ),
      ],
    );
  }

  Widget _buildProgressSection(BuildContext context, PlaybackState playback) {
    return RepaintBoundary(
      child: _NowPlayingProgressSection(
        positionListenable: widget.runtime.playback.positionListenable,
        duration: playback.duration,
        error: playback.error,
        onSeek: (target) => unawaited(widget.runtime.playback.seek(target)),
      ),
    );
  }

  Widget _buildControlsRow(BuildContext context, PlaybackState playback) {
    final hasQueue = playback.queue.isNotEmpty;
    final primaryColor = hasQueue
        ? Colors.white
        : Colors.white.withValues(alpha: 0.30);

    return RepaintBoundary(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _ImmersiveIconButton(
            tooltip: playback.shuffle ? '关闭随机播放' : '随机播放',
            hitSize: 38,
            active: playback.shuffle,
            onPressed: widget.runtime.playback.toggleShuffle,
            child: Icon(
              Icons.shuffle_rounded,
              size: 20,
              color: playback.shuffle
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.54),
            ),
          ),
          _ImmersiveIconButton(
            tooltip: '上一首',
            hitSize: 48,
            onPressed: hasQueue ? widget.runtime.playback.prev : null,
            child: AppleSkipPrevIcon(size: 30, color: primaryColor),
          ),
          // 彻底移除 56x56 白色实体大圆盘：改用大而粗实的纯白播放/暂停图标
          Tooltip(
            message: playback.playing ? '暂停' : '播放',
            child: SlimPressable(
              enabled: hasQueue,
              pressedScale: 0.86,
              child: Material(
                key: const Key('now-playing-play-pause'),
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: hasQueue
                      ? () => unawaited(widget.runtime.playback.togglePlay())
                      : null,
                  customBorder: const CircleBorder(),
                  splashFactory: NoSplash.splashFactory,
                  hoverColor: Colors.white.withValues(alpha: 0.10),
                  splashColor: Colors.white.withValues(alpha: 0.16),
                  highlightColor: Colors.white.withValues(alpha: 0.12),
                  child: SizedBox(
                    width: 58,
                    height: 58,
                    child: Center(
                      child: SlimPlayIconSwitcher(
                        child: playback.loading || playback.buffering
                            ? SizedBox(
                                key: const ValueKey('loading'),
                                width: 28,
                                height: 28,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.6,
                                  color: primaryColor,
                                ),
                              )
                            : playback.playing
                                ? ApplePauseIcon(
                                    key: const ValueKey('pause'),
                                    size: 40,
                                    color: primaryColor,
                                  )
                                : ApplePlayIcon(
                                    key: const ValueKey('play'),
                                    size: 40,
                                    color: primaryColor,
                                  ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _ImmersiveIconButton(
            tooltip: '下一首',
            hitSize: 48,
            onPressed: hasQueue ? () => widget.runtime.playback.next() : null,
            child: AppleSkipNextIcon(size: 30, color: primaryColor),
          ),
          _ImmersiveIconButton(
            tooltip: switch (playback.repeat) {
              RepeatMode.off => '顺序播放',
              RepeatMode.all => '列表循环',
              RepeatMode.one => '单曲循环',
            },
            hitSize: 38,
            active: playback.repeat != RepeatMode.off,
            onPressed: widget.runtime.playback.cycleRepeat,
            child: Icon(
              playback.repeat == RepeatMode.one
                  ? Icons.repeat_one_rounded
                  : Icons.repeat_rounded,
              size: 20,
              color: playback.repeat != RepeatMode.off
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.54),
            ),
          ),
        ],
      ),
    );
  }

  /// 桌面端播控下方紧凑居中次级工具行：
  /// 默认仅展示单个喇叭图标（点击平滑展开细轨音量条与专用静音按钮）与播放队列图标，
  /// 两者以细竖线分隔整体居中于播控下方，避免旧版左右贴边形成空洞或失衡。
  /// 主播放进度条仍是左侧列唯一的全宽醒目进度轨；音量条使用更细轨道与更低不透明度，
  /// 避免与主播放进度条争夺视觉重心。
  Widget _buildDesktopUtilityRow(BuildContext context, PlaybackState playback) {
    final isMuted = playback.volume <= 0.001;
    final volumePercent = (playback.volume.clamp(0.0, 1.0) * 100).round();
    final volIcon = isMuted
        ? Icons.volume_off_rounded
        : (playback.volume < 0.45
            ? Icons.volume_down_rounded
            : Icons.volume_up_rounded);

    return RepaintBoundary(
      child: ValueListenableBuilder<bool>(
        valueListenable: _desktopVolumeExpanded,
        builder: (context, expanded, _) {
          final toggleTooltip = expanded
              ? '收起音量'
              : (isMuted ? '已静音 · 展开音量' : '音量 $volumePercent% · 展开调节');
          return Center(
            child: Row(
              key: const Key('np-desktop-utility-row'),
              mainAxisSize: MainAxisSize.min,
              children: [
                _ImmersiveIconButton(
                  key: const Key('np-desktop-volume-button'),
                  tooltip: toggleTooltip,
                  semanticValue: isMuted ? '已静音' : '$volumePercent%',
                  expanded: expanded,
                  hitSize: 36,
                  active: expanded,
                  onPressed: _toggleDesktopVolumePopover,
                  child: Icon(
                    volIcon,
                    size: 19,
                    color: expanded
                        ? Colors.white
                        : Colors.white.withValues(
                            alpha: isMuted ? 0.86 : 0.66,
                          ),
                  ),
                ),
                _DesktopVolumeRevealSlot(
                  key: const Key('np-desktop-volume-reveal'),
                  visible: expanded,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(width: 6),
                      SizedBox(
                        key: const Key('np-desktop-volume-slider'),
                        width: 104,
                        child: _AppleProgressBar(
                          key: const Key('np-desktop-volume-bar'),
                          trackKey: const Key('np-desktop-volume-track'),
                          fillKey: const Key('np-desktop-volume-fill'),
                          semanticLabel: '音量',
                          value: playback.volume.clamp(0.0, 1.0),
                          enabled: true,
                          idleHeight: 3.0,
                          activeHeight: 4.5,
                          idleTrackAlpha: 0.12,
                          emphasizedTrackAlpha: 0.20,
                          idleActiveAlpha: 0.46,
                          emphasizedActiveAlpha: 0.82,
                          disabledActiveAlpha: 0.18,
                          onChangeStart: _setVolume,
                          onChanged: _setVolume,
                          onChangeEnd: _setVolume,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _ImmersiveIconButton(
                        key: const Key('np-desktop-mute-button'),
                        tooltip: isMuted ? '取消静音' : '静音',
                        semanticValue: isMuted ? '已静音' : '未静音',
                        toggled: isMuted,
                        hitSize: 30,
                        onPressed: () => _toggleMute(playback),
                        child: Icon(
                          isMuted
                              ? Icons.volume_up_rounded
                              : Icons.volume_off_rounded,
                          size: 17,
                          color: Colors.white.withValues(
                            alpha: isMuted ? 0.86 : 0.62,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  width: 1,
                  height: 14,
                  margin: const EdgeInsets.symmetric(horizontal: 10),
                  color: Colors.white.withValues(alpha: 0.14),
                ),
                _ImmersiveIconButton(
                  key: const Key('np-queue-button'),
                  tooltip: '播放队列',
                  hitSize: 36,
                  active: widget.queueOpen,
                  onPressed: widget.onToggleQueue,
                  child: Icon(
                    Icons.queue_music_rounded,
                    size: 20,
                    color: widget.queueOpen
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.68),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

}

double _lyricOpacityFor(int index, int activeIndex) {
  if (activeIndex < 0) {
    if (index == 0) return 0.72;
    if (index == 1) return 0.44;
    if (index == 2) return 0.30;
    return 0.22;
  }
  if (index == activeIndex) return 1.0;
  final distance = (index - activeIndex).abs();
  final isPast = index < activeIndex;
  if (distance == 1) return isPast ? 0.36 : 0.48;
  if (distance == 2) return isPast ? 0.24 : 0.32;
  return 0.18;
}

/// 独立订阅进度 notifier 的进度条与时间区：位置 tick 仅重绘本区，不触发整页重建。
class _NowPlayingProgressSection extends StatefulWidget {
  const _NowPlayingProgressSection({
    required this.positionListenable,
    required this.duration,
    required this.error,
    required this.onSeek,
  });

  final ValueListenable<Duration> positionListenable;
  final Duration duration;
  final String error;
  final ValueChanged<Duration> onSeek;

  @override
  State<_NowPlayingProgressSection> createState() =>
      _NowPlayingProgressSectionState();
}

class _NowPlayingProgressSectionState
    extends State<_NowPlayingProgressSection> {
  double? _draggingProgress;

  void _commitSeek(double ratio) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return;
    final target = Duration(
      milliseconds: (totalMs * ratio.clamp(0.0, 1.0)).round(),
    );
    widget.onSeek(target);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Duration>(
      valueListenable: widget.positionListenable,
      builder: (context, position, _) {
        final duration = widget.duration;
        final durationMs = duration.inMilliseconds;
        final raw = durationMs > 0
            ? (position.inMilliseconds / durationMs).clamp(0.0, 1.0)
            : 0.0;
        final value = _draggingProgress ?? raw;
        final pos = _draggingProgress != null && durationMs > 0
            ? Duration(
                milliseconds: (durationMs * _draggingProgress!).round(),
              )
            : position;

        return Column(
          children: [
            _AppleProgressBar(
              key: const Key('np-seek-bar'),
              trackKey: const Key('np-seek-bar-track'),
              fillKey: const Key('np-seek-bar-fill'),
              semanticLabel: '播放进度',
              value: value,
              enabled: durationMs > 0,
              onChangeStart: (v) => setState(() => _draggingProgress = v),
              onChanged: (v) => setState(() => _draggingProgress = v),
              onChangeEnd: (v) {
                setState(() => _draggingProgress = null);
                _commitSeek(v);
              },
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Text(
                  formatTime(pos),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.56),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                if (widget.error.isNotEmpty)
                  Flexible(
                    child: Text(
                      widget.error,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFFFF8A80),
                      ),
                    ),
                  ),
                const Spacer(),
                Text(
                  formatTime(duration),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.56),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

/// 歌词滚动面板：由自身持有行进度 notifier 与滚动定位，
/// 仅在当前行变化时更新对应行，同一句内进度 tick 零重建。
class _NowPlayingLyricsPane extends StatefulWidget {
  const _NowPlayingLyricsPane({
    super.key,
    required this.runtime,
    required this.trackId,
    required this.lines,
    required this.centered,
    required this.wide,
  });

  final AppRuntime runtime;
  final String? trackId;
  final List<LyricLine> lines;
  final bool centered;
  final bool wide;

  @override
  State<_NowPlayingLyricsPane> createState() => _NowPlayingLyricsPaneState();
}

class _NowPlayingLyricsPaneState extends State<_NowPlayingLyricsPane> {
  final ScrollController _lyricScroll = ScrollController();
  final Map<int, GlobalKey> _lineKeys = <int, GlobalKey>{};
  final ValueNotifier<int> _activeIndex = ValueNotifier<int>(-1);
  bool _userScrollingLyrics = false;
  Timer? _resumeAutoFollowTimer;
  String? _lastScheduledTrackId;
  int _lastScheduledIndex = -1;

  int _computeActiveIndex() {
    if (widget.lines.isEmpty) return -1;
    return findActiveLyricIndex(
      widget.lines,
      widget.runtime.playback.state.position,
    );
  }

  @override
  void initState() {
    super.initState();
    _activeIndex.value = _computeActiveIndex();
    widget.runtime.playback.positionListenable.addListener(
      _handlePositionChanged,
    );
    _scheduleAlign(_activeIndex.value, immediate: true);
  }

  @override
  void didUpdateWidget(covariant _NowPlayingLyricsPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      oldWidget.runtime.playback.positionListenable.removeListener(
        _handlePositionChanged,
      );
      widget.runtime.playback.positionListenable.addListener(
        _handlePositionChanged,
      );
    }
    final trackChanged = widget.trackId != oldWidget.trackId;
    final linesChanged = !identical(widget.lines, oldWidget.lines);
    if (trackChanged || linesChanged) {
      if (trackChanged) {
        _lineKeys.clear();
      }
      _resumeAutoFollowTimer?.cancel();
      _resumeAutoFollowTimer = null;
      _userScrollingLyrics = false;
      _lastScheduledIndex = -1;
      final next = _computeActiveIndex();
      if (_activeIndex.value != next) {
        _activeIndex.value = next;
      }
      _scheduleAlign(next, immediate: true);
    }
  }

  @override
  void dispose() {
    widget.runtime.playback.positionListenable.removeListener(
      _handlePositionChanged,
    );
    _resumeAutoFollowTimer?.cancel();
    _activeIndex.dispose();
    _lyricScroll.dispose();
    super.dispose();
  }

  void _handlePositionChanged() {
    if (!mounted) return;
    final next = _computeActiveIndex();
    if (next == _activeIndex.value) return;
    _activeIndex.value = next;
    _scheduleAlign(next, immediate: false);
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

  void _scheduleAlign(int activeIndex, {required bool immediate}) {
    if (activeIndex < 0 || _userScrollingLyrics) return;
    if (!immediate &&
        widget.trackId == _lastScheduledTrackId &&
        activeIndex == _lastScheduledIndex) {
      return;
    }
    _lastScheduledTrackId = widget.trackId;
    _lastScheduledIndex = activeIndex;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrollingLyrics) return;
      final ctx = _lineKeys[activeIndex]?.currentContext;
      final reduced = SlimMotion.reducedMotion(context);
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.36,
          duration: (immediate || reduced)
              ? Duration.zero
              : const Duration(milliseconds: 340),
          curve: SlimMotion.easeOut,
        );
        return;
      }
      if (!_lyricScroll.hasClients) return;
      final position = _lyricScroll.position;
      final count = widget.lines.length;
      if (!position.hasContentDimensions || count <= 1) return;
      final target =
          (position.maxScrollExtent * activeIndex / (count - 1)).clamp(
            0.0,
            position.maxScrollExtent,
          );
      if ((position.pixels - target).abs() <= position.viewportDimension * 0.5) {
        return;
      }
      _lyricScroll.jumpTo(target);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _userScrollingLyrics) return;
        final fallbackCtx = _lineKeys[activeIndex]?.currentContext;
        if (fallbackCtx == null) return;
        Scrollable.ensureVisible(
          fallbackCtx,
          alignment: 0.36,
          duration: Duration.zero,
        );
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = widget.lines;
    if (widget.trackId == null || lines.isEmpty) {
      return Center(
        child: Text(
          widget.trackId == null ? '暂无播放曲目' : '暂无歌词',
          style: TextStyle(
            fontSize: widget.wide ? 22 : 18,
            fontWeight: FontWeight.w700,
            color: Colors.white.withValues(alpha: 0.36),
          ),
        ),
      );
    }

    final reduced = SlimMotion.reducedMotion(context);

    return RepaintBoundary(
      child: ShaderMask(
        shaderCallback: (bounds) {
          final height = bounds.height;
          if (widget.wide || height <= 0) {
            return const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0.0, 0.12, 0.86, 1.0],
            ).createShader(bounds);
          }
          // 移动端顶部副表头高约 54px（46px 小封面 + 8px 底距）：
          // 表头覆盖区（0..56px）保持全透明，随后在 56..76px 平滑过渡到实显，
          // 滚动歌词干净穿入表头后方渐隐区，不与曲目名/封面文字相撞；底部渐隐保持顺滑。
          final zeroStop = (56.0 / height).clamp(0.0, 0.30).toDouble();
          final fullStop = (76.0 / height)
              .clamp(zeroStop + 0.01, 0.42)
              .toDouble();
          return LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [
              Colors.transparent,
              Colors.transparent,
              Colors.white,
              Colors.white,
              Colors.transparent,
            ],
            stops: [0.0, zeroStop, fullStop, 0.86, 1.0],
          ).createShader(bounds);
        },
        blendMode: BlendMode.dstIn,
        child: NotificationListener<ScrollNotification>(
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
            key: const Key('now-playing-lyrics-list'),
            controller: _lyricScroll,
            padding: EdgeInsets.symmetric(
              vertical: widget.wide ? 110 : 72,
              horizontal: widget.wide ? 6 : 2,
            ),
            itemCount: lines.length,
            itemBuilder: (context, index) {
              final line = lines[index];
              final lineKey = _lineKeys.putIfAbsent(index, GlobalKey.new);
              return Padding(
                key: lineKey,
                padding: EdgeInsets.symmetric(
                  vertical: widget.wide ? 6.5 : 5.5,
                ),
                child: _LyricLineTile(
                  index: index,
                  text: line.text,
                  translation: line.translation,
                  activeIndexListenable: _activeIndex,
                  centered: widget.centered,
                  wide: widget.wide,
                  reducedMotion: reduced,
                  onTap: () =>
                      unawaited(widget.runtime.playback.seek(line.time)),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 桌面端音量展开条平滑显隐容器：
/// 通过单一动画控制器同步驱动水平裁剪、淡入与轻位移；
/// 展开遵循 [SlimMotion.standard] / [SlimMotion.easeOut]，收起遵循
/// [SlimMotion.exit] / [SlimMotion.exitCurve]；完全收起后卸载子树，
/// 避免隐藏滑块残留语义节点或占据布局宽度。
class _DesktopVolumeRevealSlot extends StatefulWidget {
  const _DesktopVolumeRevealSlot({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  State<_DesktopVolumeRevealSlot> createState() =>
      _DesktopVolumeRevealSlotState();
}

class _DesktopVolumeRevealSlotState extends State<_DesktopVolumeRevealSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _animation;
  late final Animation<Offset> _slideAnimation;
  bool _syncingVisibility = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: SlimMotion.standard,
      reverseDuration: SlimMotion.exit,
      value: widget.visible ? 1.0 : 0.0,
    );
    _animation = CurvedAnimation(
      parent: _controller,
      curve: SlimMotion.easeOut,
      reverseCurve: SlimMotion.exitCurve,
    )..addStatusListener(_handleStatusChanged);
    _slideAnimation = Tween<Offset>(
      begin: const Offset(-0.08, 0),
      end: Offset.zero,
    ).animate(_animation);
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (_syncingVisibility) return;
    if (status.isDismissed && mounted) {
      setState(() {});
    }
  }

  void _syncVisualState() {
    if (SlimMotion.reducedMotion(context)) {
      _snapToTarget();
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  void _snapToTarget() {
    _syncingVisibility = true;
    try {
      _controller.value = widget.visible ? 1.0 : 0.0;
    } finally {
      _syncingVisibility = false;
    }
  }

  @override
  void didUpdateWidget(covariant _DesktopVolumeRevealSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      _syncVisualState();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (SlimMotion.reducedMotion(context) &&
        !_controller.isDismissed &&
        !_controller.isCompleted) {
      _snapToTarget();
    }
  }

  @override
  void dispose() {
    _animation.removeStatusListener(_handleStatusChanged);
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }

    return IgnorePointer(
      ignoring: !widget.visible,
      child: SizeTransition(
        axis: Axis.horizontal,
        alignment: Alignment.centerLeft,
        sizeFactor: _animation,
        child: FadeTransition(
          opacity: _animation,
          child: SlideTransition(
            position: _slideAnimation,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 移动端条件区域平滑展开/收起容器：
/// 通过单一动画控制器同步驱动尺寸裁剪、淡入淡出与轻微位移；
/// 入场遵循 [SlimMotion.standard] / [SlimMotion.easeOut]，退场遵循
/// [SlimMotion.exit] / [SlimMotion.exitCurve]；完全收起后卸载子节点，
/// 避免隐藏内容残留语义节点或触发多余的封面请求。
class _MobileRevealSlot extends StatefulWidget {
  const _MobileRevealSlot({
    super.key,
    required this.visible,
    required this.alignment,
    required this.child,
    this.slideBegin = Offset.zero,
  });

  final bool visible;
  final Alignment alignment;
  final Offset slideBegin;
  final Widget child;

  @override
  State<_MobileRevealSlot> createState() => _MobileRevealSlotState();
}

class _MobileRevealSlotState extends State<_MobileRevealSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _animation;
  late final Animation<Offset> _slideAnimation;
  bool _syncingVisibility = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: SlimMotion.standard,
      reverseDuration: SlimMotion.exit,
      value: widget.visible ? 1.0 : 0.0,
    );
    _animation = CurvedAnimation(
      parent: _controller,
      curve: SlimMotion.easeOut,
      reverseCurve: SlimMotion.exitCurve,
    )..addStatusListener(_handleStatusChanged);
    _slideAnimation = Tween<Offset>(
      begin: widget.slideBegin,
      end: Offset.zero,
    ).animate(_animation);
  }

  void _handleStatusChanged(AnimationStatus status) {
    if (_syncingVisibility) return;
    if (status.isDismissed && mounted) {
      setState(() {});
    }
  }

  void _syncVisualState() {
    if (SlimMotion.reducedMotion(context)) {
      _snapToTarget();
    } else if (widget.visible) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  void _snapToTarget() {
    _syncingVisibility = true;
    try {
      _controller.value = widget.visible ? 1.0 : 0.0;
    } finally {
      _syncingVisibility = false;
    }
  }

  @override
  void didUpdateWidget(covariant _MobileRevealSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      _syncVisualState();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (SlimMotion.reducedMotion(context) &&
        !_controller.isDismissed &&
        !_controller.isCompleted) {
      _snapToTarget();
    }
  }

  @override
  void dispose() {
    _animation.removeStatusListener(_handleStatusChanged);
    _animation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible && _controller.isDismissed) {
      return const SizedBox.shrink();
    }

    Widget content = RepaintBoundary(child: widget.child);
    if (widget.slideBegin != Offset.zero) {
      content = SlideTransition(
        position: _slideAnimation,
        child: content,
      );
    }

    return IgnorePointer(
      ignoring: !widget.visible,
      child: _RevealSizeBox(
        sizeFactor: _animation,
        alignment: widget.alignment,
        child: FadeTransition(
          opacity: _animation,
          child: content,
        ),
      ),
    );
  }
}

/// 与 [SizeTransition] 视觉一致的单层垂直尺寸显隐盒：
/// 一步完成高度插值、对齐定位与裁剪，不额外嵌套 ClipRect/Align 重排链。
class _RevealSizeBox extends AnimatedWidget {
  const _RevealSizeBox({
    required Animation<double> sizeFactor,
    required this.alignment,
    required this.child,
  }) : super(listenable: sizeFactor);

  Animation<double> get sizeFactor => listenable as Animation<double>;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return _RevealSizeRenderWidget(
      factor: math.max(sizeFactor.value, 0.0),
      alignment: alignment,
      child: child,
    );
  }
}

class _RevealSizeRenderWidget extends SingleChildRenderObjectWidget {
  const _RevealSizeRenderWidget({
    required this.factor,
    required this.alignment,
    required super.child,
  });

  final double factor;
  final Alignment alignment;

  @override
  _RenderRevealSizeBox createRenderObject(BuildContext context) {
    return _RenderRevealSizeBox(
      factor: factor,
      alignment: alignment,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderRevealSizeBox renderObject,
  ) {
    renderObject
      ..factor = factor
      ..alignment = alignment;
  }
}

class _RenderRevealSizeBox extends RenderShiftedBox {
  _RenderRevealSizeBox({
    required double factor,
    required Alignment alignment,
  })  : _factor = factor.clamp(0.0, 1.0),
        _align = alignment,
        super(null);

  double _factor;
  set factor(double value) {
    final clamped = value.clamp(0.0, 1.0);
    if (_factor == clamped) return;
    _factor = clamped;
    markNeedsLayout();
  }

  Alignment _align;
  Alignment get alignment => _align;
  set alignment(Alignment value) {
    if (_align == value) return;
    _align = value;
    markNeedsLayout();
  }

  @override
  Size computeDryLayout(covariant BoxConstraints constraints) {
    final RenderBox? child = this.child;
    if (child == null) return constraints.smallest;
    final Size childSize = child.getDryLayout(constraints.loosen());
    return constraints.constrain(
      Size(childSize.width, childSize.height * _factor),
    );
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    final Size childSize = child.size;
    size = constraints.constrain(
      Size(childSize.width, childSize.height * _factor),
    );
    final BoxParentData childParentData = child.parentData! as BoxParentData;
    childParentData.offset = alignment.alongOffset(
      (size - childSize) as Offset,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null || _factor <= 0.0 || size.isEmpty) return;
    final BoxParentData childParentData = child.parentData! as BoxParentData;
    context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      (PaintingContext context, Offset offset) {
        context.paintChild(child, offset + childParentData.offset);
      },
    );
  }
}

/// 单行大号粗体歌词项：带景深缩放、柔和悬停底色与紧凑译文排版。
/// 仅监听行活跃索引变化，同一句内进度 tick 不会触发任何行重建。
class _LyricLineTile extends StatefulWidget {
  const _LyricLineTile({
    required this.index,
    required this.text,
    required this.translation,
    required this.activeIndexListenable,
    required this.centered,
    required this.wide,
    required this.reducedMotion,
    required this.onTap,
  });

  final int index;
  final String text;
  final String? translation;
  final ValueListenable<int> activeIndexListenable;
  final bool centered;
  final bool wide;
  final bool reducedMotion;
  final VoidCallback onTap;

  @override
  State<_LyricLineTile> createState() => _LyricLineTileState();
}

class _LyricLineTileState extends State<_LyricLineTile> {
  bool _active = false;
  double _opacity = 1.0;
  double _fontSize = 21.0;
  double _translationSize = 13.5;

  @override
  void initState() {
    super.initState();
    _computeVisualState();
    widget.activeIndexListenable.addListener(_handleActiveIndexChanged);
  }

  @override
  void didUpdateWidget(covariant _LyricLineTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.activeIndexListenable,
      widget.activeIndexListenable,
    )) {
      oldWidget.activeIndexListenable.removeListener(_handleActiveIndexChanged);
      widget.activeIndexListenable.addListener(_handleActiveIndexChanged);
    }
    _computeVisualState();
  }

  @override
  void dispose() {
    widget.activeIndexListenable.removeListener(_handleActiveIndexChanged);
    super.dispose();
  }

  void _computeVisualState() {
    final activeIndex = widget.activeIndexListenable.value;
    _active = activeIndex == widget.index;
    _opacity = _lyricOpacityFor(widget.index, activeIndex);
    _fontSize = _active
        ? (widget.wide ? 32.0 : 25.0)
        : (widget.wide ? 25.0 : 21.0);
    _translationSize = _active
        ? (widget.wide ? 17.0 : 15.0)
        : (widget.wide ? 14.5 : 13.5);
  }

  void _handleActiveIndexChanged() {
    if (!mounted) return;
    final activeIndex = widget.activeIndexListenable.value;
    final nextActive = activeIndex == widget.index;
    final nextOpacity = _lyricOpacityFor(widget.index, activeIndex);
    final nextFontSize = nextActive
        ? (widget.wide ? 32.0 : 25.0)
        : (widget.wide ? 25.0 : 21.0);
    final nextTranslationSize = nextActive
        ? (widget.wide ? 17.0 : 15.0)
        : (widget.wide ? 14.5 : 13.5);
    if (_active == nextActive &&
        _opacity == nextOpacity &&
        _fontSize == nextFontSize &&
        _translationSize == nextTranslationSize) {
      return;
    }
    setState(() {
      _active = nextActive;
      _opacity = nextOpacity;
      _fontSize = nextFontSize;
      _translationSize = nextTranslationSize;
    });
  }

  @override
  Widget build(BuildContext context) {
    final duration =
        widget.reducedMotion ? Duration.zero : SlimMotion.standard;
    final translation = widget.translation;
    final hasTrans = translation != null && translation.trim().isNotEmpty;
    final active = _active;
    final opacity = _opacity;
    // 继承主题字体栈（fontFamily / fontFamilyFallback 等），避免裸 TextStyle 覆写默认字体族。
    final inheritedTextStyle = DefaultTextStyle.of(context).style;

    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(14),
        splashFactory: NoSplash.splashFactory,
        hoverColor: Colors.white.withValues(alpha: 0.08),
        splashColor: Colors.white.withValues(alpha: 0.12),
        highlightColor: Colors.white.withValues(alpha: 0.08),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: AnimatedScale(
            scale: widget.reducedMotion ? 1.0 : (active ? 1.0 : 0.96),
            alignment: widget.centered
                ? Alignment.center
                : Alignment.centerLeft,
            duration: duration,
            curve: SlimMotion.easeOut,
            child: Column(
              crossAxisAlignment: widget.centered
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              children: [
                AnimatedDefaultTextStyle(
                  duration: duration,
                  curve: SlimMotion.easeOut,
                  style: inheritedTextStyle.copyWith(
                    fontSize: _fontSize,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w700,
                    height: 1.24,
                    letterSpacing: active ? -0.4 : -0.25,
                    color: Colors.white.withValues(alpha: opacity),
                  ),
                  child: Text(
                    widget.text,
                    textAlign: widget.centered
                        ? TextAlign.center
                        : TextAlign.left,
                  ),
                ),
                if (hasTrans) ...[
                  const SizedBox(height: 3.5),
                  AnimatedDefaultTextStyle(
                    duration: duration,
                    curve: SlimMotion.easeOut,
                    style: inheritedTextStyle.copyWith(
                      fontSize: _translationSize,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      height: 1.28,
                      color: Colors.white.withValues(
                        alpha: (opacity * 0.78).clamp(0.14, 0.80),
                      ),
                    ),
                    child: Text(
                      translation,
                      textAlign: widget.centered
                          ? TextAlign.center
                          : TextAlign.left,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 固定高度主舞台的封面/歌词转场包装：
/// 由 AnimatedSwitcher 驱动透明度/轻位移/微缩放，并为舞台子内容建立独立重绘层。
class _MobileStageTransition extends StatelessWidget {
  const _MobileStageTransition({
    required this.animation,
    required this.slideBegin,
    required this.child,
  });

  final Animation<double> animation;
  final Offset slideBegin;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: slideBegin,
          end: Offset.zero,
        ).animate(animation),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.985, end: 1.0).animate(animation),
          child: RepaintBoundary(child: child),
        ),
      ),
    );
  }
}

/// 沉浸页极简纯图标按钮：无框、无文字胶囊；悬停或激活时仅浮现轻柔半透明圆形底。
class _ImmersiveIconButton extends StatelessWidget {
  const _ImmersiveIconButton({
    super.key,
    required this.tooltip,
    required this.hitSize,
    required this.onPressed,
    required this.child,
    this.active = false,
    this.semanticValue,
    this.expanded,
    this.toggled,
  });

  final String tooltip;
  final double hitSize;
  final VoidCallback? onPressed;
  final Widget child;
  final bool active;
  final String? semanticValue;
  final bool? expanded;
  final bool? toggled;

  @override
  Widget build(BuildContext context) {
    Widget button = RepaintBoundary(
      child: Tooltip(
        message: tooltip,
        child: SlimPressable(
          enabled: onPressed != null,
          pressedScale: 0.88,
          child: Material(
            color: active
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              onTap: onPressed,
              customBorder: const CircleBorder(),
              splashFactory: NoSplash.splashFactory,
              hoverColor: Colors.white.withValues(alpha: 0.12),
              splashColor: Colors.white.withValues(alpha: 0.18),
              highlightColor: Colors.white.withValues(alpha: 0.14),
              child: SizedBox(
                width: hitSize,
                height: hitSize,
                child: Center(child: child),
              ),
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: onPressed != null,
      value: semanticValue,
      expanded: expanded,
      toggled: toggled,
      child: button,
    );
  }
}

/// Apple Music 风格纤细无常驻圆球进度/音量轨道：悬停或拖拽时平滑微增粗并提亮。
/// 主播放进度条沿用默认全宽高权重参数；次级音量条通过更细轨道与更低不透明度降权。
class _AppleProgressBar extends StatefulWidget {
  const _AppleProgressBar({
    super.key,
    required this.value,
    required this.enabled,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
    this.idleHeight = 4.5,
    this.activeHeight = 7.5,
    this.idleTrackAlpha = 0.20,
    this.emphasizedTrackAlpha = 0.28,
    this.idleActiveAlpha = 0.86,
    this.emphasizedActiveAlpha = 1.0,
    this.disabledActiveAlpha = 0.28,
    this.trackKey,
    this.fillKey,
    this.semanticLabel,
  });

  final double value;
  final bool enabled;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final double idleHeight;
  final double activeHeight;
  final double idleTrackAlpha;
  final double emphasizedTrackAlpha;
  final double idleActiveAlpha;
  final double emphasizedActiveAlpha;
  final double disabledActiveAlpha;
  final Key? trackKey;
  final Key? fillKey;
  final String? semanticLabel;

  @override
  State<_AppleProgressBar> createState() => _AppleProgressBarState();
}

class _AppleProgressBarState extends State<_AppleProgressBar> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final emphasized = widget.enabled && (_hovered || _dragging);
    final progress = widget.value.isFinite
        ? widget.value.clamp(0.0, 1.0)
        : 0.0;
    Widget bar = MouseRegion(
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
                ? (d) => widget.onChangeEnd(ratioFor(d.localPosition))
                : null,
            onHorizontalDragStart: widget.enabled
                ? (d) {
                    setState(() => _dragging = true);
                    widget.onChangeStart(ratioFor(d.localPosition));
                  }
                : null,
            onHorizontalDragUpdate: widget.enabled
                ? (d) => widget.onChanged(ratioFor(d.localPosition))
                : null,
            onHorizontalDragEnd: widget.enabled
                ? (_) {
                    setState(() => _dragging = false);
                    widget.onChangeEnd(widget.value);
                  }
                : null,
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            child: SizedBox(
              height: 20,
              child: Center(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: AnimatedContainer(
                    key: widget.trackKey,
                    duration: SlimMotion.resolveDuration(
                      context,
                      SlimMotion.micro,
                    ),
                    curve: SlimMotion.easeOut,
                    height: emphasized
                        ? widget.activeHeight
                        : widget.idleHeight,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          color: Colors.white.withValues(
                            alpha: emphasized
                                ? widget.emphasizedTrackAlpha
                                : widget.idleTrackAlpha,
                          ),
                        ),
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: progress,
                          child: ColoredBox(
                            key: widget.fillKey,
                            color: Colors.white.withValues(
                              alpha: !widget.enabled
                                  ? widget.disabledActiveAlpha
                                  : (emphasized
                                      ? widget.emphasizedActiveAlpha
                                      : widget.idleActiveAlpha),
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
        },
      ),
    );
    if (widget.semanticLabel != null) {
      return Semantics(
        label: widget.semanticLabel,
        value: '${(progress * 100).round()}%',
        enabled: widget.enabled,
        child: bar,
      );
    }
    return bar;
  }
}

/// 独立订阅当前曲目封面地址的流光氛围层：
/// 仅在封面 URL 变化时重建，不随播放控制或位置 tick 触发扇出。
class _AmbientCoverLayer extends StatefulWidget {
  const _AmbientCoverLayer({
    super.key,
    required this.runtime,
  });

  final AppRuntime runtime;

  @override
  State<_AmbientCoverLayer> createState() => _AmbientCoverLayerState();
}

class _AmbientCoverLayerState extends State<_AmbientCoverLayer> {
  String? _coverSource;

  @override
  void initState() {
    super.initState();
    _coverSource = widget.runtime.playback.state.current?.cover;
    widget.runtime.playback.addListener(_handlePlaybackChanged);
  }

  @override
  void didUpdateWidget(covariant _AmbientCoverLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.runtime, widget.runtime)) {
      oldWidget.runtime.playback.removeListener(_handlePlaybackChanged);
      widget.runtime.playback.addListener(_handlePlaybackChanged);
      _coverSource = widget.runtime.playback.state.current?.cover;
    }
  }

  @override
  void dispose() {
    widget.runtime.playback.removeListener(_handlePlaybackChanged);
    super.dispose();
  }

  void _handlePlaybackChanged() {
    final next = widget.runtime.playback.state.current?.cover;
    if (next == _coverSource) return;
    setState(() => _coverSource = next);
  }

  @override
  Widget build(BuildContext context) {
    return _AmbientCoverBackdrop(source: _coverSource);
  }
}

/// Apple Music 风格封面流光氛围背景：
/// - 与各封面组件共享统一缩略图缓存键，在 1/4 分辨率画布上叠加双层交错缩放后做大半径高斯模糊；
/// - 叠加克制深邃对比度保护层，杜绝亮色封面上文字发虚与同心圆色带 banding；
/// - 无封面或图片加载失败时优雅回退为无色带纯中性深暗层次。
class _AmbientCoverBackdrop extends StatelessWidget {
  const _AmbientCoverBackdrop({
    required this.source,
  });

  final String? source;

  static Widget _layoutAura(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        ...previousChildren,
        ?currentChild,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final normalized = source?.trim();
    final hasSource = normalized != null &&
        normalized.isNotEmpty &&
        !normalized.startsWith('content://');
    final duration = SlimMotion.resolveDuration(
      context,
      const Duration(milliseconds: 480),
    );

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 无封面中性深暗底色（柔和斜向平滑过渡，无固定强调色同心圆色带）
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF23232A),
                  Color(0xFF1A1A20),
                  Color(0xFF141418),
                  Color(0xFF101014),
                ],
                stops: [0.0, 0.35, 0.72, 1.0],
              ),
            ),
          ),
          // 封面流光层（切歌时平滑交融）
          AnimatedSwitcher(
            duration: duration,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            layoutBuilder: _layoutAura,
            child: hasSource
                ? _BlurredCoverAura(
                    key: ValueKey('aura-$normalized'),
                    source: normalized,
                  )
                : const SizedBox.expand(key: ValueKey('aura-empty')),
          ),
          // 柔和深色对比度保护罩 + 轻暗角：保证纯白粗体歌词在任何亮色封面下清晰可读
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x4A0B0B10),
                  Color(0x660B0B10),
                  Color(0x8C09090E),
                ],
                stops: [0.0, 0.48, 1.0],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 1/4 分辨率下采样 + 18σ（等效全分辨率 72σ）流光模糊：
/// 模糊像素量为原来的 1/16，配合 [RepaintBoundary] 与 `BlendMode.modulate`
/// 避免额外 Opacity SaveLayer，复用与顶部曲目条/列表缩略图一致的封面缓存键。
class _BlurredCoverAura extends StatelessWidget {
  const _BlurredCoverAura({
    super.key,
    required this.source,
  });

  final String source;

  Widget _buildLowResImage({required bool dimmed}) {
    return Image(
      image: buildCoverArtImageProvider(source, logicalSize: 40),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      color: dimmed ? const Color.fromRGBO(255, 255, 255, 0.55) : null,
      colorBlendMode: dimmed ? BlendMode.modulate : null,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final height = constraints.maxHeight;
            if (!width.isFinite ||
                !height.isFinite ||
                width <= 0 ||
                height <= 0) {
              return const SizedBox.expand();
            }
            final lowWidth = math.max(1.0, width * 0.25);
            final lowHeight = math.max(1.0, height * 0.25);
            return OverflowBox(
              alignment: Alignment.topLeft,
              minWidth: 0,
              maxWidth: double.infinity,
              minHeight: 0,
              maxHeight: double.infinity,
              child: Transform.scale(
                scale: 4.0,
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: lowWidth,
                  height: lowHeight,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(
                      sigmaX: 18,
                      sigmaY: 18,
                      tileMode: TileMode.mirror,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Transform.scale(
                          scale: 1.45,
                          alignment: const Alignment(-0.25, -0.2),
                          child: _buildLowResImage(dimmed: false),
                        ),
                        Transform.scale(
                          scale: 1.75,
                          alignment: const Alignment(0.45, 0.35),
                          child: Transform.rotate(
                            angle: 0.38,
                            child: _buildLowResImage(dimmed: true),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
