// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../bridge/api.dart' as bridge_api;
import 'desktop_bridge.dart';

const int defaultUpdateDownloadMaxBytes = 512 * 1024 * 1024;
const int updateDownloadMaxRedirects = 5;

/// 桌面端应用内更新预检结果（与 Rust DTO 解耦，便于无 FRB 单测）。
@immutable
class DesktopUpdatePreflight {
  const DesktopUpdatePreflight({
    required this.ok,
    required this.code,
    required this.message,
  });

  final bool ok;
  final String code;
  final String message;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopUpdatePreflight &&
          runtimeType == other.runtimeType &&
          ok == other.ok &&
          code == other.code &&
          message == other.message;

  @override
  int get hashCode => ok.hashCode ^ code.hashCode ^ message.hashCode;
}

/// 桌面端应用内更新安装结果（`quitNow` 为 true 时调用方需立即退出应用）。
@immutable
class DesktopUpdateInstallResult {
  const DesktopUpdateInstallResult({
    required this.ok,
    required this.quitNow,
    required this.code,
    required this.message,
  });

  final bool ok;
  final bool quitNow;
  final String code;
  final String message;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopUpdateInstallResult &&
          runtimeType == other.runtimeType &&
          ok == other.ok &&
          quitNow == other.quitNow &&
          code == other.code &&
          message == other.message;

  @override
  int get hashCode =>
      ok.hashCode ^ quitNow.hashCode ^ code.hashCode ^ message.hashCode;
}

/// 桌面端应用内更新安装端口（预检、安装与退出）。
abstract interface class DesktopUpdateInstaller {
  Future<DesktopUpdatePreflight> preflight();

  Future<DesktopUpdateInstallResult> install({
    required String artifactPath,
    required String signature,
    required String expectedVersion,
  });

  Future<void> quitForUpdate();
}

/// 生产实现：经 FRB 调用 Rust `slim-update` 预检与安装，异常统一降级为可手动下载。
class FrbDesktopUpdateInstaller implements DesktopUpdateInstaller {
  FrbDesktopUpdateInstaller({required DesktopBridge desktopBridge})
    : _desktopBridge = desktopBridge;

  static const String unavailableMessage = '桌面更新服务暂不可用，请手动下载更新';

  final DesktopBridge _desktopBridge;

  @override
  Future<DesktopUpdatePreflight> preflight() async {
    try {
      final dto = await bridge_api.desktopUpdatePreflight();
      return DesktopUpdatePreflight(
        ok: dto.ok,
        code: dto.code,
        message: dto.message,
      );
    } catch (_) {
      return const DesktopUpdatePreflight(
        ok: false,
        code: 'UPDATE_BRIDGE_UNAVAILABLE',
        message: unavailableMessage,
      );
    }
  }

  @override
  Future<DesktopUpdateInstallResult> install({
    required String artifactPath,
    required String signature,
    required String expectedVersion,
  }) async {
    try {
      final dto = await bridge_api.desktopUpdateInstall(
        artifactPath: artifactPath,
        signature: signature,
        expectedVersion: expectedVersion,
      );
      return DesktopUpdateInstallResult(
        ok: dto.ok,
        quitNow: dto.quitNow,
        code: dto.code,
        message: dto.message,
      );
    } catch (_) {
      return const DesktopUpdateInstallResult(
        ok: false,
        quitNow: false,
        code: 'UPDATE_BRIDGE_UNAVAILABLE',
        message: unavailableMessage,
      );
    }
  }

  @override
  Future<void> quitForUpdate() => _desktopBridge.quitApp();
}

/// 受信任更新地址校验：绝对 HTTPS、无认证信息、端口 443、GitHub 官方域。
bool isTrustedUpdateUrl(Uri uri) {
  if (!uri.isAbsolute) return false;
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (!uri.hasAuthority || uri.host.isEmpty) return false;
  if (uri.userInfo.isNotEmpty || uri.authority.contains('@')) return false;
  if (uri.port != 443) return false;
  final host = uri.host.toLowerCase();
  if (host.endsWith('.')) return false;
  return host == 'github.com' || host.endsWith('.githubusercontent.com');
}

