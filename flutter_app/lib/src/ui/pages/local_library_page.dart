import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../library/library_query.dart';
import '../../playback/playback_state.dart';
import '../../session/session_state.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';
import '../widgets/cover_card.dart';
import '../workspace_route.dart';

enum _GroupSort { name, trackCount, recent }

/// 专属本地曲库二级页（方案 A）：
/// - 顶部胶囊分段切换（全部歌曲 / 专辑 / 艺人 / 文件夹 / 本地歌单）与搜索/排序工具栏；
/// - 真虚拟滚动 CustomScrollView + SliverGrid / SliverList，曲库再大也流畅滚动；
/// - 点击任意分组下钻到 CollectionDetailPage 播放与管理。
class LocalLibraryPage extends StatefulWidget {
  const LocalLibraryPage({
    super.key,
    required this.runtime,
    required this.initialTab,
    required this.onNavigate,
  });

  final AppRuntime runtime;
  final LocalLibraryTab initialTab;
  final ValueChanged<WorkspaceRoute> onNavigate;

  @override
  State<LocalLibraryPage> createState() => _LocalLibraryPageState();
}

class _LocalLibraryPageState extends State<LocalLibraryPage> {
  static const _tabLabels = <LocalLibraryTab, String>{
    LocalLibraryTab.all: '全部歌曲',
    LocalLibraryTab.album: '专辑',
    LocalLibraryTab.artist: '艺人',
    LocalLibraryTab.folder: '文件夹',
    LocalLibraryTab.localPlaylists: '本地歌单',
  };

  static const _trackSortLabels = <LocalSort, String>{
    LocalSort.smart: '默认排序',
    LocalSort.title: '按标题',
    LocalSort.artist: '按歌手',
    LocalSort.album: '按专辑',
    LocalSort.duration: '按时长',
    LocalSort.added: '最近添加',
  };

  static const _groupSortLabels = <_GroupSort, String>{
    _GroupSort.name: '按名称',
    _GroupSort.trackCount: '曲目最多',
    _GroupSort.recent: '最近添加',
  };

  late LocalLibraryTab _tab = widget.initialTab;
  late Listenable _listenable;
  final TextEditingController _filterController = TextEditingController();
  String _query = '';
  LocalSort _trackSort = LocalSort.smart;
  _GroupSort _groupSort = _GroupSort.name;
  List<LocalTrack>? _allTracksSource;
  String? _allTracksQuery;
  LocalSort? _allTracksSort;
  List<LocalTrack> _allTracksCache = const <LocalTrack>[];
  List<LocalGroup>? _groupsSource;
  String? _groupsQuery;
  _GroupSort? _groupsSort;
  List<LocalGroup> _groupsCache = const <LocalGroup>[];

  @override
  void initState() {
    super.initState();
    _listenable = _createListenable();
  }

