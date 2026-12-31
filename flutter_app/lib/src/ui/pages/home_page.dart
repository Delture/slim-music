import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../library/library_query.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/track_tile.dart';
import '../workspace_route.dart';

/// 本地音乐封面墙维度切换（专辑 / 艺人 / 文件夹 / 本地歌单）。
enum HomeLocalTab { album, artist, folder, localPlaylists }

/// 视觉优先卡片主页：
/// 1. 每日推荐横幅卡片（未登录网易云时自动折叠，不留空占位）；
/// 2. 网易云歌单封面墙（圆角封面卡片网格 + 右键/长按菜单）；
/// 3. 本地音乐封面墙（默认直接展示专辑封面卡片 + 分区旁轻量切换）。
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.runtime,
    required this.onNavigate,
  });

  final AppRuntime runtime;
  final ValueChanged<WorkspaceRoute> onNavigate;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  HomeLocalTab _localTab = HomeLocalTab.album;

  Future<void> _createNeteasePlaylist() async {
    final name = await showTextInputDialog(
      context: context,
      title: '新建网易云歌单',
      hintText: '输入歌单名称',
      confirmText: '创建',
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await widget.runtime.library.createNeteasePlaylist(name.trim());
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('创建歌单失败：$error')),
      );
    }
  }

  Future<void> _createLocalPlaylist() async {
    final name = await showTextInputDialog(
      context: context,
      title: '新建本地歌单',
      hintText: '输入本地歌单名称',
      confirmText: '创建',
    );
    if (name == null || name.trim().isEmpty) return;
    try {
      await widget.runtime.library.createLocalPlaylist(name.trim());
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('创建本地歌单失败：$error')),
      );
    }
  }

  Future<void> _showPlaylistContextMenu(
    Playlist playlist,
    Offset globalPosition,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(
          value: 'open',
          child: Row(
            children: [
              Icon(Icons.open_in_new_rounded, size: 17),
              SizedBox(width: 10),
              Text('打开歌单'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: 'play',
          child: Row(
            children: [
              Icon(Icons.play_arrow_rounded, size: 17),
              SizedBox(width: 10),
              Text('播放全部'),
            ],
          ),
        ),
        if (playlist.subscribed && !playlist.isLiked)
          PopupMenuItem(
            value: 'unsubscribe',
            child: Row(
              children: [
                Icon(
                  Icons.bookmark_remove_outlined,
                  size: 17,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 10),
                Text(
                  '取消收藏',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ),
          ),
        if (playlist.owned && !playlist.isLiked)
          PopupMenuItem(
            value: 'delete',
            child: Row(
              children: [
                Icon(
                  Icons.delete_outline_rounded,
                  size: 17,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 10),
                Text(
                  '删除歌单',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ),
          ),
      ],
    );

    if (!mounted || selected == null) return;
    switch (selected) {
      case 'open':
        widget.onNavigate(NeteasePlaylistDetailRoute(playlist));
      case 'play':
        await _playPlaylist(playlist);
      case 'unsubscribe':
        final ok = await _confirmDanger(
          title: '取消收藏歌单',
          content: '确认取消收藏「${playlist.name}」？',
          confirmText: '取消收藏',
        );
        if (!ok) return;
        try {
          await widget.runtime.library.setNeteasePlaylistSubscribed(
            playlist.id,
            subscribed: false,
          );
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('取消收藏失败：$error')),
          );
        }
      case 'delete':
        final ok = await _confirmDanger(
          title: '删除网易云歌单',
          content: '确认永久删除歌单「${playlist.name}」？此操作会同步到网易云账号。',
          confirmText: '删除',
        );
        if (!ok) return;
        try {
          await widget.runtime.library.deleteNeteasePlaylist(playlist.id);
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('删除歌单失败：$error')),
          );
        }
    }
  }

  Future<void> _showLocalPlaylistMenu(
    LocalPlaylist playlist,
    Offset globalPosition,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        const PopupMenuItem(
          value: 'play',
          child: Row(
            children: [
              Icon(Icons.play_arrow_rounded, size: 17),
              SizedBox(width: 10),
              Text('播放全部'),
            ],
          ),
        ),
        const PopupMenuItem(
          value: 'rename',
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 17),
              SizedBox(width: 10),
              Text('重命名'),
            ],
          ),
        ),
        PopupMenuItem(
          value: 'delete',
          child: Row(
            children: [
              Icon(
                Icons.delete_outline_rounded,
                size: 17,
                color: Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 10),
              Text(
                '删除本地歌单',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ),
        ),
      ],
    );

    if (!mounted || selected == null) return;
    switch (selected) {
      case 'play':
        if (playlist.tracks.isNotEmpty) {
          widget.runtime.playback.playList(playlist.tracks);
        }
      case 'rename':
        final next = await showTextInputDialog(
          context: context,
          title: '重命名本地歌单',
          hintText: '输入新名称',
          initialValue: playlist.name,
          confirmText: '保存',
        );
        if (next == null || next.trim().isEmpty) return;
        try {
          await widget.runtime.library.renameLocalPlaylist(
            playlist.id,
            next.trim(),
          );
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('重命名失败：$error')),
          );
        }
      case 'delete':
        final ok = await _confirmDanger(
          title: '删除本地歌单',
          content: '仅移除歌单记录，不会删除磁盘上的音频原件。',
          confirmText: '删除',
        );
        if (!ok) return;
        try {
          await widget.runtime.library.deleteLocalPlaylist(playlist.id);
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('删除失败：$error')),
          );
        }
    }
  }

  Future<bool> _confirmDanger({
    required String title,
    required String content,
    required String confirmText,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmText),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _playPlaylist(Playlist playlist) async {
    await widget.runtime.library.loadPlaylistTracks(playlist);
    final tracks = widget.runtime.library.playlistTracksState(playlist.id).tracks;
    if (tracks.isNotEmpty) {
      widget.runtime.playback.playList(tracks);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该歌单暂无可播放曲目')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge([
      widget.runtime.session,
      widget.runtime.library,
    ]);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final contentWidth = math.max(240.0, width - horizontalPad * 2);
        final columns = _gridColumnsFor(contentWidth);

        return ListenableBuilder(
          listenable: listenable,
          builder: (context, _) {
            final session = widget.runtime.session.state;
            final library = widget.runtime.library;
            final isLoggedIn = session.isLoggedIn;

            return CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    8,
                    horizontalPad,
                    112,
                  ),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      // 1. 每日推荐横幅卡片（未登录自动折叠，不留空占位）
                      if (isLoggedIn) ...[
                        _DailyRecommendBanner(
                          tracks: library.dailyTracks,
                          loading: library.dailyLoading,
                          error: library.dailyError,
                          compact: width < 640,
                          onPlayAll: () {
                            if (library.dailyTracks.isNotEmpty) {
                              widget.runtime.playback.playList(
                                library.dailyTracks,
                              );
                            } else {
                              unawaited(
                                library.loadDailyRecommend(force: true),
                              );
                            }
                          },
                          onOpen: () =>
                              widget.onNavigate(const DailyDetailRoute()),
                        ),
                        const SizedBox(height: 30),
                      ],

                      // 2. 网易云歌单封面墙
                      _SectionHeader(
                        title: '网易云歌单',
                        subtitle: isLoggedIn && library.playlists.isNotEmpty
                            ? '${library.playlists.length} 个歌单'
                            : null,
                        trailing: isLoggedIn
                            ? Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _QuietIconAction(
                                    tooltip: '新建歌单',
                                    icon: Icons.add_rounded,
                                    onPressed: _createNeteasePlaylist,
                                  ),
                                  const SizedBox(width: 4),
                                  _QuietIconAction(
                                    tooltip: '刷新歌单',
                                    icon: Icons.refresh_rounded,
                                    spinning: library.playlistsLoading,
                                    onPressed: () => unawaited(
                                      library.loadMyPlaylists(refresh: true),
                                    ),
                                  ),
                                ],
                              )
                            : null,
                      ),
                      const SizedBox(height: 14),
                      if (!isLoggedIn)
                        _EmptyInlineCard(
                          icon: Icons.cloud_outlined,
                          title: '登录网易云音乐',
                          subtitle: '扫码登录后自动呈现每日推荐与个人歌单封面墙',
                          actionLabel: '前往设置登录',
                          onAction: () =>
                              widget.onNavigate(const SettingsRoute()),
                        )
                      else if (library.playlists.isEmpty &&
                          library.playlistsLoading)
                        _CardGridSkeleton(columns: columns)
                      else if (library.playlists.isEmpty)
                        _EmptyInlineCard(
                          icon: Icons.library_music_outlined,
                          title: library.playlistsError.isNotEmpty
                              ? '歌单加载失败'
                              : '暂无网易云歌单',
                          subtitle: library.playlistsError.isNotEmpty
                              ? library.playlistsError
                              : '你可以新建歌单或稍后刷新',
                          actionLabel: '重新加载',
                          onAction: () => unawaited(
                            library.loadMyPlaylists(refresh: true),
                          ),
                        )
                      else
                        _CoverCardGrid(
                          columns: columns,
                          itemCount: library.playlists.length,
                          itemBuilder: (context, index) {
                            final pl = library.playlists[index];
                            return _CoverCard(
                              title: pl.name,
                              subtitle: '${pl.trackCount} 首',
                              cover: pl.cover,
                              badge: pl.isLiked ? '我喜欢' : null,
                              onTap: () => widget.onNavigate(
                                NeteasePlaylistDetailRoute(pl),
                              ),
                              onPlayTap: () => unawaited(_playPlaylist(pl)),
                              onSecondaryTapDown: (details) => unawaited(
                                _showPlaylistContextMenu(
                                  pl,
                                  details.globalPosition,
                                ),
                              ),
                              onLongPressStart: (details) => unawaited(
                                _showPlaylistContextMenu(
                                  pl,
                                  details.globalPosition,
                                ),
                              ),
                            );
                          },
                        ),

                      const SizedBox(height: 34),

                      // 3. 本地音乐封面墙（默认专辑卡片 + 分区栏旁轻量切换）
                      _buildLocalSection(
                        context: context,
                        columns: columns,
                        isNarrow: width < 640,
                      ),
                    ]),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildLocalSection({
    required BuildContext context,
    required int columns,
    required bool isNarrow,
  }) {
    final library = widget.runtime.library;
    final session = widget.runtime.session.state;
    final localTracks = library.localTracks;

    Widget switcher = _LocalTabChips(
      current: _localTab,
      onChanged: (next) => setState(() => _localTab = next),
    );

    Widget actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_localTab == HomeLocalTab.localPlaylists)
          _QuietIconAction(
            tooltip: '新建本地歌单',
            icon: Icons.add_rounded,
            onPressed: _createLocalPlaylist,
          )
        else if (localTracks.isNotEmpty)
          TextButton(
            onPressed: () => widget.onNavigate(
              const LocalDetailRoute(
                kind: LocalDetailKind.all,
                initialTitle: '全部本地歌曲',
              ),
            ),
            child: Text('全部 ${localTracks.length} 首'),
          ),
        const SizedBox(width: 4),
        _QuietIconAction(
          tooltip: '重新扫描本地音乐',
          icon: Icons.refresh_rounded,
          spinning: library.localScanning,
          onPressed: () => unawaited(library.scanLocal()),
        ),
      ],
    );

    Widget body;
    if (_localTab == HomeLocalTab.localPlaylists) {
      final lists = library.localPlaylists;
      if (lists.isEmpty) {
        body = _EmptyInlineCard(
          icon: Icons.queue_music_rounded,
          title: '还没有本地歌单',
          subtitle: '自由组合本地与网易云曲目，保存在本机 local_playlists.json',
          actionLabel: '新建本地歌单',
          onAction: _createLocalPlaylist,
        );
      } else {
        body = _CoverCardGrid(
          columns: columns,
          itemCount: lists.length,
          itemBuilder: (context, index) {
            final pl = lists[index];
            String? cover;
            for (final t in pl.tracks) {
              if (t.cover != null && t.cover!.isNotEmpty) {
                cover = t.cover;
                break;
              }
            }
            return _CoverCard(
              title: pl.name,
              subtitle: '${pl.tracks.length} 首',
              cover: cover,
              placeholderIcon: Icons.queue_music_rounded,
              onTap: () => widget.onNavigate(LocalPlaylistDetailRoute(pl.id)),
              onPlayTap: pl.tracks.isEmpty
                  ? null
                  : () => widget.runtime.playback.playList(pl.tracks),
              onSecondaryTapDown: (details) => unawaited(
                _showLocalPlaylistMenu(pl, details.globalPosition),
              ),
              onLongPressStart: (details) => unawaited(
                _showLocalPlaylistMenu(pl, details.globalPosition),
              ),
            );
          },
        );
      }
    } else if (localTracks.isEmpty) {
      if (library.usesAndroidLocalSource) {
        final needsPermission = library.localNeedsPermission;
        body = _EmptyInlineCard(
          icon: needsPermission
              ? Icons.lock_open_rounded
              : Icons.library_music_outlined,
          title: needsPermission ? '需要音频读取权限' : '暂未发现本机音乐',
          subtitle: library.localError.isNotEmpty
              ? library.localError
              : (needsPermission
                  ? '授权访问本机音频后即可自动生成专辑、艺人及文件夹封面墙'
                  : '确认设备媒体库内包含音频文件后点击重新扫描'),
          actionLabel: needsPermission ? '允许访问音频' : '重新扫描',
          onAction: () => unawaited(
            library.scanLocal(requestPermission: true),
          ),
        );
      } else {
        final hasFolders = session.settings.localFolders.isNotEmpty;
        body = _EmptyInlineCard(
          icon: Icons.folder_open_rounded,
          title: hasFolders ? '所选目录暂未扫描到曲目' : '尚未配置本地音乐目录',
          subtitle: library.localError.isNotEmpty
              ? library.localError
              : (hasFolders
                  ? '确认目录内包含 MP3 / FLAC / M4A / OGG 等音频后重新扫描'
                  : '前往设置添加本地音乐文件夹，即可生成专辑封面墙'),
          actionLabel: hasFolders ? '立即扫描' : '添加本地目录',
          onAction: hasFolders
              ? () => unawaited(library.scanLocal())
              : () => widget.onNavigate(const SettingsRoute()),
        );
      }
    } else {
      final grouping = switch (_localTab) {
        HomeLocalTab.album => LocalGrouping.album,
        HomeLocalTab.artist => LocalGrouping.artist,
        HomeLocalTab.folder => LocalGrouping.folder,
        HomeLocalTab.localPlaylists => LocalGrouping.album,
      };
      final detailKind = switch (_localTab) {
        HomeLocalTab.album => LocalDetailKind.album,
        HomeLocalTab.artist => LocalDetailKind.artist,
        HomeLocalTab.folder => LocalDetailKind.folder,
        HomeLocalTab.localPlaylists => LocalDetailKind.album,
      };
      final groups = groupLocalTracks(
        localTracks,
        grouping,
        folderOf: library.localFolderOf,
      );

      body = _CoverCardGrid(
        columns: columns,
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final g = groups[index];
          final subtitle = switch (_localTab) {
            HomeLocalTab.album =>
              g.sub.isNotEmpty ? '${g.sub} · ${g.tracks.length} 首' : '${g.tracks.length} 首',
            HomeLocalTab.artist => '${g.tracks.length} 首歌曲',
            HomeLocalTab.folder => '${g.tracks.length} 首',
            HomeLocalTab.localPlaylists => '${g.tracks.length} 首',
          };
          return _CoverCard(
            title: g.name,
            subtitle: subtitle,
            cover: g.cover,
            placeholderIcon: switch (_localTab) {
              HomeLocalTab.album => Icons.album_rounded,
              HomeLocalTab.artist => Icons.person_rounded,
              HomeLocalTab.folder => Icons.folder_rounded,
              HomeLocalTab.localPlaylists => Icons.queue_music_rounded,
            },
            circularAvatar: _localTab == HomeLocalTab.artist,
            onTap: () => widget.onNavigate(
              LocalDetailRoute(
                kind: detailKind,
                groupKey: g.key,
                initialTitle: g.name,
              ),
            ),
            onPlayTap: () {
              final ordered = sortLocalTracks(
                g.tracks,
                LocalSort.smart,
                inAlbumDetail: detailKind == LocalDetailKind.album,
              );
              widget.runtime.playback.playList(
                ordered.map((e) => e.track).toList(growable: false),
              );
            },
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isNarrow) ...[
          _SectionHeader(title: '本地音乐', trailing: actions),
          const SizedBox(height: 10),
          switcher,
        ] else
          Row(
            children: [
              Text('本地音乐', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(width: 16),
              Expanded(child: switcher),
              actions,
            ],
          ),
        const SizedBox(height: 14),
        body,
      ],
    );
  }

  static int _gridColumnsFor(double contentWidth) {
    if (contentWidth >= 1120) return 6;
    if (contentWidth >= 880) return 5;
    if (contentWidth >= 660) return 4;
    if (contentWidth >= 420) return 3;
    return 2;
  }
}