/// 字符串形式的受信任更新地址校验。
bool isTrustedUpdateUrlString(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return false;
  return isTrustedUpdateUrl(uri);
}

/// 用户主动取消下载时抛出的受控异常。
class UpdateDownloadCancelled implements Exception {
  const UpdateDownloadCancelled();

  @override
  String toString() => '已取消下载';
}

/// 网络失败、校验失败或写盘失败等受控下载异常。
class UpdateDownloadException implements Exception {
  const UpdateDownloadException(
    this.message, {
    this.code = 'UPDATE_DOWNLOAD_FAILED',
  });

  final String message;
  final String code;

  @override
  String toString() => message;
}

/// 下载取消令牌：支持同步取消与监听通知。
class UpdateDownloadCancelToken {
  bool _cancelled = false;
  final Set<void Function()> _listeners = <void Function()>{};

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

typedef UpdateDownloadProgressCallback = void Function(int received, int total);

/// 更新包流式下载端口：成功返回已落盘的临时文件绝对路径。
abstract interface class UpdateArtifactDownloader {
  Future<String> download({
    required Uri url,
    required UpdateDownloadCancelToken cancelToken,
    required UpdateDownloadProgressCallback onProgress,
    int maxBytes = defaultUpdateDownloadMaxBytes,
  });
}

/// 生产流式下载器：逐跳校验受信任 GitHub HTTPS、流式写入应用临时目录并限制大小。
class HttpUpdateArtifactDownloader implements UpdateArtifactDownloader {
  HttpUpdateArtifactDownloader({
    HttpClient? client,
    this.maxBytes = defaultUpdateDownloadMaxBytes,
    this.totalTimeout = const Duration(minutes: 15),
    this.readTimeout = const Duration(seconds: 30),
    Future<Directory> Function()? createTempDirectory,
  }) : _client = client,
       _createTempDirectory =
           createTempDirectory ??
           (() => Directory.systemTemp.createTemp('slimmusic-dl-'));

  final HttpClient? _client;
  final Future<Directory> Function() _createTempDirectory;
  final int maxBytes;
  final Duration totalTimeout;
  final Duration readTimeout;

  @override
  Future<String> download({
    required Uri url,
    required UpdateDownloadCancelToken cancelToken,
    required UpdateDownloadProgressCallback onProgress,
    int maxBytes = defaultUpdateDownloadMaxBytes,
  }) async {
    if (cancelToken.isCancelled) {
      throw const UpdateDownloadCancelled();
    }
    final limit = maxBytes < this.maxBytes ? maxBytes : this.maxBytes;
    final deadline = DateTime.now().add(totalTimeout);
    var current = _requireTrustedUrl(url);
    final visited = <String>{current.toString()};
    final client = _client ?? HttpClient();
    final ownsClient = _client == null;
    try {
      for (var redirects = 0; ; redirects++) {
        if (cancelToken.isCancelled) {
          throw const UpdateDownloadCancelled();
        }
        final remaining = _remaining(deadline);
        HttpClientRequest? request;
        try {
          request = await client.getUrl(current).timeout(remaining);
          request.followRedirects = false;
          final response = await request.close().timeout(_remaining(deadline));
          final status = response.statusCode;
          if (status >= 300 && status < 400) {
            final location =
                response.headers.value(HttpHeaders.locationHeader)?.trim() ??
                '';
            await _discardResponse(response);
            if (location.isEmpty) {
              throw const UpdateDownloadException(
                '更新重定向缺少目标地址',
                code: 'UPDATE_DOWNLOAD_REDIRECT',
              );
            }
            if (redirects >= updateDownloadMaxRedirects) {
              throw const UpdateDownloadException(
                '更新重定向次数超过上限',
                code: 'UPDATE_DOWNLOAD_REDIRECT',
              );
            }
            final next = _parseRedirect(location);
            if (!visited.add(next.toString())) {
              throw const UpdateDownloadException(
                '检测到循环重定向',
                code: 'UPDATE_DOWNLOAD_REDIRECT',
              );
            }
            current = _requireTrustedUrl(next);
            continue;
          }
          if (status != HttpStatus.ok) {
            await _discardResponse(response);
            throw UpdateDownloadException('下载更新失败：HTTP $status');
          }
          final contentLength = response.contentLength;
          if (contentLength > limit) {
            request.abort();
            await _discardResponse(response);
            throw const UpdateDownloadException(
              '更新包超过大小上限',
              code: 'UPDATE_DOWNLOAD_TOO_LARGE',
            );
          }
          return await _streamToTempFile(
            response: response,
            request: request,
            url: current,
            cancelToken: cancelToken,
            onProgress: onProgress,
            maxBytes: limit,
            deadline: deadline,
          );
        } on UpdateDownloadCancelled {
          request?.abort();
          rethrow;
        } on UpdateDownloadException {
          request?.abort();
          rethrow;
        } on TimeoutException {
          request?.abort();
          throw const UpdateDownloadException('下载更新超时，请检查网络后重试');
        } catch (error) {
          request?.abort();
          if (cancelToken.isCancelled) {
            throw const UpdateDownloadCancelled();
          }
          if (error is HttpException) {
            final message = error.message.trim();
            throw UpdateDownloadException(
              message.isEmpty ? '下载更新失败，请检查网络连接' : message,
            );
          }
          if (error is SocketException) {
            throw const UpdateDownloadException('下载更新失败，请检查网络连接');
          }
          throw const UpdateDownloadException('下载更新失败，请稍后重试');
        }
      }
    } finally {
      if (ownsClient) {
        client.close(force: true);
      }
    }
  }