  @override
  void didUpdateWidget(covariant LocalLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab != widget.initialTab) {
      _tab = widget.initialTab;
    }
    if (oldWidget.runtime != widget.runtime) {
      _listenable = _createListenable();
      _resetCaches();
    }
  }

  Listenable _createListenable() => Listenable.merge([
    widget.runtime.library,
    widget.runtime.playback,
    widget.runtime.session,
  ]);

  void _resetCaches() {
    _allTracksSource = null;
    _allTracksQuery = null;
    _allTracksSort = null;
    _allTracksCache = const <LocalTrack>[];
    _groupsSource = null;
    _groupsQuery = null;
    _groupsSort = null;
    _groupsCache = const <LocalGroup>[];
  }

  final SlimScrollController _scrollController = SlimScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    _filterController.dispose();
    super.dispose();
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
        final ok = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('删除本地歌单'),
            content: const Text('仅移除歌单记录，不会删除磁盘上的音频原件。'),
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
        } catch (error) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('删除失败：$error')),
          );
        }
    }
  }

  List<LocalTrack> _resolveAllTracks(List<LocalTrack> localTracks) {
    if (identical(localTracks, _allTracksSource) &&
        _allTracksQuery == _query &&
        _allTracksSort == _trackSort) {
      return _allTracksCache;
    }
    _allTracksSource = localTracks;
    _allTracksQuery = _query;
    _allTracksSort = _trackSort;
    _allTracksCache = localTracks.isEmpty
        ? const <LocalTrack>[]
        : sortLocalTracks(filterLocalTracks(localTracks, _query), _trackSort);
    return _allTracksCache;
  }

  List<LocalGroup> _resolveGroups(List<LocalGroup> allGroups) {
    if (identical(allGroups, _groupsSource) &&
        _groupsQuery == _query &&
        _groupsSort == _groupSort) {
      return _groupsCache;
    }
    _groupsSource = allGroups;
    _groupsQuery = _query;
    _groupsSort = _groupSort;
    final filtered = _query.trim().isEmpty
        ? allGroups
        : filterByQuery(allGroups, _query, (g) => '${g.name} ${g.sub}');
    _groupsCache = _sortGroups(filtered);
    return _groupsCache;
  }

  List<LocalGroup> _sortGroups(List<LocalGroup> groups) {
    if (_groupSort == _GroupSort.name || groups.length <= 1) {
      return groups;
    }
    final byRecent = _groupSort == _GroupSort.recent;
    final scored = <
      ({LocalGroup group, String nameKey, int count, int latest})
    >[
      for (final g in groups)
        (
          group: g,
          nameKey: normalizeSearch(g.name),
          count: g.tracks.length,
          latest: byRecent ? _latestAddedMs(g) : 0,
        ),
    ];
    switch (_groupSort) {
      case _GroupSort.name:
        break;
      case _GroupSort.trackCount:
        scored.sort((a, b) {
          final byCount = b.count.compareTo(a.count);
          if (byCount != 0) return byCount;
          return a.nameKey.compareTo(b.nameKey);
        });
      case _GroupSort.recent:
        scored.sort((a, b) {
          final byLatest = b.latest.compareTo(a.latest);
          if (byLatest != 0) return byLatest;
          final byCount = b.count.compareTo(a.count);
          if (byCount != 0) return byCount;
          return a.nameKey.compareTo(b.nameKey);
        });
    }
    return [for (final item in scored) item.group];
  }

  static int _latestAddedMs(LocalGroup g) {
    var maxAdded = 0;
    for (final t in g.tracks) {
      final added = t.track.addedMs ?? 0;
      if (added > maxAdded) maxAdded = added;
    }
    return maxAdded;
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final contentWidth = math.max(240.0, width - horizontalPad * 2);
        final columns = responsiveCoverGridColumns(contentWidth);
        final compact = width < 560;

        return ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final library = widget.runtime.library;
            final session = widget.runtime.session.state;
            final playback = widget.runtime.playback.state;
            final palette = context.palette;

            final localTracks = library.localTracks;
            final filteredTracks = _tab == LocalLibraryTab.all
                ? _resolveAllTracks(localTracks)
                : const <LocalTrack>[];
            final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

            return CustomScrollView(
              key: const Key('local-library-scroll'),
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    topInset + 6,
                    horizontalPad,
                    16,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SingleChildScrollView(
                          key: const Key('local-library-tab-bar'),
                          scrollDirection: Axis.horizontal,
                          child: SlimSegmentedPill<LocalLibraryTab>(
                            values: LocalLibraryTab.values,
                            selected: _tab,
                            labelOf: (tab) => _tabLabels[tab]!,
                            onSelected: (next) {
                              if (_tab == next) return;
                              setState(() => _tab = next);
                            },
                            backgroundColor: palette.surface,
                            compact: compact,
                          ),
                        ),
                        const SizedBox(height: 14),
                        _buildToolbar(
                          context: context,
                          compact: compact,
                          filteredTracks: filteredTracks,
                          scanning: library.localScanning,
                        ),
                      ],
                    ),
                  ),
                ),
                _buildContentSliver(
                  context: context,
                  horizontalPad: horizontalPad,
                  columns: columns,
                  localTracks: localTracks,
                  filteredTracks: filteredTracks,
                  session: session,
                  playback: playback,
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

  Widget _buildToolbar({
    required BuildContext context,
    required bool compact,
    required List<LocalTrack> filteredTracks,
    required bool scanning,
  }) {
    final palette = context.palette;
    final hint = switch (_tab) {
      LocalLibraryTab.all => '筛选歌曲 / 歌手 / 拼音首字母',
      LocalLibraryTab.album => '筛选专辑或艺人',
      LocalLibraryTab.artist => '筛选艺人',
      LocalLibraryTab.folder => '筛选文件夹',
      LocalLibraryTab.localPlaylists => '筛选本地歌单',
    };

    final searchField = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: compact ? double.infinity : 300),
      child: TextField(
        key: const Key('local-library-filter-input'),
        controller: _filterController,
        onChanged: (v) => setState(() => _query = v),
        decoration: InputDecoration(
          hintText: hint,
          prefixIcon: Icon(
            Icons.search_rounded,
            size: 18,
            color: palette.textTertiary,
          ),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  tooltip: '清空筛选',
                  icon: const Icon(Icons.close_rounded, size: 16),
                  onPressed: () {
                    _filterController.clear();
                    setState(() => _query = '');
                  },
                ),
        ),
      ),
    );

    final actions = <Widget>[
      if (_tab == LocalLibraryTab.all && filteredTracks.isNotEmpty)
        FilledButton.icon(
          key: const Key('local-library-play-all'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () => widget.runtime.playback.playList(
            filteredTracks.map((e) => e.track).toList(growable: false),
          ),
          icon: const Icon(Icons.play_arrow_rounded, size: 17),
          label: Text('播放全部 (${filteredTracks.length})'),
        ),
      if (_tab == LocalLibraryTab.all)
        _SortPillButton<LocalSort>(
          key: const Key('local-library-sort-menu'),
          current: _trackSort,
          labels: _trackSortLabels,
          onSelected: (s) => setState(() => _trackSort = s),
        ),
      if (_tab == LocalLibraryTab.album ||
          _tab == LocalLibraryTab.artist ||
          _tab == LocalLibraryTab.folder)
        _SortPillButton<_GroupSort>(
          key: const Key('local-library-group-sort-menu'),
          current: _groupSort,
          labels: _groupSortLabels,
          onSelected: (s) => setState(() => _groupSort = s),
        ),
      if (_tab == LocalLibraryTab.localPlaylists)
        FilledButton.icon(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            minimumSize: const Size(0, 36),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: _createLocalPlaylist,
          icon: const Icon(Icons.add_rounded, size: 17),
          label: const Text('新建歌单'),
        )
      else
        Tooltip(
          message: '重新扫描本地音乐',
          child: IconButton(
            onPressed: scanning
                ? null
                : () => unawaited(widget.runtime.library.scanLocal()),
            visualDensity: VisualDensity.compact,
            icon: scanning
                ? SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: palette.accent,
                    ),
                  )
                : Icon(
                    Icons.refresh_rounded,
                    size: 19,
                    color: palette.textSecondary,
                  ),
          ),
        ),
    ];

    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          searchField,
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: actions,
          ),
        ],
      );
    }

    return Row(
      children: [
        Expanded(child: Align(alignment: Alignment.centerLeft, child: searchField)),
        const SizedBox(width: 12),
        for (var i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          actions[i],
        ],
      ],
    );
  }

  Widget _buildContentSliver({
    required BuildContext context,
    required double horizontalPad,
    required int columns,
    required List<LocalTrack> localTracks,
    required List<LocalTrack> filteredTracks,
    required SessionState session,
    required PlaybackState playback,
  }) {
    final library = widget.runtime.library;

    // 1. 本地歌单视图
    if (_tab == LocalLibraryTab.localPlaylists) {
      final allLists = library.localPlaylists;
      final lists = _query.trim().isEmpty
          ? allLists
          : filterByQuery(allLists, _query, (p) => p.name);
      if (lists.isEmpty) {
        return SliverPadding(
          padding: EdgeInsets.fromLTRB(horizontalPad, 24, horizontalPad, 116),
          sliver: SliverToBoxAdapter(
            child: _LocalEmptyState(
              icon: Icons.queue_music_rounded,
              title: allLists.isEmpty ? '还没有本地歌单' : '未找到匹配的本地歌单',
              subtitle: allLists.isEmpty ? '可自由组合本地与网易云曲目' : '尝试更换筛选关键词',
              actionLabel: allLists.isEmpty ? '新建本地歌单' : '清空筛选',
              onAction: allLists.isEmpty
                  ? _createLocalPlaylist
                  : () {
                      _filterController.clear();
                      setState(() => _query = '');
                    },
            ),
          ),
        );
      }
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(horizontalPad, 0, horizontalPad, 116),
        sliver: SliverGrid.builder(
          key: const Key('local-library-grid'),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 16,
            mainAxisSpacing: 20,
            childAspectRatio: 0.78,
          ),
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
            return CoverCard(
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
        ),
      );
    }

    // 2. 空本地曲库引导（未授权或未添加目录）
    if (localTracks.isEmpty) {
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(horizontalPad, 24, horizontalPad, 116),
        sliver: SliverToBoxAdapter(
          child: library.usesAndroidLocalSource
              ? _LocalEmptyState(
                  icon: library.localNeedsPermission
                      ? Icons.lock_open_rounded
                      : Icons.library_music_outlined,
                  title: library.localNeedsPermission
                      ? '需要音频读取权限'
                      : '暂未发现本机音乐',
                  subtitle: library.localError.isNotEmpty
                      ? library.localError
                      : (library.localNeedsPermission
                          ? '授权后自动扫描本机音乐并按专辑、艺人整理'
                          : '确认设备中有音频文件后重试'),
                  actionLabel: library.localNeedsPermission ? '允许访问音频' : '重新扫描',
                  onAction: () => unawaited(
                    library.scanLocal(requestPermission: true),
                  ),
                )
              : _LocalEmptyState(
                  icon: Icons.folder_open_rounded,
                  title: session.settings.localFolders.isNotEmpty
                      ? '所选目录暂未扫描到曲目'
                      : '尚未配置本地音乐目录',
                  subtitle: library.localError.isNotEmpty
                      ? library.localError
                      : (session.settings.localFolders.isNotEmpty
                          ? '确认目录内包含 MP3 / FLAC / M4A / OGG 等音频'
                          : '前往设置添加本地音乐文件夹'),
                  actionLabel: session.settings.localFolders.isNotEmpty
                      ? '立即扫描'
                      : '添加本地目录',
                  onAction: session.settings.localFolders.isNotEmpty
                      ? () => unawaited(library.scanLocal())
                      : () => widget.onNavigate(const SettingsRoute()),
                ),
        ),
      );
    }

    // 3. 全部歌曲（真虚拟滚动 SliverList.builder）
    if (_tab == LocalLibraryTab.all) {
      if (filteredTracks.isEmpty) {
        return SliverPadding(
          padding: EdgeInsets.fromLTRB(horizontalPad, 24, horizontalPad, 116),
          sliver: SliverToBoxAdapter(
            child: _LocalEmptyState(
              icon: Icons.music_off_rounded,
              title: '未找到匹配曲目',
              subtitle: '尝试更换关键词或拼音首字母',
              actionLabel: '清空筛选',
              onAction: () {
                _filterController.clear();
                setState(() => _query = '');
              },
            ),
          ),
        );
      }

      final tracks = filteredTracks.map((e) => e.track).toList(growable: false);
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(horizontalPad, 0, horizontalPad, 116),
        sliver: SliverList.builder(
          key: const Key('local-library-track-list'),
          itemCount: tracks.length,
          itemBuilder: (context, index) {
            final track = tracks[index];
            final isCurrent = playback.current?.id == track.id;
            return TrackTile(
              track: track,
              index: index,
              isCurrent: isCurrent,
              isPlaying: isCurrent && playback.playing,
              isLiked: false,
              onPlay: () => widget.runtime.playback.playList(
                tracks,
                startIndex: index,
              ),
              onEnqueue: () {
                widget.runtime.playback.enqueue(track);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('已加入播放队列：${track.title}')),
                );
              },
              onAddToLocalPlaylist: () => unawaited(_addToLocalPlaylist(track)),
            );
          },
        ),
      );
    }

    // 4. 专辑 / 艺人 / 文件夹（真虚拟滚动 SliverGrid.builder）
    final grouping = switch (_tab) {
      LocalLibraryTab.album => LocalGrouping.album,
      LocalLibraryTab.artist => LocalGrouping.artist,
      LocalLibraryTab.folder => LocalGrouping.folder,
      LocalLibraryTab.all || LocalLibraryTab.localPlaylists =>
        LocalGrouping.album,
    };
    final detailKind = switch (_tab) {
      LocalLibraryTab.album => LocalDetailKind.album,
      LocalLibraryTab.artist => LocalDetailKind.artist,
      LocalLibraryTab.folder => LocalDetailKind.folder,
      LocalLibraryTab.all || LocalLibraryTab.localPlaylists =>
        LocalDetailKind.album,
    };
    final allGroups = library.localGroups(grouping);
    final groups = _resolveGroups(allGroups);

    if (groups.isEmpty) {
      return SliverPadding(
        padding: EdgeInsets.fromLTRB(horizontalPad, 24, horizontalPad, 116),
        sliver: SliverToBoxAdapter(
          child: _LocalEmptyState(
            icon: Icons.search_off_rounded,
            title: '未找到匹配分组',
            subtitle: '尝试更换筛选关键词',
            actionLabel: '清空筛选',
            onAction: () {
              _filterController.clear();
              setState(() => _query = '');
            },
          ),
        ),
      );
    }

    return SliverPadding(
      padding: EdgeInsets.fromLTRB(horizontalPad, 0, horizontalPad, 116),
      sliver: SliverGrid.builder(
        key: const Key('local-library-grid'),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 16,
          mainAxisSpacing: 20,
          childAspectRatio: 0.78,
        ),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final g = groups[index];
          final subtitle = switch (_tab) {
            LocalLibraryTab.album =>
              g.sub.isNotEmpty
                  ? '${g.sub} · ${g.tracks.length} 首'
                  : '${g.tracks.length} 首',
            LocalLibraryTab.artist => '${g.tracks.length} 首',
            LocalLibraryTab.folder => '${g.tracks.length} 首',
            LocalLibraryTab.all || LocalLibraryTab.localPlaylists =>
              '${g.tracks.length} 首',
          };
          return CoverCard(
            title: g.name,
            subtitle: subtitle,
            cover: g.cover,
            placeholderIcon: switch (_tab) {
              LocalLibraryTab.album => Icons.album_rounded,
              LocalLibraryTab.artist => Icons.person_rounded,
              LocalLibraryTab.folder => Icons.folder_rounded,
              LocalLibraryTab.all || LocalLibraryTab.localPlaylists =>
                Icons.music_note_rounded,
            },
            circularAvatar: _tab == LocalLibraryTab.artist,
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
      ),
    );
  }
}

class _SortPillButton<T> extends StatelessWidget {
  const _SortPillButton({
    super.key,
    required this.current,
    required this.labels,
    required this.onSelected,
  });

  final T current;
  final Map<T, String> labels;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return PopupMenuButton<T>(
      tooltip: '排序方式',
      initialValue: current,
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final entry in labels.entries)
          PopupMenuItem<T>(
            value: entry.key,
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  child: entry.key == current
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
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.borderSubtle),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sort_rounded, size: 15, color: palette.textSecondary),
            const SizedBox(width: 6),
            Text(
              labels[current] ?? '',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: palette.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocalEmptyState extends StatelessWidget {
  const _LocalEmptyState({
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
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: palette.borderSubtle),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: palette.surfaceRaised,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, size: 24, color: palette.textSecondary),
              ),
              const SizedBox(height: 12),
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
                style: TextStyle(
                  fontSize: 12.5,
                  color: palette.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: onAction, child: Text(actionLabel)),
            ],
          ),
        ),
      ),
    );
  }
}