/// 每日推荐横幅卡片：大封面视觉焦点，支持一键播放全部或进入列表。
class _DailyRecommendBanner extends StatelessWidget {
  const _DailyRecommendBanner({
    required this.tracks,
    required this.loading,
    required this.error,
    required this.compact,
    required this.onPlayAll,
    required this.onOpen,
  });

  final List<Track> tracks;
  final bool loading;
  final String error;
  final bool compact;
  final VoidCallback onPlayAll;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final leadCover = tracks.isNotEmpty ? tracks.first.cover : null;
    final previewTitles = tracks
        .take(3)
        .map((t) => t.title)
        .where((s) => s.isNotEmpty)
        .join(' · ');

    return Material(
      key: const Key('daily-recommend-banner'),
      color: palette.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onOpen,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: palette.borderSubtle),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                palette.accent.withValues(alpha: palette.isDark ? 0.16 : 0.10),
                palette.surface,
              ],
            ),
          ),
          padding: EdgeInsets.all(compact ? 16 : 20),
          child: Row(
            children: [
              CoverArt(
                source: leadCover,
                size: compact ? 84 : 112,
                borderRadius: 14,
                placeholderIcon: Icons.wb_sunny_outlined,
              ),
              SizedBox(width: compact ? 14 : 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: palette.accentSoft,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '今日精选',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: palette.accent,
                            ),
                          ),
                        ),
                        if (tracks.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Text(
                            '${tracks.length} 首',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textTertiary,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '每日推荐',
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        fontSize: compact ? 20 : 24,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      loading && tracks.isEmpty
                          ? '正在同步今日推荐歌单…'
                          : (error.isNotEmpty && tracks.isEmpty
                              ? error
                              : (previewTitles.isEmpty
                                  ? '根据你的听歌口味每日更新'
                                  : previewTitles)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: onPlayAll,
                          icon: const Icon(Icons.play_arrow_rounded, size: 18),
                          label: const Text('播放全部'),
                        ),
                        OutlinedButton(
                          onPressed: onOpen,
                          child: const Text('查看列表'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        if (subtitle != null) ...[
          const SizedBox(width: 10),
          Text(
            subtitle!,
            style: TextStyle(fontSize: 12.5, color: palette.textTertiary),
          ),
        ],
        const Spacer(),
        ?trailing,
      ],
    );
  }
}

