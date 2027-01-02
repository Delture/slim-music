import 'dart:async';

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../library/library_query.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';
import '../workspace_route.dart';

/// 二级合集详情页：统一承接
/// - 每日推荐 (`DailyDetailRoute`)
/// - 网易云歌单 (`NeteasePlaylistDetailRoute`)
/// - 本地专辑 / 艺人 / 文件夹 / 全部歌曲 (`LocalDetailRoute`)
/// - 本地歌单 (`LocalPlaylistDetailRoute`)
class CollectionDetailPage extends StatefulWidget {
  const CollectionDetailPage({
    super.key,
    required this.runtime,
    required this.route,
    required this.onPop,
  });

  final AppRuntime runtime;
  final WorkspaceRoute route;
  final VoidCallback onPop;

  @override
  State<CollectionDetailPage> createState() => _CollectionDetailPageState();
}

class _CollectionDetailPageState extends State<CollectionDetailPage> {
  late Listenable _listenable;
  final TextEditingController _filterController = TextEditingController();
  String _filterQuery = '';
  LocalSort _localSort = LocalSort.smart;
  List<LocalTrack>? _localPlaylistEnriched;
  String? _enrichedSignature;
  LocalDetailRoute? _cachedLocalRoute;
  List<LocalTrack>? _cachedLocalTracksSource;
  Object? _cachedLocalGroupsSource;
  String? _cachedLocalFilter;
  LocalSort? _cachedLocalSort;
  ({
    String title,
    String subtitle,
    String badge,
    String? cover,
    List<Track> tracks,
  })?
  _cachedLocalResult;

  @override
  void initState() {
    super.initState();
    _listenable = _createListenable();
    _ensureLoaded();
  }

  Listenable _createListenable() => Listenable.merge([
    widget.runtime.library,
    widget.runtime.playback,
    widget.runtime.session,
  ]);

