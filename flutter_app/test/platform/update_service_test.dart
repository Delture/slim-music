// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/platform/android_bridge.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/desktop_update_installer.dart';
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
  int quitCalls = 0;

  @override
  Future<bool> openExternalUrl(String url) async {
    openedUrls.add(url);
    final handler = onOpenExternalUrl;
    return handler == null ? true : handler(url);
  }

  @override
  Future<void> quitApp() async {
    quitCalls++;
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDesktopUpdateInstaller implements DesktopUpdateInstaller {
  DesktopUpdatePreflight preflightResult = const DesktopUpdatePreflight(
    ok: true,
    code: 'OK',
    message: '当前为受管安装，可执行应用内更新',
  );
  DesktopUpdateInstallResult installResult = const DesktopUpdateInstallResult(
    ok: true,
    quitNow: true,
    code: 'WINDOWS_INSTALLER_STARTED',
    message: '更新安装程序已启动',
  );
  Object? preflightError;
  Object? installError;
  Future<DesktopUpdatePreflight> Function()? onPreflight;
  Future<DesktopUpdateInstallResult> Function()? onInstall;
  int preflightCalls = 0;
  int installCalls = 0;
  int quitCalls = 0;
  final List<({String artifactPath, String signature, String expectedVersion})>
  installs = [];

  @override
  Future<DesktopUpdatePreflight> preflight() async {
    preflightCalls++;
    final handler = onPreflight;
    if (handler != null) return handler();
    final error = preflightError;
    if (error != null) throw error;
    return preflightResult;
  }

  @override
  Future<DesktopUpdateInstallResult> install({
    required String artifactPath,
    required String signature,
    required String expectedVersion,
  }) async {
    installCalls++;
    installs.add((
      artifactPath: artifactPath,
      signature: signature,
      expectedVersion: expectedVersion,
    ));
    final handler = onInstall;
    if (handler != null) return handler();
    final error = installError;
    if (error != null) throw error;
    return installResult;
  }

  @override
  Future<void> quitForUpdate() async {
    quitCalls++;
  }
}

class _FakeArtifactDownloader implements UpdateArtifactDownloader {
  final List<Uri> requestedUrls = [];
  Future<String> Function(
    Uri url,
    UpdateDownloadCancelToken cancelToken,
    UpdateDownloadProgressCallback onProgress,
  )?
  onDownload;

  @override
  Future<String> download({
    required Uri url,
    required UpdateDownloadCancelToken cancelToken,
    required UpdateDownloadProgressCallback onProgress,
    int maxBytes = defaultUpdateDownloadMaxBytes,
  }) {
    requestedUrls.add(url);
    final handler = onDownload;
    if (handler == null) {
      return Future<String>.error(const UpdateDownloadException('测试未配置下载响应'));
    }
    return handler(url, cancelToken, onProgress);
  }
}

class _FakeHttpHeaders implements HttpHeaders {
  _FakeHttpHeaders([Map<String, List<String>>? values])
    : _values = values ?? const <String, List<String>>{};

  final Map<String, List<String>> _values;

  @override
  String? value(String name) {
    final values = _values[name.toLowerCase()];
    return values == null || values.isEmpty ? null : values.first;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _FakeHttpClientResponse({
    required this.statusCode,
    this.contentLength = -1,
    this.location,
    List<int> body = const <int>[],
    this.stream,
  }) : _body = body;

  @override
  final int statusCode;

  @override
  final int contentLength;

  final String? location;
  final List<int> _body;
  final Stream<List<int>>? stream;

  @override
  HttpHeaders get headers => _FakeHttpHeaders({
    if (location != null) HttpHeaders.locationHeader: [location!],
  });

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final source = stream ?? Stream<List<int>>.fromIterable([_body]);
    return source.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this._onClose);

  final Future<HttpClientResponse> Function() _onClose;

  @override
  bool followRedirects = true;

  bool aborted = false;

  @override
  Future<HttpClientResponse> close() => _onClose();

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    aborted = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.handler);

  final Future<HttpClientResponse> Function(
    Uri url,
    _FakeHttpClientRequest request,
  )
  handler;
  final List<Uri> requestedUrls = [];
  final List<_FakeHttpClientRequest> requests = [];

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requestedUrls.add(url);
    late final _FakeHttpClientRequest request;
    request = _FakeHttpClientRequest(() => handler(url, request));
    requests.add(request);
    return request;
  }

  @override
  void close({bool force = false}) {}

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

const String _macAppUrl =
    'https://github.com/Delture/slim-music/releases/download/v1.2.0/SlimMusic_1.2.0_aarch64.app.tar.gz';
const String _macDmgUrl =
    'https://github.com/Delture/slim-music/releases/download/v1.2.0/SlimMusic_1.2.0_aarch64.dmg';
