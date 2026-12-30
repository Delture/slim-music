// 纯播放领域逻辑（无 Flutter / IO 依赖）：队列排列、移动、移除、快照截断、错误归类与歌词行定位。
import 'dart:math' as math;

import '../domain/models.dart';

/// 持久化队列上限。
const int maxSavedQueue = 500;

final RegExp _transientErrorRe = RegExp(
  r'invalid parameter|unknown error|failed to fetch|networkerror|timeout|timed out|http request failed|api error|json error|crypto error',
);

bool isTransientPlayError(Object? e) {
  final raw = e?.toString() ?? '';
  return _transientErrorRe.hasMatch(raw.toLowerCase()) || raw.contains('取直链失败');
}

bool _isAsciiOnly(String value) {
  for (final unit in value.codeUnits) {
    if (unit > 0x7f) return false;
  }
  return true;
}

bool _containsChinese(String value) => RegExp(r'[\u4e00-\u9fff]').hasMatch(value);

String _capError(String message) =>
    message.length <= 60 ? message : message.substring(0, 60);

/// 播放栏可见错误：只给需要用户处理的短中文；技术原文不进 UI。
String friendlyPlayError(Object? e, {String? title}) {
  final raw = (e?.toString() ?? '').trim();
  final lower = raw.toLowerCase();
  final trimmedTitle = title?.trim() ?? '';
  final tip = trimmedTitle.isEmpty ? '' : '「$trimmedTitle」';

  if (RegExp(r'authentication required|auth required|请先登录|未登录|301')
          .hasMatch(lower) ||
      (raw.contains('登录') && RegExp(r'过期|失效|重新').hasMatch(raw))) {
    return _capError('登录已过期，请到「设置」重新扫码登录');
  }
  if (RegExp(r'无版权|需要 vip|需要vip|\bvip\b').hasMatch(lower) ||
      RegExp(r'copyright', caseSensitive: false).hasMatch(raw)) {
    return _capError(
      tip.isNotEmpty ? '无法播放$tip（无版权或需要 VIP）' : '无法播放（无版权或需要 VIP）',
    );
  }
  if (RegExp(r'rate limit|rate limited|风控|限流|503').hasMatch(lower)) {
    return _capError('请求过于频繁，请稍后再试');
  }
  if (isTransientPlayError(raw)) {
    return _capError(tip.isNotEmpty ? '暂时无法播放$tip，请稍后重试' : '暂时无法播放，请稍后重试');
  }
  final fallback = tip.isNotEmpty ? '播放出错：$trimmedTitle' : '播放出错';
  // 纯英文 / 技术堆栈 / 无中文的原始错误 → 泛化。
  if (raw.isEmpty || _isAsciiOnly(raw) || !_containsChinese(raw)) {
    return _capError(fallback);
  }
  if (raw.length > 60) {
    return _capError(fallback);
  }
  return _capError(raw);
}

/// 是否接近曲末（0.85 秒窗口）。
bool isNearEnd(Duration currentTime, Duration duration) {
  return duration > Duration.zero &&
      currentTime >= duration - const Duration(milliseconds: 850);
}

/// 把横坐标映射到 [0, 1]，对 NaN / Infinity / 非正宽度安全。
double clampRatio(double x, double left, double width) {
  if (!(width > 0) || !x.isFinite || !left.isFinite) return 0;
  final ratio = (x - left) / width;
  if (ratio.isNaN) return 0;
  if (ratio <= 0) return 0;
  if (ratio >= 1) return 1;
  return ratio;
}

/// 音量恒落 [0, 1]，NaN / Infinity 回退默认值。
double clampVolume(num? v, {double fallback = 0.8}) {
  final safeFallback = fallback.isFinite
      ? fallback.clamp(0.0, 1.0).toDouble()
      : 0.8;
  if (v == null) return safeFallback;
  final value = v.toDouble();
  if (!value.isFinite) return safeFallback;
  return value.clamp(0.0, 1.0).toDouble();
}

