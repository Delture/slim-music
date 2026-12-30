import 'package:flutter/foundation.dart';

import '../domain/models.dart';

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
  })  : queue = List<Track>.unmodifiable(queue),
        order = List<int>.unmodifiable(order);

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
    return PlaybackState(
      queue: queue ?? this.queue,
      order: order ?? this.order,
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

  @override
  int get hashCode => Object.hash(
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
}
