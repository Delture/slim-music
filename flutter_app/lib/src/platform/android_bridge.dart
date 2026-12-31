import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'system_media_bridge.dart';

/// Android 端 MethodChannel / EventChannel 名称。
const String androidMethodChannelName = 'dev.slimmusic.app/android';
const String androidEventChannelName = 'dev.slimmusic.app/android/events';

@immutable
class AndroidAudioTrack {
  const AndroidAudioTrack({
    this.uri = '',
    this.title = '',
    this.artist = '',
    this.album = '',
    this.folder = '',
    this.path = '',
    this.albumId = 0,
    this.durationMs = 0,
    this.albumArt = '',
    this.cover = '',
    this.track = 0,
    this.year = 0,
    this.addedMs = 0,
  });

  factory AndroidAudioTrack.fromMap(Map<Object?, Object?> map) {
    return AndroidAudioTrack(
      uri: _asString(map['uri']),
      title: _asString(map['title']),
      artist: _asString(map['artist']),
      album: _asString(map['album']),
      folder: _asString(map['folder']),
      path: _asString(map['path']),
      albumId: _asInt(map['albumId']),
      durationMs: _asInt(map['durationMs']),
      albumArt: _asString(map['albumArt']),
      cover: _asString(map['cover']),
      track: _asInt(map['track']),
      year: _asInt(map['year']),
      addedMs: _asInt(map['addedMs']),
    );
  }

  final String uri;
  final String title;
  final String artist;
  final String album;
  final String folder;
  final String path;
  final int albumId;
  final int durationMs;
  final String albumArt;
  final String cover;
  final int track;
  final int year;
  final int addedMs;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AndroidAudioTrack &&
        other.uri == uri &&
        other.title == title &&
        other.artist == artist &&
        other.album == album &&
        other.folder == folder &&
        other.path == path &&
        other.albumId == albumId &&
        other.durationMs == durationMs &&
        other.albumArt == albumArt &&
        other.cover == cover &&
        other.track == track &&
        other.year == year &&
        other.addedMs == addedMs;
  }

  @override
  int get hashCode => Object.hash(
    uri,
    title,
    artist,
    album,
    folder,
    path,
    albumId,
    durationMs,
    albumArt,
    cover,
    track,
    year,
    addedMs,
  );
}

@immutable
class AndroidLrcBytes {
  const AndroidLrcBytes({this.lrcB64 = '', this.tlyricB64 = ''});

  final String lrcB64;
  final String tlyricB64;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AndroidLrcBytes &&
        other.lrcB64 == lrcB64 &&
        other.tlyricB64 == tlyricB64;
  }

  @override
  int get hashCode => Object.hash(lrcB64, tlyricB64);
}

enum AndroidDownloadPhase { idle, downloading, done, error }

@immutable
class AndroidDownloadStatus {
  const AndroidDownloadStatus({
    required this.state,
    this.received = 0,
    this.total = 0,
    this.error = '',
  });

  final AndroidDownloadPhase state;
  final int received;
  final int total;
  final String error;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AndroidDownloadStatus &&
        other.state == state &&
        other.received == received &&
        other.total == total &&
        other.error == error;
  }

  @override
  int get hashCode => Object.hash(state, received, total, error);
}

enum AndroidInstallState { started, permissionRequired, missing, failed }

@immutable
class AndroidInstallResult {
  const AndroidInstallResult({required this.state, this.message});

  final AndroidInstallState state;
  final String? message;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AndroidInstallResult &&
        other.state == state &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(state, message);
}

/// Android 原生能力端口（MediaStore、LRC、通知权限、APK 更新、系统媒体等）。
abstract interface class AndroidBridge {
  Future<void> connect();

  Stream<SystemMediaEvent> get mediaEvents;
  Stream<void> get libraryChanges;
  Stream<String> get apkInstallEvents;

  Future<bool> hasAudioPermission();
  Future<bool> requestAudioPermission();
  Future<bool> requestNotificationPermission();
  Future<List<AndroidAudioTrack>> queryAudio();
  Future<Map<int, String>> loadAlbumCovers();
  Future<AndroidLrcBytes> readLrc(String uri);
  Future<void> setSystemBarTheme({
    required String background,
    required bool light,
  });
  Future<void> moveToBack();
  Future<String> getAppVersion();
  Future<bool> openUrl(String url);
  Future<AndroidDownloadStatus> downloadApk(String url);
  Future<AndroidDownloadStatus> downloadStatus();
  Future<AndroidInstallResult> installApk();

