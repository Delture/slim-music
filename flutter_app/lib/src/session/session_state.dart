import 'package:flutter/foundation.dart';

import '../domain/models.dart';

/// 会话与歌词的不可变状态快照。
@immutable
class SessionState {
  const SessionState({
    this.settings = const Settings(),
    this.profile,
    this.likedIds = const <int>{},
    this.activeLyricTrackId,
    this.displayedLyricTrackId,
    this.displayedLyric,
  });

  /// 设置唯一事实来源（与 settings.json 对齐）。
  final Settings settings;

  /// 当前登录用户资料；未登录或已登出时为 null。
  final Profile? profile;

  /// 已红心的网易云歌曲 id 集合。
  final Set<int> likedIds;

  /// 当前歌词目标曲目 id；无目标时为 null。
  final String? activeLyricTrackId;

  /// 当前已显示歌词所属曲目 id；无显示歌词时为 null。
  final String? displayedLyricTrackId;

  /// 当前已显示的歌词；切歌/登出后立即清空。
  final LyricPayload? displayedLyric;

  bool get isLoggedIn => profile != null;

  bool isLiked(int? ncmId) => ncmId != null && likedIds.contains(ncmId);
}
