import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/platform/android_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';

const String _testMethodChannel = 'test/slimmusic/android';
const String _testEventChannel = 'test/slimmusic/android/events';

SystemMediaSnapshot _snapshot({
  String id = 'ncm:1',
  String title = '晴天',
  String artist = '周杰伦',
  String album = '叶惠美',
  String? artworkUri,
  int durationMs = 200000,
  int positionMs = 1234,
  bool playing = true,
  bool buffering = false,
  bool canNext = true,
  bool canPrevious = true,
  int intentEpoch = 3,
}) {
  return SystemMediaSnapshot(
    id: id,
    title: title,
    artist: artist,
    album: album,
    durationMs: durationMs,
    artworkUri: artworkUri,
    positionMs: positionMs,
    playing: playing,
    buffering: buffering,
    canNext: canNext,
    canPrevious: canPrevious,
    intentEpoch: intentEpoch,
  );
}

class FakeAndroidBridge implements AndroidBridge {
  final StreamController<SystemMediaEvent> mediaController =
      StreamController<SystemMediaEvent>.broadcast();
  final List<SystemMediaSnapshot> startCalls = [];
  final List<SystemMediaSnapshot> updateCalls = [];
  int stopCalls = 0;
  int notificationPermissionCalls = 0;
  int closeCalls = 0;
  int connectCalls = 0;
  bool notificationPermissionHangs = false;
  bool throwOnStart = false;
  bool throwOnUpdate = false;
  bool throwOnStop = false;
  bool startResult = true;
  bool updateResult = true;
  Completer<void>? startGate;
  Completer<void>? updateGate;
  Completer<void>? stopGate;

  void emitMedia(SystemMediaEvent event) {
    mediaController.add(event);
  }

  @override
  Future<void> connect() async {
    connectCalls++;
  }

  @override
  Stream<SystemMediaEvent> get mediaEvents => mediaController.stream;

  @override
  Stream<void> get libraryChanges => const Stream<void>.empty();

  @override
  Stream<String> get apkInstallEvents => const Stream<String>.empty();

  @override
  Future<bool> hasAudioPermission() async => true;

  @override
  Future<bool> requestAudioPermission() async => true;

  @override
  Future<bool> requestNotificationPermission() async {
    notificationPermissionCalls++;
    if (notificationPermissionHangs) {
      return Completer<bool>().future;
    }
    return true;
  }

  @override
  Future<List<AndroidAudioTrack>> queryAudio() async =>
      const <AndroidAudioTrack>[];

  @override
  Future<Map<int, String>> loadAlbumCovers() async => const <int, String>{};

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
      const AndroidInstallResult(state: AndroidInstallState.started);

  @override
  Future<bool> mediaStart(SystemMediaSnapshot snapshot) async {
    startCalls.add(snapshot);
    final gate = startGate;
    if (gate != null) {
      await gate.future;
    }
    if (throwOnStart) throw PlatformException(code: 'start-failed');
    return startResult;
  }

  @override
  Future<bool> mediaUpdate(SystemMediaSnapshot snapshot) async {
    updateCalls.add(snapshot);
    final gate = updateGate;
    if (gate != null) await gate.future;
    if (throwOnUpdate) throw PlatformException(code: 'update-failed');
    return updateResult;
  }

  @override
  Future<void> mediaStop() async {
    stopCalls++;
    final gate = stopGate;
    if (gate != null) await gate.future;
    if (throwOnStop) throw PlatformException(code: 'stop-failed');
  }

  @override
  Future<void> close() async {
    closeCalls++;
  }
}

