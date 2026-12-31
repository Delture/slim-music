import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/library/android_local_source.dart';
import 'package:slim_music/src/platform/android_bridge.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/platform/update_service.dart';

import 'library/support/fake_library_core_api.dart';
import 'playback/support/fakes.dart';

class _RecordingCoreApi extends FakeCoreApi {
  _RecordingCoreApi(this.log);

  final List<String> log;
  final StreamController<LibraryUpdate> _updates =
      StreamController<LibraryUpdate>.broadcast();

  @override
  Stream<LibraryUpdate> get libraryUpdates => _updates.stream;

  @override
  Future<void> dispose() async {
    log.add('core.dispose');
    await super.dispose();
    if (!_updates.isClosed) {
      await _updates.close();
    }
  }
}

class _RecordingAudioBackend extends FakeAudioBackend {
  _RecordingAudioBackend(this.log);

  final List<String> log;

  @override
  Future<void> dispose() async {
    log.add('audioBackend.dispose');
    await super.dispose();
  }
}

class _RecordingMediaBridge implements SystemMediaBridge {
  _RecordingMediaBridge(this.log);

  final List<String> log;
  final StreamController<SystemMediaEvent> _events =
      StreamController<SystemMediaEvent>.broadcast();
  final List<SystemMediaSnapshot> updates = [];

  @override
  Stream<SystemMediaEvent> get events => _events.stream;

  void emit(SystemMediaEvent event) {
    if (!_events.isClosed) _events.add(event);
  }

  @override
  Future<void> update(SystemMediaSnapshot snapshot) async {
    updates.add(snapshot);
  }

  @override
  Future<void> clear() async {
    log.add('mediaBridge.clear');
  }

  @override
  Future<void> dispose() async {
    log.add('mediaBridge.dispose');
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}

class _RecordingAndroidBridge implements AndroidBridge {
  _RecordingAndroidBridge(this.log);

  final List<String> log;
  final StreamController<SystemMediaEvent> _media =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<void> _library = StreamController<void>.broadcast();
  final StreamController<String> _install = StreamController<String>.broadcast();

  @override
  Future<void> connect() async {}

  @override
  Stream<SystemMediaEvent> get mediaEvents => _media.stream;

  @override
  Stream<void> get libraryChanges => _library.stream;

  @override
  Stream<String> get apkInstallEvents => _install.stream;

  @override
  Future<bool> hasAudioPermission() async => true;

  @override
  Future<bool> requestAudioPermission() async => true;

  @override
  Future<bool> requestNotificationPermission() async => true;

  @override
  Future<List<AndroidAudioTrack>> queryAudio() async => const [];

  @override
  Future<Map<int, String>> loadAlbumCovers() async => const {};

  @override
  Future<AndroidLrcBytes> readLrc(String uri) async => const AndroidLrcBytes();

  @override
  Future<void> setSystemBarTheme({
    required String background,
    required bool light,
  }) async {}

  @override
  Future<void> moveToBack() async {}

  @override
  Future<String> getAppVersion() async => '2.0.0';

  @override
  Future<bool> openUrl(String url) async => true;

  @override
  Future<AndroidDownloadStatus> downloadApk(String url) async =>
      const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);

  @override
  Future<AndroidDownloadStatus> downloadStatus() async =>
      const AndroidDownloadStatus(state: AndroidDownloadPhase.idle);

  @override
  Future<AndroidInstallResult> installApk() async =>
      const AndroidInstallResult(state: AndroidInstallState.missing);

  @override
  Future<bool> mediaStart(SystemMediaSnapshot snapshot) async => true;

  @override
  Future<bool> mediaUpdate(SystemMediaSnapshot snapshot) async => true;

  @override
  Future<void> mediaStop() async {}

  @override
  Future<void> close() async {
    log.add('androidBridge.close');
    await _media.close();
    await _library.close();
    await _install.close();
  }
}

class _StubAndroidLocalSource implements AndroidLocalSource {
  final StreamController<void> _changes = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<Map<int, String>> loadAlbumCovers() async => const {};

  @override
  Future<AndroidLocalQuery> query({required bool requestPermission}) async {
    return const AndroidLocalQuery(items: [], needsPermission: false);
  }

  Future<void> close() => _changes.close();
}

