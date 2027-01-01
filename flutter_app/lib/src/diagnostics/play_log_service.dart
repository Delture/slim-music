// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';

import '../core/core_api.dart';

/// 轻量播放诊断日志服务：内存环形缓冲 + 防抖批量落盘，不依赖 Flutter UI。
class PlayLogService {
  PlayLogService({
    required LibraryCoreApi core,
    Duration flushDebounce = const Duration(milliseconds: 800),
    int maxMemoryLines = 240,
  }) : _core = core,
       _flushDebounce = flushDebounce,
       _maxMemoryLines = maxMemoryLines;

  final LibraryCoreApi _core;
  final Duration _flushDebounce;
  final int _maxMemoryLines;

  final List<String> _memoryLines = <String>[];
  final List<String> _pendingLines = <String>[];

  Timer? _flushTimer;
  Future<void> _flushChain = Future<void>.value();
  int _clearGeneration = 0;
  bool _disposed = false;
  Future<void>? _disposeFuture;

  static const int _maxLineLength = 800;
  static const List<String> _urgentEventMarkers = <String>[
    'fail',
    'error',
    'stall',
  ];
  static final RegExp _urlPattern = RegExp(
    r'https?://[^\s"<>]+',
    caseSensitive: false,
  );
  static final RegExp _musicUCookiePattern = RegExp(
    r'\bMUSIC_U\s*=\s*[^\s;,}\]"]*',
    caseSensitive: false,
  );
  static final RegExp _cookieHeaderPattern = RegExp(
    r'\bCookie\s*:\s*[^\r\n]+',
    caseSensitive: false,
  );
  static final RegExp _lineBreakPattern = RegExp(r'[\r\n]+');

  /// 记录一条播放事件：写入内存环形缓冲并排队落盘；错误类事件立即刷盘。
  void log(String event, Map<String, Object?> data) {
    if (_disposed) return;
    final line = _formatLine(event, data);
    _memoryLines.add(line);
    if (_maxMemoryLines <= 0) {
      _memoryLines.clear();
    } else if (_memoryLines.length > _maxMemoryLines) {
      _memoryLines.removeRange(0, _memoryLines.length - _maxMemoryLines);
    }
    _pendingLines.add(line);

    final normalizedEvent = event.toLowerCase();
    final urgent = _urgentEventMarkers.any(normalizedEvent.contains);
    _flushTimer?.cancel();
    _flushTimer = null;
    if (urgent) {
      unawaited(flush());
    } else {
      _flushTimer = Timer(_flushDebounce, () {
        _flushTimer = null;
        if (_disposed) return;
        unawaited(flush());
      });
    }
  }

  /// 串行批量刷盘；落盘失败吞掉异常，绝不影响播放。
  Future<void> flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    final operation = _flushChain.then((_) => _drainPending());
    _flushChain = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<void> _drainPending() async {
    final generation = _clearGeneration;
    while (_pendingLines.isNotEmpty) {
      if (_clearGeneration != generation) return;
      final batch = '${_pendingLines.join('\n')}\n';
      _pendingLines.clear();
      try {
        await _core.appendPlayLog(batch);
      } catch (_) {
        // 落盘失败不影响播放。
      }
      if (_clearGeneration != generation) return;
    }
  }

  /// 先刷盘再读取磁盘日志；磁盘为空或读取失败时回退内存缓冲。
  Future<String> readText() async {
    await flush();
    try {
      final disk = await _core.readPlayLog();
      if (disk.trim().isNotEmpty) return disk;
    } catch (_) {
      // 读取失败回退内存缓冲。
    }
    return _memoryLines.join('\n');
  }

  /// 清空内存缓冲、待写队列与磁盘日志；在途旧批量写入不会落到清空之后。
  Future<void> clearAll() async {
    _clearGeneration++;
    _memoryLines.clear();
    _pendingLines.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    final operation = _flushChain.then((_) async {
      try {
        await _core.clearPlayLog();
      } catch (_) {
        // 诊断日志清理失败不影响应用。
      }
    });
    _flushChain = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    await operation;
  }

  /// 取消定时器并尽量完成最后一次刷盘；幂等。
  Future<void> dispose() {
    final existing = _disposeFuture;
    if (existing != null) return existing;
    _flushTimer?.cancel();
    _flushTimer = null;
    _disposed = true;
    final future = flush();
    _disposeFuture = future;
    return future;
  }

  String _formatLine(String event, Map<String, Object?> data) {
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final safeEvent = _sanitizeText(event);
    final payload = <String, Object?>{};
    data.forEach((key, value) {
      if (_isCookieKey(key)) return;
      payload[_sanitizeText(key)] = _sanitizeValue(value);
    });
    final buffer = StringBuffer('$timestamp [$safeEvent]');
    if (payload.isNotEmpty) {
      try {
        buffer.write(' ${jsonEncode(payload)}');
      } catch (_) {
        buffer.write(' [unserializable]');
      }
    }
    var line = buffer.toString().replaceAll(_lineBreakPattern, ' ');
    if (line.length > _maxLineLength) {
      line = '${line.substring(0, _maxLineLength - 3)}...';
    }
    return line;
  }

  bool _isCookieKey(String key) => key.toLowerCase().contains('cookie');

  String _sanitizeText(String input) {
    return input
        .replaceAll(_urlPattern, '[url]')
        .replaceAll(_musicUCookiePattern, '[redacted]')
        .replaceAll(_cookieHeaderPattern, '[redacted]');
  }

  Object? _sanitizeValue(Object? value) {
    if (value == null) return null;
    if (value is String) return _sanitizeText(value);
    if (value is num || value is bool) return value;
    if (value is Map) {
      final sanitized = <String, Object?>{};
      value.forEach((key, item) {
        final stringKey = key.toString();
        if (_isCookieKey(stringKey)) return;
        sanitized[_sanitizeText(stringKey)] = _sanitizeValue(item);
      });
      return sanitized;
    }
    if (value is Iterable) {
      return [for (final item in value) _sanitizeValue(item)];
    }
    return _sanitizeText(value.toString());
  }
}
