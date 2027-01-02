import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../library/library_query.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';
import '../widgets/cover_card.dart';
import '../workspace_route.dart';

/// 视觉优先卡片主页：
/// 1. 每日推荐横幅卡片（未登录网易云时自动折叠，不留空占位；移动端封面与内容高度严格齐平）；
/// 2. 网易云歌单封面墙（圆角封面卡片网格 + 右键/长按菜单）；
/// 3. 本地音乐（方案 A：分类胶囊入口 + 单行横向精选封面预览 <= 10 项 + 专属本地曲库二级页）。
class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.runtime,
    required this.onNavigate,
  });

  /// 首页本地音乐横向精选预览严格上限。
  static const int maxLocalPreviewItems = 10;

  final AppRuntime runtime;
  final ValueChanged<WorkspaceRoute> onNavigate;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late Listenable _listenable;
  final SlimScrollController _scrollController = SlimScrollController();
  final SlimScrollController _localRailController = SlimScrollController();
  List<LocalGroup>? _featuredAlbumsSource;
  List<LocalGroup> _featuredAlbumsCache = const <LocalGroup>[];

  @override
  void initState() {
    super.initState();
    _listenable = _createListenable();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _localRailController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime != widget.runtime) {
      _listenable = _createListenable();
      _featuredAlbumsSource = null;
      _featuredAlbumsCache = const <LocalGroup>[];
    }
  }

  Listenable _createListenable() => Listenable.merge([
    widget.runtime.session,
    widget.runtime.library,
  ]);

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

  /// 按最近添加优先、曲目数次之、名称兜底挑选首页横向精选本地专辑（严格 <= 10 项）。
  static List<LocalGroup> _pickFeaturedAlbums(List<LocalGroup> albumGroups) {
    if (albumGroups.length <= 1) return albumGroups;
    final scored = <
      ({LocalGroup group, int latest, int count, String nameKey})
    >[
      for (final g in albumGroups)
        (
          group: g,
          latest: _latestAddedMs(g),
          count: g.tracks.length,
          nameKey: normalizeSearch(g.name),
        ),
    ];
    scored.sort((a, b) {
      final byRecent = b.latest.compareTo(a.latest);
      if (byRecent != 0) return byRecent;
      final byCount = b.count.compareTo(a.count);
      if (byCount != 0) return byCount;
      return a.nameKey.compareTo(b.nameKey);
    });
    return [
      for (final item in scored.take(HomePage.maxLocalPreviewItems))
        item.group,
    ];
  }

  static int _latestAddedMs(LocalGroup g) {
    var latest = 0;
    for (final t in g.tracks) {
      final added = t.track.addedMs ?? 0;
      if (added > latest) latest = added;
    }
    return latest;
  }

  List<LocalGroup> _featuredAlbums(List<LocalGroup> albumGroups) {
    if (identical(albumGroups, _featuredAlbumsSource)) {
      return _featuredAlbumsCache;
    }
    _featuredAlbumsSource = albumGroups;
    _featuredAlbumsCache = _pickFeaturedAlbums(albumGroups);
    return _featuredAlbumsCache;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final contentWidth = math.max(240.0, width - horizontalPad * 2);
        final columns = responsiveCoverGridColumns(contentWidth);
        final isNarrow = width < 640;

        return ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final session = widget.runtime.session.state;
            final library = widget.runtime.library;
            final isLoggedIn = session.isLoggedIn;
            final topInset = MediaQuery.paddingOf(context).top;

            return CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    topInset + 8,
                    horizontalPad,
                    0,
                  ),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      // 1. 每日推荐横幅卡片（未登录自动折叠，不留空占位）
                      if (isLoggedIn) ...[
                        _DailyRecommendBanner(
                          tracks: library.dailyTracks,
                          loading: library.dailyLoading,
                          error: library.dailyError,
                          compact: isNarrow,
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
                        const SizedBox(height: 28),
                      ],

                      // 2. 网易云歌单封面墙标题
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
                    ]),
                  ),
                ),
                if (!isLoggedIn)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                    sliver: SliverToBoxAdapter(
                      child: _EmptyInlineCard(
                        icon: Icons.cloud_outlined,
                        title: '登录网易云音乐',
                        subtitle: '扫码登录后自动呈现每日推荐与个人歌单封面墙',
                        actionLabel: '前往设置登录',
                        onAction: () =>
                            widget.onNavigate(const SettingsRoute()),
                      ),
                    ),
                  )
                else if (library.playlists.isEmpty &&
                    library.playlistsLoading)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                    sliver: _CardGridSkeleton(columns: columns),
                  )
                else if (library.playlists.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                    sliver: SliverToBoxAdapter(
                      child: _EmptyInlineCard(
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
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                    sliver: _CoverCardSliverGrid(
                      columns: columns,
                      itemCount: library.playlists.length,
                      itemBuilder: (context, index) {
                        final pl = library.playlists[index];
                        return CoverCard(
                          title: pl.name,
                          subtitle: '${pl.trackCount} 首',
                          cover: pl.cover,
                          badge: pl.isLiked ? '我喜欢' : null,
                          coverRetryToken: library.playlistsRefreshEpoch,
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
                  ),

                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    32,
                    horizontalPad,
                    112,
                  ),
                  sliver: SliverToBoxAdapter(
                    // 3. 本地音乐（方案 A：分类胶囊入口 + 单行横向精选预览 <= 10 项）
                    child: _buildLocalSection(
                      context: context,
                      isNarrow: isNarrow,
                    ),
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
    required bool isNarrow,
  }) {
    final library = widget.runtime.library;
    final session = widget.runtime.session.state;
    final localTracks = library.localTracks;
    final localPlaylists = library.localPlaylists;
    final palette = context.palette;

    final albumGroups = localTracks.isEmpty
        ? const <LocalGroup>[]
        : library.localGroups(LocalGrouping.album);
    final artistGroups = localTracks.isEmpty
        ? const <LocalGroup>[]
        : library.localGroups(LocalGrouping.artist);
    final folderGroups = localTracks.isEmpty
        ? const <LocalGroup>[]
        : library.localGroups(LocalGrouping.folder);

    final defaultLibraryTab = localTracks.isEmpty && localPlaylists.isNotEmpty
        ? LocalLibraryTab.localPlaylists
        : LocalLibraryTab.album;

    final header = _SectionHeader(
      title: '本地音乐',
      subtitle: localTracks.isNotEmpty ? '${localTracks.length} 首' : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SlimPressable(
            pressedScale: 0.96,
            child: Material(
              color: palette.surface,
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                key: const Key('home-local-view-all-btn'),
                onTap: () => widget.onNavigate(
                  LocalLibraryRoute(initialTab: defaultLibraryTab),
                ),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: palette.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '查看全部',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: palette.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 15,
                        color: palette.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _QuietIconAction(
            tooltip: '重新扫描本地音乐',
            icon: Icons.refresh_rounded,
            spinning: library.localScanning,
            onPressed: () => unawaited(library.scanLocal()),
          ),
        ],
      ),
    );

    // 未授权（Android）或未添加目录（桌面）且无本地歌单时，保持简洁单行空态引导卡片
    if (localTracks.isEmpty && localPlaylists.isEmpty) {
      final Widget emptyCard;
      if (library.usesAndroidLocalSource) {
        final needsPermission = library.localNeedsPermission;
        emptyCard = _EmptyInlineCard(
          icon: needsPermission
              ? Icons.lock_open_rounded
              : Icons.library_music_outlined,
          title: needsPermission ? '需要音频读取权限' : '暂未发现本机音乐',
          subtitle: library.localError.isNotEmpty
              ? library.localError
              : (needsPermission ? '授权后自动索引本机音频与专辑封面' : '确认设备包含音频文件后重试'),
          actionLabel: needsPermission ? '允许访问音频' : '重新扫描',
          onAction: () => unawaited(
            library.scanLocal(requestPermission: true),
          ),
        );
      } else {
        final hasFolders = session.settings.localFolders.isNotEmpty;
        emptyCard = _EmptyInlineCard(
          icon: Icons.folder_open_rounded,
          title: hasFolders ? '所选目录暂未扫描到曲目' : '尚未配置本地音乐目录',
          subtitle: library.localError.isNotEmpty
              ? library.localError
              : (hasFolders ? '确认目录包含音频文件后重新扫描' : '前往设置添加本地音乐文件夹'),
          actionLabel: hasFolders ? '立即扫描' : '添加本地目录',
          onAction: hasFolders
              ? () => unawaited(library.scanLocal())
              : () => widget.onNavigate(const SettingsRoute()),
        );
      }

      return Column(
        key: const Key('home-local-section'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          const SizedBox(height: 14),
          emptyCard,
        ],
      );
    }

    // 分类胶囊入口：全部歌曲 / 专辑 / 艺人 / 文件夹 / 本地歌单
    final categoryEntries = <(LocalLibraryTab, IconData, String, int)>[
      (LocalLibraryTab.all, Icons.music_note_rounded, '全部歌曲', localTracks.length),
      (LocalLibraryTab.album, Icons.album_rounded, '专辑', albumGroups.length),
      (LocalLibraryTab.artist, Icons.person_rounded, '艺人', artistGroups.length),
      (LocalLibraryTab.folder, Icons.folder_rounded, '文件夹', folderGroups.length),
      (
        LocalLibraryTab.localPlaylists,
        Icons.queue_music_rounded,
        '本地歌单',
        localPlaylists.length,
      ),
    ];

    final categoryRow = SingleChildScrollView(
      key: const Key('home-local-category-row'),
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < categoryEntries.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            _LocalCategoryCapsule(
              key: Key('home-local-cat-${categoryEntries[i].$1.name}'),
              icon: categoryEntries[i].$2,
              label: categoryEntries[i].$3,
              count: categoryEntries[i].$4,
              onTap: () => widget.onNavigate(
                LocalLibraryRoute(initialTab: categoryEntries[i].$1),
              ),
            ),
          ],
        ],
      ),
    );

    final double cardWidth = isNarrow ? 144 : 158;
    final double railHeight = isNarrow ? 200 : 214;

    Widget previewRail;
    if (localTracks.isNotEmpty) {
      final featured = _featuredAlbums(albumGroups);
      final hasMore = albumGroups.length > HomePage.maxLocalPreviewItems;
      final totalItems = featured.length + (hasMore ? 1 : 0);

      previewRail = SizedBox(
        key: const Key('home-local-preview-rail'),
        height: railHeight,
        child: ListView.separated(
          controller: _localRailController,
          scrollDirection: Axis.horizontal,
          itemCount: totalItems,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (context, index) {
            if (hasMore && index == featured.length) {
              return _MoreAlbumsCard(
                key: const Key('home-local-preview-more-card'),
                width: cardWidth,
                totalCount: albumGroups.length,
                remainingCount:
                    albumGroups.length - HomePage.maxLocalPreviewItems,
                onTap: () => widget.onNavigate(
                  const LocalLibraryRoute(initialTab: LocalLibraryTab.album),
                ),
              );
            }
            final g = featured[index];
            final subtitle = g.sub.isNotEmpty
                ? '${g.sub} · ${g.tracks.length} 首'
                : '${g.tracks.length} 首';
            return SizedBox(
              key: Key('home-local-preview-item-$index'),
              width: cardWidth,
              child: CoverCard(
                title: g.name,
                subtitle: subtitle,
                cover: g.cover,
                placeholderIcon: Icons.album_rounded,
                onTap: () => widget.onNavigate(
                  LocalDetailRoute(
                    kind: LocalDetailKind.album,
                    groupKey: g.key,
                    initialTitle: g.name,
                  ),
                ),
                onPlayTap: () {
                  final ordered = sortLocalTracks(
                    g.tracks,
                    LocalSort.smart,
                    inAlbumDetail: true,
                  );
                  widget.runtime.playback.playList(
                    ordered.map((e) => e.track).toList(growable: false),
                  );
                },
              ),
            );
          },
        ),
      );
    } else {
      // 尚无本地曲目但已有本地歌单：展示本地歌单横向精选预览（同样上限 10 项）
      final featuredLists = localPlaylists
          .take(HomePage.maxLocalPreviewItems)
          .toList(growable: false);
      final hasMore = localPlaylists.length > HomePage.maxLocalPreviewItems;
      previewRail = SizedBox(
        key: const Key('home-local-preview-rail'),
        height: railHeight,
        child: ListView.separated(
          controller: _localRailController,
          scrollDirection: Axis.horizontal,
          itemCount: featuredLists.length + (hasMore ? 1 : 0),
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (context, index) {
            if (hasMore && index == featuredLists.length) {
              return _MoreAlbumsCard(
                key: const Key('home-local-preview-more-card'),
                width: cardWidth,
                totalCount: localPlaylists.length,
                remainingCount:
                    localPlaylists.length - HomePage.maxLocalPreviewItems,
                unitLabel: '个歌单',
                onTap: () => widget.onNavigate(
                  const LocalLibraryRoute(
                    initialTab: LocalLibraryTab.localPlaylists,
                  ),
                ),
              );
            }
            final pl = featuredLists[index];
            String? cover;
            for (final t in pl.tracks) {
              if (t.cover != null && t.cover!.isNotEmpty) {
                cover = t.cover;
                break;
              }
            }
            return SizedBox(
              key: Key('home-local-preview-item-$index'),
              width: cardWidth,
              child: CoverCard(
                title: pl.name,
                subtitle: '${pl.tracks.length} 首',
                cover: cover,
                placeholderIcon: Icons.queue_music_rounded,
                onTap: () => widget.onNavigate(LocalPlaylistDetailRoute(pl.id)),
                onPlayTap: pl.tracks.isEmpty
                    ? null
                    : () => widget.runtime.playback.playList(pl.tracks),
              ),
            );
          },
        ),
      );
    }

    return Column(
      key: const Key('home-local-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        const SizedBox(height: 12),
        categoryRow,
        const SizedBox(height: 14),
        previewRail,
      ],
    );
  }
}