void main() {
  test('AppRuntime.dispose 按依赖逆序释放：先停音频再清媒体会话，最后关闭核心与共享桥', () async {
    final log = <String>[];
    final core = _RecordingCoreApi(log)
      ..session = PlaybackSession(
        queue: [localTrack('a', title: '晴天')],
        order: const [0],
        pos: 0,
        currentTime: Duration.zero,
        wasPlaying: false,
      );
    final backend = _RecordingAudioBackend(log);
    final mediaBridge = _RecordingMediaBridge(log);
    final androidBridge = _RecordingAndroidBridge(log);
    final localSource = _StubAndroidLocalSource();
    addTearDown(localSource.close);

    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: backend,
      androidBridge: androidBridge,
      systemMediaBridge: mediaBridge,
      androidLocalSource: localSource,
      awaitRestore: true,
    );

    // 验证 SystemMediaSync 已联通：远程播放命令可驱动播放器并回传快照。
    mediaBridge.emit(const SystemMediaCommandEvent(SystemMediaCommand.play));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(runtime.playback.state.playing, isTrue);
    expect(mediaBridge.updates, isNotEmpty);

    await runtime.dispose();

    // 精确断言关键逆序边界。
    expect(log, [
      'audioBackend.dispose',
      'mediaBridge.clear',
      'mediaBridge.dispose',
      'core.dispose',
      'androidBridge.close',
    ]);
  });

  test('AppRuntime.create 在 Android 源模式下不重复触发桌面文件夹扫描', () async {
    final log = <String>[];
    final core = _RecordingCoreApi(log)
      ..settings = const Settings(localFolders: ['/music']);
    final libraryCore = FakeLibraryCoreApi();
    final localSource = _StubAndroidLocalSource();
    addTearDown(localSource.close);

    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: libraryCore,
      audioBackend: _RecordingAudioBackend(log),
      androidLocalSource: localSource,
      awaitRestore: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(libraryCore.scanLocalCalls, 0);
    await runtime.dispose();
  });

  test('桌面端 AppRuntime.dispose 在关闭桌面桥前先清理媒体会话与更新服务', () async {
    final log = <String>[];
    final core = _RecordingCoreApi(log);
    final backend = _RecordingAudioBackend(log);
    final desktopBridge = _RecordingDesktopBridge(log);
    final fetcher = _RecordingUpdateFetcher(log);
    final updater = UpdateService(
      platform: UpdatePlatform.windowsX64,
      readCurrentVersion: desktopBridge.getAppVersion,
      fetcher: fetcher,
      desktopBridge: desktopBridge,
    );

    final runtime = await AppRuntime.create(
      core: core,
      libraryCore: FakeLibraryCoreApi(),
      audioBackend: backend,
      desktopBridge: desktopBridge,
      systemMediaBridge: DesktopSystemMediaBridge(desktopBridge),
      updateService: updater,
      awaitRestore: true,
    );

    await runtime.dispose();

    expect(log, [
      'audioBackend.dispose',
      'desktopBridge.mediaClear',
      'updateFetcher.close',
      'core.dispose',
      'desktopBridge.close',
    ]);
  });
}

class _RecordingUpdateFetcher implements UpdateFetcher {
  _RecordingUpdateFetcher(this.log);

  final List<String> log;

  @override
  Future<UpdateHttpResponse> fetch(Uri uri, {required Duration timeout}) async {
    return const UpdateHttpResponse(statusCode: 404);
  }

  @override
  Future<void> close() async {
    log.add('updateFetcher.close');
  }
}

class _RecordingDesktopBridge implements DesktopBridge {
  _RecordingDesktopBridge(this.log);

  final List<String> log;
  final StreamController<SystemMediaEvent> _media =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<bool> _maximized = StreamController<bool>.broadcast();

  @override
  Stream<SystemMediaEvent> get mediaEvents => _media.stream;

  @override
  Stream<bool> get maximizedChanges => _maximized.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<String> getAppVersion() async => '2.0.0-dev.1';

  @override
  Future<String?> pickFolder() async => null;

  @override
  Future<bool> openExternalUrl(String url) async => true;

  @override
  Future<void> mediaUpdate(SystemMediaSnapshot snapshot) async {}

  @override
  Future<void> mediaClear() async {
    log.add('desktopBridge.mediaClear');
  }

  @override
  Future<void> startDragging() async {}

  @override
  Future<void> minimize() async {}

  @override
  Future<void> toggleMaximize() async {}

  @override
  Future<bool> isMaximized() async => false;

  @override
  Future<void> hideToTray() async {}

  @override
  Future<void> showWindow() async {}

  @override
  Future<void> quitApp() async {}

  @override
  Future<void> close() async {
    log.add('desktopBridge.close');
    await _media.close();
    await _maximized.close();
  }
}
