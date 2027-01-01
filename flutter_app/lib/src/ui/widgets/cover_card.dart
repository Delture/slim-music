import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';

/// 通用封面卡片：用于网易云歌单墙、首页本地精选横向预览与本地曲库虚拟网格。
/// 支持悬停播放按钮、长按/右键菜单与圆形艺人头像模式。
class CoverCard extends StatefulWidget {
  const CoverCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.cover,
    required this.onTap,
    this.onPlayTap,
    this.onSecondaryTapDown,
    this.onLongPressStart,
    this.badge,
    this.placeholderIcon = Icons.music_note_rounded,
    this.circularAvatar = false,
    this.coverRetryToken = 0,
  });

  final String title;
  final String subtitle;
  final String? cover;
  final VoidCallback onTap;
  final VoidCallback? onPlayTap;
  final GestureTapDownCallback? onSecondaryTapDown;
  final GestureLongPressStartCallback? onLongPressStart;
  final String? badge;
  final IconData placeholderIcon;
  final bool circularAvatar;
  final int coverRetryToken;

  @override
  State<CoverCard> createState() => _CoverCardState();
}

class _CoverCardState extends State<CoverCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return SlimPressable(
      pressedScale: 0.975,
      onHoverChanged: (v) {
        if (_hovered != v) setState(() => _hovered = v);
      },
      child: GestureDetector(
        onSecondaryTapDown: widget.onSecondaryTapDown,
        onLongPressStart: widget.onLongPressStart,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(14),
            hoverColor: palette.surfaceHover.withValues(alpha: 0.45),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, c) {
                        final side = math.min(c.maxWidth, c.maxHeight);
                        final radius = widget.circularAvatar ? side / 2 : 12.0;
                        return Center(
                          child: Stack(
                            children: [
                              CoverArt(
                                source: widget.cover,
                                size: side,
                                borderRadius: radius,
                                placeholderIcon: widget.placeholderIcon,
                                retryToken: widget.coverRetryToken,
                              ),
                              if (widget.badge != null)
                                Positioned(
                                  top: 8,
                                  left: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.accent,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      widget.badge!,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        color: palette.onAccent,
                                      ),
                                    ),
                                  ),
                                ),
                              if (widget.onPlayTap != null)
                                Positioned(
                                  right: 8,
                                  bottom: 8,
                                  child: AnimatedScale(
                                    duration: SlimMotion.resolveDuration(
                                      context,
                                      SlimMotion.micro,
                                    ),
                                    curve: SlimMotion.easeOut,
                                    scale: _hovered ? 1.0 : 0.86,
                                    child: AnimatedOpacity(
                                      duration: SlimMotion.resolveDuration(
                                        context,
                                        SlimMotion.micro,
                                      ),
                                      curve: SlimMotion.easeOut,
                                      opacity: _hovered ? 1.0 : 0.0,
                                      child: SlimPressable(
                                        pressedScale: 0.92,
                                        child: Material(
                                          color: palette.accent,
                                          shape: const CircleBorder(),
                                          elevation: 4,
                                          child: InkWell(
                                            onTap: widget.onPlayTap,
                                            customBorder: const CircleBorder(),
                                            child: SizedBox(
                                              width: 34,
                                              height: 34,
                                              child: Icon(
                                                Icons.play_arrow_rounded,
                                                size: 20,
                                                color: palette.onAccent,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: palette.uiTitleWeight,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.textSecondary,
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

/// 响应式封面网格列数计算（供首页歌单墙与本地曲库共用）。
int responsiveCoverGridColumns(double contentWidth) {
  if (contentWidth >= 1120) return 6;
  if (contentWidth >= 880) return 5;
  if (contentWidth >= 660) return 4;
  if (contentWidth >= 420) return 3;
  return 2;
}