/// 每日推荐横幅卡片：
/// - 移动端（compact）：104px 封面与右侧文案/单行胶囊按钮严格等高齐平，消除上下留白失衡；
/// - 桌面端：116px 封面配紧凑视觉层级与单行胶囊操作。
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
    final subtitleText = loading && tracks.isEmpty
        ? '正在同步今日推荐…'
        : (error.isNotEmpty && tracks.isEmpty
            ? error
            : (previewTitles.isEmpty ? '根据你的听歌口味每日更新' : previewTitles));

    final coverSize = compact ? 104.0 : 116.0;
    final buttonHeight = compact ? 34.0 : 36.0;

    return SlimPressable(
      pressedScale: 0.99,
      child: Material(
        key: const Key('daily-recommend-banner'),
        color: palette.surfaceRaised,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          onTap: onOpen,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: palette.borderSubtle),
            ),
            padding: EdgeInsets.all(compact ? 14 : 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                CoverArt(
                  key: const Key('daily-recommend-cover'),
                  source: leadCover,
                  size: coverSize,
                  borderRadius: 14,
                  placeholderIcon: Icons.wb_sunny_outlined,
                ),
                SizedBox(width: compact ? 14 : 20),
                Expanded(
                  child: SizedBox(
                    height: coverSize,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (compact) ...[
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      '每日推荐',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .headlineMedium
                                          ?.copyWith(fontSize: 18, height: 1.15),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.accentSoft,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      tracks.isNotEmpty
                                          ? '${tracks.length} 首'
                                          : '今日精选',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: palette.accent,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 5),
                              Text(
                                subtitleText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: palette.textSecondary,
                                  height: 1.25,
                                ),
                              ),
                            ] else ...[
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: palette.accentSoft,
                                      borderRadius: BorderRadius.circular(999),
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
                              const SizedBox(height: 6),
                              Text(
                                '每日推荐',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context)
                                    .textTheme
                                    .headlineMedium
                                    ?.copyWith(fontSize: 22, height: 1.15),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                subtitleText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: palette.textSecondary,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ],
                        ),
                        Row(
                          key: const Key('daily-recommend-actions'),
                          children: [
                            FilledButton.icon(
                              key: const Key('daily-play-all-btn'),
                              style: FilledButton.styleFrom(
                                shape: const StadiumBorder(),
                                minimumSize: Size(0, buttonHeight),
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 13 : 16,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.compact,
                                textStyle: (Theme.of(context)
                                            .textTheme
                                            .labelLarge ??
                                        const TextStyle())
                                    .copyWith(
                                      fontSize: compact ? 12.5 : 13,
                                      fontWeight: palette.uiButtonWeight,
                                    ),
                              ),
                              onPressed: onPlayAll,
                              icon: Icon(
                                Icons.play_arrow_rounded,
                                size: compact ? 16 : 18,
                              ),
                              label: const Text(
                                '播放全部',
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: OutlinedButton(
                                key: const Key('daily-open-list-btn'),
                                style: OutlinedButton.styleFrom(
                                  shape: const StadiumBorder(),
                                  minimumSize: Size(0, buttonHeight),
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 12 : 15,
                                  ),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  visualDensity: VisualDensity.compact,
                                  textStyle: (Theme.of(context)
                                              .textTheme
                                              .labelLarge ??
                                          const TextStyle())
                                      .copyWith(
                                        fontSize: compact ? 12.5 : 13,
                                        fontWeight: FontWeight.w500,
                                      ),
                                ),
                                onPressed: onOpen,
                                child: const Text(
                                  '查看列表',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  softWrap: false,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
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
}

class _LocalCategoryCapsule extends StatelessWidget {
  const _LocalCategoryCapsule({
    super.key,
    required this.icon,
    required this.label,
    required this.count,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SlimPressable(
      pressedScale: 0.96,
      child: Material(
        color: palette.surface,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          hoverColor: palette.surfaceHover.withValues(alpha: 0.65),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: palette.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 15, color: palette.accent),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: palette.textPrimary,
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 6),
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: palette.textTertiary,
                      fontFeatures: const [FontFeature.tabularFigures()],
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

class _MoreAlbumsCard extends StatelessWidget {
  const _MoreAlbumsCard({
    super.key,
    required this.width,
    required this.totalCount,
    required this.remainingCount,
    required this.onTap,
    this.unitLabel = '张专辑',
  });

  final double width;
  final int totalCount;
  final int remainingCount;
  final VoidCallback onTap;
  final String unitLabel;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SizedBox(
      width: width,
      child: SlimPressable(
        pressedScale: 0.975,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(14),
            hoverColor: palette.surfaceHover.withValues(alpha: 0.45),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: palette.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: palette.borderSubtle),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: palette.accentSoft,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              size: 20,
                              color: palette.accent,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '+$remainingCount',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: palette.textPrimary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '查看全部',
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
                    '共 $totalCount $unitLabel',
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

class _CoverCardSliverGrid extends StatelessWidget {
  const _CoverCardSliverGrid({
    required this.columns,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int columns;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    return SliverGrid.builder(
      key: const Key('home-playlist-grid'),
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
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: palette.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 21, color: palette.textSecondary),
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
                const SizedBox(height: 2),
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
    return _CoverCardSliverGrid(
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
