import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/platform/system_media_bridge.dart';
import 'package:slim_music/src/platform/system_media_sync.dart';
import 'package:slim_music/src/playback/playback_controller.dart';

import '../playback/support/fakes.dart';

void settle(FakeAsync fake, [int rounds = 40]) {
  for (var i = 0; i < rounds; i++) {
    fake.flushMicrotasks();
  }
}

class FakeSystemMediaBridge implements SystemMediaBridge {
  final StreamController<SystemMediaEvent> _events =
      StreamController<SystemMediaEvent>.broadcast();
  final List<SystemMediaSnapshot> updates = [];
  int clearCalls = 0;
  int disposeCalls = 0;
  Future<void> Function(SystemMediaSnapshot snapshot)? onUpdate;
  Future<void> Function()? onClear;
  Future<void> Function()? onDispose;

  @override
  Stream<SystemMediaEvent> get events => _events.stream;

  void emit(SystemMediaEvent event) {
    _events.add(event);
  }

  @override
  Future<void> update(SystemMediaSnapshot snapshot) {
    updates.add(snapshot);
    final handler = onUpdate;
    if (handler != null) return handler(snapshot);
    return Future<void>.value();
  }

  @override
  Future<void> clear() {
    clearCalls++;
    final handler = onClear;
    if (handler != null) return handler();
    return Future<void>.value();
  }

  @override
  Future<void> dispose() {
    disposeCalls++;
    final handler = onDispose;
    if (handler != null) return handler();
    return Future<void>.value();
  }
}

class SyncEnv {
  SyncEnv({Duration disposeTimeout = const Duration(milliseconds: 800)}) {
    core = FakeCoreApi();
    core.loadSourceHandler = (id, refresh) async =>
        UrlPlaySource('https://cdn.test/$id.mp3', fromCache: false);
    audio = FakeAudioBackend();
    controller = PlaybackController(
      core: core,
      audioBackend: audio,
      initialVolume: 0.8,
    );
    bridge = FakeSystemMediaBridge();
    sync = SystemMediaSync(
      playback: controller,
      bridge: bridge,
      now: () => clock,
      disposeTimeout: disposeTimeout,
    );
  }

  late final FakeCoreApi core;
  late final FakeAudioBackend audio;
  late final PlaybackController controller;
  late final FakeSystemMediaBridge bridge;
  late final SystemMediaSync sync;
  DateTime clock = DateTime(2026, 1, 1, 12);

  void disposeInside(FakeAsync fake) {
    var syncDone = false;
    unawaited(() async {
      await sync.dispose();
      syncDone = true;
      await controller.dispose();
    }());
    settle(fake);
    expect(syncDone, isTrue);
  }
}

Track _track(
  String name, {
  String? title,
  String? artist,
  int durationMs = 200000,
  String? cover,
}) {
  return Track(
    id: 'local:$name',
    source: TrackSource.local,
    title: title ?? name,
    artists: [artist ?? '歌手'],
    album: '专辑',
    durationMs: durationMs,
    cover: cover,
    path: '/music/$name.flac',
  );
}

