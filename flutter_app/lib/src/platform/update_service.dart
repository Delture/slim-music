// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'android_bridge.dart';
import 'desktop_bridge.dart';

/// 更新检查与安装支持的目标平台。
enum UpdatePlatform { macosArm64, windowsX64, androidArm64 }

/// 平台无关的 SemVer 比较：严格校验输入并返回 -1 / 0 / 1。
///
/// 支持可选 `v`/`V` 前缀、1–3 段非负数字核心号（不足补 0）、可选预发布段，
/// 忽略 `+build` 元数据；非法格式抛 [FormatException]。
int cmpVersion(String a, String b) {
  final left = _parseVersion(a);
  final right = _parseVersion(b);
  for (var i = 0; i < 3; i++) {
    final diff = left.core[i].compareTo(right.core[i]);
    if (diff != 0) return diff < 0 ? -1 : 1;
  }
  final leftPre = left.prerelease;
  final rightPre = right.prerelease;
  if (leftPre == null && rightPre == null) return 0;
  if (leftPre == null) return 1;
  if (rightPre == null) return -1;
  final leftParts = leftPre.split('.');
  final rightParts = rightPre.split('.');
  final length = leftParts.length > rightParts.length
      ? leftParts.length
      : rightParts.length;
  for (var i = 0; i < length; i++) {
    if (i >= leftParts.length) return -1;
    if (i >= rightParts.length) return 1;
    final leftPart = leftParts[i];
    final rightPart = rightParts[i];
    if (leftPart == rightPart) continue;
    final leftNumeric = _isDigits(leftPart);
    final rightNumeric = _isDigits(rightPart);
    if (leftNumeric && rightNumeric) {
      final diff = BigInt.parse(leftPart).compareTo(BigInt.parse(rightPart));
      if (diff != 0) return diff < 0 ? -1 : 1;
      continue;
    }
    if (leftNumeric != rightNumeric) return leftNumeric ? -1 : 1;
    final diff = leftPart.compareTo(rightPart);
    if (diff != 0) return diff < 0 ? -1 : 1;
  }
  return 0;
}

class _ParsedVersion {
  const _ParsedVersion(this.core, this.prerelease);

  final List<BigInt> core;
  final String? prerelease;
}

_ParsedVersion _parseVersion(String raw) {
  var text = raw.trim();
  if (text.isEmpty) {
    throw const FormatException('版本号不能为空');
  }
  if (text.startsWith('v') || text.startsWith('V')) {
    text = text.substring(1);
  }
  if (text.isEmpty) {
    throw FormatException('版本号格式无效：$raw');
  }
  final plusIndex = text.indexOf('+');
  if (plusIndex >= 0) {
    final build = text.substring(plusIndex + 1);
    if (!_isValidIdentifierList(build)) {
      throw FormatException('版本号 build 元数据无效：$raw');
    }
    text = text.substring(0, plusIndex);
  }
  String? prerelease;
  final dashIndex = text.indexOf('-');
  if (dashIndex >= 0) {
    prerelease = text.substring(dashIndex + 1);
    if (!_isValidIdentifierList(prerelease)) {
      throw FormatException('版本号预发布标识无效：$raw');
    }
    text = text.substring(0, dashIndex);
  }
  final segments = text.split('.');
  if (segments.isEmpty || segments.length > 3) {
    throw FormatException('版本号核心段数无效：$raw');
  }
  final core = <BigInt>[];
  for (final segment in segments) {
    if (segment.isEmpty || !_isDigits(segment)) {
      throw FormatException('版本号核心号无效：$raw');
    }
    core.add(BigInt.parse(segment));
  }
  while (core.length < 3) {
    core.add(BigInt.zero);
  }
  return _ParsedVersion(List<BigInt>.unmodifiable(core), prerelease);
}

bool _isDigits(String value) {
  if (value.isEmpty) return false;
  for (final codeUnit in value.codeUnits) {
    if (codeUnit < 48 || codeUnit > 57) return false;
  }
  return true;
}

bool _isValidIdentifierList(String value) {
  if (value.isEmpty) return false;
  for (final part in value.split('.')) {
    if (part.isEmpty) return false;
    for (final codeUnit in part.codeUnits) {
      final isDigit = codeUnit >= 48 && codeUnit <= 57;
      final isUpper = codeUnit >= 65 && codeUnit <= 90;
      final isLower = codeUnit >= 97 && codeUnit <= 122;
      final isHyphen = codeUnit == 45;
      if (!isDigit && !isUpper && !isLower && !isHyphen) return false;
    }
  }
  return true;
}

