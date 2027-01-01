import 'dart:async';
import 'dart:math' as math;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/audio/audio_backend.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/playback/playback_controller.dart';
import 'package:slim_music/src/playback/playback_state.dart';

import 'support/fakes.dart';

class LogEntry {
  LogEntry(this.event, this.data);
  final String event;
  final Map<String, Object?> data;
}

class PrefEvent {
  PrefEvent({this.volume, this.shuffle, this.repeat});
  final double? volume;
  final bool? shuffle;
  final RepeatMode? repeat;
}

class TestEnv {
  TestEnv({
    math.Random? random,
    double initialVolume = 0.8,
    bool initialShuffle = false,
    RepeatMode initialRepeat = RepeatMode.off,
  }) {
    core = FakeCoreApi();
    audio = FakeAudioBackend();
    core.loadSourceHandler = (id, refresh) async =>
        UrlPlaySource('https://cdn.test/$id.mp3', fromCache: false);
    controller = PlaybackController(
      core: core,
      audioBackend: audio,
      random: random,
      initialVolume: initialVolume,
      initialShuffle: initialShuffle,
      initialRepeat: initialRepeat,
      logger: (event, data) => logs.add(LogEntry(event, data)),
      onPlaybackPrefsChanged: ({volume, shuffle, repeat}) {
        prefEvents.add(
          PrefEvent(volume: volume, shuffle: shuffle, repeat: repeat),
        );
      },
    );
  }

  late final FakeCoreApi core;
  late final FakeAudioBackend audio;
  late final PlaybackController controller;
  final List<LogEntry> logs = [];
  final List<PrefEvent> prefEvents = [];

  void disposeInside(FakeAsync fake) {
    unawaited(controller.dispose());
    settle(fake);
  }
}

void settle(FakeAsync fake, [int rounds = 40]) {
  for (var i = 0; i < rounds; i++) {
    fake.flushMicrotasks();
  }
}

