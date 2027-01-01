import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../domain/models.dart';

/// 结构变更时一次性冻结的不可变列表；[PlaybackState.copyWith] 复用未变更引用，
/// 避免每次进度/状态更新重新拷贝包装 O(N) 列表。
class _FrozenTrackList extends UnmodifiableListView<Track> {
  _FrozenTrackList(List<Track> source)
      : super(List<Track>.of(source, growable: false));
}

class _FrozenOrderList extends UnmodifiableListView<int> {
  _FrozenOrderList(List<int> source)
      : super(List<int>.of(source, growable: false));
}

List<Track> _freezeTracks(List<Track> source) {
  if (source is _FrozenTrackList) return source;
  if (source.isEmpty) return const <Track>[];
  return _FrozenTrackList(source);
}

List<int> _freezeOrder(List<int> source) {
  if (source is _FrozenOrderList) return source;
  if (source.isEmpty) return const <int>[];
  return _FrozenOrderList(source);
}

/// 播放器对外不可变状态快照。
@immutable
class PlaybackState {
  PlaybackState({
    required List<Track> queue,
    required List<int> order,
    required this.pos,
    required this.playing,
    required this.loading,
    required this.buffering,
    required this.shuffle,
    required this.repeat,
    required this.position,
    required this.duration,
    required this.volume,
    required this.error,
  })  : queue = _freezeTracks(queue),
        order = _freezeOrder(order);

  /// 内部构造：入参列表已通过 [_freezeTracks] / [_freezeOrder] 冻结。
  PlaybackState._({
    required this.queue,
    required this.order,
    required this.pos,
    required this.playing,
    required this.loading,
    required this.buffering,
    required this.shuffle,
    required this.repeat,
    required this.position,
    required this.duration,
    required this.volume,
    required this.error,
  });

  final List<Track> queue;

  /// 播放顺序：`queue` 的下标序列；恒为 `0..queue.length-1` 的严格双射。
  final List<int> order;

  /// 在 `order` 中的位置；空队列恒为 -1。
  final int pos;
  final bool playing;
  final bool loading;
  final bool buffering;
  final bool shuffle;
  final RepeatMode repeat;
  final Duration position;
  final Duration duration;
  final double volume;
  final String error;

  /// 当前曲目：由 `order[pos]` 映射到 `queue`。
  Track? get current {
    if (pos < 0 || pos >= order.length) return null;
    final qi = order[pos];
    if (qi < 0 || qi >= queue.length) return null;
    return queue[qi];
  }

  PlaybackState copyWith({
    List<Track>? queue,
    List<int>? order,
    int? pos,
    bool? playing,
    bool? loading,
    bool? buffering,
    bool? shuffle,
    RepeatMode? repeat,
    Duration? position,
    Duration? duration,
    double? volume,
    String? error,
  }) {
    return PlaybackState._(
      queue: queue == null ? this.queue : _freezeTracks(queue),
      order: order == null ? this.order : _freezeOrder(order),
      pos: pos ?? this.pos,
      playing: playing ?? this.playing,
      loading: loading ?? this.loading,
      buffering: buffering ?? this.buffering,
      shuffle: shuffle ?? this.shuffle,
      repeat: repeat ?? this.repeat,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      volume: volume ?? this.volume,
      error: error ?? this.error,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlaybackState &&
        listEquals(other.queue, queue) &&
        listEquals(other.order, order) &&
        other.pos == pos &&
        other.playing == playing &&
        other.loading == loading &&
        other.buffering == buffering &&
        other.shuffle == shuffle &&
        other.repeat == repeat &&
        other.position == position &&
        other.duration == duration &&
        other.volume == volume &&
        other.error == error;
  }

  late final int _hashCode = Object.hash(
    Object.hashAll(queue),
    Object.hashAll(order),
    pos,
    playing,
    loading,
    buffering,
    shuffle,
    repeat,
    position,
    duration,
    volume,
    error,
  );

  @override
  int get hashCode => _hashCode;
}
