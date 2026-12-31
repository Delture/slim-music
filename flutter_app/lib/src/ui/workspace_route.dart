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