void main() {
  group('切歌立即停旧曲与加载代际', () {
    test('手动 next 立即停旧曲并归零，140ms 后只取最终目标，旧事件被隔离', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(101, title: '晴天', durationMs: 269000);
        final b = neteaseTrack(102, title: '七里香', durationMs: 299000);
        final c = neteaseTrack(103, title: '稻香', durationMs: 223000);
        final bSource = Completer<PlaySource?>();
        env.core.loadSourceHandler = (id, refresh) {
          if (id == 101) {
            return Future.value(
              UrlPlaySource('https://cdn.test/a.mp3', fromCache: false),
            );
          }
          if (id == 102) return bSource.future;
          return Future.value(
            UrlPlaySource('https://cdn.test/c.mp3', fromCache: false),
          );
        };

        env.controller.playList([a, b, c], startIndex: 0);
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.audio.openCalls, hasLength(1));
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 50));
        expect(env.controller.state.position, const Duration(seconds: 50));

        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();
        env.controller.next();

        // 同步立即停旧曲、切目标元数据与时长
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.error, '');
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.duration, const Duration(seconds: 299));
        expect(env.controller.state.loading, isTrue);
        expect(h1.disposed, isTrue);
        expect(h1.disposeCalls, 1);

        // 旧句柄迟到事件被隔离
        h1.emitPosition(const Duration(seconds: 123));
        h1.emitPlaying(true);
        h1.emitDuration(const Duration(seconds: 999));
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.duration, const Duration(seconds: 299));
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.pos, 1);

        expect(env.core.loadSourceCalls, isEmpty);
        fake.elapse(const Duration(milliseconds: 139));
        settle(fake);
        expect(env.core.loadSourceCalls, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.core.loadSourceCalls.single.ncmId, 102);
        expect(env.core.loadSourceCalls.single.refresh, isFalse);
        expect(env.audio.openCalls, isEmpty);
        expect(env.controller.state.playing, isFalse);

        bSource.complete(
          UrlPlaySource('https://cdn.test/b.mp3', fromCache: false),
        );
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        final openCall = env.audio.openCalls.single;
        expect(openCall.autoplay, isTrue);
        expect(openCall.startAt, Duration.zero);
        expect(
          (openCall.source as NetworkAudioSource).url,
          'https://cdn.test/b.mp3',
        );
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.duration, const Duration(seconds: 299));
        env.disposeInside(fake);
      });
    });

    test('连点 3 次 next 合并为 140ms 后一次最终目标加载，时长实时跟进', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(201, title: 'A', durationMs: 100000);
        final b = neteaseTrack(202, title: 'B', durationMs: 200000);
        final c = neteaseTrack(203, title: 'C', durationMs: 210000);
        final d = neteaseTrack(204, title: 'D', durationMs: 220000);

        env.controller.playList([a, b, c, d], startIndex: 0);
        settle(fake);
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.next();
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.title, 'B');
        expect(env.controller.state.duration, const Duration(seconds: 200));
        env.controller.next();
        expect(env.controller.state.pos, 2);
        expect(env.controller.state.current?.title, 'C');
        expect(env.controller.state.duration, const Duration(seconds: 210));
        env.controller.next();
        expect(env.controller.state.pos, 3);
        expect(env.controller.state.current?.title, 'D');
        expect(env.controller.state.duration, const Duration(seconds: 220));
        expect(env.controller.state.playing, isFalse);
        expect(env.core.loadSourceCalls, isEmpty);
        expect(env.audio.openCalls, isEmpty);

        fake.elapse(const Duration(milliseconds: 139));
        settle(fake);
        expect(env.core.loadSourceCalls, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.core.loadSourceCalls.single.ncmId, 204);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.current?.id, d.id);
        env.disposeInside(fake);
      });
    });

    test('曲末 next(auto:true) 立即停旧曲并立即加载，不等待 140ms', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(301, title: 'A', durationMs: 200000);
        final b = neteaseTrack(302, title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 150));
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.next(auto: true);

        expect(env.controller.state.pos, 1);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.duration, const Duration(seconds: 300));
        expect(h1.disposed, isTrue);
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, hasLength(1));
        expect(env.audio.openCalls.single.autoplay, isTrue);
        expect(env.controller.state.playing, isTrue);
        env.disposeInside(fake);
      });
    });

    test('repeat=one 的 auto next 只 seek(0) 并确保播放，不停止不重载', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(311, title: 'A', durationMs: 200000);
        final b = neteaseTrack(312, title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        env.controller.applyPlaybackPrefs(
          shuffle: false,
          repeat: RepeatMode.one,
        );
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 120));
        expect(env.controller.state.playing, isTrue);
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();
        h1.seekCalls.clear();
        h1.playCalls = 0;
        h1.pauseCalls = 0;
        h1.disposeCalls = 0;

        env.controller.next(auto: true);
        settle(fake);

        expect(env.controller.state.pos, 0);
        expect(h1.disposed, isFalse);
        expect(h1.disposeCalls, 0);
        expect(h1.pauseCalls, 0);
        expect(h1.seekCalls, contains(Duration.zero));
        expect(h1.playCalls, 1);
        expect(env.core.loadSourceCalls, isEmpty);
        expect(env.audio.openCalls, isEmpty);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.duration, const Duration(seconds: 200));

        h1.emitPosition(const Duration(seconds: 12));
        expect(env.controller.state.position, const Duration(seconds: 12));
        env.disposeInside(fake);
      });
    });

    test('prev 已加载且进度 >3s 仅 seek(0)，不停播不重载', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(401, title: 'A', durationMs: 200000);
        final b = neteaseTrack(402, title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 1);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 50));
        expect(env.controller.state.position, const Duration(seconds: 50));
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();
        h1.pauseCalls = 0;
        h1.disposeCalls = 0;
        h1.seekCalls.clear();

        env.controller.prev();
        settle(fake);

        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.position, Duration.zero);
        expect(h1.pauseCalls, 0);
        expect(h1.disposeCalls, 0);
        expect(h1.disposed, isFalse);
        expect(h1.seekCalls, contains(Duration.zero));
        expect(env.core.loadSourceCalls, isEmpty);
        expect(env.audio.openCalls, isEmpty);
        env.disposeInside(fake);
      });
    });

    test('next 防抖期间 prev 按控制器当前进度（未加载）切上一首而非读旧进度', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(411, title: 'A', durationMs: 200000);
        final b = neteaseTrack(412, title: 'B', durationMs: 300000);
        final c = neteaseTrack(413, title: 'C', durationMs: 250000);
        env.controller.playList([a, b, c], startIndex: 1);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 50));

        env.controller.next();
        expect(env.controller.state.pos, 2);
        expect(env.controller.state.current?.id, c.id);
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.playing, isFalse);

        env.controller.prev();
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.duration, const Duration(seconds: 300));
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.playing, isFalse);
        expect(h1.seekCalls, isEmpty);

        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();
        fake.elapse(const Duration(milliseconds: 140));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.core.loadSourceCalls.single.ncmId, b.ncmId);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.current?.id, b.id);
        env.disposeInside(fake);
      });
    });

    test('playList 切歌单立即停旧曲并预填新首曲时长', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(501, title: 'A', durationMs: 200000);
        final b = neteaseTrack(502, title: 'B', durationMs: 300000);
        final c = localTrack('c', title: 'C', durationMs: 180000);
        final d = localTrack('d', title: 'D', durationMs: 190000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 42));
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.playList([c, d], startIndex: 0);
        expect(env.controller.state.queue.map((t) => t.id).toList(), [
          c.id,
          d.id,
        ]);
        expect(env.controller.state.pos, 0);
        expect(env.controller.state.current?.id, c.id);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.error, '');
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.duration, const Duration(seconds: 180));
        expect(h1.disposed, isTrue);
        expect(env.audio.openCalls, isEmpty);
        expect(env.core.loadSourceCalls, isEmpty);

        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.audio.openCalls.single.source, isA<FileAudioSource>());
        expect(
          (env.audio.openCalls.single.source as FileAudioSource).path,
          '/music/c.flac',
        );
        expect(env.audio.openCalls.single.autoplay, isTrue);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.current?.id, c.id);
        env.disposeInside(fake);
      });
    });

    test('removeQueueTrack 移除当前曲停旧曲切下一首；移除末首不自动播放；移除非当前曲不影响播放', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(511, title: 'A', durationMs: 200000);
        final b = neteaseTrack(512, title: 'B', durationMs: 300000);
        final c = neteaseTrack(513, title: 'C', durationMs: 250000);
        env.controller.playList([a, b, c], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 20));
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.removeQueueTrack(0);
        expect(env.controller.state.queue.map((t) => t.id).toList(), [
          b.id,
          c.id,
        ]);
        expect(env.controller.state.pos, 0);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.duration, const Duration(seconds: 300));
        expect(env.controller.state.error, '');
        expect(h1.disposed, isTrue);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.audio.openCalls.single.autoplay, isTrue);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.current?.id, b.id);

        // 移除末首当前曲：停在新的末首且不自动播放
        final env2 = TestEnv();
        final a2 = neteaseTrack(521, title: 'A', durationMs: 200000);
        final b2 = neteaseTrack(522, title: 'B', durationMs: 300000);
        env2.controller.playList([a2, b2], startIndex: 1);
        settle(fake);
        final h2 = env2.audio.handles[0];
        h2.emitPosition(const Duration(seconds: 30));
        env2.audio.openCalls.clear();
        env2.controller.removeQueueTrack(1);
        expect(env2.controller.state.queue.map((t) => t.id).toList(), [a2.id]);
        expect(env2.controller.state.pos, 0);
        expect(env2.controller.state.current?.id, a2.id);
        expect(env2.controller.state.playing, isFalse);
        expect(env2.controller.state.position, Duration.zero);
        expect(env2.controller.state.duration, const Duration(seconds: 200));
        expect(h2.disposed, isTrue);
        settle(fake);
        expect(env2.audio.openCalls, hasLength(1));
        expect(env2.audio.openCalls.single.autoplay, isFalse);
        expect(env2.audio.handles.last.playCalls, 0);
        expect(env2.controller.state.playing, isFalse);
        expect(env2.controller.state.current?.id, a2.id);
        env2.disposeInside(fake);

        // 移除非当前曲：不重启、不重置进度
        final env3 = TestEnv();
        final a3 = neteaseTrack(531, title: 'A', durationMs: 200000);
        final b3 = neteaseTrack(532, title: 'B', durationMs: 300000);
        final c3 = neteaseTrack(533, title: 'C', durationMs: 250000);
        env3.controller.playList([a3, b3, c3], startIndex: 0);
        settle(fake);
        final h3 = env3.audio.handles[0];
        h3.emitPosition(const Duration(seconds: 20));
        env3.core.loadSourceCalls.clear();
        env3.audio.openCalls.clear();
        h3.pauseCalls = 0;
        h3.disposeCalls = 0;

        env3.controller.removeQueueTrack(2);
        settle(fake);
        expect(env3.controller.state.queue.map((t) => t.id).toList(), [
          a3.id,
          b3.id,
        ]);
        expect(env3.controller.state.pos, 0);
        expect(env3.controller.state.playing, isTrue);
        expect(env3.controller.state.position, const Duration(seconds: 20));
        expect(h3.disposed, isFalse);
        expect(h3.pauseCalls, 0);
        expect(h3.disposeCalls, 0);
        expect(env3.audio.openCalls, isEmpty);
        expect(env3.core.loadSourceCalls, isEmpty);
        env3.disposeInside(fake);
        env.disposeInside(fake);
      });
    });

    test('duration 事件只接受 >0 值，不覆盖 Track.durationMs 预填', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(601, title: 'A', durationMs: 200000);
        final b = neteaseTrack(602, title: 'B', durationMs: 299000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 10));
        env.controller.next();
        expect(env.controller.state.duration, const Duration(seconds: 299));
        h1.emitDuration(const Duration(seconds: 999));
        expect(env.controller.state.duration, const Duration(seconds: 299));
        fake.elapse(const Duration(milliseconds: 140));
        settle(fake);
        final h2 = env.audio.handles.last;
        h2.emitDuration(Duration.zero);
        expect(env.controller.state.duration, const Duration(seconds: 299));
        h2.emitDuration(const Duration(milliseconds: -100));
        expect(env.controller.state.duration, const Duration(seconds: 299));
        h2.emitDuration(const Duration(milliseconds: 123500));
        expect(
          env.controller.state.duration,
          const Duration(milliseconds: 123500),
        );
        env.disposeInside(fake);
      });
    });
  });

  group('togglePlay 在途边界与防抖升级', () {
    test('140ms 防抖期间 togglePlay 立即取消防抖并加载，不重复取链', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(701, title: 'A', durationMs: 200000);
        final b = neteaseTrack(702, title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.next();
        expect(env.core.loadSourceCalls, isEmpty);
        expect(env.controller.state.playing, isFalse);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.core.loadSourceCalls.single.ncmId, b.ncmId);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.playing, isTrue);

        fake.elapse(const Duration(milliseconds: 200));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        env.disposeInside(fake);
      });
    });

    test('loadInFlight && loadAutoplay=true 时 togglePlay 不重复取链', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(711, title: 'A', durationMs: 200000);
        final b = neteaseTrack(712, title: 'B', durationMs: 300000);
        final bSource = Completer<PlaySource?>();
        env.core.loadSourceHandler = (id, refresh) {
          if (id == 711) {
            return Future.value(
              UrlPlaySource('https://cdn.test/a.mp3', fromCache: false),
            );
          }
          return bSource.future;
        };
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.next();
        fake.elapse(const Duration(milliseconds: 140));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, isEmpty);
        expect(env.controller.state.playing, isFalse);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, isEmpty);
        expect(env.controller.state.playing, isFalse);

        bSource.complete(
          UrlPlaySource('https://cdn.test/b.mp3', fromCache: false),
        );
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.audio.openCalls.single.autoplay, isTrue);
        expect(env.controller.state.playing, isTrue);
        env.disposeInside(fake);
      });
    });

    test('loadAutoplay=false 预加载期间 togglePlay 升级为播放且不重复取链（resolve 在途）', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(721, title: 'A', durationMs: 200000);
        final b = neteaseTrack(722, title: 'B', durationMs: 300000);
        final aSource = Completer<PlaySource?>();
        env.core.loadSourceHandler = (id, refresh) {
          if (id == 722) {
            return Future.value(
              UrlPlaySource('https://cdn.test/b.mp3', fromCache: false),
            );
          }
          return aSource.future;
        };
        env.controller.playList([a, b], startIndex: 1);
        settle(fake);
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        env.controller.removeQueueTrack(1);
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.core.loadSourceCalls.single.ncmId, a.ncmId);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.loading, isTrue);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.controller.state.loading, isTrue);

        aSource.complete(
          UrlPlaySource('https://cdn.test/a.mp3', fromCache: false),
        );
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.current?.id, a.id);
        env.disposeInside(fake);
      });
    });

    test('loadAutoplay=false 且 open 在途期间 togglePlay 完成后立即 play()', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(731, title: 'A', durationMs: 200000);
        final b = neteaseTrack(732, title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 1);
        settle(fake);
        env.core.loadSourceCalls.clear();
        env.audio.openCalls.clear();

        final gate = Completer<void>();
        FakeAudioHandle? pendingHandle;
        env.audio.openHandler = (source, autoplay, startAt) async {
          pendingHandle = FakeAudioHandle(
            source: source,
            autoplay: autoplay,
            startAt: startAt,
          );
          await gate.future;
          return pendingHandle!;
        };

        env.controller.removeQueueTrack(1);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.audio.openCalls.single.autoplay, isFalse);
        expect(pendingHandle, isNotNull);
        expect(pendingHandle!.playCalls, 0);
        expect(env.controller.state.loading, isTrue);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.loading, isTrue);
        expect(pendingHandle!.playCalls, 0);

        gate.complete();
        settle(fake);
        expect(pendingHandle!.playCalls, 1);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.current?.id, a.id);
        env.disposeInside(fake);
      });
    });

    test('restoreSession 保留 seekTo、一律 pause 打开且期间抑制写回', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: '晴天', durationMs: 269000);
        final b = localTrack('b', title: '七里香', durationMs: 299000);
        env.core.session = PlaybackSession(
          queue: [a, b],
          order: const [0, 1],
          pos: 0,
          currentTime: const Duration(milliseconds: 87500),
          wasPlaying: true,
        );

        unawaited(env.controller.restoreSession());
        settle(fake);

        expect(env.audio.openCalls, hasLength(1));
        final open = env.audio.openCalls.single;
        expect(open.source, isA<FileAudioSource>());
        expect((open.source as FileAudioSource).path, '/music/a.flac');
        expect(open.autoplay, isFalse);
        expect(open.startAt, const Duration(milliseconds: 87500));
        expect(env.controller.state.pos, 0);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.loading, isFalse);
        expect(
          env.controller.state.position,
          const Duration(milliseconds: 87500),
        );
        expect(env.controller.state.duration, const Duration(seconds: 269));
        expect(env.core.savedSessions, isEmpty);

        fake.elapse(const Duration(milliseconds: 999));
        settle(fake);
        expect(env.core.savedSessions, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.savedSessions, hasLength(1));
        final snap = env.core.savedSessions.single;
        expect(snap.queue.map((t) => t.id).toList(), [a.id, b.id]);
        expect(snap.order, [0, 1]);
        expect(snap.pos, 0);
        expect(snap.currentTime, const Duration(milliseconds: 87500));
        expect(snap.wasPlaying, isFalse);
        env.disposeInside(fake);
      });
    });
  });

  group('曲末推进去重、卡顿恢复与错误处理', () {
    test('AudioCompleted 与近曲末 AudioFailed 共用 600ms 去重', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 300000);
        final c = localTrack('c', title: 'C', durationMs: 250000);
        env.controller.playList([a, b, c], startIndex: 0);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        final h1 = env.audio.handles[0];

        h1.emitCompleted();
        settle(fake);
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.playing, isTrue);
        expect(env.audio.openCalls, hasLength(2));
        final h2 = env.audio.handles[1];

        // 600ms 内近曲末 error 与重复 completed 均不连跳
        h2.emitPosition(const Duration(milliseconds: 299500));
        h2.emitFailed('stream ended with error');
        h2.emitCompleted();
        settle(fake);
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.error, '');
        expect(env.audio.openCalls, hasLength(2));

        fake.elapse(const Duration(milliseconds: 599));
        settle(fake);
        h2.emitCompleted();
        settle(fake);
        expect(env.controller.state.pos, 1);

        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        h2.emitCompleted();
        settle(fake);
        expect(env.controller.state.pos, 2);
        expect(env.controller.state.current?.id, c.id);
        expect(env.controller.state.playing, isTrue);
        expect(env.audio.openCalls, hasLength(3));
        env.disposeInside(fake);
      });
    });

    test('近曲末 AudioFailed 在播放意图下触发曲末推进', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(milliseconds: 199500));
        h1.emitFailed('near end error');
        settle(fake);
        expect(env.controller.state.pos, 1);
        expect(env.controller.state.current?.id, b.id);
        expect(env.controller.state.playing, isTrue);
        expect(env.audio.openCalls, hasLength(2));
        env.disposeInside(fake);
      });
    });

    test('暂停状态收到 AudioFailed 不弹窗不恢复', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        final h1 = env.audio.handles[0];
        final opensBefore = env.audio.openCalls.length;
        h1.emitPosition(const Duration(seconds: 10));
        h1.emitFailed('boom');
        settle(fake);
        expect(env.controller.state.error, '');
        expect(env.controller.state.playing, isFalse);
        expect(env.audio.openCalls.length, opensBefore);
        expect(h1.disposed, isFalse);
        env.disposeInside(fake);
      });
    });

    test('播放意图 4s 无进度推进触发有界恢复（最多 3 次，首次不强制刷新）', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(801, title: 'T801', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.playing, isTrue);

        fake.elapse(const Duration(seconds: 4));
        settle(fake);
        expect(env.core.loadSourceCalls.map((c) => c.refresh).toList(), [
          false,
          false,
        ]);
        expect(env.audio.openCalls, hasLength(2));
        expect(env.controller.state.playing, isTrue);

        fake.elapse(const Duration(seconds: 4));
        settle(fake);
        expect(env.core.loadSourceCalls.map((c) => c.refresh).toList(), [
          false,
          false,
          true,
        ]);
        expect(env.audio.openCalls, hasLength(3));
        expect(env.controller.state.playing, isTrue);

        fake.elapse(const Duration(seconds: 4));
        settle(fake);
        expect(env.core.loadSourceCalls.map((c) => c.refresh).toList(), [
          false,
          false,
          true,
          true,
        ]);
        expect(env.audio.openCalls, hasLength(4));

        fake.elapse(const Duration(seconds: 4));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(4));
        expect(env.audio.openCalls, hasLength(4));
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.error, contains('播放卡住'));
        env.disposeInside(fake);
      });
    });

    test('曾卡顿恢复后若重新有进度推进，恢复计数重置', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(811, title: 'T811', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        fake.elapse(const Duration(seconds: 4));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(2));
        expect(env.core.loadSourceCalls.last.refresh, isFalse);
        final h2 = env.audio.handles.last;
        h2.emitPosition(const Duration(seconds: 5));
        settle(fake);
        fake.elapse(const Duration(seconds: 4));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(3));
        expect(env.core.loadSourceCalls.last.refresh, isFalse);
        env.disposeInside(fake);
      });
    });

    test('播放中媒体错误有界恢复 3 次后停播显示中文错误', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(821, title: 'T821', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));

        env.audio.handles.last.emitFailed('media error 1');
        settle(fake);
        expect(env.core.loadSourceCalls.map((c) => c.refresh).toList(), [
          false,
          false,
        ]);
        expect(env.audio.openCalls, hasLength(2));
        expect(env.controller.state.playing, isTrue);

        env.audio.handles.last.emitFailed('media error 2');
        settle(fake);
        expect(env.core.loadSourceCalls.map((c) => c.refresh).toList(), [
          false,
          false,
          true,
        ]);
        expect(env.audio.openCalls, hasLength(3));

        env.audio.handles.last.emitFailed('media error 3');
        settle(fake);
        expect(env.core.loadSourceCalls.map((c) => c.refresh).toList(), [
          false,
          false,
          true,
          true,
        ]);
        expect(env.audio.openCalls, hasLength(4));

        env.audio.handles.last.emitFailed('media error 4');
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(4));
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.error, contains('播放出错'));
        env.disposeInside(fake);
      });
    });
  });

  group('暂停换缓存、预取与持久化', () {
    test('暂停时网易云 URL 静默换为已缓存文件句柄并保持暂停在原进度', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(901, title: 'A', durationMs: 200000);
        var calls = 0;
        env.core.loadSourceHandler = (id, refresh) async {
          calls++;
          if (calls == 1) {
            return UrlPlaySource('https://cdn.test/a.mp3', fromCache: false);
          }
          if (calls == 2) {
            return FilePlaySource('/cache/a.flac', fromCache: true);
          }
          return UrlPlaySource('https://cdn.test/a.mp3', fromCache: false);
        };
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 10));
        expect(env.controller.state.position, const Duration(seconds: 10));

        unawaited(env.controller.pause());
        settle(fake);

        expect(env.core.loadSourceCalls, hasLength(2));
        expect(env.core.loadSourceCalls.last.refresh, isFalse);
        expect(env.audio.openCalls, hasLength(2));
        final swapOpen = env.audio.openCalls.last;
        expect(swapOpen.source, isA<FileAudioSource>());
        expect((swapOpen.source as FileAudioSource).path, '/cache/a.flac');
        expect(swapOpen.autoplay, isFalse);
        expect(swapOpen.startAt, const Duration(seconds: 10));
        expect(h1.disposed, isTrue);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.position, const Duration(seconds: 10));
        expect(env.controller.state.current?.id, a.id);

        // 换缓存完成后不递归触发暂停换缓存
        final h2 = env.audio.handles.last;
        h2.emitPlaying(false);
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(2));
        env.disposeInside(fake);
      });
    });

    test('未近曲末且暂停检查到缓存文件才换源；近曲末不触发', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(911, title: 'A', durationMs: 200000);
        env.core.loadSourceHandler = (id, refresh) async =>
            UrlPlaySource('https://cdn.test/a.mp3', fromCache: false);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(milliseconds: 199500));
        unawaited(env.controller.pause());
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, hasLength(1));
        expect(h1.disposed, isFalse);
        env.disposeInside(fake);
      });
    });

    test('暂停换缓存期间用户点播则取消换源并保证可播', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(921, title: 'A', durationMs: 200000);
        final cacheSource = Completer<PlaySource?>();
        var calls = 0;
        env.core.loadSourceHandler = (id, refresh) {
          calls++;
          if (calls == 1) {
            return Future.value(
              UrlPlaySource('https://cdn.test/a.mp3', fromCache: false),
            );
          }
          return cacheSource.future;
        };
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 10));
        unawaited(env.controller.pause());
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(2));
        expect(env.controller.state.playing, isFalse);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(h1.playCalls, 1);

        cacheSource.complete(FilePlaySource('/cache/a.flac', fromCache: true));
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(h1.disposed, isFalse);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.current?.id, a.id);
        env.disposeInside(fake);
      });
    });

    test('预取：repeat=one 不预取另一首；入队/切歌强制预取；剩余 <=40s 预取并去重同 id', () {
      fakeAsync((fake) {
        final env = TestEnv(initialRepeat: RepeatMode.one);
        final a = neteaseTrack(931, title: 'A', durationMs: 200000);
        final b = neteaseTrack(932, title: 'B', durationMs: 200000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        expect(env.core.prefetchCalls, isEmpty);

        env.controller.cycleRepeat(); // one -> off
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 100)); // remain 100s
        expect(env.core.prefetchCalls, isEmpty);
        h1.emitPosition(const Duration(seconds: 165)); // remain 35s
        expect(env.core.prefetchCalls, [b.ncmId]);
        h1.emitPosition(const Duration(seconds: 166)); // 同 id 去重
        expect(env.core.prefetchCalls, [b.ncmId]);

        final env2 = TestEnv();
        env2.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env2.core.prefetchCalls, isEmpty);
        env2.controller.enqueue(b);
        expect(env2.core.prefetchCalls, [b.ncmId]);
        env2.disposeInside(fake);
        env.disposeInside(fake);
      });
    });

    test('状态变化防抖写入 playback.json，seek 重置防抖', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 300000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        expect(env.core.savedSessions, isEmpty);
        fake.elapse(const Duration(milliseconds: 399));
        settle(fake);
        expect(env.core.savedSessions, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.savedSessions, hasLength(1));
        final snap = env.core.savedSessions.single;
        expect(snap.queue.map((t) => t.id).toList(), [a.id, b.id]);
        expect(snap.order, [0, 1]);
        expect(snap.pos, 0);
        expect(snap.wasPlaying, isFalse);

        env.core.savedSessions.clear();
        unawaited(env.controller.seek(const Duration(seconds: 30)));
        settle(fake);
        fake.elapse(const Duration(milliseconds: 200));
        unawaited(env.controller.seek(const Duration(seconds: 40)));
        settle(fake);
        fake.elapse(const Duration(milliseconds: 399));
        settle(fake);
        expect(env.core.savedSessions, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.savedSessions, hasLength(1));
        expect(
          env.core.savedSessions.single.currentTime,
          const Duration(seconds: 40),
        );
        env.disposeInside(fake);
      });
    });

    test('进度更新约每 2 秒节流安排一次持久化', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 200000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        fake.elapse(const Duration(milliseconds: 400));
        settle(fake);
        env.core.savedSessions.clear();

        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 12));
        settle(fake);
        fake.elapse(const Duration(milliseconds: 1499));
        settle(fake);
        expect(env.core.savedSessions, isEmpty);
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.savedSessions, hasLength(1));
        expect(
          env.core.savedSessions.single.currentTime,
          const Duration(seconds: 12),
        );

        // 2s 冷却窗口内的后续进度不重复安排
        h1.emitPosition(const Duration(seconds: 13));
        settle(fake);
        fake.elapse(const Duration(milliseconds: 1600));
        settle(fake);
        expect(env.core.savedSessions, hasLength(1));

        fake.elapse(const Duration(milliseconds: 500));
        h1.emitPosition(const Duration(seconds: 14));
        settle(fake);
        fake.elapse(const Duration(milliseconds: 1500));
        settle(fake);
        expect(env.core.savedSessions, hasLength(2));
        expect(
          env.core.savedSessions.last.currentTime,
          const Duration(seconds: 14),
        );
        env.disposeInside(fake);
      });
    });
  });

  group('URL 规范化、瞬时重试与诊断日志', () {
    test('网易云 URL http 规范化一次为 https，诊断日志不记录签名 URL', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(1001, title: 'A', durationMs: 200000);
        env.core.loadSourceHandler = (id, refresh) async => UrlPlaySource(
          'HTTP://cdn.test/stream.mp3?sign=SECRET',
          fromCache: false,
        );
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(
          (env.audio.openCalls.single.source as NetworkAudioSource).url,
          'https://cdn.test/stream.mp3?sign=SECRET',
        );
        expect(env.logs, isNotEmpty);
        for (final entry in env.logs) {
          final text = '${entry.event} ${entry.data.values.join(' ')}';
          expect(text.contains('SECRET'), isFalse);
          expect(text.contains('cdn.test'), isFalse);
        }
        env.disposeInside(fake);
      });
    });

    test('取源瞬时错误静默延迟 220ms 并 forceRefresh=true 重试一次', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(1011, title: 'A', durationMs: 200000);
        var calls = 0;
        env.core.loadSourceHandler = (id, refresh) async {
          calls++;
          if (calls == 1) throw Exception('Invalid parameter');
          return UrlPlaySource('https://cdn.test/a.mp3', fromCache: false);
        };
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.controller.state.loading, isTrue);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.error, '');
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, isEmpty);

        fake.elapse(const Duration(milliseconds: 219));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));

        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(2));
        expect(env.core.loadSourceCalls.last.refresh, isTrue);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.error, '');
        env.disposeInside(fake);
      });
    });

    test('打开句柄瞬时错误同样延迟 220ms 重试一次', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        var opens = 0;
        env.audio.openHandler = (source, autoplay, startAt) async {
          opens++;
          if (opens == 1) throw Exception('failed to fetch');
          final handle = FakeAudioHandle(
            source: source,
            autoplay: autoplay,
            startAt: startAt,
          );
          env.audio.handles.add(handle);
          return handle;
        };
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        expect(env.controller.state.loading, isTrue);
        expect(env.controller.state.error, '');
        expect(env.controller.state.playing, isFalse);

        fake.elapse(const Duration(milliseconds: 219));
        settle(fake);
        expect(env.audio.openCalls, hasLength(1));
        fake.elapse(const Duration(milliseconds: 1));
        settle(fake);
        expect(env.audio.openCalls, hasLength(2));
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.error, '');
        env.disposeInside(fake);
      });
    });

    test('非瞬时错误直接显示中文错误且不重试', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = neteaseTrack(1021, title: 'A', durationMs: 200000);
        env.core.loadSourceHandler = (id, refresh) async =>
            throw Exception('无版权');
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.error, contains('无法播放'));
        expect(env.core.loadSourceCalls, hasLength(1));
        expect(env.audio.openCalls, isEmpty);
        fake.elapse(const Duration(seconds: 1));
        settle(fake);
        expect(env.core.loadSourceCalls, hasLength(1));
        env.disposeInside(fake);
      });
    });
  });

  group('play/pause 幂等、偏好回调与队列操作', () {
    test('空队列与已暂停时 pause 严格 no-op，play/pause/toggle 正常切换', () {
      fakeAsync((fake) {
        final env = TestEnv();
        unawaited(env.controller.pause());
        unawaited(env.controller.play());
        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.queue, isEmpty);
        expect(env.controller.state.pos, -1);
        expect(env.controller.state.playing, isFalse);
        expect(env.audio.openCalls, isEmpty);
        expect(env.core.loadSourceCalls, isEmpty);

        final a = localTrack('a', title: 'A', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.audio.openCalls, hasLength(1));
        final h1 = env.audio.handles[0];
        expect(h1.playCalls, 0);

        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(h1.pauseCalls, 1);

        // 已暂停且无在途自动播放：严格 no-op
        unawaited(env.controller.pause());
        settle(fake);
        expect(h1.pauseCalls, 1);
        expect(env.audio.openCalls, hasLength(1));

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(h1.playCalls, 1);
        expect(env.audio.openCalls, hasLength(1));

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(h1.pauseCalls, 2);
        env.disposeInside(fake);
      });
    });

    test('偏好回调：setVolume/toggleShuffle/cycleRepeat 更新状态并回调', () {
      fakeAsync((fake) {
        final env = TestEnv(random: math.Random(42));
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 300000);
        final c = localTrack('c', title: 'C', durationMs: 250000);
        env.controller.playList([a, b, c], startIndex: 0);
        settle(fake);

        unawaited(env.controller.setVolume(0.35));
        settle(fake);
        expect(env.controller.state.volume, 0.35);
        expect(env.audio.volume, 0.35);
        expect(env.prefEvents.last.volume, 0.35);

        unawaited(env.controller.setVolume(5));
        settle(fake);
        expect(env.controller.state.volume, 1);
        expect(env.prefEvents.last.volume, 1);

        final beforeId = env.controller.state.current?.id;
        env.controller.toggleShuffle();
        expect(env.controller.state.shuffle, isTrue);
        expect(env.controller.state.current?.id, beforeId);
        expect(env.controller.state.order, hasLength(3));
        expect([...env.controller.state.order]..sort(), [0, 1, 2]);
        expect(env.prefEvents.last.shuffle, isTrue);

        env.controller.cycleRepeat();
        expect(env.controller.state.repeat, RepeatMode.all);
        expect(env.prefEvents.last.repeat, RepeatMode.all);
        env.controller.cycleRepeat();
        expect(env.controller.state.repeat, RepeatMode.one);
        env.controller.cycleRepeat();
        expect(env.controller.state.repeat, RepeatMode.off);
        env.disposeInside(fake);
      });
    });

    test('moveQueueTrack 保持当前曲与游标；清空队列重置所有状态和定时器', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 300000);
        final c = localTrack('c', title: 'C', durationMs: 250000);
        env.controller.playList([a, b, c], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 15));

        env.controller.moveQueueTrack(0, 2);
        expect(env.controller.state.pos, 2);
        expect(env.controller.state.current?.id, a.id);
        expect(env.controller.state.queue.map((t) => t.id).toList(), [
          b.id,
          c.id,
          a.id,
        ]);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.state.position, const Duration(seconds: 15));
        expect(h1.disposed, isFalse);

        env.controller.playList([], startIndex: 0);
        expect(env.controller.state.queue, isEmpty);
        expect(env.controller.state.order, isEmpty);
        expect(env.controller.state.pos, -1);
        expect(env.controller.state.current, isNull);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.state.loading, isFalse);
        expect(env.controller.state.position, Duration.zero);
        expect(env.controller.state.duration, Duration.zero);
        expect(env.controller.state.error, '');
        expect(h1.disposed, isTrue);

        // 清空前的定时器不再触发加载
        fake.elapse(const Duration(seconds: 2));
        settle(fake);
        expect(env.controller.state.loading, isFalse);
        env.disposeInside(fake);
      });
    });

    test('playQueueIndex 按显示顺序切歌且不打乱随机序，越界安全忽略', () {
      fakeAsync((fake) {
        final env = TestEnv(random: math.Random(7));
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 200000);
        final c = localTrack('c', title: 'C', durationMs: 200000);
        env.controller.toggleShuffle();
        env.controller.playList([a, b, c], startIndex: 0);
        settle(fake);

        final orderBefore = List<int>.of(env.controller.state.order);
        final targetTrack = env.controller.state.queue[orderBefore[2]];

        env.controller.playQueueIndex(-1);
        env.controller.playQueueIndex(99);
        expect(env.controller.state.pos, 0);

        env.controller.playQueueIndex(2);
        settle(fake);
        expect(env.controller.state.order, orderBefore);
        expect(env.controller.state.pos, 2);
        expect(env.controller.state.current?.id, targetTrack.id);
        expect(env.controller.state.playing, isTrue);

        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.state.playing, isFalse);

        // 点击当前所在曲目：恢复播放不重开句柄
        final openCountBefore = env.audio.openCalls.length;
        env.controller.playQueueIndex(2);
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.audio.openCalls.length, openCountBefore);
        env.disposeInside(fake);
      });
    });
  });

  group('userIntentVersion 与焦点/降音扩展', () {
    test('用户入口各递增一次，auto next 与焦点控制不递增', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 200000);
        final c = localTrack('c', title: 'C', durationMs: 200000);
        expect(env.controller.userIntentVersion, 0);

        env.controller.playList([a, b], startIndex: 0);
        expect(env.controller.userIntentVersion, 1);
        settle(fake);

        env.controller.next(auto: true);
        expect(env.controller.userIntentVersion, 1);
        settle(fake);
        expect(env.controller.state.current?.id, b.id);

        env.controller.next();
        expect(env.controller.userIntentVersion, 2);
        settle(fake);

        env.controller.enqueue(c);
        expect(env.controller.userIntentVersion, 2);
        settle(fake);

        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.userIntentVersion, 3);

        unawaited(env.controller.play());
        settle(fake);
        expect(env.controller.userIntentVersion, 4);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(env.controller.userIntentVersion, 5);

        unawaited(env.controller.togglePlay());
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(env.controller.userIntentVersion, 6);

        unawaited(env.controller.seek(const Duration(seconds: 5)));
        settle(fake);
        expect(env.controller.userIntentVersion, 7);

        env.controller.playQueueIndex(env.controller.state.pos);
        expect(env.controller.userIntentVersion, 8);
        settle(fake);

        env.controller.playQueueIndex(0);
        expect(env.controller.userIntentVersion, 9);
        settle(fake);

        env.controller.prev();
        expect(env.controller.userIntentVersion, 10);
        settle(fake);

        unawaited(env.controller.pauseForFocus());
        settle(fake);
        expect(env.controller.userIntentVersion, 10);
        expect(env.controller.state.playing, isFalse);

        unawaited(env.controller.playForFocus());
        settle(fake);
        expect(env.controller.userIntentVersion, 10);
        expect(env.controller.state.playing, isTrue);

        // 空队列 enqueue 自动起播递增一次；非空入队不递增。
        final env2 = TestEnv();
        env2.controller.enqueue(a);
        expect(env2.controller.userIntentVersion, 1);
        settle(fake);
        env2.controller.enqueue(b);
        expect(env2.controller.userIntentVersion, 1);
        env2.disposeInside(fake);

        // prev 在 >3s 时内部 seek(0) 也只递增一次。
        final env3 = TestEnv();
        env3.controller.playList([a], startIndex: 0);
        settle(fake);
        final versionBeforePrev = env3.controller.userIntentVersion;
        final h3 = env3.audio.handles[0];
        h3.emitPosition(const Duration(seconds: 30));
        env3.controller.prev();
        expect(env3.controller.userIntentVersion, versionBeforePrev + 1);
        settle(fake);
        expect(h3.seekCalls, contains(Duration.zero));

        env.disposeInside(fake);
        env3.disposeInside(fake);
      });
    });

    test('setOutputDucked 仅缩放实际输出音量，不改状态、不持久化', () {
      fakeAsync((fake) {
        final env = TestEnv(initialVolume: 0.8);
        final a = localTrack('a', title: 'A', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        env.audio.volumeCalls.clear();
        env.prefEvents.clear();

        unawaited(env.controller.setOutputDucked(true));
        settle(fake);
        expect(env.controller.outputDucked, isTrue);
        expect(env.controller.state.volume, 0.8);
        expect(env.audio.volume, 0.2);
        expect(env.audio.volumeCalls, [0.2]);
        expect(env.prefEvents, isEmpty);

        unawaited(env.controller.setVolume(0.5));
        settle(fake);
        expect(env.controller.state.volume, 0.5);
        expect(env.prefEvents.last.volume, 0.5);
        expect(env.audio.volume, 0.125);
        expect(env.audio.volumeCalls.last, 0.125);

        unawaited(env.controller.setVolume(8));
        settle(fake);
        expect(env.controller.state.volume, 1);
        expect(env.audio.volume, 0.25);

        final prefCount = env.prefEvents.length;
        unawaited(env.controller.setOutputDucked(false));
        settle(fake);
        expect(env.controller.outputDucked, isFalse);
        expect(env.controller.state.volume, 1);
        expect(env.audio.volume, 1);
        expect(env.prefEvents.length, prefCount);

        unawaited(env.controller.setVolume(0.4));
        settle(fake);
        expect(env.controller.state.volume, 0.4);
        expect(env.audio.volume, 0.4);
        env.disposeInside(fake);
      });
    });

    test('pauseForFocus/playForFocus 复用底层播放暂停逻辑且不改变用户意图版本', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);
        final h1 = env.audio.handles[0];
        final version = env.controller.userIntentVersion;

        unawaited(env.controller.pauseForFocus());
        settle(fake);
        expect(env.controller.state.playing, isFalse);
        expect(h1.pauseCalls, 1);
        expect(env.controller.userIntentVersion, version);

        unawaited(env.controller.playForFocus());
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        expect(h1.playCalls, 1);
        expect(env.controller.userIntentVersion, version);

        unawaited(env.controller.pause());
        settle(fake);
        expect(env.controller.userIntentVersion, version + 1);

        env.disposeInside(fake);

        final emptyEnv = TestEnv();
        unawaited(emptyEnv.controller.pauseForFocus());
        unawaited(emptyEnv.controller.playForFocus());
        settle(fake);
        expect(emptyEnv.controller.userIntentVersion, 0);
        expect(emptyEnv.controller.state.playing, isFalse);
        emptyEnv.disposeInside(fake);
      });
    });

    test('togglePlay 在 140ms 防抖期间也只递增一次用户意图版本', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        final b = localTrack('b', title: 'B', durationMs: 200000);
        env.controller.playList([a, b], startIndex: 0);
        settle(fake);
        env.controller.next();
        final afterNext = env.controller.userIntentVersion;
        unawaited(env.controller.togglePlay());
        expect(env.controller.userIntentVersion, afterNext + 1);
        settle(fake);
        expect(env.controller.state.playing, isTrue);
        env.disposeInside(fake);
      });
    });
  });

  group('进度轻量通知与状态列表复用', () {
    test('positionListenable 独立更新进度且不触发主 state 广播，seek 同步两者', () {
      fakeAsync((fake) {
        final env = TestEnv();
        final a = localTrack('a', title: 'A', durationMs: 200000);
        env.controller.playList([a], startIndex: 0);
        settle(fake);

        var mainNotifications = 0;
        void onMain() => mainNotifications++;
        env.controller.addListener(onMain);

        final observed = <Duration>[];
        void onPosition() =>
            observed.add(env.controller.positionListenable.value);
        env.controller.positionListenable.addListener(onPosition);

        final h1 = env.audio.handles[0];
        h1.emitPosition(const Duration(seconds: 42));
        expect(env.controller.state.position, const Duration(seconds: 42));
        expect(
          env.controller.positionListenable.value,
          const Duration(seconds: 42),
        );
        expect(observed, <Duration>[const Duration(seconds: 42)]);
        expect(mainNotifications, 0);

        // 同一进度重复回调不重复通知
        h1.emitPosition(const Duration(seconds: 42));
        expect(observed, <Duration>[const Duration(seconds: 42)]);
        expect(mainNotifications, 0);

        unawaited(env.controller.seek(const Duration(seconds: 12)));
        settle(fake);
        expect(env.controller.state.position, const Duration(seconds: 12));
        expect(
          env.controller.positionListenable.value,
          const Duration(seconds: 12),
        );
        expect(observed, <Duration>[
          const Duration(seconds: 42),
          const Duration(seconds: 12),
        ]);
        expect(mainNotifications, 0);

        // 结构性状态变更仍走主导播通知，且同步 positionListenable
        unawaited(env.controller.pause());
        settle(fake);
        expect(mainNotifications, greaterThan(0));

        env.controller.removeListener(onMain);
        env.controller.positionListenable.removeListener(onPosition);
        env.disposeInside(fake);
      });
    });

    test('PlaybackState.copyWith 仅改进度时复用冻结的 queue/order 引用', () {
      final a = localTrack('a', title: 'A', durationMs: 200000);
      final b = localTrack('b', title: 'B', durationMs: 300000);
      final queueInput = <Track>[a, b];
      final orderInput = <int>[1, 0];
      final state = PlaybackState(
        queue: queueInput,
        order: orderInput,
        pos: 0,
        playing: true,
        loading: false,
        buffering: false,
        shuffle: true,
        repeat: RepeatMode.off,
        position: Duration.zero,
        duration: const Duration(seconds: 300),
        volume: 0.8,
        error: '',
      );
      // 冻结列表不受入参后续修改影响，且保持只读
      queueInput.clear();
      orderInput.clear();
      expect(state.queue, hasLength(2));
      expect(state.order, <int>[1, 0]);
      expect(() => state.queue.add(a), throwsUnsupportedError);
      expect(() => state.order[0] = 0, throwsUnsupportedError);

      final ticked = state.copyWith(position: const Duration(seconds: 15));
      expect(identical(ticked.queue, state.queue), isTrue);
      expect(identical(ticked.order, state.order), isTrue);
      expect(ticked.position, const Duration(seconds: 15));
      expect(ticked == state, isFalse);
      expect(ticked.hashCode, isNot(state.hashCode));

      final same = state.copyWith(position: state.position);
      expect(same, state);
      expect(same.hashCode, state.hashCode);
      expect(identical(same.queue, state.queue), isTrue);
      expect(identical(same.order, state.order), isTrue);
    });
  });
}