@immutable
class UpdateHttpResponse {
  const UpdateHttpResponse({
    required this.statusCode,
    this.location,
    this.bodyBytes = const <int>[],
  });

  final int statusCode;
  final String? location;
  final List<int> bodyBytes;
}

abstract interface class UpdateFetcher {
  Future<UpdateHttpResponse> fetch(Uri uri, {required Duration timeout});
  Future<void> close();
}

/// 生产更新抓取器：不自动跟随重定向，响应体逐块读取并限制在 512 KiB 内。
class HttpUpdateFetcher implements UpdateFetcher {
  HttpUpdateFetcher({HttpClient? client}) : _client = client ?? HttpClient();

  static const int maxBodyBytes = 512 * 1024;

  final HttpClient _client;
  bool _closed = false;

  @override
  Future<UpdateHttpResponse> fetch(Uri uri, {required Duration timeout}) async {
    if (_closed) {
      throw StateError('更新请求客户端已关闭');
    }
    final deadline = DateTime.now().add(timeout);
    HttpClientRequest? openedRequest;
    try {
      final request = await _client
          .getUrl(uri)
          .timeout(_remaining(deadline, timeout));
      openedRequest = request;
      request.followRedirects = false;
      final response = await request.close().timeout(
        _remaining(deadline, timeout),
      );
      if (response.contentLength > maxBodyBytes) {
        request.abort();
        throw const HttpException('更新响应体超过 512 KiB 上限');
      }
      final builder = BytesBuilder(copy: false);
      final completer = Completer<void>();
      late final StreamSubscription<List<int>> subscription;
      subscription = response.listen(
        (chunk) {
          if (completer.isCompleted) return;
          if (builder.length + chunk.length > maxBodyBytes) {
            completer.completeError(const HttpException('更新响应体超过 512 KiB 上限'));
            unawaited(subscription.cancel());
            request.abort();
            return;
          }
          builder.add(chunk);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        cancelOnError: true,
      );
      try {
        await completer.future.timeout(_remaining(deadline, timeout));
      } catch (_) {
        await subscription.cancel();
        request.abort();
        rethrow;
      }
      return UpdateHttpResponse(
        statusCode: response.statusCode,
        location: response.headers.value(HttpHeaders.locationHeader),
        bodyBytes: builder.takeBytes(),
      );
    } catch (_) {
      openedRequest?.abort();
      rethrow;
    }
  }

  Duration _remaining(DateTime deadline, Duration timeout) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('更新请求超时', timeout);
    }
    return remaining;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.close(force: true);
  }
}

class _UpdateCancelled implements Exception {
  const _UpdateCancelled();
}

/// 应用内更新服务：桌面端打开 GitHub 受信任链接，Android 端下载并调起安装器。
class UpdateService extends ChangeNotifier {
  UpdateService({
    required this.platform,
    required Future<String> Function() readCurrentVersion,
    UpdateFetcher? fetcher,
    AndroidBridge? androidBridge,
    DesktopBridge? desktopBridge,
    this.requestTimeout = const Duration(seconds: 15),
    this.androidPollInterval = const Duration(milliseconds: 300),
    this.repo = 'Delture/slim-music',
  }) : _readCurrentVersion = readCurrentVersion,
       _fetcher = fetcher ?? HttpUpdateFetcher(),
       _androidBridge = androidBridge,
       _desktopBridge = desktopBridge;

  static const int _maxRedirects = 5;
  static const int _maxResponseBytes = 512 * 1024;
  static const int _maxIdlePolls = 20;
  static const int _maxConsecutivePollErrors = 5;

  final UpdatePlatform platform;
  final Duration requestTimeout;
  final Duration androidPollInterval;
  final String repo;
  final Future<String> Function() _readCurrentVersion;
  final UpdateFetcher _fetcher;
  final AndroidBridge? _androidBridge;
  final DesktopBridge? _desktopBridge;

  String _currentVersion = '';
  String _latestVersion = '';
  String _releaseNotes = '';
  String _downloadUrl = '';
  String _releasePageUrl = '';
  bool _available = false;
  bool _checking = false;
  bool _downloading = false;
  double _progress = 0;
  bool _prompt = false;
  String _error = '';
  String _installMessage = '';

  bool _checkStarted = false;
  bool _disposed = false;
  int _generation = 0;
  Future<bool>? _inflightCheck;
  Timer? _pollTimer;
  Completer<void>? _pollCompleter;