  Future<bool> mediaStart(SystemMediaSnapshot snapshot);
  Future<bool> mediaUpdate(SystemMediaSnapshot snapshot);
  Future<void> mediaStop();

  Future<void> close();
}

/// 基于单 EventChannel 的 Android 桥实现：按 `type` 分流到三路事件流。
class MethodChannelAndroidBridge implements AndroidBridge {
  MethodChannelAndroidBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel(androidMethodChannelName),
       _eventChannel =
           eventChannel ?? const EventChannel(androidEventChannelName);

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  final StreamController<SystemMediaEvent> _mediaController =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<void> _libraryController =
      StreamController<void>.broadcast();
  final StreamController<String> _installController =
      StreamController<String>.broadcast();

  StreamSubscription<dynamic>? _eventSubscription;
  bool _closed = false;

  @override
  Stream<SystemMediaEvent> get mediaEvents => _mediaController.stream;

  @override
  Stream<void> get libraryChanges => _libraryController.stream;

  @override
  Stream<String> get apkInstallEvents => _installController.stream;

  @override
  Future<void> connect() async {
    if (_closed) return;
    _ensureSubscribed();
  }

  void _ensureSubscribed() {
    if (_eventSubscription != null || _closed) return;
    _eventSubscription = _eventChannel.receiveBroadcastStream().listen(
      _handleRawEvent,
      onError: (Object _) {
        // 原生事件通道错误静默忽略，不向 UI 抛未捕获异常。
      },
    );
  }

  @override
  Future<bool> hasAudioPermission() async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>(
        'hasAudioPermission',
      );
      return _asBool(result);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> requestAudioPermission() async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>(
        'requestAudioPermission',
      );
      return _parseGranted(result);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> requestNotificationPermission() async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>(
        'requestNotificationPermission',
      );
      return _parseGranted(result);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<List<AndroidAudioTrack>> queryAudio() async {
    final result = await _methodChannel.invokeMethod<Object?>('queryAudio');
    final List<Object?> rawList;
    if (result is List) {
      rawList = result;
    } else if (result is Map && result['tracks'] is List) {
      rawList = result['tracks'] as List;
    } else {
      return const <AndroidAudioTrack>[];
    }
    final tracks = <AndroidAudioTrack>[];
    for (final item in rawList) {
      if (item is Map) {
        tracks.add(AndroidAudioTrack.fromMap(item));
      }
    }
    return tracks;
  }

  @override
  Future<Map<int, String>> loadAlbumCovers() async {
    final result = await _methodChannel.invokeMethod<Object?>('albumCovers');
    final Map<Object?, Object?> raw;
    if (result is Map) {
      final covers = result['covers'];
      raw = covers is Map ? covers : result;
    } else {
      return const <int, String>{};
    }
    final covers = <int, String>{};
    raw.forEach((key, value) {
      final albumId = key is int ? key : int.tryParse(key.toString());
      if (albumId != null && value is String && value.isNotEmpty) {
        covers[albumId] = value;
      }
    });
    return covers;
  }

  @override
  Future<AndroidLrcBytes> readLrc(String uri) async {
    final result = await _methodChannel.invokeMethod<Object?>('readLrc', {
      'uri': uri,
    });
    if (result is! Map) return const AndroidLrcBytes();
    return AndroidLrcBytes(
      lrcB64: _asString(result['lrcB64'] ?? result['lrc_b64']),
      tlyricB64: _asString(
        result['tlyricB64'] ?? result['tlyric_b64'] ?? result['transB64'],
      ),
    );
  }

  @override
  Future<void> setSystemBarTheme({
    required String background,
    required bool light,
  }) async {
    await _methodChannel.invokeMethod<void>('setSystemBarTheme', {
      'background': background,
      'light': light,
    });
  }

  @override
  Future<void> moveToBack() async {
    await _methodChannel.invokeMethod<void>('moveToBack');
  }

  @override
  Future<String> getAppVersion() async {
    final result = await _methodChannel.invokeMethod<Object?>('getAppVersion');
    if (result is! String) {
      throw StateError('原生返回了无效的应用版本号');
    }
    final version = result.trim();
    if (version.isEmpty) {
      throw StateError('原生返回了空的应用版本号');
    }
    return version;
  }