class _LocalTabChips extends StatelessWidget {
  const _LocalTabChips({
    required this.current,
    required this.onChanged,
  });

  final HomeLocalTab current;
  final ValueChanged<HomeLocalTab> onChanged;

  static const _items = <(HomeLocalTab, String)>[
    (HomeLocalTab.album, '专辑'),
    (HomeLocalTab.artist, '艺人'),
    (HomeLocalTab.folder, '文件夹'),
    (HomeLocalTab.localPlaylists, '本地歌单'),
  ];

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (tab, label) in _items)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Material(
                color: current == tab ? palette.accentSoft : palette.surface,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  onTap: () => onChanged(tab),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: current == tab
                            ? palette.accent.withValues(alpha: 0.45)
                            : palette.borderSubtle,
                      ),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight:
                            current == tab ? FontWeight.w600 : FontWeight.w500,
                        color: current == tab
                            ? palette.accent
                            : palette.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CoverCardGrid extends StatelessWidget {
  const _CoverCardGrid({
    required this.columns,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int columns;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: 16,
        mainAxisSpacing: 20,
        childAspectRatio: 0.78,
      ),
      itemCount: itemCount,
      itemBuilder: itemBuilder,
    );
  }
}

class _CoverCard extends StatefulWidget {
  const _CoverCard({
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

  @override
  State<_CoverCard> createState() => _CoverCardState();
}

class _CoverCardState extends State<_CoverCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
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
                              ),
                              if (widget.badge != null)
                                Positioned(
                                  top: 8,
                                  left: 8,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.accent,
                                      borderRadius: BorderRadius.circular(6),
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
                                  child: AnimatedOpacity(
                                    duration: const Duration(milliseconds: 140),
                                    opacity: _hovered ? 1.0 : 0.0,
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
                      fontWeight: FontWeight.w600,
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

class _EmptyInlineCard extends StatelessWidget {
  const _EmptyInlineCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: palette.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 22, color: palette.textSecondary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          OutlinedButton(onPressed: onAction, child: Text(actionLabel)),
        ],
      ),
    );
  }
}

class _QuietIconAction extends StatelessWidget {
  const _QuietIconAction({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.spinning = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: spinning ? null : onPressed,
        visualDensity: VisualDensity.compact,
        icon: spinning
            ? SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: palette.accent,
                ),
              )
            : Icon(icon, size: 19, color: palette.textSecondary),
      ),
    );
  }
}

class _CardGridSkeleton extends StatelessWidget {
  const _CardGridSkeleton({required this.columns});

  final int columns;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return _CoverCardGrid(
      columns: columns,
      itemCount: columns,
      itemBuilder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Container(
            height: 12,
            width: 96,
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 10,
            width: 56,
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ],
      ),
    );
  }
}