const String _winSetupUrl =
    'https://github.com/Delture/slim-music/releases/download/v1.2.0/SlimMusic_1.2.0_x64-setup.exe';
const String _releasePageV120 =
    'https://github.com/Delture/slim-music/releases/tag/v1.2.0';

Future<String> _createDownloadedArtifact(String fileName) async {
  final directory = await Directory.systemTemp.createTemp('slimmusic-dl-');
  final file = File('${directory.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(const [1, 2, 3, 4]);
  return file.path;
}

Map<String, Object?> _signedMacPlatforms({
  String appUrl = _macAppUrl,
  String signature = '  MAC_SIGNATURE  ',
  String dmgUrl = _macDmgUrl,
}) {
  return <String, Object?>{
    'darwin-aarch64': {'url': dmgUrl},
    'darwin-aarch64-app': {'url': appUrl, 'signature': signature},
  };
}

Map<String, Object?> _signedWindowsPlatforms({
  String setupUrl = _winSetupUrl,
  String signature = '  WIN_SIGNATURE  ',
  String fallbackUrl = _winSetupUrl,
}) {
  return <String, Object?>{
    'windows-x86_64': {'url': fallbackUrl, 'signature': signature},
    'windows-x86_64-nsis': {'url': setupUrl, 'signature': signature},
  };
}

UpdateService _makeService({
  UpdatePlatform platform = UpdatePlatform.macosArm64,
  required _FakeFetcher fetcher,
  String current = '1.0.0',
  Future<String> Function()? readCurrentVersion,
  _FakeDesktopBridge? desktopBridge,
  _FakeAndroidBridge? androidBridge,
  DesktopUpdateInstaller? desktopInstaller,
  UpdateArtifactDownloader? artifactDownloader,
  Future<void> Function()? onBeforeDesktopInstall,
  Duration requestTimeout = const Duration(seconds: 2),
  Duration androidPollInterval = const Duration(milliseconds: 1),
}) {
  return UpdateService(
    platform: platform,
    readCurrentVersion: readCurrentVersion ?? () async => current,
    fetcher: fetcher,
    desktopBridge: desktopBridge ?? _FakeDesktopBridge(),
    androidBridge: androidBridge ?? _FakeAndroidBridge(),
    desktopInstaller: desktopInstaller,
    artifactDownloader: artifactDownloader,
    onBeforeDesktopInstall: onBeforeDesktopInstall,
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

    test('macOS/Windows 应用内条目与手动回退链接按契约解析并校验受信任 URL', () async {
      final fetcher = _FakeFetcher();
      final service = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64': {
              'url': 'https://github.com/Delture/slim-music/SlimMusic_1.2.0_aarch64.dmg',
            },
            'darwin-aarch64-app': {
              'url': 'https://objects.githubusercontent.com/app.tar.gz',
              'signature': '  MAC_SIG  ',
            },
          },
        ),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(
        service.downloadUrl,
        'https://objects.githubusercontent.com/app.tar.gz',
      );
      expect(service.fallbackUrl, '');

      // 应用内条目缺签名时，downloadUrl 回退到 darwin-aarch64 的 DMG。
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'darwin-aarch64': {
              'url': 'https://github.com/Delture/slim-music/a.tar.gz',
            },
            'darwin-aarch64-app': {
              'url': 'https://github.com/Delture/slim-music/b.tar.gz',
              'signature': '   ',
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
              'signature': 'WIN_SIG',
            },
          },
        ),
      );
      expect(await windows.checkUpdate(), isTrue);
      expect(
        windows.downloadUrl,
        'https://github.com/Delture/slim-music/setup.exe',
      );

      // Windows 应用内条目缺签名时回退到 windows-x86_64。
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: {
            'windows-x86_64': {
              'url': 'https://github.com/Delture/slim-music/fallback-setup.exe',
            },
            'windows-x86_64-nsis': {
              'url': 'https://github.com/Delture/slim-music/setup.exe',
            },
          },
        ),
      );
      expect(await windows.checkUpdate(), isTrue);
      expect(
        windows.downloadUrl,
        'https://github.com/Delture/slim-music/fallback-setup.exe',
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
        expect(
          service.downloadUrl,
          'https://github.com/Delture/slim-music/releases/tag/v1.2.0',
          reason: invalidUrl,
        );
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
      expect(
        service.downloadUrl,
        'https://github.com/Delture/slim-music/releases/tag/v1.2.0',
      );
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

  group('UpdateService 桌面端应用内更新', () {
    test('macOS/Windows 签名条目与回退键选择符合清单契约', () async {
      final fetcher = _FakeFetcher();
      final mac = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedMacPlatforms()));
      expect(await mac.checkUpdate(), isTrue);
      expect(mac.downloadUrl, _macAppUrl);
      expect(mac.fallbackUrl, '');
      mac.dispose();

      final windows = _makeService(
        platform: UpdatePlatform.windowsX64,
        fetcher: fetcher,
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedWindowsPlatforms()));
      expect(await windows.checkUpdate(), isTrue);
      expect(windows.downloadUrl, _winSetupUrl);
      expect(windows.fallbackUrl, '');
      windows.dispose();
    });

    test('缺签名或资产地址不可信时直接拒绝且不预检不下载', () async {
      final fetcher = _FakeFetcher();
      final installer = _FakeDesktopUpdateInstaller();
      final downloader = _FakeArtifactDownloader();
      final service = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
        desktopInstaller: installer,
        artifactDownloader: downloader,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(platforms: _signedMacPlatforms(signature: '   ')),
      );
      expect(await service.checkUpdate(), isTrue);
      expect(service.downloadUrl, _macDmgUrl);
      await service.installUpdate();
      expect(installer.preflightCalls, 0);
      expect(installer.installCalls, 0);
      expect(downloader.requestedUrls, isEmpty);
      expect(service.lastErrorCode, 'UPDATE_SIGNATURE_MISSING');
      expect(service.error, '此版本未提供更新签名，无法应用内更新，请手动下载');
      expect(service.fallbackUrl, _releasePageV120);
      expect(service.fallbackLabel, '打开发布页');
      expect(service.downloading, isFalse);
      service.dispose();

      final untrustedInstaller = _FakeDesktopUpdateInstaller();
      final untrustedDownloader = _FakeArtifactDownloader();
      final untrusted = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
        desktopInstaller: untrustedInstaller,
        artifactDownloader: untrustedDownloader,
      );
      fetcher.onFetch = (uri, timeout) async => _jsonResponse(
        _manifest(
          platforms: _signedMacPlatforms(appUrl: 'http://evil.com/app.tar.gz'),
        ),
      );
      expect(await untrusted.checkUpdate(), isTrue);
      expect(untrusted.downloadUrl, _macDmgUrl);
      await untrusted.installUpdate();
      expect(untrustedInstaller.preflightCalls, 0);
      expect(untrustedDownloader.requestedUrls, isEmpty);
      expect(untrusted.lastErrorCode, 'UPDATE_ASSET_URL_UNTRUSTED');
      expect(untrusted.error, '更新下载地址不受信任，请前往发布页手动下载');
      expect(untrusted.fallbackUrl, _releasePageV120);
      expect(untrusted.fallbackLabel, '打开发布页');
      untrusted.dispose();
    });

    test('预检失败不下载并按平台错误码生成回退链接与标签', () async {
      final fetcher = _FakeFetcher();
      final windowsBridge = _FakeDesktopBridge();
      final windowsInstaller = _FakeDesktopUpdateInstaller()
        ..preflightResult = const DesktopUpdatePreflight(
          ok: false,
          code: 'WINDOWS_PORTABLE',
          message: '当前为便携版或安装目录未登记，无法执行应用内自动更新',
        );
      final windowsDownloader = _FakeArtifactDownloader();
      final windows = _makeService(
        platform: UpdatePlatform.windowsX64,
        fetcher: fetcher,
        desktopBridge: windowsBridge,
        desktopInstaller: windowsInstaller,
        artifactDownloader: windowsDownloader,
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedWindowsPlatforms()));
      expect(await windows.checkUpdate(), isTrue);
      await windows.installUpdate();
      expect(windowsInstaller.preflightCalls, 1);
      expect(windowsInstaller.installCalls, 0);
      expect(windowsDownloader.requestedUrls, isEmpty);
      expect(windows.lastErrorCode, 'WINDOWS_PORTABLE');
      expect(windows.error, '当前为便携版或安装目录未登记，无法执行应用内自动更新');
      expect(windows.fallbackUrl, _winSetupUrl);
      expect(windows.fallbackLabel, '下载安装版');
      await windows.openFallbackDownload();
      expect(windowsBridge.openedUrls, [_winSetupUrl]);
      expect(windows.error, '');
      windows.dispose();

      for (final code in const ['MACOS_APP_TRANSLOCATED', 'MACOS_READ_ONLY']) {
        final bridge = _FakeDesktopBridge();
        final installer = _FakeDesktopUpdateInstaller()
          ..preflightResult = DesktopUpdatePreflight(
            ok: false,
            code: code,
            message: '预检失败：$code',
          );
        final downloader = _FakeArtifactDownloader();
        final service = _makeService(
          platform: UpdatePlatform.macosArm64,
          fetcher: fetcher,
          desktopBridge: bridge,
          desktopInstaller: installer,
          artifactDownloader: downloader,
        );
        fetcher.onFetch = (uri, timeout) async =>
            _jsonResponse(_manifest(platforms: _signedMacPlatforms()));
        expect(await service.checkUpdate(), isTrue);
        await service.installUpdate();
        expect(installer.preflightCalls, 1, reason: code);
        expect(installer.installCalls, 0, reason: code);
        expect(downloader.requestedUrls, isEmpty, reason: code);
        expect(service.lastErrorCode, code);
        expect(service.error, '预检失败：$code');
        expect(service.fallbackUrl, _macDmgUrl, reason: code);
        expect(service.fallbackLabel, '下载 DMG', reason: code);
        await service.openFallbackDownload();
        expect(bridge.openedUrls, [_macDmgUrl], reason: code);
        service.dispose();
      }

      // 其他预检失败走发布页回退。
      final otherInstaller = _FakeDesktopUpdateInstaller()
        ..preflightResult = const DesktopUpdatePreflight(
          ok: false,
          code: 'MACOS_NOT_WRITABLE',
          message: '应用所在目录不可写',
        );
      final other = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
        desktopInstaller: otherInstaller,
        artifactDownloader: _FakeArtifactDownloader(),
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedMacPlatforms()));
      expect(await other.checkUpdate(), isTrue);
      await other.installUpdate();
      expect(other.lastErrorCode, 'MACOS_NOT_WRITABLE');
      expect(other.fallbackUrl, _releasePageV120);
      expect(other.fallbackLabel, '打开发布页');
      other.dispose();
    });

    test('流式下载进度、安装前暂停回调、验签安装与立即退出', () async {
      for (final scenario in [
        (
          platform: UpdatePlatform.windowsX64,
          platforms: _signedWindowsPlatforms(),
          code: 'WINDOWS_INSTALLER_STARTED',
          signature: 'WIN_SIGNATURE',
          fileName: 'update.exe',
        ),
        (
          platform: UpdatePlatform.macosArm64,
          platforms: _signedMacPlatforms(),
          code: 'MACOS_RELAUNCH_STARTED',
          signature: 'MAC_SIGNATURE',
          fileName: 'update.app.tar.gz',
        ),
      ]) {
        final fetcher = _FakeFetcher();
        final installer = _FakeDesktopUpdateInstaller();
        final downloader = _FakeArtifactDownloader();
        final progressValues = <double>[];
        var beforeInstallCalls = 0;
        bool? installingDuringCallback;
        String? installMessageDuringCallback;
        late String downloadedPath;
        downloader.onDownload = (url, token, onProgress) async {
          downloadedPath = await _createDownloadedArtifact(scenario.fileName);
          onProgress(50, 100);
          await Future<void>.delayed(Duration.zero);
          onProgress(100, 100);
          return downloadedPath;
        };
        installer.installResult = DesktopUpdateInstallResult(
          ok: true,
          quitNow: true,
          code: scenario.code,
          message: '安装已启动',
        );
        late final UpdateService service;
        service = _makeService(
          platform: scenario.platform,
          fetcher: fetcher,
          desktopInstaller: installer,
          artifactDownloader: downloader,
          onBeforeDesktopInstall: () async {
            beforeInstallCalls++;
            installingDuringCallback = service.installing;
            installMessageDuringCallback = service.installMessage;
          },
        );
        service.addListener(() => progressValues.add(service.progress));
        fetcher.onFetch = (uri, timeout) async =>
            _jsonResponse(_manifest(platforms: scenario.platforms));
        expect(await service.checkUpdate(), isTrue);
        await service.installUpdate();

        expect(downloader.requestedUrls, hasLength(1));
        expect(installer.preflightCalls, 1);
        expect(installer.installCalls, 1);
        expect(beforeInstallCalls, 1);
        expect(installingDuringCallback, isTrue);
        expect(installMessageDuringCallback, '正在校验签名并安装更新…');
        expect(progressValues, contains(0.5));
        expect(progressValues, contains(1.0));
        expect(progressValues, contains(-1));
        expect(installer.installs.single.signature, scenario.signature);
        expect(installer.installs.single.expectedVersion, '1.2.0');
        expect(installer.installs.single.artifactPath, downloadedPath);
        expect(installer.quitCalls, 1);
        expect(service.downloading, isFalse);
        expect(service.installing, isFalse);
        expect(service.lastErrorCode, scenario.code);
        expect(service.installMessage, '安装已启动');
        expect(service.error, '');
        expect(service.installedPendingRestart, isFalse);
        expect(File(downloadedPath).existsSync(), isFalse);
        expect(File(downloadedPath).parent.existsSync(), isFalse);
        service.dispose();
      }
    });

    test('MACOS_INSTALLED_LAUNCH_FAILED 绝不退出并标记等待手动重开', () async {
      final fetcher = _FakeFetcher();
      final installer = _FakeDesktopUpdateInstaller()
        ..installResult = const DesktopUpdateInstallResult(
          ok: true,
          quitNow: false,
          code: 'MACOS_INSTALLED_LAUNCH_FAILED',
          message: '新版本已安装，但启动应用失败',
        );
      final downloader = _FakeArtifactDownloader();
      late String downloadedPath;
      downloader.onDownload = (url, token, onProgress) async {
        downloadedPath = await _createDownloadedArtifact('update.app.tar.gz');
        onProgress(100, 100);
        return downloadedPath;
      };
      final service = _makeService(
        platform: UpdatePlatform.macosArm64,
        fetcher: fetcher,
        desktopInstaller: installer,
        artifactDownloader: downloader,
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedMacPlatforms()));
      expect(await service.checkUpdate(), isTrue);
      await service.installUpdate();
      expect(installer.installCalls, 1);
      expect(installer.quitCalls, 0);
      expect(service.installedPendingRestart, isTrue);
      expect(service.available, isFalse);
      expect(service.downloading, isFalse);
      expect(service.installing, isFalse);
      expect(service.lastErrorCode, 'MACOS_INSTALLED_LAUNCH_FAILED');
      expect(service.installMessage, '新版本已安装，但启动应用失败');
      expect(service.error, '');
      expect(service.fallbackUrl, '');
      expect(File(downloadedPath).parent.existsSync(), isFalse);
      // available 已置为 false，重复调用不再触发安装或退出。
      await service.installUpdate();
      expect(installer.installCalls, 1);
      expect(installer.quitCalls, 0);
      service.dispose();
    });

    test('验签/启动器/交换失败绝不退出，清理临时文件并提供发布页回退', () async {
      final fetcher = _FakeFetcher();
      for (final failure in const [
        (code: 'SIGNATURE_INVALID', message: '更新签名校验失败'),
        (code: 'WINDOWS_INSTALLER_LAUNCH_FAILED', message: '无法启动更新安装程序：拒绝访问'),
        (code: 'MACOS_SWAP_FAILED', message: '替换应用包失败'),
      ]) {
        final installer = _FakeDesktopUpdateInstaller()
          ..installResult = DesktopUpdateInstallResult(
            ok: false,
            quitNow: false,
            code: failure.code,
            message: failure.message,
          );
        final downloader = _FakeArtifactDownloader();
        late String downloadedPath;
        downloader.onDownload = (url, token, onProgress) async {
          downloadedPath = await _createDownloadedArtifact('update.bin');
          onProgress(100, 100);
          return downloadedPath;
        };
        final service = _makeService(
          platform: UpdatePlatform.macosArm64,
          fetcher: fetcher,
          desktopInstaller: installer,
          artifactDownloader: downloader,
        );
        fetcher.onFetch = (uri, timeout) async =>
            _jsonResponse(_manifest(platforms: _signedMacPlatforms()));
        expect(await service.checkUpdate(), isTrue);
        await service.installUpdate();
        expect(installer.installCalls, 1, reason: failure.code);
        expect(installer.quitCalls, 0, reason: failure.code);
        expect(service.lastErrorCode, failure.code);
        expect(service.error, failure.message);
        expect(service.installMessage, '');
        expect(service.fallbackUrl, _releasePageV120, reason: failure.code);
        expect(service.fallbackLabel, '打开发布页');
        expect(service.downloading, isFalse);
        expect(service.installing, isFalse);
        expect(service.installedPendingRestart, isFalse);
        expect(File(downloadedPath).parent.existsSync(), isFalse);
        service.dispose();
      }

      // 安装桥抛异常时转为受控错误，同样不退出。
      final throwInstaller = _FakeDesktopUpdateInstaller()
        ..installError = StateError('bridge crash');
      final throwDownloader = _FakeArtifactDownloader();
      late String throwPath;
      throwDownloader.onDownload = (url, token, onProgress) async {
        throwPath = await _createDownloadedArtifact('update.bin');
        return throwPath;
      };
      final throwing = _makeService(
        platform: UpdatePlatform.windowsX64,
        fetcher: fetcher,
        desktopInstaller: throwInstaller,
        artifactDownloader: throwDownloader,
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedWindowsPlatforms()));
      expect(await throwing.checkUpdate(), isTrue);
      await throwing.installUpdate();
      expect(throwInstaller.quitCalls, 0);
      expect(throwing.lastErrorCode, 'UPDATE_BRIDGE_UNAVAILABLE');
      expect(throwing.error, FrbDesktopUpdateInstaller.unavailableMessage);
      expect(throwing.fallbackUrl, _releasePageV120);
      expect(File(throwPath).parent.existsSync(), isFalse);
      throwing.dispose();
    });

    test('取消下载设置克制状态并立即中止；下载失败清理状态与回退', () async {
      final fetcher = _FakeFetcher();
      final installer = _FakeDesktopUpdateInstaller();
      final downloader = _FakeArtifactDownloader();
      final started = Completer<void>();
      final service = _makeService(
        platform: UpdatePlatform.windowsX64,
        fetcher: fetcher,
        desktopInstaller: installer,
        artifactDownloader: downloader,
      );
      downloader.onDownload = (url, token, onProgress) async {
        final dir = await Directory.systemTemp.createTemp('slimmusic-dl-');
        final file = File('${dir.path}/update.exe');
        await file.writeAsBytes(const [1, 2, 3]);
        onProgress(10, 100);
        final completer = Completer<String>();
        token.addListener(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
          if (!completer.isCompleted) {
            completer.completeError(const UpdateDownloadCancelled());
          }
        });
        if (!started.isCompleted) started.complete();
        return completer.future;
      };
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedWindowsPlatforms()));
      expect(await service.checkUpdate(), isTrue);
      final installFuture = service.installUpdate();
      await started.future;
      expect(service.downloading, isTrue);
      expect(service.installing, isFalse);
      expect(service.canCancelDownload, isTrue);
      expect(service.progress, closeTo(0.1, 0.0001));
      service.cancelDownload();
      expect(service.canCancelDownload, isFalse);
      await installFuture;
      expect(service.downloading, isFalse);
      expect(service.installing, isFalse);
      expect(service.lastErrorCode, 'UPDATE_DOWNLOAD_CANCELLED');
      expect(service.installMessage, '已取消下载');
      expect(service.error, '');
      expect(service.fallbackUrl, '');
      expect(installer.installCalls, 0);
      expect(installer.quitCalls, 0);
      service.dispose();

      // 下载失败：受控错误与发布页回退。
      final failInstaller = _FakeDesktopUpdateInstaller();
      final failDownloader = _FakeArtifactDownloader()
        ..onDownload = (url, token, onProgress) async {
          throw const UpdateDownloadException('网络中断');
        };
      final failing = _makeService(
        platform: UpdatePlatform.windowsX64,
        fetcher: fetcher,
        desktopInstaller: failInstaller,
        artifactDownloader: failDownloader,
      );
      fetcher.onFetch = (uri, timeout) async =>
          _jsonResponse(_manifest(platforms: _signedWindowsPlatforms()));
      expect(await failing.checkUpdate(), isTrue);
      await failing.installUpdate();
      expect(failing.lastErrorCode, 'UPDATE_DOWNLOAD_FAILED');
      expect(failing.error, '网络中断');
      expect(failing.installMessage, '');
      expect(failing.fallbackUrl, _releasePageV120);
      expect(failing.fallbackLabel, '打开发布页');
      expect(failing.downloading, isFalse);
      expect(failInstaller.installCalls, 0);
      expect(failInstaller.quitCalls, 0);
      failing.dispose();
    });

    test('FrbDesktopUpdateInstaller 在 FRB 不可用时返回受控错误并委托退出', () async {
      final bridge = _FakeDesktopBridge();
      final installer = FrbDesktopUpdateInstaller(desktopBridge: bridge);
      final preflight = await installer.preflight();
      expect(preflight.ok, isFalse);
      expect(preflight.code, 'UPDATE_BRIDGE_UNAVAILABLE');
      expect(preflight.message, FrbDesktopUpdateInstaller.unavailableMessage);
      final install = await installer.install(
        artifactPath: '/tmp/update.exe',
        signature: 'sig',
        expectedVersion: '1.2.0',
      );
      expect(install.ok, isFalse);
      expect(install.quitNow, isFalse);
      expect(install.code, 'UPDATE_BRIDGE_UNAVAILABLE');
      expect(install.message, FrbDesktopUpdateInstaller.unavailableMessage);
      await installer.quitForUpdate();
      expect(bridge.quitCalls, 1);
    });
  });

  group('HttpUpdateArtifactDownloader 生产下载器', () {
    test('流式下载、可信重定向、进度回调与保留扩展名', () async {
      final createdDirectories = <Directory>[];
      final client = _FakeHttpClient((url, request) async {
        if (url.host == 'github.com') {
          return _FakeHttpClientResponse(
            statusCode: 302,
            location: 'https://objects.githubusercontent.com/SlimMusic_1.2.0_x64-setup.exe',
          );
        }
        return _FakeHttpClientResponse(
          statusCode: 200,
          contentLength: 8,
          stream: Stream<List<int>>.fromIterable(const [
            [1, 2, 3],
            [4, 5, 6, 7, 8],
          ]),
        );
      });
      final downloader = HttpUpdateArtifactDownloader(
        client: client,
        createTempDirectory: () async {
          final directory = await Directory.systemTemp.createTemp(
            'slimmusic-dl-',
          );
          createdDirectories.add(directory);
          return directory;
        },
      );
      final progress = <(int, int)>[];
      final path = await downloader.download(
        url: Uri.parse(_winSetupUrl),
        cancelToken: UpdateDownloadCancelToken(),
        onProgress: (received, total) => progress.add((received, total)),
      );
      expect(client.requestedUrls, hasLength(2));
      expect(client.requestedUrls[1].host, 'objects.githubusercontent.com');
      expect(client.requests.first.followRedirects, isFalse);
      expect(progress, [(3, 8), (8, 8)]);
      expect(path, endsWith('.exe'));
      expect(File(path).readAsBytesSync(), [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(createdDirectories.single.existsSync(), isTrue);
      await createdDirectories.single.delete(recursive: true);
    });

    test('拒绝不可信初始地址与跳出 GitHub 白名单/非法重定向', () async {
      final noRequestClient = _FakeHttpClient(
        (url, request) async => _FakeHttpClientResponse(statusCode: 200),
      );
      final noRequestDownloader = HttpUpdateArtifactDownloader(
        client: noRequestClient,
      );
      await expectLater(
        noRequestDownloader.download(
          url: Uri.parse('https://evil.com/update.exe'),
          cancelToken: UpdateDownloadCancelToken(),
          onProgress: (received, total) {},
        ),
        throwsA(
          isA<UpdateDownloadException>().having(
            (error) => error.code,
            'code',
            'UPDATE_DOWNLOAD_UNTRUSTED',
          ),
        ),
      );
      expect(noRequestClient.requestedUrls, isEmpty);

      for (final location in const [
        'https://evil.com/update.exe',
        'https://github.com.evil.com/update.exe',
        'http://github.com/update.exe',
        'https://user:pass@github.com/update.exe',
        'https://github.com:8443/update.exe',
        '/relative/update.exe',
      ]) {
        final client = _FakeHttpClient(
          (url, request) async =>
              _FakeHttpClientResponse(statusCode: 302, location: location),
        );
        final downloader = HttpUpdateArtifactDownloader(client: client);
        await expectLater(
          downloader.download(
            url: Uri.parse(_winSetupUrl),
            cancelToken: UpdateDownloadCancelToken(),
            onProgress: (received, total) {},
          ),
          throwsA(isA<UpdateDownloadException>()),
          reason: location,
        );
        expect(client.requestedUrls, hasLength(1), reason: location);
      }

      // 循环重定向拒绝。
      final loopClient = _FakeHttpClient(
        (url, request) async =>
            _FakeHttpClientResponse(statusCode: 302, location: _winSetupUrl),
      );
      final loopDownloader = HttpUpdateArtifactDownloader(client: loopClient);
      await expectLater(
        loopDownloader.download(
          url: Uri.parse(_winSetupUrl),
          cancelToken: UpdateDownloadCancelToken(),
          onProgress: (received, total) {},
        ),
        throwsA(isA<UpdateDownloadException>()),
      );
      expect(loopClient.requestedUrls, hasLength(1));

      // 最多跟随 5 跳重定向，第 6 次重定向仍存在时拒绝。
      var hop = 0;
      final hopClient = _FakeHttpClient((url, request) async {
        hop++;
        return _FakeHttpClientResponse(
          statusCode: 302,
          location: 'https://github.com/Delture/slim-music/hop$hop.exe',
        );
      });
      final hopDownloader = HttpUpdateArtifactDownloader(client: hopClient);
      await expectLater(
        hopDownloader.download(
          url: Uri.parse(_winSetupUrl),
          cancelToken: UpdateDownloadCancelToken(),
          onProgress: (received, total) {},
        ),
        throwsA(
          isA<UpdateDownloadException>().having(
            (error) => error.code,
            'code',
            'UPDATE_DOWNLOAD_REDIRECT',
          ),
        ),
      );
      expect(hopClient.requestedUrls, hasLength(6));
    });

    test('超过大小上限与流失败立即中止并清理临时目录', () async {
      final createdDirectories = <Directory>[];
      Future<Directory> createTemp() async {
        final directory = await Directory.systemTemp.createTemp(
          'slimmusic-dl-',
        );
        createdDirectories.add(directory);
        return directory;
      }

      // Content-Length 超限在创建临时目录前拒绝。
      final lengthClient = _FakeHttpClient(
        (url, request) async =>
            _FakeHttpClientResponse(statusCode: 200, contentLength: 9),
      );
      final lengthDownloader = HttpUpdateArtifactDownloader(
        client: lengthClient,
        createTempDirectory: createTemp,
      );
      await expectLater(
        lengthDownloader.download(
          url: Uri.parse(_winSetupUrl),
          cancelToken: UpdateDownloadCancelToken(),
          onProgress: (received, total) {},
          maxBytes: 8,
        ),
        throwsA(
          isA<UpdateDownloadException>().having(
            (error) => error.code,
            'code',
            'UPDATE_DOWNLOAD_TOO_LARGE',
          ),
        ),
      );
      expect(createdDirectories, isEmpty);
      expect(lengthClient.requests.single.aborted, isTrue);

      // 流式累计超限：创建后清理临时目录并中止请求。
      final sizeClient = _FakeHttpClient(
        (url, request) async => _FakeHttpClientResponse(
          statusCode: 200,
          contentLength: -1,
          stream: Stream<List<int>>.fromIterable(const [
            [1, 2, 3, 4],
            [5, 6, 7, 8, 9],
          ]),
        ),
      );
      final sizeDownloader = HttpUpdateArtifactDownloader(
        client: sizeClient,
        createTempDirectory: createTemp,
      );
      await expectLater(
        sizeDownloader.download(
          url: Uri.parse(_winSetupUrl),
          cancelToken: UpdateDownloadCancelToken(),
          onProgress: (received, total) {},
          maxBytes: 8,
        ),
        throwsA(
          isA<UpdateDownloadException>().having(
            (error) => error.code,
            'code',
            'UPDATE_DOWNLOAD_TOO_LARGE',
          ),
        ),
      );
      expect(createdDirectories, hasLength(1));
      expect(createdDirectories.single.existsSync(), isFalse);
      expect(sizeClient.requests.single.aborted, isTrue);

      // 网络流中途报错：清理临时目录并抛出受控下载异常。
      final streamClient = _FakeHttpClient(
        (url, request) async => _FakeHttpClientResponse(
          statusCode: 200,
          contentLength: -1,
          stream: Stream<List<int>>.multi((controller) {
            controller.add(const [1, 2, 3]);
            controller.addError(const SocketException('连接中断'));
            controller.close();
          }),
        ),
      );
      final streamDownloader = HttpUpdateArtifactDownloader(
        client: streamClient,
        createTempDirectory: createTemp,
      );
      await expectLater(
        streamDownloader.download(
          url: Uri.parse(_winSetupUrl),
          cancelToken: UpdateDownloadCancelToken(),
          onProgress: (received, total) {},
        ),
        throwsA(isA<UpdateDownloadException>()),
      );
      expect(createdDirectories, hasLength(2));
      expect(createdDirectories.last.existsSync(), isFalse);
      expect(streamClient.requests.single.aborted, isTrue);
    });

    test('取消令牌立即中止请求并清理临时目录，预取消不发起请求', () async {
      final preCancelledClient = _FakeHttpClient(
        (url, request) async => _FakeHttpClientResponse(statusCode: 200),
      );
      final preCancelledDownloader = HttpUpdateArtifactDownloader(
        client: preCancelledClient,
      );
      final preCancelledToken = UpdateDownloadCancelToken()..cancel();
      await expectLater(
        preCancelledDownloader.download(
          url: Uri.parse(_winSetupUrl),
          cancelToken: preCancelledToken,
          onProgress: (received, total) {},
        ),
        throwsA(isA<UpdateDownloadCancelled>()),
      );
      expect(preCancelledClient.requestedUrls, isEmpty);

      final createdDirectories = <Directory>[];
      final controller = StreamController<List<int>>();
      final client = _FakeHttpClient(
        (url, request) async => _FakeHttpClientResponse(
          statusCode: 200,
          contentLength: -1,
          stream: controller.stream,
        ),
      );
      final downloader = HttpUpdateArtifactDownloader(
        client: client,
        createTempDirectory: () async {
          final directory = await Directory.systemTemp.createTemp(
            'slimmusic-dl-',
          );
          createdDirectories.add(directory);
          return directory;
        },
      );
      final token = UpdateDownloadCancelToken();
      final firstChunk = Completer<void>();
      final future = downloader.download(
        url: Uri.parse(_winSetupUrl),
        cancelToken: token,
        onProgress: (received, total) {
          if (!firstChunk.isCompleted) firstChunk.complete();
        },
      );
      controller.add(const [1, 2, 3, 4]);
      await firstChunk.future;
      expect(createdDirectories, hasLength(1));
      expect(createdDirectories.single.existsSync(), isTrue);
      token.cancel();
      await expectLater(future, throwsA(isA<UpdateDownloadCancelled>()));
      expect(createdDirectories.single.existsSync(), isFalse);
      expect(client.requests.single.aborted, isTrue);
      await controller.close();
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