  @override
  Future<bool> openUrl(String url) async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>('openUrl', {
        'url': url,
      });
      if (result is Map) return _asBool(result['ok']);
      return _asBool(result);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<AndroidDownloadStatus> downloadApk(String url) async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>('downloadApk', {
        'url': url,
      });
      if (result is Map && result.containsKey('state')) {
        return _parseDownloadStatus(result);
      }
      return const AndroidDownloadStatus(
        state: AndroidDownloadPhase.downloading,
      );
    } on PlatformException catch (e) {
      return AndroidDownloadStatus(
        state: AndroidDownloadPhase.error,
        error: e.message ?? e.code,
      );
    } on MissingPluginException {
      return const AndroidDownloadStatus(
        state: AndroidDownloadPhase.error,
        error: '平台通道未注册',
      );
    }
  }

  @override
  Future<AndroidDownloadStatus> downloadStatus() async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>(
        'downloadStatus',
      );
      return _parseDownloadStatus(result);
    } on PlatformException catch (e) {
      return AndroidDownloadStatus(
        state: AndroidDownloadPhase.error,
        error: e.message ?? e.code,
      );
    } on MissingPluginException {
      return const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);
    }
  }

  @override
  Future<AndroidInstallResult> installApk() async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>('installApk');
      return _parseInstallResult(result);
    } on PlatformException catch (e) {
      final message = e.message ?? e.code;
      final lower = '$message ${e.code}'.toLowerCase();
      if (lower.contains('missing') || message.contains('不存在')) {
        return AndroidInstallResult(
          state: AndroidInstallState.missing,
          message: message,
        );
      }
      return AndroidInstallResult(
        state: AndroidInstallState.failed,
        message: message,
      );
    } on MissingPluginException {
      return const AndroidInstallResult(
        state: AndroidInstallState.failed,
        message: '平台通道未注册',
      );
    }
  }

  @override
  Future<bool> mediaStart(SystemMediaSnapshot snapshot) async {
    final result = await _methodChannel.invokeMethod<Object?>(
      'mediaStart',
      snapshot.toMap(),
    );
    return _parseMediaAck(result);
  }

  @override
  Future<bool> mediaUpdate(SystemMediaSnapshot snapshot) async {
    final result = await _methodChannel.invokeMethod<Object?>(
      'mediaUpdate',
      snapshot.toMap(),
    );
    return _parseMediaAck(result);
  }

  @override
  Future<void> mediaStop() async {
    await _methodChannel.invokeMethod<void>('mediaStop');
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final sub = _eventSubscription;
    _eventSubscription = null;
    if (sub != null) {
      try {
        unawaited(sub.cancel().catchError((Object _) {}));
      } catch (_) {
        // 取消订阅失败不阻塞关闭。
      }
    }
    if (!_mediaController.isClosed) {
      unawaited(_mediaController.close().catchError((Object _) {}));
    }
    if (!_libraryController.isClosed) {
      unawaited(_libraryController.close().catchError((Object _) {}));
    }
    if (!_installController.isClosed) {
      unawaited(_installController.close().catchError((Object _) {}));
    }
  }

  void _handleRawEvent(dynamic raw) {
    if (_closed || raw is! Map) return;
    final map = <String, Object?>{};
    raw.forEach((key, value) {
      if (key is String) map[key] = value;
    });
    // 兼容 { type, payload: {...} } 包装。
    for (final wrapperKey in const ['payload', 'data']) {
      final nested = map[wrapperKey];
      if (nested is Map) {
        nested.forEach((key, value) {
          if (key is String && !map.containsKey(key)) map[key] = value;
        });
      }
    }
    final typeRaw = map['type'];
    if (typeRaw is! String || typeRaw.trim().isEmpty) return;
    final type = typeRaw.trim().toLowerCase();
    final compactType = type.replaceAll('_', '').replaceAll('-', '');
    if (compactType == 'library' ||
        compactType == 'librarychange' ||
        compactType == 'librarychanged') {
      if (!_libraryController.isClosed) _libraryController.add(null);
      return;
    }
    if (type.contains('install')) {
      if (_installController.isClosed) return;
      final payload = _asString(map['message']).isNotEmpty
          ? _asString(map['message'])
          : _asString(map['state']).isNotEmpty
          ? _asString(map['state'])
          : _asString(map['event']).isNotEmpty
          ? _asString(map['event'])
          : _asString(map['data']);
      _installController.add(payload);
      return;
    }
    final event = _parseMediaEvent(map, type);
    if (event != null && !_mediaController.isClosed) {
      _mediaController.add(event);
    }
  }

  SystemMediaEvent? _parseMediaEvent(Map<String, Object?> map, String type) {
    final rawSubType = map['event'] ?? map['subtype'] ?? map['kind'];
    final subType = rawSubType is String ? rawSubType.trim().toLowerCase() : '';
    final isNoisy =
        type.contains('noisy') ||
        type.contains('becoming') ||
        subType.contains('noisy') ||
        subType.contains('becoming') ||
        map['noisy'] == true ||
        map['becomingNoisy'] == true;
    if (isNoisy) return const SystemMediaBecomingNoisyEvent();

    final hasChange =
        map['change'] != null ||
        map['focusChange'] != null ||
        map['focus_change'] != null ||
        map['focus'] != null;
    final isFocus =
        type.contains('focus') || subType.contains('focus') || hasChange;
    if (isFocus) {
      final change = _parseFocusChange(
        map['change'] ??
            map['focusChange'] ??
            map['focus_change'] ??
            map['focus'] ??
            map['event'] ??
            map['kind'],
      );
      if (change == null) return null;
      final epochRaw =
          map['intentEpoch'] ??
          map['intent_epoch'] ??
          map['epoch'] ??
          map['intentVersion'];
      return SystemMediaFocusEvent(change, intentEpoch: _asInt(epochRaw));
    }

    final isCommand =
        type.contains('command') ||
        type.contains('remote') ||
        type == 'media' ||
        type == 'playback' ||
        map['command'] != null ||
        map['action'] != null ||
        _parseCommand(subType) != null ||
        _parseCommand(type) != null;
    if (isCommand) {
      final command = _parseCommand(
        map['command'] ?? map['action'] ?? map['event'] ?? map['kind'] ?? type,
      );
      if (command == null) return null;
      final posRaw = map['positionMs'] ?? map['position_ms'] ?? map['position'];
      int? positionMs;
      if (posRaw is num) {
        positionMs = posRaw.round();
      } else if (posRaw is String) {
        positionMs = int.tryParse(posRaw) ?? double.tryParse(posRaw)?.round();
      }
      return SystemMediaCommandEvent(command, positionMs: positionMs);
    }
    return null;
  }
}