  String get currentVersion => _currentVersion;
  String get latestVersion => _latestVersion;
  String get releaseNotes => _releaseNotes;
  String get downloadUrl => _downloadUrl;
  String get releasePageUrl => _releasePageUrl;
  bool get available => _available;
  bool get checking => _checking;
  bool get downloading => _downloading;
  double get progress => _progress;
  bool get prompt => _prompt;
  String get error => _error;
  String get installMessage => _installMessage;

  bool _isActive(int generation) => !_disposed && generation == _generation;

  void _notify(int generation) {
    if (!_isActive(generation)) return;
    notifyListeners();
  }

  Future<bool> checkUpdate({bool silent = false}) {
    if (_disposed) return Future<bool>.value(_available);
    if (_downloading) return Future<bool>.value(_available);
    final inflight = _inflightCheck;
    if (inflight != null) return inflight;
    if (silent && _checkStarted) return Future<bool>.value(_available);
    final completer = Completer<bool>();
    final future = completer.future;
    _inflightCheck = future;
    unawaited(
      _runCheck(silent).then<void>(
        (result) {
          if (identical(_inflightCheck, future)) _inflightCheck = null;
          if (!completer.isCompleted) completer.complete(result);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_inflightCheck, future)) _inflightCheck = null;
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      ),
    );
    return future;
  }

  Future<bool> _runCheck(bool silent) async {
    final generation = _generation;
    _checkStarted = true;
    if (!silent) _error = '';
    _checking = true;
    _notify(generation);
    if (!_isActive(generation)) return _available;
    try {
      final current = (await _readCurrentVersion()).trim();
      if (!_isActive(generation)) return _available;
      if (current.isEmpty) {
        throw const FormatException('当前应用版本号为空');
      }
      _parseVersion(current);
      final latestJson = await _fetchLatestJson(generation);
      if (!_isActive(generation)) return _available;
      final rawVersion = latestJson['version'];
      if (rawVersion is! String) {
        throw const FormatException('更新信息缺少版本号');
      }
      var latest = rawVersion.trim();
      if (latest.startsWith('v') || latest.startsWith('V')) {
        latest = latest.substring(1);
      }
      if (latest.isEmpty) {
        throw const FormatException('更新信息中的版本号为空');
      }
      _parseVersion(latest);
      final isNewer = cmpVersion(latest, current) > 0;
      final rawNotes = latestJson['notes'];
      final notes = rawNotes is String ? rawNotes : '';
      final rawPlatforms = latestJson['platforms'];
      final platformMap = rawPlatforms is Map
          ? rawPlatforms
          : const <Object?, Object?>{};
      final releasePage = 'https://github.com/$repo/releases/tag/v$latest';
      final download = platform == UpdatePlatform.androidArm64
          ? 'https://github.com/$repo/releases/download/v$latest/SlimMusic_${latest}_android_arm64.apk'
          : _resolveDesktopDownloadUrl(platformMap);
      _currentVersion = current;
      _latestVersion = latest;
      _releaseNotes = notes;
      _releasePageUrl = releasePage;
      _downloadUrl = download;
      _available = isNewer;
      _prompt = isNewer;
      _error = '';
      _installMessage = '';
      _checking = false;
      _notify(generation);
      return isNewer;
    } on _UpdateCancelled {
      if (_isActive(generation)) {
        _checking = false;
        _notify(generation);
      }
      return _available;
    } catch (error) {
      if (!_isActive(generation)) return _available;
      _checking = false;
      if (!silent) _error = _describeUpdateError(error);
      _notify(generation);
      return _available;
    }
  }

  String _resolveDesktopDownloadUrl(Map<Object?, Object?> platforms) {
    final List<String> keys;
    switch (platform) {
      case UpdatePlatform.macosArm64:
        keys = const ['darwin-aarch64', 'darwin-aarch64-app'];
      case UpdatePlatform.windowsX64:
        keys = const ['windows-x86_64', 'windows-x86_64-nsis'];
      case UpdatePlatform.androidArm64:
        keys = const <String>[];
    }
    for (final key in keys) {
      final entry = platforms[key];
      if (entry is! Map) continue;
      final rawUrl = entry['url'];
      if (rawUrl is! String || rawUrl.trim().isEmpty) continue;
      final normalized = rawUrl.trim();
      return _isTrustedDesktopDownloadUrl(normalized) ? normalized : '';
    }
    return '';
  }

  bool _isTrustedDesktopDownloadUrl(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null) return false;
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (!uri.hasAuthority || uri.host.isEmpty) return false;
    if (uri.userInfo.isNotEmpty || uri.authority.contains('@')) return false;
    if (uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    if (host.endsWith('.')) return false;
    return host == 'github.com' || host.endsWith('.githubusercontent.com');
  }

  Future<Map<String, dynamic>> _fetchLatestJson(int generation) async {
    final initial = Uri.parse(
      'https://github.com/$repo/releases/latest/download/latest.json',
    );
    final deadline = DateTime.now().add(requestTimeout);
    var current = initial;
    final visited = <String>{current.toString()};
    for (var redirects = 0; ; redirects++) {
      if (!_isActive(generation)) throw const _UpdateCancelled();
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('检查更新超时', requestTimeout);
      }
      final response = await _fetcher
          .fetch(current, timeout: remaining)
          .timeout(remaining);
      if (!_isActive(generation)) throw const _UpdateCancelled();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final rawLocation = response.location?.trim() ?? '';
        if (rawLocation.isEmpty) {
          throw const HttpException('更新重定向缺少目标地址');
        }
        if (redirects >= _maxRedirects) {
          throw const HttpException('更新重定向次数超过上限');
        }
        final next = _parseRedirectUri(rawLocation);
        if (!visited.add(next.toString())) {
          throw const HttpException('检测到循环重定向');
        }
        current = next;
        continue;
      }
      if (response.statusCode != 200) {
        throw HttpException('检查更新失败：HTTP ${response.statusCode}');
      }
      if (response.bodyBytes.length > _maxResponseBytes) {
        throw const FormatException('更新信息超过 512 KiB 大小上限');
      }
      Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(response.bodyBytes));
      } catch (_) {
        throw const FormatException('更新信息不是有效的 JSON');
      }
      if (decoded is! Map) {
        throw const FormatException('更新信息 JSON 顶层必须为对象');
      }
      final result = <String, dynamic>{};
      decoded.forEach((key, value) {
        if (key is String) result[key] = value;
      });
      return result;
    }
  }

  Uri _parseRedirectUri(String rawLocation) {
    final parsed = Uri.tryParse(rawLocation);
    if (parsed == null ||
        !parsed.hasScheme ||
        !parsed.isAbsolute ||
        parsed.scheme.toLowerCase() != 'https' ||
        !parsed.hasAuthority ||
        parsed.host.isEmpty) {
      throw const HttpException('更新重定向地址必须为绝对 HTTPS 地址');
    }
    if (parsed.userInfo.isNotEmpty) {
      throw const HttpException('更新重定向地址不能包含认证信息');
    }
    return parsed;
  }

  String _describeUpdateError(Object error) {
    if (error is TimeoutException) {
      return '检查更新超时，请检查网络后重试';
    }
    if (error is FormatException) {
      final text = error.message.trim();
      return text.isNotEmpty ? text : '更新信息格式无效';
    }
    if (error is HttpException) {
      final text = error.message.trim();
      return text.isNotEmpty ? text : '检查更新失败，请检查网络连接';
    }
    return '检查更新失败：$error';
  }

  void dismissPrompt() {
    if (_disposed || !_prompt) return;
    _prompt = false;
    notifyListeners();
  }

  Future<void> installUpdate() async {
    if (_disposed || !_available || _downloading) return;
    final generation = _generation;
    if (platform == UpdatePlatform.androidArm64) {
      await _installAndroid(generation);
    } else {
      await _installDesktop(generation);
    }
  }

  Future<void> _installDesktop(int generation) async {
    final bridge = _desktopBridge;
    final target = _downloadUrl.isNotEmpty ? _downloadUrl : _releasePageUrl;
    if (bridge == null || target.isEmpty) {
      _error = bridge == null ? '桌面平台通道不可用，无法打开更新链接' : '缺少更新链接，请稍后重新检查更新';
      _notify(generation);
      return;
    }
    _downloading = true;
    _progress = 0;
    _error = '';
    _installMessage = '';
    _notify(generation);
    if (!_isActive(generation)) return;
    try {
      final opened = await bridge.openExternalUrl(target);
      if (!_isActive(generation)) return;
      if (!opened) {
        _error = '无法打开下载链接，请检查系统默认浏览器后重试';
      } else {
        _error = '';
      }
    } catch (_) {
      if (_isActive(generation)) {
        _error = '无法打开下载链接，请检查系统默认浏览器后重试';
      }
    } finally {
      if (_isActive(generation)) {
        _downloading = false;
        _notify(generation);
      }
    }
  }

  Future<void> _installAndroid(int generation) async {
    final bridge = _androidBridge;
    final url = _downloadUrl;
    if (bridge == null || url.isEmpty) {
      _error = bridge == null
          ? 'Android 平台通道不可用，无法下载更新'
          : '缺少 Android 安装包下载地址，请重新检查更新';
      _notify(generation);
      return;
    }
    _downloading = true;
    _progress = 0;
    _error = '';
    _installMessage = '';
    _notify(generation);
    if (!_isActive(generation)) return;
    try {
      final initial = await bridge.downloadApk(url);
      if (!_isActive(generation)) return;
      if (initial.state == AndroidDownloadPhase.error) {
        _error = initial.error.trim().isNotEmpty
            ? initial.error.trim()
            : '下载安装包失败，请检查网络后重试';
        return;
      }
      var done = initial.state == AndroidDownloadPhase.done;
      if (done) {
        _setProgress(generation, 1);
      } else {
        _updateProgress(generation, initial);
      }
      var idlePolls = 0;
      var consecutiveErrors = 0;
      while (!done) {
        if (!_isActive(generation)) return;
        await _waitPollInterval();
        if (!_isActive(generation)) return;
        AndroidDownloadStatus status;
        try {
          status = await bridge.downloadStatus();
          consecutiveErrors = 0;
        } catch (_) {
          if (!_isActive(generation)) return;
          consecutiveErrors++;
          if (consecutiveErrors >= _maxConsecutivePollErrors) {
            _error = '读取下载状态连续失败，请稍后重试';
            return;
          }
          continue;
        }
        if (!_isActive(generation)) return;
        switch (status.state) {
          case AndroidDownloadPhase.error:
            _error = status.error.trim().isNotEmpty
                ? status.error.trim()
                : '下载安装包失败，请稍后重试';
            return;
          case AndroidDownloadPhase.done:
            _setProgress(generation, 1);
            done = true;
          case AndroidDownloadPhase.downloading:
            idlePolls = 0;
            _updateProgress(generation, status);
          case AndroidDownloadPhase.idle:
            idlePolls++;
            if (idlePolls > _maxIdlePolls) {
              _error = '下载长时间无进展，请检查网络后重试';
              return;
            }
            _updateProgress(generation, status);
        }
      }
      if (!_isActive(generation)) return;
      final installResult = await bridge.installApk();
      if (!_isActive(generation)) return;
      final detail = installResult.message?.trim() ?? '';
      switch (installResult.state) {
        case AndroidInstallState.permissionRequired:
          _installMessage = detail.isNotEmpty
              ? detail
              : '需要授予“安装未知应用”权限，授权后请重新点击安装';
          _error = '';
        case AndroidInstallState.started:
          _installMessage = detail.isNotEmpty ? detail : '安装程序已启动，请按系统提示完成安装';
          _error = '';
        case AndroidInstallState.missing:
          _error = detail.isNotEmpty ? detail : '安装包不存在，请重新下载';
          _installMessage = '';
        case AndroidInstallState.failed:
          _error = detail.isNotEmpty ? detail : '安装失败，请重试';
          _installMessage = '';
      }
    } catch (_) {
      if (_isActive(generation)) {
        _error = '下载或安装更新失败，请稍后重试';
      }
    } finally {
      if (_isActive(generation)) {
        _downloading = false;
        _notify(generation);
      }
    }
  }

  void _updateProgress(int generation, AndroidDownloadStatus status) {
    final next = status.total > 0
        ? (status.received / status.total).clamp(0.0, 1.0).toDouble()
        : -1.0;
    _setProgress(generation, next);
  }

  void _setProgress(int generation, double value) {
    if (_progress == value) return;
    _progress = value;
    _notify(generation);
  }

  Future<void> _waitPollInterval() {
    final interval = androidPollInterval;
    if (interval <= Duration.zero) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    late final Timer timer;
    timer = Timer(interval, () {
      if (identical(_pollTimer, timer)) {
        _pollTimer = null;
        _pollCompleter = null;
      }
      if (!completer.isCompleted) completer.complete();
    });
    _pollTimer = timer;
    _pollCompleter = completer;
    return completer.future;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _inflightCheck = null;
    final timer = _pollTimer;
    _pollTimer = null;
    timer?.cancel();
    final pollCompleter = _pollCompleter;
    _pollCompleter = null;
    if (pollCompleter != null && !pollCompleter.isCompleted) {
      pollCompleter.complete();
    }
    unawaited(Future<void>.sync(_fetcher.close).catchError((Object _) {}));
    super.dispose();
  }
}
