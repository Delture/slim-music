import 'package:flutter/foundation.dart';

import '../domain/models.dart';
import '../library/library_query.dart';

/// 主工作区导航路由模型：桌面与移动同构，栈底固定为主页，
/// 无侧边栏与底部 TabBar，所有二级内容均通过顶栏返回胶囊 / Esc / 鼠标侧键返回。
@immutable
sealed class WorkspaceRoute {
  const WorkspaceRoute();
}

final class HomeRoute extends WorkspaceRoute {
  const HomeRoute();
}

final class DailyDetailRoute extends WorkspaceRoute {
  const DailyDetailRoute();
}

final class NeteasePlaylistDetailRoute extends WorkspaceRoute {
  const NeteasePlaylistDetailRoute(this.playlist);

  final Playlist playlist;
}

/// 本地曲库二级页维度（全部歌曲 / 专辑 / 艺人 / 文件夹 / 本地歌单）。
enum LocalLibraryTab { all, album, artist, folder, localPlaylists }

/// 专属本地曲库浏览页路由（方案 A 二级页）。
final class LocalLibraryRoute extends WorkspaceRoute {
  const LocalLibraryRoute({this.initialTab = LocalLibraryTab.album});

  final LocalLibraryTab initialTab;
}

enum LocalDetailKind { all, album, artist, folder }

final class LocalDetailRoute extends WorkspaceRoute {
  const LocalDetailRoute({
    required this.kind,
    this.groupKey,
    this.initialTitle,
  });

  final LocalDetailKind kind;
  final String? groupKey;
  final String? initialTitle;

  LocalGrouping? get grouping => switch (kind) {
    LocalDetailKind.all => null,
    LocalDetailKind.album => LocalGrouping.album,
    LocalDetailKind.artist => LocalGrouping.artist,
    LocalDetailKind.folder => LocalGrouping.folder,
  };
}

final class LocalPlaylistDetailRoute extends WorkspaceRoute {
  const LocalPlaylistDetailRoute(this.playlistId);

  final String playlistId;
}

final class SearchRoute extends WorkspaceRoute {
  const SearchRoute({this.initialQuery = ''});

  final String initialQuery;
}

final class SettingsRoute extends WorkspaceRoute {
  const SettingsRoute();
}