  @override
  void didUpdateWidget(covariant CollectionDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime != widget.runtime) {
      _listenable = _createListenable();
    }
    if (oldWidget.route != widget.route) {
      _filterController.clear();
      _filterQuery = '';
      _localSort = LocalSort.smart;
      _localPlaylistEnriched = null;
      _enrichedSignature = null;
      _cachedLocalRoute = null;
      _cachedLocalResult = null;
      _ensureLoaded();
    }
  }

  final SlimScrollController _scrollController = SlimScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    _filterController.dispose();
    super.dispose();
  }

  void _ensureLoaded() {
    final route = widget.route;
    if (route is DailyDetailRoute) {
      unawaited(widget.runtime.library.loadDailyRecommend());
    } else if (route is NeteasePlaylistDetailRoute) {
      unawaited(widget.runtime.library.loadPlaylistTracks(route.playlist));
    }
  }

  void _maybeEnrichLocalPlaylist(LocalPlaylist playlist) {
    final sig = '${playlist.id}:${playlist.tracks.map((e) => e.id).join(',')}';
    if (_enrichedSignature == sig) return;
    _enrichedSignature = sig;
    if (playlist.tracks.isEmpty) {
      _localPlaylistEnriched = const [];
      return;
    }
    unawaited(widget.runtime.library.enrichTracks(playlist.tracks).then((res) {
      if (!mounted || _enrichedSignature != sig) return;
      setState(() => _localPlaylistEnriched = res);
    }).catchError((Object _) {}));
  }

  Future<void> _addToLocalPlaylist(Track track) async {
    await showAddToLocalPlaylistDialog(
      context: context,
      playlists: widget.runtime.library.localPlaylists,
      onSelectPlaylist: (playlistId) async {
        try {
          await widget.runtime.library.addLocalPlaylistTrack(playlistId, track);
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已将「${track.title}」添加到本地歌单')),
          );
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('添加失败：$error')),
          );
        }
      },
      onCreatePlaylist: (name) =>
          widget.runtime.library.createLocalPlaylist(name),
    );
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

  Future<void> _renameLocalPlaylist(LocalPlaylist playlist) async {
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
  }

  Future<void> _deleteLocalPlaylist(LocalPlaylist playlist) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除本地歌单'),
        content: Text('确认删除「${playlist.name}」？磁盘音频原件不受影响。'),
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
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.runtime.library.deleteLocalPlaylist(playlist.id);
      if (mounted) widget.onPop();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除失败：$error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final compact = width < 640;

        return ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final resolved = _resolveCollection();
            final playback = widget.runtime.playback.state;
            final session = widget.runtime.session.state;
            final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

            return CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    topInset + 8,
                    horizontalPad,
                    16,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _DetailHeader(
                          title: resolved.title,
                          subtitle: resolved.subtitle,
                          badge: resolved.badge,
                          cover: resolved.cover,
                          compact: compact,
                          trackCount: resolved.tracks.length,
                          fromCache: resolved.fromCache,
                          loading: resolved.loading,
                          onPlayAll: resolved.tracks.isEmpty
                              ? null
                              : () => widget.runtime.playback.playList(
                                  resolved.tracks,
                                ),
                          onRefresh: resolved.onRefresh,
                          extraActions: resolved.extraActions,
                        ),
                        const SizedBox(height: 18),
                        _FilterAndSortBar(
                          controller: _filterController,
                          query: _filterQuery,
                          onQueryChanged: (v) =>
                              setState(() => _filterQuery = v),
                          showLocalSort: widget.route is LocalDetailRoute,
                          localSort: _localSort,
                          onSortChanged: (s) => setState(() => _localSort = s),
                        ),
                      ],
                    ),
                  ),
                ),

                if (resolved.error.isNotEmpty && resolved.tracks.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontalPad,
                      vertical: 32,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: _DetailPlaceholder(
                        icon: Icons.error_outline_rounded,
                        title: '加载失败',
                        subtitle: resolved.error,
                        actionLabel: resolved.onRefresh != null ? '重试' : null,
                        onAction: resolved.onRefresh,
                      ),
                    ),
                  )
                else if (resolved.loading && resolved.tracks.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (resolved.tracks.isEmpty)
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: horizontalPad,
                      vertical: 32,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: _DetailPlaceholder(
                        icon: Icons.music_off_rounded,
                        title: _filterQuery.trim().isNotEmpty
                            ? '未找到匹配曲目'
                            : '列表为空',
                        subtitle: _filterQuery.trim().isNotEmpty
                            ? '尝试更换关键词或拼音首字母筛选'
                            : '当前合集暂无曲目',
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPad,
                      0,
                      horizontalPad,
                      116,
                    ),
                    sliver: SliverList.builder(
                      itemCount: resolved.tracks.length,
                      itemBuilder: (context, index) {
                        final track = resolved.tracks[index];
                        final isCurrent = playback.current?.id == track.id;
                        final originalIndex = resolved.originalIndices?[index];
                        return TrackTile(
                          track: track,
                          index: index,
                          isCurrent: isCurrent,
                          isPlaying: isCurrent && playback.playing,
                          isLiked: session.isLiked(track.ncmId),
                          showAlbum: resolved.showAlbum,
                          showSourceBadge: resolved.showSourceBadge,
                          onPlay: () => widget.runtime.playback.playList(
                            resolved.tracks,
                            startIndex: index,
                          ),
                          onToggleLike: track.source == TrackSource.netease
                              ? () => unawaited(_toggleLike(track))
                              : null,
                          onEnqueue: () {
                            widget.runtime.playback.enqueue(track);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text('已加入播放队列：${track.title}'),
                              ),
                            );
                          },
                          onAddToLocalPlaylist:
                              widget.route is LocalPlaylistDetailRoute
                                  ? null
                                  : () => unawaited(_addToLocalPlaylist(track)),
                          onRemoveFromPlaylist: resolved.localPlaylistId != null
                              ? () => unawaited(
                                  widget.runtime.library
                                      .removeLocalPlaylistTrack(
                                        resolved.localPlaylistId!,
                                        track.id,
                                        index: originalIndex,
                                      )
                                      .catchError((Object e) {
                                        if (context.mounted) {
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            SnackBar(
                                              content: Text('移除失败：$e'),
                                            ),
                                          );
                                        }
                                        return LocalPlaylist(
                                          id: resolved.localPlaylistId!,
                                          name: '',
                                          tracks: const [],
                                          updatedAt: 0,
                                        );
                                      }),
                                )
                              : null,
                        );
                      },
                    ),
                  ),
                if (keyboardInset > 0)
                  SliverToBoxAdapter(child: SizedBox(height: keyboardInset)),
              ],
            );
          },
        );
      },
    );
  }

  _ResolvedCollection _resolveCollection() {
    final library = widget.runtime.library;
    final route = widget.route;

    switch (route) {
      case DailyDetailRoute():
        final filtered = filterTracks(library.dailyTracks, _filterQuery);
        return _ResolvedCollection(
          title: '每日推荐',
          subtitle: '根据你的网易云听歌偏好每日更新',
          badge: '网易云',
          cover: library.dailyTracks.isNotEmpty
              ? library.dailyTracks.first.cover
              : null,
          tracks: filtered,
          loading: library.dailyLoading,
          error: library.dailyError,
          onRefresh: () => unawaited(library.loadDailyRecommend(force: true)),
        );

      case NeteasePlaylistDetailRoute(:final playlist):
        final state = library.playlistTracksState(playlist.id);
        final latestPlaylist = library.playlists.cast<Playlist?>().firstWhere(
          (p) => p?.id == playlist.id,
          orElse: () => null,
        );
        String? resolvedCover = latestPlaylist?.cover ?? playlist.cover;
        if (resolvedCover == null || resolvedCover.trim().isEmpty) {
          for (final t in state.tracks) {
            final c = t.cover?.trim();
            if (c != null && c.isNotEmpty) {
              resolvedCover = c;
              break;
            }
          }
        }
        final List<Track> shown;
        if (_filterQuery.trim().isEmpty) {
          shown = state.tracks;
        } else if (state.enrichedTracks != null) {
          shown = filterLocalTracks(
            state.enrichedTracks!,
            _filterQuery,
          ).map((e) => e.track).toList(growable: false);
        } else {
          shown = filterTracks(state.tracks, _filterQuery);
        }
        return _ResolvedCollection(
          title: playlist.name,
          subtitle: playlist.isLiked ? '我喜欢的网易云曲目' : '网易云歌单',
          badge: playlist.isLiked ? '我喜欢' : '网易云',
          cover: resolvedCover,
          tracks: shown,
          loading: state.loading,
          fromCache: state.fromCache,
          error: state.error,
          onRefresh: () => unawaited(
            library.loadPlaylistTracks(playlist, refresh: true),
          ),
        );

      case LocalDetailRoute(:final kind, :final groupKey, :final initialTitle):
        final groups = kind == LocalDetailKind.all
            ? null
            : library.localGroups(route.grouping!);
        final badge = switch (kind) {
          LocalDetailKind.album => '本地专辑',
          LocalDetailKind.artist => '本地艺人',
          LocalDetailKind.folder => '文件夹',
          LocalDetailKind.all => '本地',
        };
        if (identical(_cachedLocalRoute, route) &&
            identical(_cachedLocalTracksSource, library.localTracks) &&
            identical(_cachedLocalGroupsSource, groups) &&
            _cachedLocalFilter == _filterQuery &&
            _cachedLocalSort == _localSort &&
            _cachedLocalResult != null) {
          final cached = _cachedLocalResult!;
          return _ResolvedCollection(
            title: cached.title,
            subtitle: cached.subtitle,
            badge: cached.badge,
            cover: cached.cover,
            tracks: cached.tracks,
            loading: library.localScanning,
            error: library.localError,
            showAlbum: kind != LocalDetailKind.album,
            onRefresh: () => unawaited(library.scanLocal()),
          );
        }
        List<LocalTrack> base;
        String title = initialTitle ?? '本地音乐';
        String subtitle = '本地曲库';
        String? cover;
        if (kind == LocalDetailKind.all) {
          base = library.localTracks;
          title = '全部本地歌曲';
          subtitle = '${base.length} 首已索引曲目';
          for (final t in base) {
            if (t.track.cover != null && t.track.cover!.isNotEmpty) {
              cover = t.track.cover;
              break;
            }
          }
        } else {
          LocalGroup? hit;
          for (final g in groups!) {
            if (g.key == groupKey) {
              hit = g;
              break;
            }
          }
          base = hit?.tracks ?? const <LocalTrack>[];
          title = hit?.name ?? initialTitle ?? '本地合集';
          subtitle = switch (kind) {
            LocalDetailKind.album => hit?.sub ?? '本地专辑',
            LocalDetailKind.artist => '本地艺人',
            LocalDetailKind.folder => hit?.sub ?? '本地文件夹',
            LocalDetailKind.all => '本地曲库',
          };
          cover = hit?.cover;
        }
        final filtered = filterLocalTracks(base, _filterQuery);
        final sorted = sortLocalTracks(
          filtered,
          _localSort,
          inAlbumDetail: kind == LocalDetailKind.album,
        );
        final tracks = sorted.map((e) => e.track).toList(growable: false);
        _cachedLocalRoute = route;
        _cachedLocalTracksSource = library.localTracks;
        _cachedLocalGroupsSource = groups;
        _cachedLocalFilter = _filterQuery;
        _cachedLocalSort = _localSort;
        _cachedLocalResult = (
          title: title,
          subtitle: subtitle,
          badge: badge,
          cover: cover,
          tracks: tracks,
        );
        return _ResolvedCollection(
          title: title,
          subtitle: subtitle,
          badge: badge,
          cover: cover,
          tracks: tracks,
          loading: library.localScanning,
          error: library.localError,
          showAlbum: kind != LocalDetailKind.album,
          onRefresh: () => unawaited(library.scanLocal()),
        );

      case LocalPlaylistDetailRoute(:final playlistId):
        LocalPlaylist? found;
        for (final p in library.localPlaylists) {
          if (p.id == playlistId) {
            found = p;
            break;
          }
        }
        if (found == null) {
          return const _ResolvedCollection(
            title: '本地歌单不存在',
            subtitle: '该本地歌单可能已被删除',
            badge: '本地歌单',
            cover: null,
            tracks: [],
          );
        }
        _maybeEnrichLocalPlaylist(found);
        String? cover;
        for (final t in found.tracks) {
          if (t.cover != null && t.cover!.isNotEmpty) {
            cover = t.cover;
            break;
          }
        }
        final List<Track> shown;
        final List<int> originalIndices;
        if (_filterQuery.trim().isEmpty) {
          shown = found.tracks;
          originalIndices = List<int>.generate(found.tracks.length, (i) => i);
        } else {
          final enriched = _localPlaylistEnriched;
          final terms = normalizeSearch(_filterQuery)
              .split(RegExp(r'\s+'))
              .where((s) => s.isNotEmpty)
              .toList(growable: false);
          shown = <Track>[];
          originalIndices = <int>[];
          for (var i = 0; i < found.tracks.length; i++) {
            final t = found.tracks[i];
            final haystack = enriched != null &&
                    i < enriched.length &&
                    enriched[i].track.id == t.id &&
                    enriched[i].searchKey.isNotEmpty
                ? enriched[i].searchKey
                : normalizeSearch([t.title, ...t.artists, t.album].join(' '));
            if (terms.every(haystack.contains)) {
              shown.add(t);
              originalIndices.add(i);
            }
          }
        }
        final playlist = found;
        return _ResolvedCollection(
          title: playlist.name,
          subtitle: '本地歌单 · 支持混合收藏本地与网易云曲目',
          badge: '本地歌单',
          cover: cover,
          tracks: shown,
          originalIndices: originalIndices,
          localPlaylistId: playlist.id,
          showSourceBadge: true,
          extraActions: [
            OutlinedButton.icon(
              onPressed: () => unawaited(_renameLocalPlaylist(playlist)),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('重命名'),
            ),
            OutlinedButton.icon(
              onPressed: () => unawaited(_deleteLocalPlaylist(playlist)),
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 16,
                color: Theme.of(context).colorScheme.error,
              ),
              label: Text(
                '删除',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ],
        );

      default:
        return const _ResolvedCollection(
          title: '',
          subtitle: '',
          badge: '',
          cover: null,
          tracks: [],
        );
    }
  }
}

