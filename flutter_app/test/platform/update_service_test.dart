import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/platform/android_bridge.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/update_service.dart';

class _FakeFetcher implements UpdateFetcher {
  final List<({Uri uri, Duration timeout})> requests = [];
  Future<UpdateHttpResponse> Function(Uri uri, Duration timeout)? onFetch;
  int closeCalls = 0;

  @override
  Future<UpdateHttpResponse> fetch(Uri uri, {required Duration timeout}) {
    requests.add((uri: uri, timeout: timeout));
    final handler = onFetch;
    if (handler == null) {
      return Future<UpdateHttpResponse>.error(StateError('测试未配置更新响应'));
    }
    return handler(uri, timeout);
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

class _FakeDesktopBridge implements DesktopBridge {
  final List<String> openedUrls = [];
  Future<bool> Function(String url)? onOpenExternalUrl;
  int closeCalls = 0;

  @override
  Future<bool> openExternalUrl(String url) async {
    openedUrls.add(url);
    final handler = onOpenExternalUrl;
    return handler == null ? true : handler(url);
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAndroidBridge implements AndroidBridge {
  final List<String> downloadUrls = [];
  final List<AndroidDownloadStatus> statuses = [];
  int statusIndex = 0;
  int statusCalls = 0;
  int installCalls = 0;
  AndroidDownloadStatus downloadResult = const AndroidDownloadStatus(
    state: AndroidDownloadPhase.downloading,
  );
  Object? downloadError;
  Object? statusError;
  int statusErrorsRemaining = 0;
  AndroidInstallResult installResult = const AndroidInstallResult(
    state: AndroidInstallState.started,
  );
  Object? installError;

  @override
  Future<AndroidDownloadStatus> downloadApk(String url) async {
    downloadUrls.add(url);
    final error = downloadError;
    if (error != null) throw error;
    return downloadResult;
  }

  @override
  Future<AndroidDownloadStatus> downloadStatus() async {
    statusCalls++;
    if (statusErrorsRemaining > 0) {
      statusErrorsRemaining--;
      throw statusError ?? StateError('status failed');
    }
    final error = statusError;
    if (error != null) throw error;
    if (statuses.isEmpty) {
      return const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);
    }
    final index = statusIndex < statuses.length
        ? statusIndex++
        : statuses.length - 1;
    return statuses[index];
  }

  @override
  Future<AndroidInstallResult> installApk() async {
    installCalls++;
    final error = installError;
    if (error != null) throw error;
    return installResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

UpdateHttpResponse _jsonResponse(
  Map<String, Object?> body, {
  int statusCode = 200,
}) {
  return UpdateHttpResponse(
    statusCode: statusCode,
    bodyBytes: utf8.encode(jsonEncode(body)),
  );
}

Map<String, Object?> _manifest({
  String version = '1.2.0',
  String notes = '修复若干问题',
  Map<String, Object?>? platforms,
}) {
  return <String, Object?>{
    'version': version,
    'notes': notes,
    'platforms': platforms ?? const <String, Object?>{},
  };
}

UpdateService _makeService({
  UpdatePlatform platform = UpdatePlatform.macosArm64,
  required _FakeFetcher fetcher,
  String current = '1.0.0',
  Future<String> Function()? readCurrentVersion,
  _FakeDesktopBridge? desktopBridge,
  _FakeAndroidBridge? androidBridge,
  Duration requestTimeout = const Duration(seconds: 2),
  Duration androidPollInterval = const Duration(milliseconds: 1),
}) {
  return UpdateService(
    platform: platform,
    readCurrentVersion: readCurrentVersion ?? () async => current,
    fetcher: fetcher,
    desktopBridge: desktopBridge ?? _FakeDesktopBridge(),
    androidBridge: androidBridge ?? _FakeAndroidBridge(),
    requestTimeout: requestTimeout,
    androidPollInterval: androidPollInterval,
  );
}

void main() {
  group('cmpVersion 严格弱序 SemVer 比较', () {
    test('合法语法、前缀、缺省段与 build 元数据', () {
      expect(cmpVersion('1.2.3', '1.2.3'), 0);
      expect(cmpVersion('v1.2.3', 'V1.2.3'), 0);
      expect(cmpVersion('1', '1.0.0'), 0);
      expect(cmpVersion('1.2', '1.2.0'), 0);
      expect(cmpVersion('1.2.3+build.1', '1.2.3+build.2'), 0);
      expect(cmpVersion('1.2.3-alpha+build.1', '1.2.3-alpha+other'), 0);
      expect(cmpVersion('01.02.03', '1.2.3'), 0);
      expect(cmpVersion('1.2.3', '1.2.4'), lessThan(0));
      expect(cmpVersion('v2.0', '1.9.9'), greaterThan(0));
    });

    test('正式版高于同核心号预发布版，预发布段按语义比较', () {
      expect(cmpVersion('1.0.0', '1.0.0-rc.1'), greaterThan(0));
      expect(cmpVersion('1.0.0-alpha', '1.0.0'), lessThan(0));
      const ordered = [
        '1.0.0-alpha',
        '1.0.0-alpha.1',
        '1.0.0-alpha.beta',
        '1.0.0-beta',
        '1.0.0-beta.2',
        '1.0.0-beta.11',
        '1.0.0-rc.1',
        '1.0.0',
      ];
      for (var i = 0; i < ordered.length; i++) {
        for (var j = 0; j < ordered.length; j++) {
          final result = cmpVersion(ordered[i], ordered[j]);
          if (i == j) {
            expect(result, 0);
          } else if (i < j) {
            expect(result, lessThan(0));
          } else {
            expect(result, greaterThan(0));
          }
        }
      }
    });

    test('数字段使用 BigInt 数值比较且前导零等价，数字段小于含非数字段', () {
      expect(cmpVersion('1.0.0-01', '1.0.0-1'), 0);
      expect(
        cmpVersion(
          '1.0.0-999999999999999999999999999999',
          '1.0.0-999999999999999999999999999998',
        ),
        greaterThan(0),
      );
      expect(cmpVersion('1.0.0-1', '1.0.0-alpha'), lessThan(0));
      expect(cmpVersion('1.0.0-alpha', '1.0.0-1'), greaterThan(0));
      expect(cmpVersion('1.0.0-a', '1.0.0-b'), lessThan(0));
      expect(cmpVersion('1.0.0-alpha', '1.0.0-alpha.1'), lessThan(0));
    });

    test('满足自反、反对称、传递与等价传递', () {
      const versions = [
        '0.0.1',
        '1.0.0-01',
        '1.0.0-1',
        '1.0.0-alpha',
        '1.0.0-alpha.1',
        '1.0.0-beta',
        '1.0.0',
        'v1.0.0+build',
        '1.0.1',
        '2.0.0-rc.1',
        '2.0.0',
      ];
      for (final a in versions) {
        expect(cmpVersion(a, a), 0);
        for (final b in versions) {
          final ab = cmpVersion(a, b);
          final ba = cmpVersion(b, a);
          expect(ab, ba == 0 ? 0 : -ba);
          for (final c in versions) {
            final bc = cmpVersion(b, c);
            final ac = cmpVersion(a, c);
            if (ab <= 0 && bc <= 0) expect(ac, lessThanOrEqualTo(0));
            if (ab == 0 && bc == 0) expect(ac, 0);
          }
        }
      }
    });

    test('非法格式抛出 FormatException，绝不静默补 0', () {
      for (final invalid in const [
        '',
        '   ',
        'v',
        'V',
        'foo',
        '1.2.x',
        '1.2.3.4',
        '-1.2.3',
        '1..2',
        '1.2.',
        '1.2.3-',
        '1.2.3+',
        '1.2.3-alpha..1',
        '1.2.3-alpha_1',
        '1.2.3+build_1',
        'vv1.2.3',
      ]) {
        expect(
          () => cmpVersion(invalid, '1.0.0'),
          throwsA(isA<FormatException>()),
          reason: invalid,
        );
      }
    });
  });

  group('UpdateService 检查更新', () {
    test('桌面端成功检查、版本规范化、提示与关闭提示', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(fetcher: fetcher, current: '1.0.0');
      var notifications = 0;
      service.addListener(() => notifications++);
      fetcher.onFetch = (uri, timeout) async {
        expect(
          uri.toString(),
          'https://github.com/Delture/slim-music/releases/latest/download/latest.json',
        );
        expect(timeout, greaterThan(Duration.zero));
        return _jsonResponse(
          _manifest(
            version: 'v1.2.0',
            notes: '新增歌词滚动',
            platforms: {
              'darwin-aarch64': {
                'url': 'https://github.com/Delture/slim-music/releases/download/v1.2.0/SlimMusic_aarch64.app.tar.gz',
              },
            },
          ),
        );
      };

      expect(await service.checkUpdate(), isTrue);
      expect(service.currentVersion, '1.0.0');
      expect(service.latestVersion, '1.2.0');
      expect(service.releaseNotes, '新增歌词滚动');
      expect(
        service.downloadUrl,
        'https://github.com/Delture/slim-music/releases/download/v1.2.0/SlimMusic_aarch64.app.tar.gz',
      );
      expect(
        service.releasePageUrl,
        'https://github.com/Delture/slim-music/releases/tag/v1.2.0',
      );
      expect(service.available, isTrue);
      expect(service.prompt, isTrue);
      expect(service.checking, isFalse);
      expect(service.error, '');
      expect(notifications, greaterThan(0));

      service.dismissPrompt();
      expect(service.prompt, isFalse);
      expect(service.available, isTrue);

      // 已发起过检查后，静默检查直接返回且不覆盖状态。
      final callsBefore = fetcher.requests.length;
      expect(await service.checkUpdate(silent: true), isTrue);
      expect(fetcher.requests.length, callsBefore);
      expect(service.prompt, isFalse);

      service.dispose();
      expect(fetcher.closeCalls, 1);
    });

    test('无新版本、预发布比较与 Android 固定 APK 地址', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(
        platform: UpdatePlatform.androidArm64,
        fetcher: fetcher,
        current: '2.0.0-dev.1',
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(version: '2.0.0-dev.1', notes: ''));
      expect(await service.checkUpdate(), isFalse);
      expect(service.available, isFalse);
      expect(service.prompt, isFalse);
      expect(service.latestVersion, '2.0.0-dev.1');
      expect(
        service.releasePageUrl,
        'https://github.com/Delture/slim-music/releases/tag/v2.0.0-dev.1',
      );
      expect(
        service.downloadUrl,
        'https://github.com/Delture/slim-music/releases/download/v2.0.0-dev.1/SlimMusic_2.0.0-dev.1_android_arm64.apk',
      );

      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(version: '2.0.0'));
      expect(await service.checkUpdate(), isTrue);
      expect(service.available, isTrue);
      expect(
        service.downloadUrl,
        'https://github.com/Delture/slim-music/releases/download/v2.0.0/SlimMusic_2.0.0_android_arm64.apk',
      );
      service.dispose();
    });

    test('macOS/Windows 资产按顺序回退并校验受信任 URL', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64-app': {
              'url': 'https://objects.githubusercontent.com/app.tar.gz',
            },
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(
        service.downloadUrl,
        'https://objects.githubusercontent.com/app.tar.gz',
      );

      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64': {
              'url': 'https://github.com/Delture/slim-music/a.tar.gz',
            },
            'darwin-aarch64-app': {
              'url': 'https://github.com/Delture/slim-music/b.tar.gz',
            },
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(
        service.downloadUrl,
        'https://github.com/Delture/slim-music/a.tar.gz',
      );
      service.dispose();

      final windows = _makeService(
        platform: UpdatePlatform.windowsX64,
        fetcher: fetcher,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'windows-x86_64-nsis': {
              'url': 'https://github.com/Delture/slim-music/setup.exe',
            },
          },
        ),
      );
      expect(await windows.checkUpdate(), isTrue);
      expect(
        windows.downloadUrl,
        'https://github.com/Delture/slim-music/setup.exe',
      );
      windows.dispose();
    });

    test('桌面资产 URL 白名单拒绝不安全地址但保留 available 与发布页', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
      );
      for (final invalidUrl in const [
        'http://github.com/a.tar.gz',
        'https://user:pass@github.com/a.tar.gz',
        'https://github.com:8443/a.tar.gz',
        'https://github.com./a.tar.gz',
        'https://github.com.evil.com/a.tar.gz',
        'https://evil-github.com/a.tar.gz',
        'https://githubusercontent.com/a.tar.gz',
        'https://evil.com/a.tar.gz',
        'not a url',
      ]) {
        fetcher.onFetch = (uri, timeout) async => _jsonResponse(
          _manifest(
            platforms: {
              'darwin-aarch64': {'url': invalidUrl},
            },
          ),
        );
        expect(await service.checkUpdate(), isTrue, reason: invalidUrl);
        expect(service.available, isTrue, reason: invalidUrl);
        expect(service.downloadUrl, '', reason: invalidUrl);
        expect(
          service.releasePageUrl,
          'https://github.com/Delture/slim-music/releases/tag/v1.2.0',
          reason: invalidUrl,
        );
      }

      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64': {'url': 'https://GITHUB.COM:443/a.tar.gz'},
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(service.downloadUrl, 'https://GITHUB.COM:443/a.tar.gz');
      service.dispose();
    });

    test('手动跟随最多 5 次 HTTPS 绝对重定向并防循环', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(
        fetcher: fetcher,
        requestTimeout: const Duration(seconds: 2),
      );
      var hop = 0;
      fetcher.onFetch = (uri, timeout) async {
        hop++;
        if (hop <= 2) {
          return UpdateHttpResponse(
            statusCode: 302,
            location: 'https://cdn.example.com/hop$hop.json',
          );
        }
        return _jsonResponse(_manifest());
      };
      expect(await service.checkUpdate(), isTrue);
      expect(fetcher.requests, hasLength(3));
      expect(
        fetcher.requests[1].uri.toString(),
        'https://cdn.example.com/hop1.json',
      );
      expect(
        fetcher.requests[2].uri.toString(),
        'https://cdn.example.com/hop2.json',
      );

      // 5 次重定向允许；第 6 次失败。
      fetcher.requests.clear();
      var redirects = 0;
      fetcher.onFetch = (uri, timeout) async {
        redirects++;
        if (redirects <= 5) {
          return UpdateHttpResponse(
            statusCode: 301,
            location: 'https://cdn.example.com/r$redirects',
          );
        }
        return _jsonResponse(_manifest());
      };
      expect(await service.checkUpdate(), isTrue);
      expect(fetcher.requests, hasLength(6));

      fetcher.requests.clear();
      redirects = 0;
      fetcher.onFetch = (uri, timeout) async {
        redirects++;
        return UpdateHttpResponse(
          statusCode: 302,
          location: 'https://cdn.example.com/r$redirects',
        );
      };
      expect(await service.checkUpdate(), isTrue);
      expect(fetcher.requests, hasLength(6));
      expect(service.error, isNotEmpty);

      // 相对协议、HTTP 降级、缺少地址、循环均拒绝，且保留上次 available 状态。
      for (final location in const [
        '/relative.json',
        'http://github.com/a.json',
        '',
        'https://github.com/Delture/slim-music/releases/latest/download/latest.json',
      ]) {
        fetcher.requests.clear();
        fetcher.onFetch = (uri, timeout) async =>
            UpdateHttpResponse(statusCode: 302, location: location);
        expect(await service.checkUpdate(), isTrue, reason: location);
        expect(service.error, isNotEmpty, reason: location);
      }
      service.dispose();
    });

    test('并发检查复用 inflight Future，下载中不发起检查', () async {
      final fetcher = _FakeFetcher();
      final desktop = _FakeDesktopBridge();
      final service = _makeService(fetcher: fetcher, desktopBridge: desktop);
      final gate = Completer<UpdateHttpResponse>();
      fetcher.onFetch = (uri, timeout) => gate.future;

      final first = service.checkUpdate();
      final second = service.checkUpdate(silent: true);
      await Future<void>.delayed(Duration.zero);
      expect(identical(first, second), isTrue);
      expect(service.checking, isTrue);
      expect(fetcher.requests, hasLength(1));
      gate.complete(_jsonResponse(_manifest()));
      expect(await first, isTrue);
      expect(await second, isTrue);
      expect(service.checking, isFalse);

      final openGate = Completer<bool>();
      desktop.onOpenExternalUrl = (_) => openGate.future;
      final installFuture = service.installUpdate();
      await Future<void>.delayed(Duration.zero);
      expect(service.downloading, isTrue);
      final callsBefore = fetcher.requests.length;
      expect(await service.checkUpdate(), isTrue);
      expect(fetcher.requests.length, callsBefore);
      openGate.complete(true);
      await installFuture;
      expect(service.downloading, isFalse);
      service.dispose();
    });

    test('失败保留上次成功状态，非静默写 error，静默不覆盖', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(fetcher: fetcher);
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          notes: '上次说明',
          platforms: {
            'darwin-aarch64': {
              'url': 'https://github.com/Delture/slim-music/a.tar.gz',
            },
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(service.available, isTrue);
      expect(service.prompt, isTrue);

      fetcher.onFetch = (uri, timeout) async =>
          UpdateHttpResponse(statusCode: 500, bodyBytes: utf8.encode('boom'));
      expect(await service.checkUpdate(), isTrue);
      final errorText = service.error;
      expect(errorText, isNotEmpty);
      expect(service.latestVersion, '1.2.0');
      expect(service.releaseNotes, '上次说明');
      expect(service.releasePageUrl, contains('/releases/tag/v1.2.0'));
      expect(service.prompt, isTrue);

      // 已启动过检查后的静默调用直接返回，不覆盖错误。
      final before = fetcher.requests.length;
      expect(await service.checkUpdate(silent: true), isTrue);
      expect(fetcher.requests.length, before);
      expect(service.error, errorText);

      // 新一次非静默检查开始时清空旧错误，失败后写入新错误并保留旧状态。
      final gate = Completer<UpdateHttpResponse>();
      fetcher.onFetch = (uri, timeout) => gate.future;
      final pending = service.checkUpdate();
      await Future<void>.delayed(Duration.zero);
      expect(service.error, '');
      gate.completeError(const SocketException('offline'));
      expect(await pending, isTrue);
      expect(service.error, isNotEmpty);
      expect(service.latestVersion, '1.2.0');
      expect(service.available, isTrue);

      // 无效 JSON 与无效版本号同样失败并保留状态。
      for (final response in [
        const UpdateHttpResponse(statusCode: 200, bodyBytes: [123, 125]),
        _jsonResponse(_manifest(version: '1.2.x')),
      ]) {
        fetcher.onFetch = (uri, timeout) async => response;
        expect(await service.checkUpdate(), isTrue);
        expect(service.error, isNotEmpty);
        expect(service.latestVersion, '1.2.0');
        expect(service.available, isTrue);
      }
      service.dispose();
    });

    test('首次静默检查失败不写入 error，总超时保护生效', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(
        fetcher: fetcher,
        requestTimeout: const Duration(milliseconds: 30),
      );
      fetcher.onFetch = (uri, timeout) =>
          Completer<UpdateHttpResponse>().future;
      expect(await service.checkUpdate(silent: true), isFalse);
      expect(service.error, '');
      expect(service.checking, isFalse);

      final started = DateTime.now();
      expect(await service.checkUpdate(), isFalse);
      expect(DateTime.now().difference(started).inMilliseconds, lessThan(1000));
      expect(service.error, contains('超时'));
      service.dispose();
    });

    test('dispose 关闭 fetcher 并阻止迟到检查结果修改状态与通知', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(fetcher: fetcher);
      final gate = Completer<UpdateHttpResponse>();
      fetcher.onFetch = (uri, timeout) => gate.future;
      var notifications = 0;
      service.addListener(() => notifications++);
      final pending = service.checkUpdate();
      await Future<void>.delayed(Duration.zero);
      final beforeDispose = notifications;
      service.dispose();
      service.dispose();
      expect(fetcher.closeCalls, 1);
      gate.complete(_jsonResponse(_manifest()));
      await pending;
      expect(notifications, beforeDispose);
      expect(service.latestVersion, '');
      expect(service.available, isFalse);
    });
  });

  group('UpdateService 安装更新', () {
    test('桌面端优先打开下载链接，失败时回退发布页并记录错误', () async {
      final fetcher = _FakeFetcher();
      final desktop = _FakeDesktopBridge();
      final service = _makeService(fetcher: fetcher, desktopBridge: desktop);
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64': {
              'url':
                  'https://github.com/Delture/slim-music/SlimMusic.app.tar.gz',
            },
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      await service.installUpdate();
      expect(desktop.openedUrls, [
        'https://github.com/Delture/slim-music/SlimMusic.app.tar.gz',
      ]);
      expect(service.error, '');
      expect(service.downloading, isFalse);

      // 资产不可信时 downloadUrl 为空，安装回退到发布页。
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64': {'url': 'http://evil.com/a.tar.gz'},
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(service.downloadUrl, '');
      desktop.onOpenExternalUrl = (_) async => true;
      await service.installUpdate();
      expect(
        desktop.openedUrls.last,
        'https://github.com/Delture/slim-music/releases/tag/v1.2.0',
      );
      expect(service.error, '');

      desktop.onOpenExternalUrl = (_) async => false;
      await service.installUpdate();
      expect(service.error, isNotEmpty);
      expect(service.error, contains('打开'));
      expect(service.downloading, isFalse);

      desktop.onOpenExternalUrl = (_) =>
          Future<bool>.error(StateError('bridge failed'));
      await service.installUpdate();
      expect(service.error, isNotEmpty);
      expect(service.downloading, isFalse);
      service.dispose();
    });

    test('Android 下载轮询、进度计算与 permissionRequired 提示', () async {
      final fetcher = _FakeFetcher();
      final android = _FakeAndroidBridge();
      final service = _makeService(
        platform: UpdatePlatform.androidArm64,
        fetcher: fetcher,
        androidBridge: android,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(_manifest());
      expect(await service.checkUpdate(), isTrue);

      android.downloadResult = const AndroidDownloadStatus(
        state: AndroidDownloadPhase.downloading,
        received: 10,
        total: 100,
      );
      android.statuses.addAll(const [
        AndroidDownloadStatus(
          state: AndroidDownloadPhase.downloading,
          received: 50,
          total: 100,
        ),
        AndroidDownloadStatus(
          state: AndroidDownloadPhase.done,
          received: 100,
          total: 100,
        ),
      ]);
      android.installResult = const AndroidInstallResult(
        state: AndroidInstallState.permissionRequired,
        message: '请允许安装未知应用',
      );

      await service.installUpdate();
      expect(android.downloadUrls, [
        'https://github.com/Delture/slim-music/releases/download/v1.2.0/SlimMusic_1.2.0_android_arm64.apk',
      ]);
      expect(android.installCalls, 1);
      expect(service.progress, 1);
      expect(service.installMessage, '请允许安装未知应用');
      expect(service.error, '');
      expect(service.downloading, isFalse);

      // started 记录提示；未知总长进度为 -1。
      android.statuses
        ..clear()
        ..addAll(const [
          AndroidDownloadStatus(
            state: AndroidDownloadPhase.downloading,
            received: 5,
            total: 0,
          ),
          AndroidDownloadStatus(state: AndroidDownloadPhase.done),
        ]);
      android.installResult = const AndroidInstallResult(
        state: AndroidInstallState.started,
      );
      await service.installUpdate();
      expect(service.installMessage, isNotEmpty);
      expect(service.error, '');
      expect(service.downloading, isFalse);

      // 总长未知时进度显示 -1。
      android.downloadResult = const AndroidDownloadStatus(
        state: AndroidDownloadPhase.downloading,
      );
      android.statuses
        ..clear()
        ..addAll(const [
          AndroidDownloadStatus(
            state: AndroidDownloadPhase.downloading,
            received: 5,
            total: 0,
          ),
          AndroidDownloadStatus(state: AndroidDownloadPhase.done),
        ]);
      final progressValues = <double>[];
      service.addListener(() => progressValues.add(service.progress));
      await service.installUpdate();
      expect(progressValues, contains(-1));
      service.dispose();
    });

    test('Android permissionRequired 提示在再次 checkUpdate 成功后清空', () async {
      final fetcher = _FakeFetcher();
      final android = _FakeAndroidBridge();
      final service = _makeService(
        platform: UpdatePlatform.androidArm64,
        fetcher: fetcher,
        androidBridge: android,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(_manifest());
      expect(await service.checkUpdate(), isTrue);

      android.downloadResult = const AndroidDownloadStatus(
        state: AndroidDownloadPhase.done,
      );
      android.installResult = const AndroidInstallResult(
        state: AndroidInstallState.permissionRequired,
        message: '请允许安装未知应用',
      );
      await service.installUpdate();
      expect(service.installMessage, '请允许安装未知应用');

      expect(await service.checkUpdate(), isTrue);
      expect(service.installMessage, '');
      service.dispose();
    });

    test('Android 错误状态、missing/failed 与连续异常/空闲超时保护', () async {
      final fetcher = _FakeFetcher();
      final android = _FakeAndroidBridge();
      final service = _makeService(
        platform: UpdatePlatform.androidArm64,
        fetcher: fetcher,
        androidBridge: android,
        androidPollInterval: const Duration(milliseconds: 1),
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(_manifest());
      expect(await service.checkUpdate(), isTrue);

      // downloadApk 直接错误。
      android.downloadResult = const AndroidDownloadStatus(
        state: AndroidDownloadPhase.error,
        error: '网络中断',
      );
      await service.installUpdate();
      expect(service.error, '网络中断');
      expect(service.downloading, isFalse);
      expect(android.statusCalls, 0);

      // 轮询 error 状态。
      android.downloadResult = const AndroidDownloadStatus(
        state: AndroidDownloadPhase.downloading,
      );
      android.statuses
        ..clear()
        ..add(
          const AndroidDownloadStatus(
            state: AndroidDownloadPhase.error,
            error: '校验失败',
          ),
        );
      await service.installUpdate();
      expect(service.error, '校验失败');
      expect(android.installCalls, 0);

      // 连续异常在阈值内可恢复。
      android.statusErrorsRemaining = 2;
      android.statuses
        ..clear()
        ..add(const AndroidDownloadStatus(state: AndroidDownloadPhase.done));
      android.installResult = const AndroidInstallResult(
        state: AndroidInstallState.started,
      );
      await service.installUpdate();
      expect(service.error, '');
      expect(android.installCalls, 1);
      expect(service.installMessage, isNotEmpty);

      // 连续异常超上限终止。
      android.statusErrorsRemaining = 100;
      android.installCalls = 0;
      await service.installUpdate();
      expect(service.error, contains('连续'));
      expect(android.installCalls, 0);
      expect(service.downloading, isFalse);

      // 空闲超时终止。
      android.statusErrorsRemaining = 0;
      android.statuses.clear();
      await service.installUpdate();
      expect(service.error, contains('无进展'));
      expect(service.downloading, isFalse);

      // missing / failed 记录 error。
      for (final installState in [
        AndroidInstallState.missing,
        AndroidInstallState.failed,
      ]) {
        android.statuses
          ..clear()
          ..add(const AndroidDownloadStatus(state: AndroidDownloadPhase.done));
        android.installResult = AndroidInstallResult(
          state: installState,
          message: installState == AndroidInstallState.missing
              ? '安装包缺失'
              : '签名不一致',
        );
        await service.installUpdate();
        expect(service.error, isNotEmpty);
        expect(service.installMessage, '');
        expect(service.downloading, isFalse);
      }
      service.dispose();
    });

    test('dispose 取消 Android 轮询，不再调用安装且不通知', () async {
      final fetcher = _FakeFetcher();
      final android = _FakeAndroidBridge();
      final service = _makeService(
        platform: UpdatePlatform.androidArm64,
        fetcher: fetcher,
        androidBridge: android,
        androidPollInterval: const Duration(milliseconds: 50),
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(_manifest());
      expect(await service.checkUpdate(), isTrue);
      android.downloadResult = const AndroidDownloadStatus(
        state: AndroidDownloadPhase.downloading,
      );
      android.statuses.add(
        const AndroidDownloadStatus(state: AndroidDownloadPhase.done),
      );
      var notifications = 0;
      service.addListener(() => notifications++);
      final future = service.installUpdate();
      await Future<void>.delayed(Duration.zero);
      final before = notifications;
      service.dispose();
      await future;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(android.installCalls, 0);
      expect(notifications, before);
      expect(fetcher.closeCalls, 1);
    });
  });

  group('HttpUpdateFetcher 生产抓取器', () {
    test('不自动跟随重定向、响应体超 512 KiB 立即失败、close 后拒绝请求', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        try {
          if (request.uri.path == '/redirect') {
            request.response.statusCode = HttpStatus.found;
            request.response.headers.set(
              HttpHeaders.locationHeader,
              'http://127.0.0.1:${server.port}/target',
            );
            await request.response.close();
          } else if (request.uri.path == '/target') {
            request.response.write('ok');
            await request.response.close();
          } else if (request.uri.path == '/big') {
            final chunk = List<int>.filled(16 * 1024, 65);
            for (var i = 0; i < 33; i++) {
              request.response.add(chunk);
            }
            await request.response.close();
          } else {
            request.response.statusCode = HttpStatus.notFound;
            await request.response.close();
          }
        } catch (_) {
          // 客户端中止大响应时连接关闭错误忽略。
        }
      });

      final fetcher = HttpUpdateFetcher();
      final redirect = await fetcher.fetch(
        Uri.parse('http://127.0.0.1:${server.port}/redirect'),
        timeout: const Duration(seconds: 2),
      );
      expect(redirect.statusCode, 302);
      expect(redirect.location, 'http://127.0.0.1:${server.port}/target');

      await expectLater(
        fetcher.fetch(
          Uri.parse('http://127.0.0.1:${server.port}/big'),
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<HttpException>()),
      );

      await fetcher.close();
      await expectLater(
        fetcher.fetch(
          Uri.parse('http://127.0.0.1:${server.port}/target'),
          timeout: const Duration(seconds: 2),
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