  Future<String> _streamToTempFile({
    required HttpClientResponse response,
    required HttpClientRequest request,
    required Uri url,
    required UpdateDownloadCancelToken cancelToken,
    required UpdateDownloadProgressCallback onProgress,
    required int maxBytes,
    required DateTime deadline,
  }) async {
    final total = response.contentLength >= 0 ? response.contentLength : 0;
    Directory? tempDir;
    File? targetFile;
    IOSink? sink;
    StreamSubscription<List<int>>? subscription;
    Timer? deadlineTimer;
    var received = 0;
    var cleaned = false;
    void Function()? cancelListener;
    final completer = Completer<void>();

    Future<void> cleanup() async {
      if (cleaned) return;
      cleaned = true;
      final activeSubscription = subscription;
      subscription = null;
      if (activeSubscription != null) {
        try {
          await activeSubscription.cancel();
        } catch (_) {}
      }
      final activeSink = sink;
      sink = null;
      if (activeSink != null) {
        try {
          await activeSink.close();
        } catch (_) {}
      }
      final directory = tempDir;
      tempDir = null;
      if (directory != null) {
        try {
          if (await directory.exists()) {
            await directory.delete(recursive: true);
          }
        } catch (_) {}
      }
    }

    try {
      final directory = await _createTempDirectory();
      tempDir = directory;
      targetFile = File(
        '${directory.path}${Platform.pathSeparator}update${_artifactExtension(url)}',
      );
      sink = targetFile.openWrite();
      final remaining = _remaining(deadline);
      deadlineTimer = Timer(remaining, () {
        if (!completer.isCompleted) {
          completer.completeError(
            const UpdateDownloadException('下载更新超时，请检查网络后重试'),
          );
        }
      });
      void onCancel() {
        request.abort();
        final active = subscription;
        subscription = null;
        if (active != null) {
          unawaited(active.cancel().catchError((Object _) {}));
        }
        if (!completer.isCompleted) {
          completer.completeError(const UpdateDownloadCancelled());
        }
      }

      cancelListener = onCancel;
      cancelToken.addListener(onCancel);
      try {
        final stream = response.timeout(
          readTimeout,
          onTimeout: (eventSink) {
            eventSink.addError(TimeoutException('读取更新数据超时', readTimeout));
            eventSink.close();
          },
        );
        subscription = stream.listen(
          (chunk) {
            if (completer.isCompleted) return;
            if (cancelToken.isCancelled) {
              completer.completeError(const UpdateDownloadCancelled());
              return;
            }
            if (!DateTime.now().isBefore(deadline)) {
              completer.completeError(
                const UpdateDownloadException('下载更新超时，请检查网络后重试'),
              );
              return;
            }
            received += chunk.length;
            if (received > maxBytes) {
              completer.completeError(
                const UpdateDownloadException(
                  '更新包超过大小上限',
                  code: 'UPDATE_DOWNLOAD_TOO_LARGE',
                ),
              );
              return;
            }
            try {
              sink!.add(chunk);
            } catch (error) {
              if (!completer.isCompleted) {
                completer.completeError(
                  UpdateDownloadException('写入临时文件失败：$error'),
                );
              }
              return;
            }
            onProgress(received, total);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (completer.isCompleted) return;
            if (cancelToken.isCancelled) {
              completer.completeError(const UpdateDownloadCancelled());
            } else if (error is TimeoutException) {
              completer.completeError(
                const UpdateDownloadException('下载更新超时，请检查网络后重试'),
              );
            } else {
              completer.completeError(
                const UpdateDownloadException('下载更新失败，请检查网络连接'),
              );
            }
          },
          onDone: () {
            if (!completer.isCompleted) completer.complete();
          },
          cancelOnError: true,
        );
        await completer.future;
      } finally {
        cancelToken.removeListener(onCancel);
      }
      deadlineTimer.cancel();
      deadlineTimer = null;
      final activeSink = sink;
      if (activeSink != null) {
        await activeSink.flush();
        await activeSink.close();
      }
      sink = null;
      final file = targetFile;
      targetFile = null;
      tempDir = null;
      return file.path;
    } catch (error) {
      final listener = cancelListener;
      if (listener != null) cancelToken.removeListener(listener);
      deadlineTimer?.cancel();
      deadlineTimer = null;
      request.abort();
      await cleanup();
      if (cancelToken.isCancelled || error is UpdateDownloadCancelled) {
        throw const UpdateDownloadCancelled();
      }
      if (error is UpdateDownloadException) {
        rethrow;
      }
      if (error is TimeoutException) {
        throw const UpdateDownloadException('下载更新超时，请检查网络后重试');
      }
      if (error is SocketException || error is HttpException) {
        throw const UpdateDownloadException('下载更新失败，请检查网络连接');
      }
      throw UpdateDownloadException('下载更新失败：$error');
    }
  }

