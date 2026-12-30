import 'dart:async';
import 'dart:math' as math;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/playback/playback_controller.dart';

import 'support/fakes.dart';

void settle(FakeAsync fake, [int rounds = 40]) {
  for (var i = 0; i < rounds; i++) {
    fake.flushMicrotasks();
  }
}

void expectInvariants(PlaybackController controller) {
  final state = controller.state;
  final n = state.queue.length;
  expect(state.order.length, n, reason: 'QueueSizeMatchesOrder');
  if (n == 0) {
    expect(state.pos, -1);
    expect(state.current, isNull);
  } else {
    expect(state.pos, inInclusiveRange(0, n - 1));
    expect([...state.order]..sort(), List<int>.generate(n, (i) => i));
    expect(state.current, state.queue[state.order[state.pos]]);
  }
  expect(state.volume.isFinite, isTrue);
  expect(state.volume, inInclusiveRange(0, 1));
  expect(state.position.isNegative, isFalse);
}

void main() {
  group('PlaybackFixed.tla 不变量定向场景', () {
    test('QueueSizeMatchesOrder：playList/empty/enqueue/remove 后队列与顺序始终一致', () {
      fakeAsync((fake) {
        final core = FakeCoreApi();
        final audio = FakeAudioBackend();
        core.loadSourceHandler = (id, refresh) async =>
            UrlPlaySource('https://cdn.test/$id.mp3', fromCache: false);
        final controller = PlaybackController(
          core: core,
          audioBackend: audio,
          random: math.Random(1),
        );
        final a = neteaseTrack(1);
        final b = localTrack('b');
        final c = neteaseTrack(3);

        controller.playList([a, b, c], startIndex: 1);
        settle(fake);
        expectInvariants(controller);

        controller.enqueue(c);
        expectInvariants(controller);

        controller.moveQueueTrack(0, 3);
        expectInvariants(controller);

        controller.removeQueueTrack(2);
        expectInvariants(controller);

        controller.toggleShuffle();
        expectInvariants(controller);

        controller.playList(const []);
        expectInvariants(controller);
        expect(controller.state.queue, isEmpty);
        expect(controller.state.pos, -1);
        unawaited(controller.dispose());
        settle(fake);
      });
    });

    test('AutoSkipBounded：全不可播在任意 repeat 下最多尝试队列长度次后停播', () {
      for (final repeat in RepeatMode.values) {
        fakeAsync((fake) {
          final core = FakeCoreApi();
          final audio = FakeAudioBackend();
          core.loadSourceHandler = (id, refresh) async => null;
          final controller = PlaybackController(
            core: core,
            audioBackend: audio,
            initialRepeat: repeat,
          );
          final a = neteaseTrack(11);
          final b = neteaseTrack(12);
          controller.playList([a, b], startIndex: 0);
          settle(fake);
          expect(core.loadSourceCalls.length, lessThanOrEqualTo(2));
          if (repeat == RepeatMode.one) {
            expect(core.loadSourceCalls, hasLength(1));
            expect(controller.state.pos, 0);
          } else {
            expect(core.loadSourceCalls, hasLength(2));
          }
          expect(controller.state.playing, isFalse);
          expect(controller.state.loading, isFalse);
          expect(controller.state.error, contains('无法播放'));
          fake.elapse(const Duration(seconds: 5));
          settle(fake);
          expect(core.loadSourceCalls.length, lessThanOrEqualTo(2));
          expectInvariants(controller);
          unawaited(controller.dispose());
          settle(fake);
        });
      }
    });

    test('AutoSkipBounded：首个不可播自动跳过并在下一首可播时恢复播放', () {
      fakeAsync((fake) {
        final core = FakeCoreApi();
        final audio = FakeAudioBackend();
        core.loadSourceHandler = (id, refresh) async {
          if (id == 21) return null;
          return UrlPlaySource('https://cdn.test/$id.mp3', fromCache: false);
        };
        final controller = PlaybackController(
          core: core,
          audioBackend: audio,
          initialRepeat: RepeatMode.all,
        );
        controller.playList([neteaseTrack(21), neteaseTrack(22)], startIndex: 0);
        settle(fake);
        expect(controller.state.pos, 1);
        expect(controller.state.current?.ncmId, 22);
        expect(controller.state.playing, isTrue);
        expect(controller.state.error, '');
        expect(core.loadSourceCalls, hasLength(2));
        expectInvariants(controller);
        unawaited(controller.dispose());
        settle(fake);
      });
    });

    test('MediaPauseNeverStarts：暂停在空队列/防抖/取源/打开各阶段都不启动播放', () {
      fakeAsync((fake) {
        // 空队列
        final core = FakeCoreApi();
        final audio = FakeAudioBackend();
        final controller = PlaybackController(core: core, audioBackend: audio);
        unawaited(controller.pause());
        settle(fake);
        expect(controller.state.playing, isFalse);
        expect(controller.state.loading, isFalse);
        expect(audio.openCalls, isEmpty);
        expect(core.loadSourceCalls, isEmpty);

        // 手动 next 140ms 防抖期间暂停
        core.loadSourceHandler = (id, refresh) async =>
            UrlPlaySource('https://cdn.test/$id.mp3', fromCache: false);
        controller.playList([neteaseTrack(31), neteaseTrack(32)], startIndex: 0);
        settle(fake);
        core.loadSourceCalls.clear();
        audio.openCalls.clear();
        controller.next();
        expect(controller.state.loading, isTrue);
        unawaited(controller.pause());
        settle(fake);
        expect(controller.state.playing, isFalse);
        expect(controller.state.loading, isFalse);
        fake.elapse(const Duration(milliseconds: 500));
        settle(fake);
        expect(core.loadSourceCalls, isEmpty);
        expect(audio.openCalls, isEmpty);
        expectInvariants(controller);
        unawaited(controller.dispose());
        settle(fake);
      });

      fakeAsync((fake) {
        // 取源在途
        final core = FakeCoreApi();
        final audio = FakeAudioBackend();
        final gate = Completer<PlaySource?>();
        core.loadSourceHandler = (id, refresh) => gate.future;
        final controller = PlaybackController(core: core, audioBackend: audio);
        controller.playList([neteaseTrack(33)], startIndex: 0);
        settle(fake);
        expect(core.loadSourceCalls, hasLength(1));
        unawaited(controller.pause());
        settle(fake);
        gate.complete(
          UrlPlaySource('https://cdn.test/33.mp3', fromCache: false),
        );
        settle(fake);
        expect(audio.openCalls, isEmpty);
        expect(controller.state.playing, isFalse);
        expect(controller.state.loading, isFalse);
        expectInvariants(controller);
        unawaited(controller.dispose());
        settle(fake);
      });

      fakeAsync((fake) {
        // 打开句柄在途
        final core = FakeCoreApi();
        final audio = FakeAudioBackend();
        core.loadSourceHandler = (id, refresh) async =>
            UrlPlaySource('https://cdn.test/34.mp3', fromCache: false);
        final openGate = Completer<void>();
        late FakeAudioHandle pending;
        audio.openHandler = (source, autoplay, startAt) async {
          pending = FakeAudioHandle(
            source: source,
            autoplay: autoplay,
            startAt: startAt,
          );
          await openGate.future;
          return pending;
        };
        final controller = PlaybackController(core: core, audioBackend: audio);
        controller.playList([neteaseTrack(34)], startIndex: 0);
        settle(fake);
        expect(audio.openCalls, hasLength(1));
        unawaited(controller.pause());
        settle(fake);
        openGate.complete();
        settle(fake);
        expect(pending.disposed, isTrue);
        expect(pending.playCalls, 0);
        expect(controller.state.playing, isFalse);
        expect(controller.state.loading, isFalse);
        expectInvariants(controller);
        unawaited(controller.dispose());
        settle(fake);
      });
    });

    test('NoStuckLoadInFlight：清空队列取消待执行跳过定时器并重置 loadInFlight/autoSkip', () {
      fakeAsync((fake) {
        final core = FakeCoreApi();
        final audio = FakeAudioBackend();
        core.loadSourceHandler = (id, refresh) async =>
            UrlPlaySource('https://cdn.test/$id.mp3', fromCache: false);
        final controller = PlaybackController(core: core, audioBackend: audio);
        controller.playList([neteaseTrack(41), neteaseTrack(42)], startIndex: 0);
        settle(fake);
        core.loadSourceCalls.clear();
        audio.openCalls.clear();

        controller.next(); // 防抖定时器挂起，loadInFlight=true
        expect(controller.state.loading, isTrue);
        controller.playList(const []); // 清空队列
        expect(controller.state.queue, isEmpty);
        expect(controller.state.order, isEmpty);
        expect(controller.state.pos, -1);
        expect(controller.state.loading, isFalse);
        expect(controller.state.playing, isFalse);
        fake.elapse(const Duration(milliseconds: 500));
        settle(fake);
        expect(core.loadSourceCalls, isEmpty);
        expect(audio.openCalls, isEmpty);
        expect(controller.state.loading, isFalse);
        expectInvariants(controller);

        // 取源在途时清空队列，返回后不得打开句柄
        final gate = Completer<PlaySource?>();
        core.loadSourceHandler = (id, refresh) => gate.future;
        controller.playList([neteaseTrack(43)], startIndex: 0);
        settle(fake);
        expect(core.loadSourceCalls, hasLength(1));
        controller.playList(const []);
        settle(fake);
        gate.complete(
          UrlPlaySource('https://cdn.test/43.mp3', fromCache: false),
        );
        settle(fake);
        expect(audio.openCalls, isEmpty);
        expect(controller.state.loading, isFalse);
        expectInvariants(controller);
        unawaited(controller.dispose());
        settle(fake);
      });
    });
  });

  group('固定种子随机动作序列模糊测试', () {
    for (final seed in [101, 202, 303, 404]) {
      test('seed=$seed：随机交错动作后每步满足全部不变量', () {
        fakeAsync((fake) {
          final rng = math.Random(seed);
          final core = FakeCoreApi();
          final audio = FakeAudioBackend();
          final pool = <Track>[
            neteaseTrack(1, durationMs: 200000),
            neteaseTrack(2, durationMs: 300000),
            neteaseTrack(1, durationMs: 200000),
            localTrack('l1', durationMs: 180000),
            localTrack('l2', durationMs: 250000),
          ];
          const errorSamples = [
            'Invalid parameter',
            'failed to fetch',
            '403 无版权',
            '需要VIP',
            'rate limit',
            'boom',
            '网络异常',
          ];
          core.loadSourceHandler = (id, refresh) async {
            final roll = rng.nextInt(10);
            if (roll == 0) return null;
            if (roll == 1) {
              return FilePlaySource('/cache/$id.flac', fromCache: true);
            }
            if (roll == 2) {
              throw Exception(errorSamples[rng.nextInt(errorSamples.length)]);
            }
            return UrlPlaySource('http://cdn.test/$id.mp3', fromCache: false);
          };
          core.prefetchHandler = (id) async => false;
          final controller = PlaybackController(
            core: core,
            audioBackend: audio,
            random: math.Random(seed + 1),
          );

          Track randomTrack() => pool[rng.nextInt(pool.length)];
          FakeAudioHandle? liveHandle() {
            for (var i = audio.handles.length - 1; i >= 0; i--) {
              if (!audio.handles[i].disposed) return audio.handles[i];
            }
            return null;
          }

          const actionCount = 120;
          for (var step = 0; step < actionCount; step++) {
            final action = rng.nextInt(19);
            final wasPausedAction = action == 9 || action == 10;
            switch (action) {
              case 0:
              case 1:
                final len = rng.nextInt(4);
                controller.playList(
                  List.generate(len, (_) => randomTrack()),
                  startIndex: rng.nextInt(5) - 1,
                );
              case 2:
                controller.playList(const []);
              case 3:
                controller.enqueue(randomTrack());
              case 4:
                controller.moveQueueTrack(
                  rng.nextInt(5) - 1,
                  rng.nextInt(5) - 1,
                );
              case 5:
                controller.removeQueueTrack(rng.nextInt(5) - 1);
              case 6:
                controller.next(auto: rng.nextBool());
              case 7:
                controller.prev();
              case 8:
                unawaited(controller.play());
              case 9:
                unawaited(controller.pause());
              case 10:
                unawaited(controller.pause());
              case 11:
                unawaited(controller.togglePlay());
              case 12:
                unawaited(
                  controller.seek(
                    Duration(milliseconds: rng.nextInt(250000)),
                  ),
                );
              case 13:
                controller.toggleShuffle();
              case 14:
                controller.cycleRepeat();
              case 15:
                final handles = audio.handles;
                if (handles.isNotEmpty) {
                  final handle = handles[rng.nextInt(handles.length)];
                  if (rng.nextBool()) {
                    final live = liveHandle();
                    if (live != null) {
                      live.emitPosition(
                        Duration(milliseconds: rng.nextInt(300000)),
                      );
                    }
                  } else {
                    handle.emitCompleted();
                  }
                }
              case 16:
                final live = liveHandle();
                if (live != null) {
                  if (rng.nextBool()) {
                    final duration = controller.state.duration;
                    final ms = duration.inMilliseconds;
                    if (ms > 500) {
                      live.emitPosition(
                        Duration(milliseconds: ms - rng.nextInt(500)),
                      );
                    }
                  }
                  live.emitFailed(
                    errorSamples[rng.nextInt(errorSamples.length)],
                  );
                }
              case 17:
                fake.elapse(const Duration(seconds: 4));
              case 18:
                final len = 1 + rng.nextInt(3);
                core.session = PlaybackSession(
                  queue: List.generate(len, (_) => randomTrack()),
                  order: List.generate(
                    len + rng.nextInt(2) - 1,
                    (_) => rng.nextInt(len + 2) - 1,
                  ),
                  pos: rng.nextInt(len + 3) - 1,
                  currentTime: Duration(milliseconds: rng.nextInt(150000) - 1000),
                  wasPlaying: rng.nextBool(),
                );
                unawaited(controller.restoreSession());
            }
            settle(fake, 60);
            if (rng.nextInt(4) == 0) {
              fake.elapse(Duration(milliseconds: rng.nextInt(1500)));
              settle(fake, 60);
            }
            expectInvariants(controller);
            if (wasPausedAction) {
              expect(
                controller.state.playing,
                isFalse,
                reason: 'MediaPauseNeverStarts step=$step',
              );
            }
          }

          // 收尾：排空在途加载/重试，清空队列后不得卡在 loading。
          fake.elapse(const Duration(seconds: 2));
          settle(fake, 80);
          expectInvariants(controller);
          controller.playList(const []);
          settle(fake, 80);
          fake.elapse(const Duration(seconds: 5));
          settle(fake, 80);
          expect(controller.state.loading, isFalse);
          expect(controller.state.queue, isEmpty);
          expect(controller.state.pos, -1);
          expectInvariants(controller);

          unawaited(controller.dispose());
          settle(fake);
          fake.elapse(const Duration(milliseconds: 500));
          settle(fake);
        });
      });
    }
  });
}