class _ResolvedCollection {
  const _ResolvedCollection({
    required this.title,
    required this.subtitle,
    required this.badge,
    required this.cover,
    required this.tracks,
    this.loading = false,
    this.fromCache = false,
    this.error = '',
    this.showAlbum = true,
    this.showSourceBadge = false,
    this.onRefresh,
    this.localPlaylistId,
    this.originalIndices,
    this.extraActions = const [],
  });

  final String title;
  final String subtitle;
  final String badge;
  final String? cover;
  final List<Track> tracks;
  final bool loading;
  final bool fromCache;
  final String error;
  final bool showAlbum;
  final bool showSourceBadge;
  final VoidCallback? onRefresh;
  final String? localPlaylistId;
  final List<int>? originalIndices;
  final List<Widget> extraActions;
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader({
    required this.title,
    required this.subtitle,
    required this.badge,
    required this.cover,
    required this.compact,
    required this.trackCount,
    required this.fromCache,
    required this.loading,
    required this.onPlayAll,
    this.onRefresh,
    this.extraActions = const [],
  });

  final String title;
  final String subtitle;
  final String badge;
  final String? cover;
  final bool compact;
  final int trackCount;
  final bool fromCache;
  final bool loading;
  final VoidCallback? onPlayAll;
  final VoidCallback? onRefresh;
  final List<Widget> extraActions;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final coverSize = compact ? 92.0 : 136.0;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        CoverArt(source: cover, size: coverSize, borderRadius: 16),
        SizedBox(width: compact ? 14 : 22),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  if (badge.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: palette.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        badge,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  if (fromCache) ...[
                    const SizedBox(width: 8),
                    Text(
                      '已缓存',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: palette.textTertiary,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontSize: compact ? 20 : 26,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$subtitle · $trackCount 首',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: palette.textSecondary),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: onPlayAll,
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('播放全部'),
                  ),
                  if (onRefresh != null)
                    OutlinedButton.icon(
                      onPressed: loading ? null : onRefresh,
                      icon: loading
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('刷新'),
                    ),
                  ...extraActions,
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _FilterAndSortBar extends StatelessWidget {
  const _FilterAndSortBar({
    required this.controller,
    required this.query,
    required this.onQueryChanged,
    required this.showLocalSort,
    required this.localSort,
    required this.onSortChanged,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final bool showLocalSort;
  final LocalSort localSort;
  final ValueChanged<LocalSort> onSortChanged;

  static const _sortLabels = <LocalSort, String>{
    LocalSort.smart: '默认排序',
    LocalSort.title: '按标题',
    LocalSort.artist: '按歌手',
    LocalSort.album: '按专辑',
    LocalSort.duration: '按时长',
    LocalSort.added: '最近添加',
  };

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      children: [
        Expanded(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: TextField(
              controller: controller,
              onChanged: onQueryChanged,
              decoration: InputDecoration(
                hintText: '筛选歌名 / 歌手 / 拼音首字母',
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 18,
                  color: palette.textTertiary,
                ),
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空筛选',
                        icon: const Icon(Icons.close_rounded, size: 16),
                        onPressed: () {
                          controller.clear();
                          onQueryChanged('');
                        },
                      ),
              ),
            ),
          ),
        ),
        if (showLocalSort) ...[
          const SizedBox(width: 10),
          PopupMenuButton<LocalSort>(
            tooltip: '排序方式',
            initialValue: localSort,
            onSelected: onSortChanged,
            itemBuilder: (context) => [
              for (final entry in _sortLabels.entries)
                PopupMenuItem(
                  value: entry.key,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 18,
                        child: entry.key == localSort
                            ? Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: palette.accent,
                              )
                            : null,
                      ),
                      const SizedBox(width: 6),
                      Text(entry.value),
                    ],
                  ),
                ),
            ],
            child: SlimPressable(
              pressedScale: 0.96,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: palette.surfaceRaised,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: palette.borderSubtle),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.sort_rounded,
                      size: 16,
                      color: palette.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _sortLabels[localSort]!,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: palette.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _DetailPlaceholder extends StatelessWidget {
  const _DetailPlaceholder({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36, color: palette.textTertiary),
          const SizedBox(height: 10),
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: palette.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: palette.textSecondary),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 14),
            OutlinedButton(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}
