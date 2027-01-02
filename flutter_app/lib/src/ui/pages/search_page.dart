import 'dart:async';

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../library/library_controller.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';

/// 联合搜索页：本地拼音实时筛选 + 网易云在线分页搜索。
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.runtime,
    this.initialQuery = '',
  });

  final AppRuntime runtime;
  final String initialQuery;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  late final TextEditingController _controller;
  late Listenable _listenable;
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;
  String _query = '';
  String? _cachedLocalQuery;
  List<LocalTrack>? _cachedLocalTracksSource;
  List<Track> _cachedLocalHits = const <Track>[];

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery;
    _controller = TextEditingController(text: _query);
    _listenable = _createListenable();
    if (_query.trim().isNotEmpty) {
      unawaited(widget.runtime.library.searchNetease(_query));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void didUpdateWidget(covariant SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime != widget.runtime) {
      _listenable = _createListenable();
      _cachedLocalQuery = null;
      _cachedLocalTracksSource = null;
      _cachedLocalHits = const <Track>[];
    }
  }

  Listenable _createListenable() => Listenable.merge([
    widget.runtime.library,
    widget.runtime.playback,
    widget.runtime.session,
  ]);

  List<Track> _localHitsFor(LibraryController library, String trimmed) {
    if (identical(_cachedLocalTracksSource, library.localTracks) &&
        _cachedLocalQuery == trimmed) {
      return _cachedLocalHits;
    }
    _cachedLocalTracksSource = library.localTracks;
    _cachedLocalQuery = trimmed;
    _cachedLocalHits = library
        .searchLocal(trimmed)
        .map((e) => e.track)
        .toList(growable: false);
    return _cachedLocalHits;
  }

  final SlimScrollController _scrollController = SlimScrollController();

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollController.dispose();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    setState(() => _query = value);
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      widget.runtime.library.clearSearch();
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 360), () {
      if (!mounted) return;
      unawaited(widget.runtime.library.searchNetease(trimmed));
    });
  }

  void _submitNow(String value) {
    _debounce?.cancel();
    final trimmed = value.trim();
    setState(() => _query = value);
    if (trimmed.isEmpty) {
      widget.runtime.library.clearSearch();
      return;
    }
    unawaited(widget.runtime.library.searchNetease(trimmed));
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

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);

        return ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final library = widget.runtime.library;
            final playback = widget.runtime.playback.state;
            final session = widget.runtime.session.state;
            final palette = context.palette;
            final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;

            final trimmed = _query.trim();
            final localHits = trimmed.isEmpty
                ? const <Track>[]
                : _localHitsFor(library, trimmed);
            final neteaseHits = library.searchNeteaseTracks;

            return CustomScrollView(
              controller: _scrollController,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    horizontalPad,
                    topInset + 8,
                    horizontalPad,
                    18,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          key: const Key('search-input'),
                          controller: _controller,
                          focusNode: _focusNode,
                          onChanged: _onChanged,
                          onSubmitted: _submitNow,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: '搜索本地曲库（支持拼音/首字母）与网易云歌曲…',
                            prefixIcon: Icon(
                              Icons.search_rounded,
                              size: 20,
                              color: palette.textTertiary,
                            ),
                            suffixIcon: _query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: '清空搜索',
                                    icon: const Icon(Icons.close_rounded, size: 18),
                                    onPressed: () {
                                      _controller.clear();
                                      _onChanged('');
                                      _focusNode.requestFocus();
                                    },
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                if (trimmed.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        // 键盘弹出时同步增加底部留白，使空态提示始终停留在键盘与悬浮播放条上方
                        padding: EdgeInsets.only(bottom: 96 + keyboardInset),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.search_rounded,
                              size: 40,
                              color: palette.textTertiary,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '本地拼音 + 网易云联合搜索',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '输入歌名、歌手、专辑或拼音首字母（如 zjl qt）即可检索',
                              style: TextStyle(
                                fontSize: 13,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  )
                else ...[
                  // 本地曲库匹配区
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPad,
                      0,
                      horizontalPad,
                      8,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Text(
                            '本地曲库',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${localHits.length} 首',
                            style: TextStyle(
                              fontSize: 12,
                              color: palette.textTertiary,
                            ),
                          ),
                          const Spacer(),
                          if (localHits.isNotEmpty)
                            TextButton(
                              onPressed: () =>
                                  widget.runtime.playback.playList(localHits),
                              child: const Text('播放全部'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (localHits.isEmpty)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        0,
                        horizontalPad,
                        22,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Text(
                          '本地曲库无匹配结果',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textTertiary,
                          ),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        0,
                        horizontalPad,
                        22,
                      ),
                      sliver: SliverList.builder(
                        itemCount: localHits.length,
                        itemBuilder: (context, index) {
                          final track = localHits[index];
                          final isCurrent = playback.current?.id == track.id;
                          return TrackTile(
                            track: track,
                            index: index,
                            isCurrent: isCurrent,
                            isPlaying: isCurrent && playback.playing,
                            isLiked: false,
                            showSourceBadge: true,
                            onPlay: () => widget.runtime.playback.playList(
                              localHits,
                              startIndex: index,
                            ),
                            onEnqueue: () =>
                                widget.runtime.playback.enqueue(track),
                            onAddToLocalPlaylist: () =>
                                unawaited(_addToLocalPlaylist(track)),
                          );
                        },
                      ),
                    ),

                  // 网易云在线结果区
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      horizontalPad,
                      4,
                      horizontalPad,
                      8,
                    ),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Text(
                            '网易云音乐',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(width: 8),
                          if (library.searchLoading && neteaseHits.isEmpty)
                            const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          else
                            Text(
                              '${neteaseHits.length} 首',
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.textTertiary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (library.searchError.isNotEmpty && neteaseHits.isEmpty)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        0,
                        horizontalPad,
                        112,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                library.searchError,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            ),
                            OutlinedButton(
                              onPressed: () =>
                                  unawaited(library.searchNetease(trimmed)),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (neteaseHits.isEmpty && !library.searchLoading)
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        0,
                        horizontalPad,
                        112,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Text(
                          '网易云暂无匹配歌曲',
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textTertiary,
                          ),
                        ),
                      ),
                    )
                  else ...[
                    SliverPadding(
                      padding: EdgeInsets.symmetric(horizontal: horizontalPad),
                      sliver: SliverList.builder(
                        itemCount: neteaseHits.length,
                        itemBuilder: (context, index) {
                          final track = neteaseHits[index];
                          final isCurrent = playback.current?.id == track.id;
                          return TrackTile(
                            track: track,
                            index: index,
                            isCurrent: isCurrent,
                            isPlaying: isCurrent && playback.playing,
                            isLiked: session.isLiked(track.ncmId),
                            showSourceBadge: true,
                            onPlay: () => widget.runtime.playback.playList(
                              neteaseHits,
                              startIndex: index,
                            ),
                            onToggleLike: () => unawaited(_toggleLike(track)),
                            onEnqueue: () =>
                                widget.runtime.playback.enqueue(track),
                            onAddToLocalPlaylist: () =>
                                unawaited(_addToLocalPlaylist(track)),
                          );
                        },
                      ),
                    ),
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalPad,
                        14,
                        horizontalPad,
                        116,
                      ),
                      sliver: SliverToBoxAdapter(
                        child: Center(
                          child: library.searchHasMore
                              ? OutlinedButton(
                                  onPressed: library.searchLoading
                                      ? null
                                      : () => unawaited(
                                          library.loadMoreNeteaseSearch(),
                                        ),
                                  child: Text(
                                    library.searchLoading ? '加载中…' : '加载更多',
                                  ),
                                )
                              : Text(
                                  '已加载全部搜索结果',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: palette.textTertiary,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ],
                  if (keyboardInset > 0)
                    SliverToBoxAdapter(child: SizedBox(height: keyboardInset)),
                ],
              ],
            );
          },
        );
      },
    );
  }
}