AndroidDownloadStatus _parseDownloadStatus(Object? raw) {
  if (raw is! Map) {
    return const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);
  }
  final stateStr = _asString(raw['state']).toLowerCase();
  final state = switch (stateStr) {
    'downloading' => AndroidDownloadPhase.downloading,
    'done' => AndroidDownloadPhase.done,
    'error' => AndroidDownloadPhase.error,
    _ => AndroidDownloadPhase.idle,
  };
  return AndroidDownloadStatus(
    state: state,
    received: _asInt(raw['received']),
    total: _asInt(raw['total']),
    error: _asString(raw['error']),
  );
}

AndroidInstallResult _parseInstallResult(Object? raw) {
  if (raw is Map) {
    final stateStr = _asString(raw['state']).toLowerCase();
    final parsedState = _parseInstallState(stateStr);
    final message = raw['message'] is String ? raw['message'] as String : null;
    if (parsedState != null) {
      return AndroidInstallResult(state: parsedState, message: message);
    }
    if (raw['needPermission'] != null) {
      return AndroidInstallResult(
        state: _asBool(raw['needPermission'])
            ? AndroidInstallState.permissionRequired
            : AndroidInstallState.started,
        message: message,
      );
    }
    if (raw['ok'] != null) {
      return AndroidInstallResult(
        state: _asBool(raw['ok'])
            ? AndroidInstallState.started
            : AndroidInstallState.failed,
        message: message,
      );
    }
    final error = _asString(raw['error']);
    if (error.isNotEmpty) {
      return AndroidInstallResult(
        state: AndroidInstallState.failed,
        message: error,
      );
    }
    return AndroidInstallResult(
      state: AndroidInstallState.failed,
      message: message,
    );
  }
  if (raw is String) {
    final parsed = _parseInstallState(raw.trim().toLowerCase());
    if (parsed != null) {
      return AndroidInstallResult(state: parsed);
    }
    return AndroidInstallResult(
      state: AndroidInstallState.failed,
      message: raw,
    );
  }
  if (raw is bool) {
    return AndroidInstallResult(
      state: raw ? AndroidInstallState.started : AndroidInstallState.failed,
    );
  }
  return const AndroidInstallResult(state: AndroidInstallState.started);
}

