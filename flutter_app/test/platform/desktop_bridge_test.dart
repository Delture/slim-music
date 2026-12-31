import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/platform/desktop_bridge.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';

const String _testMethodChannel = 'test/slimmusic/desktop';
const String _testEventChannel = 'test/slimmusic/desktop/events';
const String _missingMethodChannel = 'test/slimmusic/desktop/missing';

SystemMediaSnapshot _snapshot({
  String id = 'local:1',
  int positionMs = 1200,
  bool playing = true,
}) {
  return SystemMediaSnapshot(
    id: id,
    title: '晴天',
    artist: '周杰伦',
    album: '叶惠美',
    durationMs: 269000,
    artworkUri: 'https://example.com/cover.jpg',
    positionMs: positionMs,
    playing: playing,
    buffering: false,
    canNext: true,
    canPrevious: true,
    intentEpoch: 2,
  );
}

class FakeDesktopBridge implements DesktopBridge {
  final StreamController<SystemMediaEvent> mediaController =
      StreamController<SystemMediaEvent>.broadcast();
  final StreamController<bool> maximizedController =
      StreamController<bool>.broadcast();

  final List<SystemMediaSnapshot> updateCalls = [];
  int clearCalls = 0;
  int closeCalls = 0;
  bool throwOnUpdate = false;
  bool throwOnClear = false;
  Completer<void>? updateGate;
  Completer<void>? clearGate;

  void emitMedia(SystemMediaEvent event) => mediaController.add(event);

  void emitMaximized(bool value) => maximizedController.add(value);

  @override
  Stream<SystemMediaEvent> get mediaEvents => mediaController.stream;

  @override
  Stream<bool> get maximizedChanges => maximizedController.stream;

  @override
  Future<void> connect() async {}

  @override
  Future<String> getAppVersion() async => '2.0.0';

  @override
  Future<String?> pickFolder() async => null;

  @override
  Future<bool> openExternalUrl(String url) async => true;

  @override
  Future<void> mediaUpdate(SystemMediaSnapshot snapshot) async {
    updateCalls.add(snapshot);
    final gate = updateGate;
    if (gate != null) await gate.future;
    if (throwOnUpdate) throw PlatformException(code: 'update-failed');
  }

  @override
  Future<void> mediaClear() async {
    clearCalls++;
    final gate = clearGate;
    if (gate != null) await gate.future;
    if (throwOnClear) throw PlatformException(code: 'clear-failed');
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
    closeCalls++;
    await mediaController.close();
    await maximizedController.close();
  }
}