/// 非负 `m:ss` 时间格式，接受 [Duration] 或秒数。
String formatTime(Object value) {
  double sec;
  if (value is Duration) {
    sec = value.inMicroseconds / Duration.microsecondsPerSecond;
  } else if (value is num) {
    sec = value.toDouble();
  } else {
    sec = 0;
  }
  if (!sec.isFinite || sec < 0) {
    sec = 0;
  } else if (sec > 359999999) {
    sec = 359999999;
  }
  final total = sec.floor();
  final minutes = total ~/ 60;
  final seconds = total % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// 生成 0..len-1 的严格双射播放序；空队列恒返回 order=[], pos=-1。
/// 随机时 `order[0] == clampedStart` 且 `pos == 0`。
({List<int> order, int pos}) computeOrder(
  int len,
  int startIndex, {
  required bool shuffle,
  math.Random? random,
}) {
  if (len <= 0) return (order: <int>[], pos: -1);
  final clampedStart = startIndex < 0 ? 0 : (startIndex >= len ? len - 1 : startIndex);
  final indices = List<int>.generate(len, (i) => i);
  if (!shuffle) {
    return (order: indices, pos: clampedStart);
  }
  final rest = [
    for (final i in indices)
      if (i != clampedStart) i,
  ];
  final rng = random ?? math.Random();
  for (var i = rest.length - 1; i > 0; i--) {
    final rawJ = (rng.nextDouble() * (i + 1)).floor();
    final j = rawJ < 0 ? 0 : (rawJ > i ? i : rawJ);
    final tmp = rest[i];
    rest[i] = rest[j];
    rest[j] = tmp;
  }
  return (order: [clampedStart, ...rest], pos: 0);
}

/// 按显示顺序移动一首：用槽位下标算术更新 pos，重复曲目下不会跳到首个副本。
({List<Track> list, int pos})? computeMoveQueue(
  List<Track> list,
  int curPos,
  int from,
  int to,
) {
  final n = list.length;
  if (from == to || from < 0 || to < 0 || from >= n || to >= n) return null;
  final nextList = List<Track>.of(list);
  final item = nextList.removeAt(from);
  nextList.insert(to, item);
  var pos = curPos;
  if (curPos >= 0 && curPos < n) {
    if (curPos == from) {
      pos = to;
    } else if (from < curPos && curPos <= to) {
      pos = curPos - 1;
    } else if (to <= curPos && curPos < from) {
      pos = curPos + 1;
    }
  } else {
    pos = -1;
  }
  return (list: nextList, pos: pos);
}

/// 按显示顺序移除一首，返回更新后的列表、pos 与加载决策。
({
  List<Track> list,
  int pos,
  bool removingCurrent,
  bool shouldReload,
  bool autoplayNext,
})? computeRemoveQueue(
  List<Track> list,
  int curPos,
  int displayIndex,
) {
  if (displayIndex < 0 || displayIndex >= list.length) return null;
  final nextList = List<Track>.of(list);
  final removingCurrent = displayIndex == curPos;
  nextList.removeAt(displayIndex);
  if (nextList.isEmpty) {
    return (
      list: <Track>[],
      pos: -1,
      removingCurrent: removingCurrent,
      shouldReload: false,
      autoplayNext: false,
    );
  }
  if (removingCurrent) {
    if (displayIndex < nextList.length) {
      return (
        list: nextList,
        pos: displayIndex,
        removingCurrent: true,
        shouldReload: true,
        autoplayNext: true,
      );
    }
    return (
      list: nextList,
      pos: nextList.length - 1,
      removingCurrent: true,
      shouldReload: true,
      autoplayNext: false,
    );
  }
  final pos = displayIndex < curPos ? curPos - 1 : curPos;
  return (
    list: nextList,
    pos: pos,
    removingCurrent: false,
    shouldReload: false,
    autoplayNext: false,
  );
}

/// 构造持久化快照：超出上限时以当前曲为锚点截取窗口并重映射 order/pos，恒保证当前曲不丢失。
PlaybackSession buildSessionSnapshot({
  required List<Track> queue,
  required List<int> order,
  required int pos,
  required Duration currentTime,
  int maxQueue = maxSavedQueue,
}) {
  final safeTime = currentTime > Duration.zero ? currentTime : Duration.zero;
  final n = queue.length;
  if (n == 0 || maxQueue <= 0) {
    return PlaybackSession(
      queue: const [],
      order: const [],
      pos: -1,
      currentTime: Duration.zero,
      wasPlaying: false,
    );
  }
  final fullOrder = order.length == n
      ? List<int>.of(order)
      : List<int>.generate(n, (i) => i);
  final safePos = pos >= 0 && pos < fullOrder.length ? pos : 0;
  if (n <= maxQueue) {
    return PlaybackSession(
      queue: List<Track>.of(queue),
      order: fullOrder,
      pos: safePos,
      currentTime: safeTime,
      wasPlaying: false,
    );
  }
  final maxWinStart = fullOrder.length - maxQueue;
  final winStart = safePos < maxWinStart ? safePos : maxWinStart;
  final winOrder = fullOrder.sublist(winStart, winStart + maxQueue);
  final compacted = <Track>[];
  for (final qi in winOrder) {
    if (qi >= 0 && qi < n) compacted.add(queue[qi]);
  }
  final newOrder = List<int>.generate(compacted.length, (i) => i);
  final rawPos = safePos - winStart;
  final newPos = compacted.isEmpty
      ? -1
      : (rawPos < 0
          ? 0
          : (rawPos >= compacted.length ? compacted.length - 1 : rawPos));
  return PlaybackSession(
    queue: compacted,
    order: newOrder,
    pos: newPos,
    currentTime: safeTime,
    wasPlaying: false,
  );
}

/// 净化从磁盘恢复的会话：去重并补全 order 为严格双射，校正 pos，且一律暂停不自动播放。
({
  List<Track> queue,
  List<int> order,
  int pos,
  Duration seekTo,
  bool wasPlaying,
})? normalizeRestoredSession(
  PlaybackSession? snap, {
  required bool shuffle,
  math.Random? random,
}) {
  if (snap == null || snap.queue.isEmpty) return null;
  final queue = List<Track>.of(snap.queue);
  final n = queue.length;
  final rawOrder = snap.order;
  final origCurQi = snap.pos >= 0 &&
          snap.pos < rawOrder.length &&
          rawOrder[snap.pos] >= 0 &&
          rawOrder[snap.pos] < n
      ? rawOrder[snap.pos]
      : null;

  final seen = List<bool>.filled(n, false);
  final deduped = <int>[];
  for (final idx in rawOrder) {
    if (idx >= 0 && idx < n && !seen[idx]) {
      seen[idx] = true;
      deduped.add(idx);
    }
  }

  List<int> finalOrder;
  int pos;
  if (deduped.isNotEmpty) {
    for (var i = 0; i < n; i++) {
      if (!seen[i]) deduped.add(i);
    }
    finalOrder = deduped;
    if (origCurQi != null) {
      final found = finalOrder.indexOf(origCurQi);
      pos = found >= 0 ? found : 0;
    } else {
      pos = snap.pos >= 0 && snap.pos < finalOrder.length ? snap.pos : 0;
    }
  } else {
    final start = snap.pos < 0 ? 0 : (snap.pos >= n ? n - 1 : snap.pos);
    final built = computeOrder(n, start, shuffle: shuffle, random: random);
    finalOrder = built.order;
    pos = built.pos;
  }
  final seekTo = snap.currentTime > Duration.zero ? snap.currentTime : Duration.zero;
  return (
    queue: queue,
    order: finalOrder,
    pos: pos,
    seekTo: seekTo,
    wasPlaying: false,
  );
}

/// 相同曲目序列判断。
bool sameTrackIds(List<Track> a, List<Track> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].id != b[i].id) return false;
  }
  return true;
}

/// O(log N) 二分查找当前时间戳对应的最新歌词行下标（与线性扫描等价）。
int findActiveLyricIndex(List<LyricLine> lines, Duration position) {
  var lo = 0;
  var hi = lines.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (lines[mid].time <= position) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo - 1;
}