AndroidInstallState? _parseInstallState(String normalized) {
  return switch (normalized) {
    'started' => AndroidInstallState.started,
    'permissionrequired' ||
    'permission_required' => AndroidInstallState.permissionRequired,
    'missing' => AndroidInstallState.missing,
    'failed' => AndroidInstallState.failed,
    _ => null,
  };
}

bool _parseMediaAck(Object? result) {
  if (result is bool) return result;
  if (result is Map) {
    if (result['ok'] != null) return _asBool(result['ok']);
    if (result['started'] != null) return _asBool(result['started']);
  }
  // 方法通道成功且无返回值按成功处理。
  return true;
}

bool _parseGranted(Object? result) {
  if (result is bool) return result;
  if (result is Map) return _asBool(result['granted']);
  return false;
}

String _asString(Object? value) {
  if (value is String) return value;
  if (value == null) return '';
  return value.toString();
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

bool _asBool(Object? value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.toLowerCase();
    return lower == 'true' || lower == '1';
  }
  return false;
}

AudioFocusChange? _parseFocusChange(Object? raw) {
  if (raw is! String) return null;
  final normalized = raw
      .trim()
      .toLowerCase()
      .replaceAll('_', '')
      .replaceAll('-', '')
      .replaceAll(' ', '');
  if (normalized.isEmpty) return null;
  if (normalized.contains('losstransient')) {
    if (normalized.contains('duck')) {
      return AudioFocusChange.lossTransientCanDuck;
    }
    return AudioFocusChange.lossTransient;
  }
  if (normalized == 'gain' || normalized.contains('focusgain')) {
    return AudioFocusChange.gain;
  }
  if (normalized == 'denied' || normalized.contains('denied')) {
    return AudioFocusChange.denied;
  }
  if (normalized == 'loss' || normalized.contains('focusloss')) {
    return AudioFocusChange.loss;
  }
  return null;
}

SystemMediaCommand? _parseCommand(Object? raw) {
  if (raw is! String) return null;
  final normalized = raw.trim().toLowerCase();
  return switch (normalized) {
    'play' => SystemMediaCommand.play,
    'pause' => SystemMediaCommand.pause,
    'toggle' || 'toggleplay' || 'playpause' => SystemMediaCommand.toggle,
    'next' || 'nexttrack' => SystemMediaCommand.next,
    'previous' || 'prev' || 'previoustrack' => SystemMediaCommand.previous,
    'seek' || 'seekto' => SystemMediaCommand.seek,
    _ => null,
  };
}

/// 把 [AndroidBridge] 的媒体通道适配为通用 [SystemMediaBridge] 端口。
class AndroidSystemMediaBridge implements SystemMediaBridge {
  AndroidSystemMediaBridge(this._bridge);

  final AndroidBridge _bridge;

  int _generation = 0;
  bool _started = false;
  bool _notificationPermissionRequested = false;
  bool _disposed = false;
  Future<void> _tail = Future<void>.value();

  @override
  Stream<SystemMediaEvent> get events => _bridge.mediaEvents;

  @override
  Future<void> update(SystemMediaSnapshot snapshot) {
    if (_disposed) return Future<void>.value();
    final generation = _generation;
    return _enqueue(() async {
      if (_disposed || generation != _generation) return;
      try {
        if (!_started) {
          if (!snapshot.playing && !snapshot.buffering) return;
          if (!_notificationPermissionRequested) {
            _notificationPermissionRequested = true;
            unawaited(() async {
              try {
                await _bridge.requestNotificationPermission();
              } catch (_) {
                // 通知权限失败不影响媒体会话启动。
              }
            }());
          }
          final ok = await _bridge.mediaStart(snapshot);
          if (_disposed || generation != _generation) return;
          if (ok) _started = true;
        } else {
          final ok = await _bridge.mediaUpdate(snapshot);
          if (!_disposed && generation == _generation && !ok) {
            _started = false;
          }
        }
      } catch (_) {
        // 原生媒体会话异常安全降级，不向播放状态机抛出。
      }
    });
  }

  @override
  Future<void> clear() {
    _generation++;
    _started = false;
    return _enqueue(() async {
      try {
        await _bridge.mediaStop();
      } catch (_) {
        // 停止失败安全降级。
      }
    });
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _started = false;
    // 不关闭共享的 AndroidBridge；仅停止后续出站调度。
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _tail.then((_) async {
      try {
        await action();
      } catch (_) {
        // 串行队列吞掉异常，保持后续操作可执行。
      }
    });
    _tail = next;
    return next;
  }
}