Future<void> _pump([int times = 2]) async {
  for (var i = 0; i < times; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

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
      const MethodChannel(_missingMethodChannel),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(desktopMethodChannelName),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(desktopEventChannelName),
      null,
    );
  });

  test('桌面通道名常量保持冻结契约', () {
    expect(desktopMethodChannelName, 'dev.slimmusic.app/desktop');
    expect(desktopEventChannelName, 'dev.slimmusic.app/desktop/events');
  });

  group('MethodChannelDesktopBridge 方法通道', () {
    test('版本、文件夹、外链、媒体与窗口控制调用参数及返回值', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async {
          calls.add(call);
          switch (call.method) {
            case 'getAppVersion':
              return ' 2.0.0-dev.1 ';
            case 'pickFolder':
              return ' /music/晴天 ';
            case 'openExternalUrl':
              return true;
            case 'updateSystemMedia':
            case 'clearSystemMedia':
            case 'startDragging':
            case 'minimize':
            case 'toggleMaximize':
            case 'hideToTray':
            case 'showWindow':
            case 'quitApp':
              return null;
            case 'isMaximized':
              return true;
          }
          return null;
        },
      );

      final bridge = MethodChannelDesktopBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );

      expect(await bridge.getAppVersion(), '2.0.0-dev.1');
      expect(await bridge.pickFolder(), '/music/晴天');
      expect(await bridge.openExternalUrl('https://github.com/a/b'), isTrue);
      final openCall = calls.firstWhere((c) => c.method == 'openExternalUrl');
      expect(openCall.arguments, {'url': 'https://github.com/a/b'});

      final snapshot = _snapshot(positionMs: 3210);
      await bridge.mediaUpdate(snapshot);
      final updateCall = calls.firstWhere(
        (c) => c.method == 'updateSystemMedia',
      );
      expect(updateCall.arguments, snapshot.toMap());
      await bridge.mediaClear();
      expect(calls.any((c) => c.method == 'clearSystemMedia'), isTrue);

      await bridge.startDragging();
      await bridge.minimize();
      await bridge.toggleMaximize();
      expect(await bridge.isMaximized(), isTrue);
      await bridge.hideToTray();
      await bridge.showWindow();
      await bridge.quitApp();

      expect(
        calls.map((c) => c.method),
        containsAll(<String>[
          'startDragging',
          'minimize',
          'toggleMaximize',
          'isMaximized',
          'hideToTray',
          'showWindow',
          'quitApp',
        ]),
      );
    });

    test('pickFolder 取消返回 null，原生异常向上抛出供 UI 区分', () async {
      Object? result;
      var fail = false;
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async {
          if (fail) {
            throw PlatformException(code: 'PICK_FAILED', message: '不可用');
          }
          return result;
        },
      );
      final bridge = MethodChannelDesktopBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );

      result = null;
      expect(await bridge.pickFolder(), isNull);
      result = '   ';
      expect(await bridge.pickFolder(), isNull);

      fail = true;
      await expectLater(bridge.pickFolder(), throwsA(isA<PlatformException>()));

      final missingBridge = MethodChannelDesktopBridge(
        methodChannel: const MethodChannel(_missingMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );
      await expectLater(
        missingBridge.pickFolder(),
        throwsA(isA<MissingPluginException>()),
      );
    });

    test('openExternalUrl 异常返回 false，getAppVersion 拒绝空值', () async {
      var mode = 'ok';
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testMethodChannel),
        (call) async {
          switch (call.method) {
            case 'openExternalUrl':
              if (mode == 'platform') {
                throw PlatformException(code: 'OPEN_FAILED');
              }
              if (mode == 'false') return false;
              return true;
            case 'getAppVersion':
              if (mode == 'platform') {
                throw PlatformException(code: 'VERSION_UNAVAILABLE');
              }
              if (mode == 'empty') return '   ';
              if (mode == 'non-string') return 123;
              return '2.0.0';
          }
          return null;
        },
      );
      final bridge = MethodChannelDesktopBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );

      mode = 'false';
      expect(await bridge.openExternalUrl('https://github.com/x'), isFalse);
      mode = 'platform';
      expect(await bridge.openExternalUrl('https://github.com/x'), isFalse);
      await expectLater(
        bridge.getAppVersion(),
        throwsA(isA<PlatformException>()),
      );
      mode = 'empty';
      await expectLater(bridge.getAppVersion(), throwsA(isA<StateError>()));
      mode = 'non-string';
      await expectLater(bridge.getAppVersion(), throwsA(isA<StateError>()));

      final missingBridge = MethodChannelDesktopBridge(
        methodChannel: const MethodChannel(_missingMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );
      expect(
        await missingBridge.openExternalUrl('https://github.com/x'),
        isFalse,
      );
    });
  });

  group('MethodChannelDesktopBridge 事件通道', () {
    test('connect 幂等、按类型分发媒体命令与最大化事件、close 后不再重连', () async {
      final eventCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel(_testEventChannel),
        (call) async {
          eventCalls.add(call);
          return null;
        },
      );
      final bridge = MethodChannelDesktopBridge(
        methodChannel: const MethodChannel(_testMethodChannel),
        eventChannel: const EventChannel(_testEventChannel),
      );
      final mediaEvents = <SystemMediaEvent>[];
      final maximized = <bool>[];
      final mediaSub = bridge.mediaEvents.listen(mediaEvents.add);
      final maxSub = bridge.maximizedChanges.listen(maximized.add);

      await bridge.connect();
      await bridge.connect();
      await _pump();
      expect(eventCalls.where((c) => c.method == 'listen'), hasLength(1));

      Future<void> send(Object? payload) async {
        await messenger.handlePlatformMessage(
          _testEventChannel,
          const StandardMethodCodec().encodeSuccessEnvelope(payload),
          (_) {},
        );
        await _pump();
      }

      for (final command in const [
        'play',
        'pause',
        'toggle',
        'next',
        'previous',
      ]) {
        await send({'type': 'mediaCommand', 'command': command});
      }
      await send({
        'type': 'mediaCommand',
        'command': 'seek',
        'positionMs': 4567,
      });
      await send({'type': 'mediaCommand', 'command': 'seek', 'positionMs': 0});
      // 非法 seek 与未知命令 / 未知事件必须丢弃。
      await send({'type': 'mediaCommand', 'command': 'seek'});
      await send({'type': 'mediaCommand', 'command': 'seek', 'positionMs': -1});
      await send({
        'type': 'mediaCommand',
        'command': 'seek',
        'positionMs': '123',
      });
      await send({
        'type': 'mediaCommand',
        'command': 'seek',
        'positionMs': 12.5,
      });
      await send({'type': 'mediaCommand', 'command': 'bogus'});
      await send({'type': 'mediaCommand'});
      await send({'type': 'unknown', 'command': 'play'});
      await send('not-a-map');
      await send({'type': 'windowMaximized', 'value': true});
      await send({'type': 'windowMaximized', 'value': false});
      await send({'type': 'windowMaximized', 'value': 'true'});
      await send({'type': 'windowMaximized'});

      expect(mediaEvents, [
        const SystemMediaCommandEvent(SystemMediaCommand.play),
        const SystemMediaCommandEvent(SystemMediaCommand.pause),
        const SystemMediaCommandEvent(SystemMediaCommand.toggle),
        const SystemMediaCommandEvent(SystemMediaCommand.next),
        const SystemMediaCommandEvent(SystemMediaCommand.previous),
        const SystemMediaCommandEvent(
          SystemMediaCommand.seek,
          positionMs: 4567,
        ),
        const SystemMediaCommandEvent(SystemMediaCommand.seek, positionMs: 0),
      ]);
      expect(maximized, [true, false]);

      await bridge.close();
      await bridge.close();
      await _pump();
      expect(eventCalls.where((c) => c.method == 'cancel'), hasLength(1));

      // 关闭后不再重连，也不转发迟到事件。
      await bridge.connect();
      await _pump();
      expect(eventCalls.where((c) => c.method == 'listen'), hasLength(1));
      await send({'type': 'windowMaximized', 'value': true});
      expect(maximized, [true, false]);

      await mediaSub.cancel();
      await maxSub.cancel();
    });
  });

  group('DesktopSystemMediaBridge', () {
    test('事件转发、更新清理与异常安全降级，dispose 不关闭共享桥', () async {
      final desktop = FakeDesktopBridge();
      final bridge = DesktopSystemMediaBridge(desktop);
      final events = <SystemMediaEvent>[];
      final sub = bridge.events.listen(events.add);
      desktop.emitMedia(const SystemMediaCommandEvent(SystemMediaCommand.next));
      await _pump();
      expect(events, [const SystemMediaCommandEvent(SystemMediaCommand.next)]);

      final snapshot = _snapshot();
      await bridge.update(snapshot);
      expect(desktop.updateCalls, [snapshot]);
      await bridge.clear();
      expect(desktop.clearCalls, 1);

      desktop.throwOnUpdate = true;
      desktop.throwOnClear = true;
      await bridge.update(_snapshot(positionMs: 2000));
      await bridge.clear();
      expect(desktop.updateCalls, hasLength(2));
      expect(desktop.clearCalls, 2);

      await bridge.dispose();
      expect(desktop.closeCalls, 0);
      await bridge.update(_snapshot(positionMs: 3000));
      await bridge.clear();
      await _pump();
      expect(desktop.updateCalls, hasLength(2));
      expect(desktop.clearCalls, 2);

      await sub.cancel();
      await desktop.close();
    });

    test('出站串行化：clear 递增代次丢弃旧 update，并等当前在途调用结束后执行', () async {
      final desktop = FakeDesktopBridge();
      final bridge = DesktopSystemMediaBridge(desktop);

      final first = _snapshot(positionMs: 1000);
      final updateGate = Completer<void>();
      desktop.updateGate = updateGate;
      final future1 = bridge.update(first);
      await _pump();
      expect(desktop.updateCalls, [first]);

      final stale = _snapshot(positionMs: 2000);
      final future2 = bridge.update(stale);
      final clearFuture = bridge.clear();
      await _pump();
      // 当前 update 在途，clear 必须等待其结束，旧 update 被代次丢弃。
      expect(desktop.clearCalls, 0);
      updateGate.complete();
      desktop.updateGate = null;
      await Future.wait([future1, future2, clearFuture]);
      expect(desktop.updateCalls, [first]);
      expect(desktop.clearCalls, 1);

      final fresh = _snapshot(positionMs: 3000);
      await bridge.update(fresh);
      expect(desktop.updateCalls, [first, fresh]);
      await desktop.close();
    });
  });
}
