import 'dart:async';

import 'package:flutter/services.dart';

import 'system_media_bridge.dart';

/// 桌面端（macOS / Windows）MethodChannel / EventChannel 名称。
const String desktopMethodChannelName = 'dev.slimmusic.app/desktop';
const String desktopEventChannelName = 'dev.slimmusic.app/desktop/events';

/// 桌面原生能力端口（窗口控制、系统媒体、文件夹选择、应用版本等）。
abstract interface class DesktopBridge {
  Stream<SystemMediaEvent> get mediaEvents;
  Stream<bool> get maximizedChanges;

  Future<void> connect();
  Future<String> getAppVersion();
  Future<String?> pickFolder();
  Future<bool> openExternalUrl(String url);
  Future<void> mediaUpdate(SystemMediaSnapshot snapshot);
  Future<void> mediaClear();
  Future<void> startDragging();
  Future<void> minimize();
  Future<void> toggleMaximize();
  Future<bool> isMaximized();
  Future<void> hideToTray();
  Future<void> showWindow();
  Future<void> quitApp();
  Future<void> close();
}

/// 基于单 EventChannel 的桌面桥实现：按 `type` 分流系统媒体命令与窗口最大化状态。
class MethodChannelDesktopBridge implements DesktopBridge {
  MethodChannelDesktopBridge({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel =
           methodChannel ?? const MethodChannel(desktopMethodChannelName),
       _eventChannel =
           eventChannel ?? const EventChannel(desktopEventChannelName);

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;

  final StreamController<SystemMediaEvent> _mediaController =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<bool> _maximizedController =
      StreamController<bool>.broadcast();

  StreamSubscription<dynamic>? _eventSubscription;
  bool _closed = false;

  @override
  Stream<SystemMediaEvent> get mediaEvents => _mediaController.stream;

  @override
  Stream<bool> get maximizedChanges => _maximizedController.stream;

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
  Future<String?> pickFolder() async {
    final result = await _methodChannel.invokeMethod<Object?>('pickFolder');
    if (result == null) return null;
    if (result is! String) {
      throw StateError('原生返回了无效的文件夹路径');
    }
    final path = result.trim();
    if (path.isEmpty) return null;
    return path;
  }

  @override
  Future<bool> openExternalUrl(String url) async {
    try {
      final result = await _methodChannel.invokeMethod<Object?>(
        'openExternalUrl',
        {'url': url},
      );
      return _parseBoolResult(result);
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> mediaUpdate(SystemMediaSnapshot snapshot) async {
    await _methodChannel.invokeMethod<void>(
      'updateSystemMedia',
      snapshot.toMap(),
    );
  }

  @override
  Future<void> mediaClear() async {
    await _methodChannel.invokeMethod<void>('clearSystemMedia');
  }

  @override
  Future<void> startDragging() async {
    await _methodChannel.invokeMethod<void>('startDragging');
  }

  @override
  Future<void> minimize() async {
    await _methodChannel.invokeMethod<void>('minimize');
  }

  @override
  Future<void> toggleMaximize() async {
    await _methodChannel.invokeMethod<void>('toggleMaximize');
  }

  @override
  Future<bool> isMaximized() async {
    final result = await _methodChannel.invokeMethod<Object?>('isMaximized');
    return _parseBoolResult(result);
  }

  @override
  Future<void> hideToTray() async {
    await _methodChannel.invokeMethod<void>('hideToTray');
  }

  @override
  Future<void> showWindow() async {
    await _methodChannel.invokeMethod<void>('showWindow');
  }

  @override
  Future<void> quitApp() async {
    await _methodChannel.invokeMethod<void>('quitApp');
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final subscription = _eventSubscription;
    _eventSubscription = null;
    if (subscription != null) {
      try {
        unawaited(subscription.cancel().catchError((Object _) {}));
      } catch (_) {
        // 取消订阅失败不阻塞关闭。
      }
    }
    if (!_mediaController.isClosed) {
      unawaited(_mediaController.close().catchError((Object _) {}));
    }
    if (!_maximizedController.isClosed) {
      unawaited(_maximizedController.close().catchError((Object _) {}));
    }
  }

  void _handleRawEvent(dynamic raw) {
    if (_closed || raw is! Map) return;
    final map = <String, Object?>{};
    raw.forEach((key, value) {
      if (key is String) map[key] = value;
    });
    final typeRaw = map['type'];
    if (typeRaw is! String) return;
    switch (typeRaw.trim()) {
      case 'mediaCommand':
        _handleMediaCommand(map);
      case 'windowMaximized':
        final value = map['value'];
        if (value is bool && !_maximizedController.isClosed) {
          _maximizedController.add(value);
        }
      default:
        // 未知事件类型静默忽略。
        return;
    }
  }

  void _handleMediaCommand(Map<String, Object?> map) {
    final command = _parseCommand(map['command']);
    if (command == null) return;
    if (command == SystemMediaCommand.seek) {
      final rawPosition = map['positionMs'];
      if (rawPosition is! int || rawPosition < 0) return;
      if (!_mediaController.isClosed) {
        _mediaController.add(
          SystemMediaCommandEvent(command, positionMs: rawPosition),
        );
      }
      return;
    }
    if (!_mediaController.isClosed) {
      _mediaController.add(SystemMediaCommandEvent(command));
    }
  }
}

SystemMediaCommand? _parseCommand(Object? raw) {
  if (raw is! String) return null;
  return switch (raw.trim().toLowerCase()) {
    'play' => SystemMediaCommand.play,
    'pause' => SystemMediaCommand.pause,
    'toggle' => SystemMediaCommand.toggle,
    'next' => SystemMediaCommand.next,
    'previous' => SystemMediaCommand.previous,
    'seek' => SystemMediaCommand.seek,
    _ => null,
  };
}

bool _parseBoolResult(Object? result) {
  if (result is bool) return result;
  if (result is num) return result != 0;
  if (result is Map) {
    for (final key in const ['maximized', 'value', 'ok', 'success']) {
      final value = result[key];
      if (value is bool) return value;
    }
  }
  return false;
}

/// 把 [DesktopBridge] 的媒体通道适配为共享 [SystemMediaBridge] 端口。
class DesktopSystemMediaBridge implements SystemMediaBridge {
  DesktopSystemMediaBridge(this._bridge);

  final DesktopBridge _bridge;

  int _generation = 0;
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
        await _bridge.mediaUpdate(snapshot);
      } catch (_) {
        // 原生媒体会话异常安全降级，不向播放状态机抛出。
      }
    });
  }

  @override
  Future<void> clear() {
    _generation++;
    return _enqueue(() async {
      if (_disposed) return;
      try {
        await _bridge.mediaClear();
      } catch (_) {
        // 停止/清理失败安全降级。
      }
    });
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    // 不关闭共享的 DesktopBridge；仅停止后续出站调度。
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