Future<void> _pump() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(
      const MethodChannel(_testMethodChannel),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(_testEventChannel),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(androidMethodChannelName),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(androidEventChannelName),
      null,
    );
  });

  group('MethodChannelAndroidBridge 方法通道', () {
    test('常规方法参数、返回值与 DTO 解析', () async {
      final calls = <MethodCall>[];
      var notificationGranted = true;
      messenger.setMockMethodCallHandler(
        const MethodChannel(androidMethodChannelName),
        (call) async {
          calls.add(call);
          switch (call.method) {
            case 'hasAudioPermission':
              return true;
            case 'requestAudioPermission':
              return {'granted': true};
            case 'requestNotificationPermission':
              return {'granted': notificationGranted};
            case 'queryAudio':
              return {
                'tracks': [
                  {
                    'uri': 'content://media/audio/1',
                    'title': '晴天',
                    'artist': '周杰伦',
                    'album': '叶惠美',
                    'folder': '叶惠美',
                    'path': '/music/晴天.flac',
                    'albumId': 42,
                    'durationMs': 269000,
                    'albumArt': 'content://media/albumart/42',
                    'cover': '/cache/local_covers/a42.jpg',
                    'track': 1001,
                    'year': 2003,
                    'addedMs': 1700000000000,
                  },
                  'invalid-entry',
                ],
              };
            case 'albumCovers':
              return {
                'covers': {'42': '/cache/a42.jpg', 7: '/cache/a7.jpg'},
              };
            case 'readLrc':
              return {'lrcB64': 'bHJj', 'tlyricB64': 'dGx5'};
            case 'setSystemBarTheme':
              return null;
            case 'moveToBack':
              return null;
            case 'getAppVersion':
              return ' 2.0.0-dev.1 ';
            case 'openUrl':
              return {'ok': true};
            case 'downloadApk':
              return {
                'state': 'downloading',
                'received': 10,
                'total': 100,
                'error': '',
              };
            case 'downloadStatus':
              return {
                'state': 'done',
                'received': 100,
                'total': 100,
                'error': '',
              };
            case 'installApk':
              return {'needPermission': true};
            case 'mediaStart':
            case 'mediaUpdate':
              return true;
            case 'mediaStop':
              return null;
          }
          return null;
        },
      );

      final bridge = MethodChannelAndroidBridge();
      await bridge.connect();

      expect(await bridge.hasAudioPermission(), isTrue);
      expect(await bridge.requestAudioPermission(), isTrue);
      expect(await bridge.requestNotificationPermission(), isTrue);

      notificationGranted = false;
      expect(await bridge.requestNotificationPermission(), isFalse);

      final tracks = await bridge.queryAudio();
      expect(tracks, hasLength(1));
      expect(
        tracks.single,
        const AndroidAudioTrack(
          uri: 'content://media/audio/1',
          title: '晴天',
          artist: '周杰伦',
          album: '叶惠美',
          folder: '叶惠美',
          path: '/music/晴天.flac',
          albumId: 42,
          durationMs: 269000,
          albumArt: 'content://media/albumart/42',
          cover: '/cache/local_covers/a42.jpg',
          track: 1001,
          year: 2003,
          addedMs: 1700000000000,
        ),
      );

      expect(await bridge.loadAlbumCovers(), {
        42: '/cache/a42.jpg',
        7: '/cache/a7.jpg',
      });

      final lrc = await bridge.readLrc('content://media/audio/1');
      expect(lrc, const AndroidLrcBytes(lrcB64: 'bHJj', tlyricB64: 'dGx5'));
      expect(calls.firstWhere((c) => c.method == 'readLrc').arguments, {
        'uri': 'content://media/audio/1',
      });

      await bridge.setSystemBarTheme(background: '#000000', light: false);
      expect(
        calls.firstWhere((c) => c.method == 'setSystemBarTheme').arguments,
        {'background': '#000000', 'light': false},
      );
      await bridge.moveToBack();
      expect(await bridge.getAppVersion(), '2.0.0-dev.1');
      expect(calls.any((c) => c.method == 'getAppVersion'), isTrue);
      expect(await bridge.openUrl('https://example.com'), isTrue);
      expect(calls.firstWhere((c) => c.method == 'openUrl').arguments, {
        'url': 'https://example.com',
      });

      expect(
        await bridge.downloadApk('https://example.com/a.apk'),
        const AndroidDownloadStatus(
          state: AndroidDownloadPhase.downloading,
          received: 10,
          total: 100,
        ),
      );
      expect(
        await bridge.downloadStatus(),
        const AndroidDownloadStatus(
          state: AndroidDownloadPhase.done,
          received: 100,
          total: 100,
        ),
      );

      expect(
        await bridge.installApk(),
        const AndroidInstallResult(
          state: AndroidInstallState.permissionRequired,
        ),
      );

      final snapshot = _snapshot();
      expect(await bridge.mediaStart(snapshot), isTrue);
      final startCall = calls.firstWhere((c) => c.method == 'mediaStart');
      expect(startCall.arguments, snapshot.toMap());
      expect(
        await bridge.mediaUpdate(snapshot.copyWith(positionMs: 999)),
        isTrue,
      );
      final updateCall = calls.firstWhere((c) => c.method == 'mediaUpdate');
      expect(updateCall.arguments, snapshot.copyWith(positionMs: 999).toMap());
      await bridge.mediaStop();
      expect(calls.last.method, 'mediaStop');

      // 注入的自定义通道应被使用。
      final customCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async {
          customCalls.add(call);
          return true;
        },
      );
      final custom = MethodChannelAndroidBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );
      expect(await custom.hasAudioPermission(), isTrue);
      expect(customCalls.single.method, 'hasAudioPermission');
    });

    test('异常与畸形返回安全降级', () async {
      var failMode = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async {
          if (failMode) {
            throw PlatformException(code: 'boom', message: 'apk missing');
          }
          switch (call.method) {
            case 'queryAudio':
              return 'bad';
            case 'albumCovers':
              return {'covers': 'bad'};
            case 'readLrc':
              return null;
            case 'openUrl':
              return false;
            case 'downloadApk':
              return null;
            case 'downloadStatus':
              return {'state': 'weird', 'received': 'not-int'};
            case 'installApk':
              return {'state': 'missing', 'message': 'apk gone'};
            case 'mediaStart':
            case 'mediaUpdate':
              return null;
            case 'hasAudioPermission':
            case 'requestAudioPermission':
            case 'requestNotificationPermission':
              return false;
          }
          return null;
        },
      );

      final bridge = MethodChannelAndroidBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );
      expect(await bridge.queryAudio(), isEmpty);
      expect(await bridge.loadAlbumCovers(), isEmpty);
      expect(await bridge.readLrc('x'), const AndroidLrcBytes());
      expect(await bridge.openUrl('https://example.com'), isFalse);
      expect(
        await bridge.downloadApk('https://example.com/a.apk'),
        const AndroidDownloadStatus(state: AndroidDownloadPhase.downloading),
      );
      expect(
        await bridge.downloadStatus(),
        const AndroidDownloadStatus(state: AndroidDownloadPhase.idle),
      );
      expect(
        await bridge.installApk(),
        const AndroidInstallResult(
          state: AndroidInstallState.missing,
          message: 'apk gone',
        ),
      );
      // 无返回值的媒体确认按成功处理。
      expect(await bridge.mediaStart(_snapshot()), isTrue);

      failMode = true;
      await expectLater(
        bridge.getAppVersion(),
        throwsA(isA<PlatformException>()),
      );
      expect(await bridge.openUrl('https://example.com'), isFalse);
      expect(
        (await bridge.downloadApk('https://example.com/a.apk')).state,
        AndroidDownloadPhase.error,
      );
      expect((await bridge.downloadStatus()).state, AndroidDownloadPhase.error);
      expect(
        await bridge.installApk(),
        const AndroidInstallResult(
          state: AndroidInstallState.missing,
          message: 'apk missing',
        ),
      );
      expect(await bridge.requestAudioPermission(), isFalse);
    });

    test('getAppVersion 拒绝空串、空白与非字符串返回值', () async {
      Object? response;
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async => response,
      );
      final bridge = MethodChannelAndroidBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );

      for (final invalid in <Object?>['', '   ', null, 123]) {
        response = invalid;
        await expectLater(bridge.getAppVersion(), throwsA(isA<StateError>()));
      }
    });
  });

  group('MethodChannelAndroidBridge 事件通道', () {
    test('单订阅按 type 分流媒体事件、曲库事件与安装事件，忽略非法消息', () async {
      final eventMethodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async => null,
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testEventChannel),
        (call) async {
          eventMethodCalls.add(call);
          return null;
        },
      );

      final bridge = MethodChannelAndroidBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );
      final mediaEvents = <SystemMediaEvent>[];
      final libraryCount = <int>[0];
      final installEvents = <String>[];
      final sub1 = bridge.mediaEvents.listen(mediaEvents.add);
      final sub2 = bridge.libraryChanges.listen((_) => libraryCount[0]++);
      final sub3 = bridge.apkInstallEvents.listen(installEvents.add);

      await bridge.connect();
      await _pump();
      expect(eventMethodCalls.where((c) => c.method == 'listen'), hasLength(1));

      Future<void> send(Object? payload) async {
        await messenger.handlePlatformMessage(
          _testEventChannel,
          const StandardMethodCodec().encodeSuccessEnvelope(payload),
          (_) {},
        );
        await _pump();
      }

      await send({'type': 'mediaCommand', 'command': 'play'});
      await send({
        'type': 'mediaCommand',
        'command': 'seek',
        'positionMs': 12345,
      });
      await send({
        'type': 'mediaFocus',
        'change': 'lossTransientCanDuck',
        'intentEpoch': 4,
      });
      await send({'type': 'becomingNoisy'});
      await send({'type': 'library'});
      await send({'type': 'apkInstall', 'message': 'permissionRequired'});
      // 兼容旧 remote / 包装 payload / 焦点常量名。
      await send({'type': 'remote', 'action': 'prev'});
      await send({
        'type': 'media',
        'payload': {'event': 'command', 'command': 'toggle'},
      });
      await send({
        'type': 'media',
        'focus': 'AUDIOFOCUS_LOSS_TRANSIENT',
        'intentEpoch': 1,
      });
      // 非法 / 未知事件静默忽略。
      await send('not-a-map');
      await send({'type': 'unknown'});
      await send({'type': 'mediaCommand', 'command': 'bogus'});
      await send({'type': 'mediaFocus', 'change': 'nope'});
      await send({'type': 'mediaFocus'});

      expect(mediaEvents, [
        const SystemMediaCommandEvent(SystemMediaCommand.play),
        const SystemMediaCommandEvent(
          SystemMediaCommand.seek,
          positionMs: 12345,
        ),
        const SystemMediaFocusEvent(
          AudioFocusChange.lossTransientCanDuck,
          intentEpoch: 4,
        ),
        const SystemMediaBecomingNoisyEvent(),
        const SystemMediaCommandEvent(SystemMediaCommand.previous),
        const SystemMediaCommandEvent(SystemMediaCommand.toggle),
        const SystemMediaFocusEvent(
          AudioFocusChange.lossTransient,
          intentEpoch: 1,
        ),
      ]);
      expect(libraryCount[0], 1);
      expect(installEvents, ['permissionRequired']);

      await bridge.close();
      await bridge.close();
      expect(eventMethodCalls.where((c) => c.method == 'cancel'), hasLength(1));

      await send({'type': 'mediaCommand', 'command': 'pause'});
      expect(mediaEvents, hasLength(7));

      await sub1.cancel();
      await sub2.cancel();
      await sub3.cancel();
    });
  });

  group('AndroidSystemMediaBridge', () {
    test('首次播放才启动并一次性请求通知权限，暂停后走 update，清理复位', () async {
      final android = FakeAndroidBridge();
      final bridge = AndroidSystemMediaBridge(android);
      final events = <SystemMediaEvent>[];
      final sub = bridge.events.listen(events.add);
      android.emitMedia(const SystemMediaCommandEvent(SystemMediaCommand.next));

      final paused = _snapshot(playing: false);
      await bridge.update(paused);
      expect(android.startCalls, isEmpty);
      expect(android.updateCalls, isEmpty);
      expect(android.notificationPermissionCalls, 0);

      android.notificationPermissionHangs = true;
      final playing = _snapshot(playing: true);
      await bridge.update(playing);
      // requestNotificationPermission 挂起也不阻塞媒体启动。
      expect(android.startCalls, [playing]);
      expect(android.notificationPermissionCalls, 1);
      expect(android.updateCalls, isEmpty);

      final pausedAfterStart = _snapshot(playing: false, positionMs: 5000);
      await bridge.update(pausedAfterStart);
      expect(android.updateCalls, [pausedAfterStart]);
      expect(android.startCalls, hasLength(1));

      // 停止后复位，重新开始时不重复请求通知权限。
      await bridge.clear();
      expect(android.stopCalls, 1);
      await bridge.update(pausedAfterStart);
      expect(android.startCalls, hasLength(1));
      final resumed = _snapshot(playing: true, positionMs: 6000);
      await bridge.update(resumed);
      expect(android.startCalls, [playing, resumed]);
      expect(android.notificationPermissionCalls, 1);

      // 异常不向播放状态机抛出，且不关闭共享桥。
      android.throwOnUpdate = true;
      await bridge.update(_snapshot(playing: true, positionMs: 7000));
      android.throwOnStop = true;
      await bridge.clear();
      await bridge.dispose();
      expect(android.closeCalls, 0);
      await bridge.update(_snapshot(playing: true, positionMs: 8000));
      expect(android.startCalls, hasLength(2));

      await _pump();
      expect(events, [const SystemMediaCommandEvent(SystemMediaCommand.next)]);
      await sub.cancel();
    });

    test('mediaUpdate 返回 false 时复位启动标记，下次播放/缓冲重新 mediaStart', () async {
      final android = FakeAndroidBridge();
      final bridge = AndroidSystemMediaBridge(android);
      final start = _snapshot(playing: true, positionMs: 0);
      await bridge.update(start);
      expect(android.startCalls, [start]);

      // 原生前台服务失活：mediaUpdate 返回 false 后复位，暂停快照不再重启。
      android.updateResult = false;
      final paused = _snapshot(playing: false, positionMs: 1000);
      await bridge.update(paused);
      expect(android.updateCalls, [paused]);
      await bridge.update(_snapshot(playing: false, positionMs: 2000));
      expect(android.startCalls, hasLength(1));
      expect(android.updateCalls, hasLength(1));

      // 下一次播放或缓冲时重新 mediaStart 恢复服务。
      android.updateResult = true;
      final resumed = _snapshot(playing: true, positionMs: 3000);
      await bridge.update(resumed);
      expect(android.startCalls, [start, resumed]);
      final next = _snapshot(playing: true, positionMs: 4000);
      await bridge.update(next);
      expect(android.updateCalls, [paused, next]);
    });

    test('串行化出站调用，clear 后队列中的旧 update 绝不重启服务', () async {
      final android = FakeAndroidBridge();
      final bridge = AndroidSystemMediaBridge(android);

      final start = _snapshot(playing: true, positionMs: 0);
      await bridge.update(start);
      expect(android.startCalls, [start]);

      // 阻塞第一次 update，再排队多次 update 与 clear。
      final updateGate = Completer<void>();
      android.updateGate = updateGate;
      final first = _snapshot(playing: true, positionMs: 1000);
      final stale = _snapshot(playing: false, positionMs: 2000);
      final future1 = bridge.update(first);
      final future2 = bridge.update(stale);
      await _pump();
      expect(android.updateCalls, [first]);
      final clearFuture = bridge.clear();
      // 执行到这里的旧队列仍被代际保护丢弃。
      updateGate.complete();
      android.updateGate = null;
      await Future.wait([future1, future2, clearFuture]);
      expect(android.updateCalls, [first]);
      expect(android.stopCalls, 1);

      // clear 之后的新 update 才会重新启动。
      final fresh = _snapshot(playing: true, positionMs: 3000);
      await bridge.update(fresh);
      expect(android.startCalls, [start, fresh]);
      expect(android.updateCalls, [first]);
    });

    test('clear 后迟到的在途 mediaStart 不标记已启动，随后正常 mediaStop', () async {
      final android = FakeAndroidBridge();
      final bridge = AndroidSystemMediaBridge(android);
      final gate = Completer<void>();
      android.startGate = gate;

      final first = _snapshot(playing: true);
      final startFuture = bridge.update(first);
      await _pump();
      expect(android.startCalls, [first]);

      final clearFuture = bridge.clear();
      gate.complete();
      android.startGate = null;
      await Future.wait([startFuture, clearFuture]);
      expect(android.stopCalls, 1);

      // 因为旧 start 迟到完成被代际保护忽略，下一次 update 仍会重新启动。
      final second = _snapshot(playing: true, positionMs: 9000);
      await bridge.update(second);
      expect(android.startCalls, [first, second]);
      expect(android.updateCalls, isEmpty);
    });
  });
}