  Duration _remaining(DateTime deadline) {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('下载更新超时', totalTimeout);
    }
    return remaining;
  }

  Uri _parseRedirect(String rawLocation) {
    final parsed = Uri.tryParse(rawLocation);
    if (parsed == null ||
        !parsed.hasScheme ||
        !parsed.isAbsolute ||
        parsed.scheme.toLowerCase() != 'https' ||
        !parsed.hasAuthority ||
        parsed.host.isEmpty) {
      throw const UpdateDownloadException(
        '更新重定向地址必须为绝对 HTTPS 地址',
        code: 'UPDATE_DOWNLOAD_REDIRECT',
      );
    }
    if (parsed.userInfo.isNotEmpty || parsed.authority.contains('@')) {
      throw const UpdateDownloadException(
        '更新重定向地址不能包含认证信息',
        code: 'UPDATE_DOWNLOAD_REDIRECT',
      );
    }
    return parsed;
  }

  Uri _requireTrustedUrl(Uri uri) {
    if (!isTrustedUpdateUrl(uri)) {
      throw const UpdateDownloadException(
        '更新下载地址不受信任',
        code: 'UPDATE_DOWNLOAD_UNTRUSTED',
      );
    }
    return uri;
  }

  Future<void> _discardResponse(HttpClientResponse response) async {
    try {
      final subscription = response.listen(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await subscription.cancel();
    } catch (_) {}
  }

  String _artifactExtension(Uri uri) {
    final path = uri.path.toLowerCase();
    for (final extension in const [
      '.tar.gz',
      '.tar.xz',
      '.tar.bz2',
      '.dmg',
      '.exe',
      '.zip',
      '.msi',
      '.apk',
    ]) {
      if (path.endsWith(extension)) return extension;
    }
    final segments = uri.pathSegments;
    final last = segments.isEmpty ? '' : segments.last;
    final dot = last.lastIndexOf('.');
    if (dot > 0 && dot < last.length - 1) {
      final candidate = last.substring(dot).toLowerCase();
      if (RegExp(r'^\.[a-z0-9]{1,10}$').hasMatch(candidate)) {
        return candidate;
      }
    }
    return '.bin';
  }
}
