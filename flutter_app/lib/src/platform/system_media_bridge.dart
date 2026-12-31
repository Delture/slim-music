import 'package:flutter/foundation.dart';

/// 三端共用的系统媒体快照（Android 4A 与 macOS / Windows 4B 同构）。
@immutable
class SystemMediaSnapshot {
  const SystemMediaSnapshot({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.durationMs,
    this.artworkUri,
    required this.positionMs,
    required this.playing,
    this.loading = false,
    required this.buffering,
    required this.canNext,
    required this.canPrevious,
    required this.intentEpoch,
  });

  final String id;
  final String title;
  final String artist;
  final String album;
  final int durationMs;
  final String? artworkUri;
  final int positionMs;
  final bool playing;
  final bool loading;
  final bool buffering;
  final bool canNext;
  final bool canPrevious;
  final int intentEpoch;

  /// 字段名精确匹配原生通道（Android / 桌面）。
  Map<String, Object?> toMap() {
    return <String, Object?>{
      'id': id,
      'title': title,
      'artist': artist,
      'album': album,
      'durationMs': durationMs,
      'artworkUri': artworkUri,
      'positionMs': positionMs,
      'playing': playing,
      'loading': loading,
      'buffering': buffering,
      'canNext': canNext,
      'canPrevious': canPrevious,
      'intentEpoch': intentEpoch,
    };
  }

  SystemMediaSnapshot copyWith({
    String? id,
    String? title,
    String? artist,
    String? album,
    int? durationMs,
    Object? artworkUri = _unset,
    int? positionMs,
    bool? playing,
    bool? loading,
    bool? buffering,
    bool? canNext,
    bool? canPrevious,
    int? intentEpoch,
  }) {
    return SystemMediaSnapshot(
      id: id ?? this.id,
      title: title ?? this.title,
      artist: artist ?? this.artist,
      album: album ?? this.album,
      durationMs: durationMs ?? this.durationMs,
      artworkUri: identical(artworkUri, _unset)
          ? this.artworkUri
          : artworkUri as String?,
      positionMs: positionMs ?? this.positionMs,
      playing: playing ?? this.playing,
      loading: loading ?? this.loading,
      buffering: buffering ?? this.buffering,
      canNext: canNext ?? this.canNext,
      canPrevious: canPrevious ?? this.canPrevious,
      intentEpoch: intentEpoch ?? this.intentEpoch,
    );
  }

  /// 曲目标识与展示元数据（含时长与封面）是否一致。
  bool sameMetadataAs(SystemMediaSnapshot other) {
    return id == other.id &&
        title == other.title &&
        artist == other.artist &&
        album == other.album &&
        durationMs == other.durationMs &&
        artworkUri == other.artworkUri;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SystemMediaSnapshot &&
        other.id == id &&
        other.title == title &&
        other.artist == artist &&
        other.album == album &&
        other.durationMs == durationMs &&
        other.artworkUri == artworkUri &&
        other.positionMs == positionMs &&
        other.playing == playing &&
        other.loading == loading &&
        other.buffering == buffering &&
        other.canNext == canNext &&
        other.canPrevious == canPrevious &&
        other.intentEpoch == intentEpoch;
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    artist,
    album,
    durationMs,
    artworkUri,
    positionMs,
    playing,
    loading,
    buffering,
    canNext,
    canPrevious,
    intentEpoch,
  );

  @override
  String toString() =>
      'SystemMediaSnapshot(id: $id, title: $title, playing: $playing, '
      'loading: $loading, buffering: $buffering, positionMs: $positionMs, '
      'durationMs: $durationMs, intentEpoch: $intentEpoch)';
}

const Object _unset = Object();

enum SystemMediaCommand { play, pause, toggle, next, previous, seek }

enum AudioFocusChange {
  gain,
  loss,
  lossTransient,
  lossTransientCanDuck,
  denied,
}

sealed class SystemMediaEvent {
  const SystemMediaEvent();
}

final class SystemMediaCommandEvent extends SystemMediaEvent {
  const SystemMediaCommandEvent(this.command, {this.positionMs});

  final SystemMediaCommand command;
  final int? positionMs;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SystemMediaCommandEvent &&
        other.command == command &&
        other.positionMs == positionMs;
  }

  @override
  int get hashCode => Object.hash(command, positionMs);

  @override
  String toString() =>
      'SystemMediaCommandEvent($command, positionMs: $positionMs)';
}

final class SystemMediaFocusEvent extends SystemMediaEvent {
  const SystemMediaFocusEvent(this.change, {required this.intentEpoch});

  final AudioFocusChange change;
  final int intentEpoch;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SystemMediaFocusEvent &&
        other.change == change &&
        other.intentEpoch == intentEpoch;
  }

  @override
  int get hashCode => Object.hash(change, intentEpoch);

  @override
  String toString() =>
      'SystemMediaFocusEvent($change, intentEpoch: $intentEpoch)';
}

final class SystemMediaBecomingNoisyEvent extends SystemMediaEvent {
  const SystemMediaBecomingNoisyEvent();

  @override
  bool operator ==(Object other) => other is SystemMediaBecomingNoisyEvent;

  @override
  int get hashCode => (SystemMediaBecomingNoisyEvent).hashCode;
}

/// 系统媒体控制端口：Android 4A 与桌面 4B 共用。
abstract interface class SystemMediaBridge {
  Stream<SystemMediaEvent> get events;
  Future<void> update(SystemMediaSnapshot snapshot);
  Future<void> clear();
  Future<void> dispose();
}

/// 空实现：非支持平台或测试兜底。
class NoopSystemMediaBridge implements SystemMediaBridge {
  const NoopSystemMediaBridge();

  @override
  Stream<SystemMediaEvent> get events => const Stream<SystemMediaEvent>.empty();

  @override
  Future<void> update(SystemMediaSnapshot snapshot) async {}

  @override
  Future<void> clear() async {}

  @override
  Future<void> dispose() async {}
}