void main() {
  group('SystemMediaSnapshot 数据结构', () {
    const snapshot = SystemMediaSnapshot(
      id: 'ncm:1',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      durationMs: 269000,
      artworkUri: 'https://cdn.test/cover.jpg',
      positionMs: 45000,
      playing: true,
      buffering: false,
      canNext: true,
      canPrevious: true,
      intentEpoch: 7,
    );

    test('toMap 字段名与原生通道精确匹配', () {
      expect(snapshot.toMap(), {
        'id': 'ncm:1',
        'title': '晴天',
        'artist': '周杰伦',
        'album': '叶惠美',
        'durationMs': 269000,
        'artworkUri': 'https://cdn.test/cover.jpg',
        'positionMs': 45000,
        'playing': true,
        'loading': false,
        'buffering': false,
        'canNext': true,
        'canPrevious': true,
        'intentEpoch': 7,
      });
    });

    test('值相等、copyWith 与 sameMetadataAs', () {
      const same = SystemMediaSnapshot(
        id: 'ncm:1',
        title: '晴天',
        artist: '周杰伦',
        album: '叶惠美',
        durationMs: 269000,
        artworkUri: 'https://cdn.test/cover.jpg',
        positionMs: 45000,
        playing: true,
        buffering: false,
        canNext: true,
        canPrevious: true,
        intentEpoch: 7,
      );
      expect(snapshot, same);
      expect(snapshot.hashCode, same.hashCode);
      expect(snapshot.loading, isFalse);

      final moved = snapshot.copyWith(
        positionMs: 50000,
        playing: false,
        loading: true,
        buffering: true,
        canNext: false,
        canPrevious: false,
        intentEpoch: 8,
      );
      expect(moved.positionMs, 50000);
      expect(moved.playing, isFalse);
      expect(moved.loading, isTrue);
      expect(moved.buffering, isTrue);
      expect(moved.canNext, isFalse);
      expect(moved.canPrevious, isFalse);
      expect(moved.intentEpoch, 8);
      expect(moved.sameMetadataAs(snapshot), isTrue);
      expect(moved, isNot(snapshot));
      expect(moved.copyWith(loading: false), isNot(moved));

      final noCover = snapshot.copyWith(artworkUri: null);
      expect(noCover.artworkUri, isNull);
      expect(noCover.sameMetadataAs(snapshot), isFalse);
      expect(snapshot.copyWith(title: '七里香').sameMetadataAs(snapshot), isFalse);
      expect(
        snapshot.copyWith(durationMs: 1).sameMetadataAs(snapshot),
        isFalse,
      );
      expect(snapshot.copyWith(id: 'x').sameMetadataAs(snapshot), isFalse);
    });

    test('NoopSystemMediaBridge 空实现可用', () async {
      const bridge = NoopSystemMediaBridge();
      expect(await bridge.events.isEmpty, isTrue);
      await bridge.update(snapshot);
      await bridge.clear();
      await bridge.dispose();
    });
  });

  group('SystemMediaSync 出站同步', () {
    test('初始空队列不清理；曲目、播放态、缓冲、元数据变化立即下发，清空队列触发 clear', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        settle(fake);
        expect(env.bridge.updates, isEmpty);
        expect(env.bridge.clearCalls, 0);

        final a = _track('a', title: 'A', artist: '甲', durationMs: 180000);
        final b = _track('b', title: 'B', durationMs: 190000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        expect(env.bridge.updates, isNotEmpty);
        var snap = env.bridge.updates.last;
        expect(snap.id, a.id);
        expect(snap.title, 'A');
        expect(snap.artist, '甲');
        expect(snap.album, '专辑');
        expect(snap.durationMs, 180000);
        expect(snap.artworkUri, isNull);
        expect(snap.positionMs, 0);
        expect(snap.playing, isTrue);
        expect(snap.buffering, isFalse);
        expect(snap.canNext, isTrue);
        expect(snap.canPrevious, isTrue);
        expect(snap.intentEpoch, 1);

        final h1 = env.audio.handles.single;
        final beforeBuffer = env.bridge.updates.length;
        h1.emitBuffering(true);
        settle(fake);
        expect(env.bridge.updates.length, beforeBuffer + 1);
        expect(env.bridge.updates.last.buffering, isTrue);

        h1.emitBuffering(false);
        settle(fake);
        final beforeDuration = env.bridge.updates.length;
        h1.emitDuration(const Duration(milliseconds: 123456));
        settle(fake);
        expect(env.bridge.updates.length, beforeDuration + 1);
        expect(env.bridge.updates.last.durationMs, 123456);

        // 封面 / 元数据变化（曲目切换）立即下发。
        final c = _track('c', title: 'C', durationMs: 150000, cover: '/c.jpg');
        env.controller.playList([c], startIndex: 0);
        settle(fake);
        snap = env.bridge.updates.last;
        expect(snap.id, c.id);
        expect(snap.artworkUri, '/c.jpg');
        expect(snap.durationMs, 150000);

        // 封面明文 HTTP 规范化为 HTTPS。
        final d = _track(
          'd',
          title: 'D',
          durationMs: 140000,
          cover: 'HTTP://cdn.test/cover.jpg',
        );
        env.controller.playList([d], startIndex: 0);
        settle(fake);
        expect(
          env.bridge.updates.last.artworkUri,
          'https://cdn.test/cover.jpg',
        );

        env.controller.playList([], startIndex: 0);
        settle(fake);
        expect(env.bridge.clearCalls, 1);
        final afterClearUpdates = env.bridge.updates.length;
        env.controller.playList([], startIndex: 0);
        settle(fake);
        expect(env.bridge.clearCalls, 1);
        expect(env.bridge.updates.length, afterClearUpdates);

        env.disposeInside(fake);
      });
    });

    test('仅进度变化按 positionInterval 节流，跳跃超阈值立即下发，暂停不周期下发', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 300000);
        env.controller.playList([a]);
        settle(fake);
        final h1 = env.audio.handles.single;
        final baseline = env.bridge.updates.length;

        // 500ms 进度：未到节流间隔，仅排程。
        h1.emitPosition(const Duration(milliseconds: 500));
        settle(fake);
        expect(env.bridge.updates.length, baseline);

        env.clock = env.clock.add(const Duration(milliseconds: 500));
        h1.emitPosition(const Duration(milliseconds: 1000));
        settle(fake);
        expect(env.bridge.updates.length, baseline);

        // 定时器到点合并下发最新进度。
        fake.elapse(const Duration(seconds: 1));
        settle(fake);
        expect(env.bridge.updates.length, baseline + 1);
        expect(env.bridge.updates.last.positionMs, 1000);

        // 时钟推进满 1s 后立即下发。
        env.clock = env.clock.add(const Duration(seconds: 1));
        h1.emitPosition(const Duration(milliseconds: 2000));
        settle(fake);
        expect(env.bridge.updates.length, baseline + 2);
        expect(env.bridge.updates.last.positionMs, 2000);

        // 跳跃 > 2s 立即下发（即使尚未到节流间隔）。
        h1.emitPosition(const Duration(milliseconds: 5000));
        settle(fake);
        expect(env.bridge.updates.length, baseline + 3);
        expect(env.bridge.updates.last.positionMs, 5000);

        // 暂停后进度事件不周期下发。
        unawaited(env.controller.pause());
        settle(fake);
        final beforePausePosition = env.bridge.updates.length;
        h1.emitPosition(const Duration(seconds: 20));
        settle(fake);
        fake.elapse(const Duration(seconds: 3));
        settle(fake);
        expect(env.bridge.updates.length, beforePausePosition);
        expect(env.bridge.updates.last.playing, isFalse);

        env.disposeInside(fake);
      });
    });

    test('单项在途队列：在途期间新快照覆盖旧待发快照', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 300000);
        env.controller.playList([a]);
        settle(fake);
        final h1 = env.audio.handles.single;

        final gate = Completer<void>();
        env.bridge.onUpdate = (_) => gate.future;
        final before = env.bridge.updates.length;
        h1.emitBuffering(true);
        settle(fake);
        expect(env.bridge.updates.length, before + 1);

        // 在途期间连续覆盖：只保留最新待发快照。
        h1.emitBuffering(false);
        settle(fake);
        h1.emitDuration(const Duration(milliseconds: 150000));
        settle(fake);
        expect(env.bridge.updates.length, before + 1);

        gate.complete();
        settle(fake);
        expect(env.bridge.updates.length, before + 2);
        expect(env.bridge.updates.last.buffering, isFalse);
        expect(env.bridge.updates.last.durationMs, 150000);

        env.bridge.onUpdate = null;
        env.disposeInside(fake);
      });
    });

    test('clear 代际保护：清空队列后旧待发快照绝不重发，新曲正常同步', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 300000);
        env.controller.playList([a]);
        settle(fake);
        final h1 = env.audio.handles.single;

        final gate = Completer<void>();
        env.bridge.onUpdate = (_) => gate.future;
        final before = env.bridge.updates.length;
        h1.emitBuffering(true);
        settle(fake);
        expect(env.bridge.updates.length, before + 1);

        unawaited(env.controller.pause());
        settle(fake);
        env.controller.playList([], startIndex: 0);
        settle(fake);
        expect(env.bridge.clearCalls, 0);

        gate.complete();
        settle(fake);
        expect(env.bridge.clearCalls, 1);
        // 旧的在途快照完成后再未重发被覆盖的旧快照。
        expect(env.bridge.updates.length, before + 1);

        env.bridge.onUpdate = null;
        final b = _track('b', durationMs: 180000);
        env.controller.playList([b]);
        settle(fake);
        expect(env.bridge.updates.last.id, b.id);
        expect(env.bridge.updates.last.playing, isTrue);

        env.disposeInside(fake);
      });
    });
  });

  group('SystemMediaSync 入站事件与焦点', () {
    test('远程命令按序驱动播放控制，seek 夹取边界并递增用户意图', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        final b = _track('b', durationMs: 220000);
        env.controller.playList([a, b]);
        settle(fake);
        var version = env.controller.userIntentVersion;

        // 连续入站事件串行按序执行。
        env.bridge.emit(
          const SystemMediaCommandEvent(SystemMediaCommand.pause),
        );
        env.bridge.emit(const SystemMediaCommandEvent(SystemMediaCommand.play));
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version + 2);
        version = env.controller.userIntentVersion;

        env.bridge.emit(
          const SystemMediaCommandEvent(SystemMediaCommand.toggle),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.userIntentVersion, version + 1);
        version = env.controller.userIntentVersion;

        env.bridge.emit(
          const SystemMediaCommandEvent(SystemMediaCommand.toggle),
        );
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version + 1);
        version = env.controller.userIntentVersion;

        env.bridge.emit(const SystemMediaCommandEvent(SystemMediaCommand.next));
        settle(fake);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.userIntentVersion, version + 1);
        version = env.controller.userIntentVersion;
        fake.elapse(const Duration(milliseconds: 140));
        settle(fake);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.playing, isTrue);

        env.bridge.emit(
          const SystemMediaCommandEvent(SystemMediaCommand.previous),
        );
        settle(fake);
        expect(env.controller.state.current?.id, a.id);
        expect(env.controller.userIntentVersion, version + 1);
        version = env.controller.userIntentVersion;
        fake.elapse(const Duration(milliseconds: 140));
        settle(fake);
        final h2 = env.audio.handles.last;
        h2.seekCalls.clear();

        env.bridge.emit(
          const SystemMediaCommandEvent(
            SystemMediaCommand.seek,
            positionMs: -500,
          ),
        );
        settle(fake);
        expect(env.controller.state.position, Duration.zero);
        expect(h2.seekCalls.last, Duration.zero);
        expect(env.controller.userIntentVersion, version + 1);
        version = env.controller.userIntentVersion;

        env.bridge.emit(
          const SystemMediaCommandEvent(
            SystemMediaCommand.seek,
            positionMs: 999999,
          ),
        );
        settle(fake);
        expect(
          env.controller.state.position,
          const Duration(milliseconds: 200000),
        );
        expect(h2.seekCalls.last, const Duration(milliseconds: 200000));
        expect(env.controller.userIntentVersion, version + 1);

        env.disposeInside(fake);
      });
    });

    test('lossTransient 焦点暂停不递增 epoch/用户意图，匹配 epoch 的 gain 自动恢复并递增 epoch', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        final epoch = env.bridge.updates.last.intentEpoch;
        final version = env.controller.userIntentVersion;

        // 旧 epoch 的 lossTransient 被忽略。
        env.bridge.emit(
          SystemMediaFocusEvent(
            AudioFocusChange.lossTransient,
            intentEpoch: epoch - 1,
          ),
        );
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version);

        env.bridge.emit(
          SystemMediaFocusEvent(
            AudioFocusChange.lossTransient,
            intentEpoch: epoch,
          ),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.userIntentVersion, version);
        expect(env.bridge.updates.last.playing, isFalse);
        expect(env.bridge.updates.last.intentEpoch, epoch);

        // 旧 epoch 的 gain 不恢复。
        env.bridge.emit(
          SystemMediaFocusEvent(AudioFocusChange.gain, intentEpoch: epoch - 1),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);

        // 匹配 epoch 的 gain 自动恢复，且不递增用户意图版本。
        env.bridge.emit(
          SystemMediaFocusEvent(AudioFocusChange.gain, intentEpoch: epoch),
        );
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version);
        expect(env.bridge.updates.last.playing, isTrue);
        expect(env.bridge.updates.last.intentEpoch, epoch + 1);

        env.disposeInside(fake);
      });
    });

    test('lossTransientCanDuck 降音不受 epoch 限制，gain 始终先取消降音', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        final version = env.controller.userIntentVersion;

        env.bridge.emit(
          const SystemMediaFocusEvent(
            AudioFocusChange.lossTransientCanDuck,
            intentEpoch: 999,
          ),
        );
        settle(fake);
        expect(env.controller.outputDucked, isTrue);
        expect(env.controller.state.volume, 0.8);
        expect(env.audio.volume, 0.2);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version);

        env.bridge.emit(
          const SystemMediaFocusEvent(AudioFocusChange.gain, intentEpoch: 0),
        );
        settle(fake);
        expect(env.controller.outputDucked, isFalse);
        expect(env.audio.volume, 0.8);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version);

        env.disposeInside(fake);
      });
    });

    test('loss/denied 调用 pauseForFocus 不递增 epoch，且之后 gain 不会自动恢复', () {
      fakeAsync((fake) {
        for (final change in [AudioFocusChange.loss, AudioFocusChange.denied]) {
          final env = SyncEnv();
          env.sync.start();
          final a = _track('a', durationMs: 200000);
          env.controller.playList([a]);
          settle(fake);
          final epoch = env.bridge.updates.last.intentEpoch;
          final version = env.controller.userIntentVersion;

          env.bridge.emit(SystemMediaFocusEvent(change, intentEpoch: epoch));
          settle(fake);
          expect(env.controller.state.playing, isFalse);
          expect(env.controller.userIntentVersion, version);
          expect(env.bridge.updates.last.intentEpoch, epoch);

          env.bridge.emit(
            SystemMediaFocusEvent(AudioFocusChange.gain, intentEpoch: epoch),
          );
          settle(fake);
          expect(env.controller.state.playing, isFalse);
          env.disposeInside(fake);
        }
      });
    });

    test('焦点暂停期间用户主动操作后 gain 不恢复', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        final epoch = env.bridge.updates.last.intentEpoch;
        final version = env.controller.userIntentVersion;

        env.bridge.emit(
          SystemMediaFocusEvent(
            AudioFocusChange.lossTransient,
            intentEpoch: epoch,
          ),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);

        // 用户远程命令恢复播放并清除瞬态暂停标记。
        env.bridge.emit(const SystemMediaCommandEvent(SystemMediaCommand.play));
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version + 1);

        // 用户再暂停，之后即使收到匹配的 gain 也不恢复。
        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        env.bridge.emit(
          SystemMediaFocusEvent(AudioFocusChange.gain, intentEpoch: epoch),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);

        env.disposeInside(fake);
      });
    });

    test('becomingNoisy 暂停并清除瞬态标记，永不自动恢复', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        final version = env.controller.userIntentVersion;

        env.bridge.emit(const SystemMediaBecomingNoisyEvent());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.userIntentVersion, version + 1);
        final epochAfterNoisy = env.bridge.updates.last.intentEpoch;
        expect(epochAfterNoisy, 2);

        env.bridge.emit(
          SystemMediaFocusEvent(
            AudioFocusChange.gain,
            intentEpoch: epochAfterNoisy,
          ),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.userIntentVersion, version + 1);

        env.disposeInside(fake);
      });
    });

    test('自动播放加载中收到 lossTransient 会取消加载，gain 恢复后重新播放', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        final gate = Completer<void>();
        final openedHandles = <FakeAudioHandle>[];
        env.audio.openHandler = (source, autoplay, startAt) async {
          await gate.future;
          final handle = FakeAudioHandle(
            source: source,
            autoplay: autoplay,
            startAt: startAt,
          );
          openedHandles.add(handle);
          return handle;
        };
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        expect(env.controller.state.loading, isTrue);
        expect(env.controller.state.playing, isFalse);
        final epoch = env.bridge.updates.last.intentEpoch;
        final version = env.controller.userIntentVersion;

        env.bridge.emit(
          SystemMediaFocusEvent(
            AudioFocusChange.lossTransient,
            intentEpoch: epoch,
          ),
        );
        settle(fake);
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.userIntentVersion, version);

        gate.complete();
        settle(fake);
        expect(openedHandles.single.disposed, isTrue);
        expect(env.controller.state.playing, isFalse);

        env.bridge.emit(
          SystemMediaFocusEvent(AudioFocusChange.gain, intentEpoch: epoch),
        );
        settle(fake);
        expect(openedHandles, hasLength(2));
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version);
        expect(env.bridge.updates.last.intentEpoch, epoch + 1);

        env.disposeInside(fake);
      });
    });
  });

  group('SystemMediaSync 降音解除与 loading 同步', () {
    void duck(SyncEnv env, FakeAsync fake) {
      env.bridge.emit(
        const SystemMediaFocusEvent(
          AudioFocusChange.lossTransientCanDuck,
          intentEpoch: 0,
        ),
      );
      settle(fake);
      expect(env.controller.outputDucked, isTrue);
      expect(env.audio.volume, 0.2);
    }

    test('降音后 loss / denied / becomingNoisy 暂停同时解除降音', () {
      fakeAsync((fake) {
        for (final change in [AudioFocusChange.loss, AudioFocusChange.denied]) {
          final env = SyncEnv();
          env.sync.start();
          final a = _track('a', durationMs: 200000);
          env.controller.playList([a]);
          settle(fake);
          duck(env, fake);
          final epoch = env.bridge.updates.last.intentEpoch;
          env.bridge.emit(SystemMediaFocusEvent(change, intentEpoch: epoch));
          settle(fake);
          expect(env.controller.state.playing, isFalse);
          expect(env.controller.outputDucked, isFalse);
          expect(env.audio.volume, 0.8);
          env.disposeInside(fake);
        }

        final noisyEnv = SyncEnv();
        noisyEnv.sync.start();
        final noisyTrack = _track('noisy', durationMs: 200000);
        noisyEnv.controller.playList([noisyTrack]);
        settle(fake);
        duck(noisyEnv, fake);
        noisyEnv.bridge.emit(const SystemMediaBecomingNoisyEvent());
        settle(fake);
        expect(noisyEnv.controller.state.playing, isFalse);
        expect(noisyEnv.controller.outputDucked, isFalse);
        expect(noisyEnv.audio.volume, 0.8);
        noisyEnv.disposeInside(fake);
      });
    });

    test('降音后 UI 暂停解除降音，再次播放保持正常音量', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        duck(env, fake);

        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.outputDucked, isFalse);
        expect(env.audio.volume, 0.8);

        unawaited(env.controller.play());
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.outputDucked, isFalse);
        expect(env.audio.volume, 0.8);

        env.disposeInside(fake);
      });
    });

    test('降音后远程 pause 命令解除降音', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        duck(env, fake);

        env.bridge.emit(
          const SystemMediaCommandEvent(SystemMediaCommand.pause),
        );
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.outputDucked, isFalse);
        expect(env.audio.volume, 0.8);

        env.disposeInside(fake);
      });
    });

    test('降音后末首自然播完暂停解除降音', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        duck(env, fake);
        final h1 = env.audio.handles.single;

        h1.emitCompleted();
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.outputDucked, isFalse);
        expect(env.audio.volume, 0.8);

        env.disposeInside(fake);
      });
    });

    test('快照携带 loading 字段并在切歌加载期间立即下发', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        final b = _track('b', durationMs: 220000);
        env.controller.playList([a, b]);
        settle(fake);
        expect(env.bridge.updates.last.loading, isFalse);
        expect(env.bridge.updates.last.playing, isTrue);
        final beforeSwitch = env.bridge.updates.length;

        env.controller.next();
        settle(fake);
        expect(env.controller.state.loading, isTrue);
        expect(env.controller.state.playing, isFalse);
        expect(env.bridge.updates.length, greaterThan(beforeSwitch));
        final loadingSnapshot = env.bridge.updates.last;
        expect(loadingSnapshot.id, b.id);
        expect(loadingSnapshot.playing, isFalse);
        expect(loadingSnapshot.loading, isTrue);

        fake.elapse(const Duration(milliseconds: 140));
        settle(fake);
        expect(env.bridge.updates.last.id, b.id);
        expect(env.bridge.updates.last.playing, isTrue);
        expect(env.bridge.updates.last.loading, isFalse);

        env.disposeInside(fake);
      });
    });
  });

  group('SystemMediaSync 生命周期与释放', () {
    test('detach 停止监听与事件处理、取消降音，不清理也不释放桥', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final a = _track('a', durationMs: 200000);
        env.controller.playList([a]);
        settle(fake);
        unawaited(env.controller.setOutputDucked(true));
        settle(fake);
        expect(env.controller.outputDucked, isTrue);
        final h1 = env.audio.handles.single;
        final updatesBefore = env.bridge.updates.length;
        final version = env.controller.userIntentVersion;

        var detached = false;
        unawaited(env.sync.detach().then((_) => detached = true));
        settle(fake);
        expect(detached, isTrue);
        expect(env.controller.outputDucked, isFalse);
        expect(env.audio.volume, 0.8);

        env.bridge.emit(
          const SystemMediaCommandEvent(SystemMediaCommand.pause),
        );
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, version);

        h1.emitPosition(const Duration(seconds: 10));
        settle(fake);
        fake.elapse(const Duration(seconds: 2));
        settle(fake);
        expect(env.bridge.updates.length, updatesBefore);
        expect(env.bridge.clearCalls, 0);
        expect(env.bridge.disposeCalls, 0);

        env.disposeInside(fake);
      });
    });

    test('dispose 幂等且顺序执行 clear -> dispose，超时保护永不卡死', () {
      fakeAsync((fake) {
        final env = SyncEnv();
        env.sync.start();
        final clearGate = Completer<void>();
        final order = <String>[];
        env.bridge.onClear = () async {
          order.add('clear-start');
          await clearGate.future;
          order.add('clear-end');
        };
        env.bridge.onDispose = () async {
          order.add('dispose');
        };

        var done = false;
        unawaited(env.sync.dispose().then((_) => done = true));
        settle(fake);
        expect(order, ['clear-start']);
        expect(env.bridge.disposeCalls, 0);
        expect(done, isFalse);

        clearGate.complete();
        settle(fake);
        expect(done, isTrue);
        expect(order, ['clear-start', 'clear-end', 'dispose']);
        expect(env.bridge.clearCalls, 1);
        expect(env.bridge.disposeCalls, 1);

        unawaited(env.sync.dispose());
        settle(fake);
        expect(env.bridge.clearCalls, 1);
        expect(env.bridge.disposeCalls, 1);
        unawaited(env.controller.dispose());
        settle(fake);

        final hangEnv = SyncEnv(
          disposeTimeout: const Duration(milliseconds: 50),
        );
        hangEnv.bridge.onClear = () => Completer<void>().future;
        hangEnv.sync.start();
        var hangDone = false;
        unawaited(hangEnv.sync.dispose().then((_) => hangDone = true));
        settle(fake);
        expect(hangEnv.bridge.clearCalls, 1);
        expect(hangEnv.bridge.disposeCalls, 0);
        expect(hangDone, isFalse);
        fake.elapse(const Duration(milliseconds: 49));
        settle(fake);
        expect(hangDone, isFalse);
        expect(hangEnv.bridge.disposeCalls, 0);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(hangDone, isTrue);
        expect(hangEnv.bridge.disposeCalls, 1);
        unawaited(hangEnv.controller.dispose());
        settle(fake);
      });
    });
  });
}
