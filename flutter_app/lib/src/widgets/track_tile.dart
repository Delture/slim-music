import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../domain/models.dart';
import '../playback/playback_core.dart';
import '../theme/slim_theme.dart';
import 'cover_art.dart';
import 'smooth_scroll.dart';

/// 高性能曲目列表行（纯中性表面，不使用背景模糊）。
class TrackTile extends StatelessWidget {
  const TrackTile({
    super.key,
    required this.track,
    required this.index,
    required this.isCurrent,
    required this.isPlaying,
    required this.isLiked,
    required this.onPlay,
    this.onToggleLike,
    this.onEnqueue,
    this.onAddToLocalPlaylist,
    this.onRemoveFromPlaylist,
    this.showCover = true,
    this.showAlbum = true,
    this.showSourceBadge = false,
  });

  final Track track;
  final int index;
  final bool isCurrent;
  final bool isPlaying;
  final bool isLiked;
  final VoidCallback onPlay;
  final VoidCallback? onToggleLike;
  final VoidCallback? onEnqueue;
  final VoidCallback? onAddToLocalPlaylist;
  final VoidCallback? onRemoveFromPlaylist;
  final bool showCover;
  final bool showAlbum;
  final bool showSourceBadge;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final artistLine = track.artists.isEmpty
        ? '未知歌手'
        : track.artists.join(' / ');
    final subLine = showAlbum && track.album.isNotEmpty
        ? '$artistLine · ${track.album}'
        : artistLine;

    return Material(
      color: isCurrent ? palette.accentSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onPlay,
        borderRadius: BorderRadius.circular(10),
        hoverColor: isCurrent
            ? palette.accentSoft
            : palette.surfaceHover.withValues(alpha: 0.65),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                child: Center(
                  child: isCurrent
                      ? Icon(
                          isPlaying
                              ? Icons.graphic_eq_rounded
                              : Icons.play_arrow_rounded,
                          size: 16,
                          color: palette.accent,
                        )
                      : Text(
                          '${index + 1}',
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.textTertiary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                ),
              ),
              if (showCover) ...[
                const SizedBox(width: 6),
                CoverArt(source: track.cover, size: 42, borderRadius: 7),
              ],
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            track.title.isEmpty ? '未命名曲目' : track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: isCurrent
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: isCurrent
                                  ? palette.accent
                                  : palette.textPrimary,
                            ),
                          ),
                        ),
                        if (showSourceBadge) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6.5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: palette.surfaceRaised,
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: palette.borderSubtle),
                            ),
                            child: Text(
                              track.source == TrackSource.local ? '本地' : '云音乐',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                color: palette.textTertiary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subLine,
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
              const SizedBox(width: 8),
              if (track.source == TrackSource.netease && onToggleLike != null)
                IconButton(
                  tooltip: isLiked ? '取消喜欢' : '喜欢',
                  visualDensity: VisualDensity.compact,
                  iconSize: 17,
                  onPressed: onToggleLike,
                  icon: Icon(
                    isLiked
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: isLiked ? palette.accent : palette.textTertiary,
                  ),
                ),
              if (track.durationMs > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    formatTime(Duration(milliseconds: track.durationMs)),
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.textTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              if (onEnqueue != null ||
                  onAddToLocalPlaylist != null ||
                  onRemoveFromPlaylist != null)
                PopupMenuButton<String>(
                  tooltip: '更多操作',
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: palette.textTertiary,
                  ),
                  onSelected: (value) {
                    switch (value) {
                      case 'enqueue':
                        onEnqueue?.call();
                      case 'add_local_playlist':
                        onAddToLocalPlaylist?.call();
                      case 'remove':
                        onRemoveFromPlaylist?.call();
                    }
                  },
                  itemBuilder: (context) => [
                    if (onEnqueue != null)
                      const PopupMenuItem(
                        value: 'enqueue',
                        child: Row(
                          children: [
                            Icon(Icons.queue_music_rounded, size: 17),
                            SizedBox(width: 10),
                            Text('加入播放队列'),
                          ],
                        ),
                      ),
                    if (onAddToLocalPlaylist != null)
                      const PopupMenuItem(
                        value: 'add_local_playlist',
                        child: Row(
                          children: [
                            Icon(Icons.playlist_add_rounded, size: 17),
                            SizedBox(width: 10),
                            Text('添加到本地歌单'),
                          ],
                        ),
                      ),
                    if (onRemoveFromPlaylist != null)
                      PopupMenuItem(
                        value: 'remove',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                              color: Theme.of(context).colorScheme.error,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              '从歌单移除',
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选择本地歌单弹窗：将曲目添加到已有或新建本地歌单。
Future<void> showAddToLocalPlaylistDialog({
  required BuildContext context,
  required List<LocalPlaylist> playlists,
  required Future<void> Function(String playlistId) onSelectPlaylist,
  required Future<LocalPlaylist> Function(String name) onCreatePlaylist,
}) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) {
      return AlertDialog(
        title: const Text('添加到本地歌单'),
        content: SizedBox(
          width: 340,
          child: playlists.isEmpty
              ? const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text('还没有本地歌单，点击下方新建一个。'),
                )
              : ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: SlimSmoothScrollBuilder(
                    builder: (context, listController) => ListView.builder(
                      controller: listController,
                      shrinkWrap: true,
                      itemCount: playlists.length,
                    itemBuilder: (context, i) {
                      final pl = playlists[i];
                      return ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        leading: const Icon(Icons.queue_music_rounded, size: 20),
                        title: Text(
                          pl.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Text(
                          '${pl.tracks.length} 首',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.palette.textTertiary,
                          ),
                        ),
                        onTap: () async {
                          Navigator.of(dialogContext).pop();
                          await onSelectPlaylist(pl.id);
                        },
                      );
                    },
                  ),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              final name = await showTextInputDialog(
                context: context,
                title: '新建本地歌单',
                hintText: '输入歌单名称',
                confirmText: '创建并添加',
              );
              if (name == null || name.trim().isEmpty) return;
              final created = await onCreatePlaylist(name.trim());
              await onSelectPlaylist(created.id);
            },
            child: const Text('新建歌单'),
          ),
        ],
      );
    },
  );
}

/// 统一单行文本输入对话框（新建/重命名歌单、添加本地目录）。
Future<String?> showTextInputDialog({
  required BuildContext context,
  required String title,
  required String hintText,
  String initialValue = '',
  String confirmText = '确定',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextInputDialog(
      title: title,
      hintText: hintText,
      initialValue: initialValue,
      confirmText: confirmText,
    ),
  );
}

class _TextInputDialog extends StatefulWidget {
  const _TextInputDialog({
    required this.title,
    required this.hintText,
    required this.initialValue,
    required this.confirmText,
  });

  final String title;
  final String hintText;
  final String initialValue;
  final String confirmText;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 340,
        child: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(hintText: widget.hintText),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(widget.confirmText),
        ),
      ],
    );
  }
}
