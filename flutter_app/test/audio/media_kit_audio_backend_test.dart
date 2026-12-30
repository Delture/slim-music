import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/audio/audio_backend.dart';
import 'package:slim_music/src/audio/media_kit_audio_backend.dart';

class FakeAdapter implements MediaKitPlayerAdapter {
  final List<String> calls = [];
  String? openedUri;
  Duration? openedStart;
  double volume = 100;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopCalls = 0;
  int disposeCalls = 0;
  final List<Duration> seekCalls = [];

  final StreamController<bool> _playing = StreamController<bool>.broadcast();
  final StreamController<Duration> _position =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _duration =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _buffering =
      StreamController<bool>.broadcast();
  final StreamController<bool> _completed = StreamController<bool>.broadcast();
  final StreamController<String> _error = StreamController<String>.broadcast();

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<Duration> get positionStream => _position.stream;

  @override
  Stream<Duration> get durationStream => _duration.stream;

  @override
  Stream<bool> get bufferingStream => _buffering.stream;

  @override
  Stream<bool> get completedStream => _completed.stream;

  @override
  Stream<String> get errorStream => _error.stream;

  void emitPlaying(bool value) => _playing.add(value);
  void emitPosition(Duration value) => _position.add(value);
  void emitDuration(Duration value) => _duration.add(value);
  void emitBuffering(bool value) => _buffering.add(value);
  void emitCompleted(bool value) => _completed.add(value);
  void emitError(String value) => _error.add(value);

  @override
  Future<void> openMedia(String uri, {Duration? start}) async {
    calls.add('open');
    openedUri = uri;
    openedStart = start;
  }

  @override
  Future<void> play() async {
    calls.add('play');
    playCalls++;
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    pauseCalls++;
  }

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek');
    seekCalls.add(position);
  }

  @override
  Future<void> setVolume(double value) async {
    calls.add('setVolume:$value');
    volume = value;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    stopCalls++;
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
    disposeCalls++;
  }
}

Future<void> flushEvents() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  group('MediaKitAudioBackend', () {
    test('每个源独立 Player 且事件严格隔离', () async {
      final adapters = <FakeAdapter>[];
      final backend = MediaKitAudioBackend(
        playerFactory: () {
          final adapter = FakeAdapter();
          adapters.add(adapter);
          return adapter;
        },
      );
      final h1 = await backend.open(
        const FileAudioSource('/music/a.flac'),
        autoplay: false,
        startAt: Duration.zero,
      );
      final h2 = await backend.open(
        const NetworkAudioSource('https://cdn.test/b.mp3'),
        autoplay: false,
        startAt: Duration.zero,
      );
      expect(adapters, hasLength(2));
      expect(adapters[0].openedUri, '/music/a.flac');
      expect(adapters[1].openedUri, 'https://cdn.test/b.mp3');

      final e1 = <AudioEvent>[];
      final e2 = <AudioEvent>[];
      h1.events.listen(e1.add);
      h2.events.listen(e2.add);

      adapters[0].emitPlaying(true);
      adapters[1].emitPosition(const Duration(seconds: 3));
      adapters[1].emitDuration(const Duration(seconds: 100));
      await flushEvents();

      expect(e1.whereType<AudioPlayingChanged>().single.playing, isTrue);
      expect(e1.whereType<AudioPositionChanged>(), isEmpty);
      expect(e2.whereType<AudioPlayingChanged>(), isEmpty);
      expect(
        e2.whereType<AudioPositionChanged>().single.position,
        const Duration(seconds: 3),
      );
      expect(
        e2.whereType<AudioDurationChanged>().single.duration,
        const Duration(seconds: 100),
      );
      await h1.dispose();
      await h2.dispose();
      await backend.dispose();
    });

    test('startAt 只通过 Media.start 传递给 open(play:false)，打开后不 seek', () async {
      final adapters = <FakeAdapter>[];
      final backend = MediaKitAudioBackend(
        playerFactory: () {
          final adapter = FakeAdapter();
          adapters.add(adapter);
          return adapter;
        },
      );

      final h0 = await backend.open(
        const FileAudioSource('/a'),
        autoplay: false,
        startAt: Duration.zero,
      );
      expect(adapters.last.openedStart, isNull);
      expect(adapters.last.calls, isNot(contains('play')));
      expect(adapters.last.calls, isNot(contains('seek')));

      final h1 = await backend.open(
        const NetworkAudioSource('https://cdn.test/a.mp3'),
        autoplay: false,
        startAt: const Duration(seconds: 12),
      );
      expect(adapters.last.openedStart, const Duration(seconds: 12));
      expect(adapters.last.playCalls, 0);
      expect(adapters.last.seekCalls, isEmpty);

      final h2 = await backend.open(
        const FileAudioSource('/b'),
        autoplay: false,
        startAt: const Duration(seconds: -5),
      );
      expect(adapters.last.openedStart, isNull);

      final h3 = await backend.open(
        const FileAudioSource('/c'),
        autoplay: true,
        startAt: const Duration(seconds: 2),
      );
      expect(adapters.last.calls.indexOf('open'), lessThan(adapters.last.calls.indexOf('play')));
      expect(adapters.last.playCalls, 1);
      expect(adapters.last.seekCalls, isEmpty);

      await h0.dispose();
      await h1.dispose();
      await h2.dispose();
      await h3.dispose();
      await backend.dispose();
    });

    test('流转发：playing/position/duration/buffering 直接转发，completed 上升沿，error 去重', () async {
      final adapter = FakeAdapter();
      final backend = MediaKitAudioBackend(playerFactory: () => adapter);
      final handle = await backend.open(
        const FileAudioSource('/a'),
        autoplay: false,
        startAt: Duration.zero,
      );
      final events = <AudioEvent>[];
      handle.events.listen(events.add);

      adapter.emitPlaying(true);
      adapter.emitPlaying(false);
      adapter.emitPosition(const Duration(seconds: 1));
      adapter.emitDuration(const Duration(seconds: 200));
      adapter.emitBuffering(true);
      adapter.emitBuffering(false);
      await flushEvents();
      expect(events.whereType<AudioPlayingChanged>().map((e) => e.playing), [true, false]);
      expect(
        events.whereType<AudioPositionChanged>().map((e) => e.position),
        [const Duration(seconds: 1)],
      );
      expect(
        events.whereType<AudioDurationChanged>().map((e) => e.duration),
        [const Duration(seconds: 200)],
      );
      expect(events.whereType<AudioBufferingChanged>().map((e) => e.buffering), [true, false]);

      events.clear();
      adapter.emitCompleted(false);
      adapter.emitCompleted(true);
      adapter.emitCompleted(true);
      adapter.emitCompleted(false);
      adapter.emitCompleted(true);
      await flushEvents();
      expect(events.whereType<AudioCompleted>(), hasLength(2));

      events.clear();
      adapter.emitError('');
      adapter.emitError('   ');
      adapter.emitError('same');
      adapter.emitError('same');
      adapter.emitError('other');
      adapter.emitError('same');
      await flushEvents();
      expect(
        events.whereType<AudioFailed>().map((e) => e.message),
        ['same', 'other', 'same'],
      );

      await handle.dispose();
      await backend.dispose();
    });

    test('startAt 位置守卫：丢弃 0 值，进入窗口释放，显式 seek 立即解除', () async {
      final adapter = FakeAdapter();
      final backend = MediaKitAudioBackend(playerFactory: () => adapter);
      final handle = await backend.open(
        const NetworkAudioSource('https://cdn.test/a.mp3'),
        autoplay: false,
        startAt: const Duration(seconds: 10),
      );
      final positions = <Duration>[];
      handle.events.listen((event) {
        if (event is AudioPositionChanged) positions.add(event.position);
      });

      adapter.emitPosition(Duration.zero);
      await flushEvents();
      expect(positions, isEmpty);

      // 非零但不在 [9s, 11s] 窗口：照常转发但守卫仍在
      adapter.emitPosition(const Duration(seconds: 5));
      adapter.emitPosition(Duration.zero);
      await flushEvents();
      expect(positions, [const Duration(seconds: 5)]);

      // 进入窗口（下限/上限包含）释放守卫
      adapter.emitPosition(const Duration(seconds: 11));
      adapter.emitPosition(Duration.zero);
      await flushEvents();
      expect(
        positions,
        [const Duration(seconds: 5), const Duration(seconds: 11), Duration.zero],
      );

      // 另一句柄：显式 seek 立即解除守卫
      final adapter2 = FakeAdapter();
      final backend2 = MediaKitAudioBackend(playerFactory: () => adapter2);
      final handle2 = await backend2.open(
        const NetworkAudioSource('https://cdn.test/b.mp3'),
        autoplay: false,
        startAt: const Duration(seconds: 10),
      );
      final positions2 = <Duration>[];
      handle2.events.listen((event) {
        if (event is AudioPositionChanged) positions2.add(event.position);
      });
      adapter2.emitPosition(Duration.zero);
      await flushEvents();
      expect(positions2, isEmpty);
      await handle2.seek(const Duration(seconds: 3));
      expect(adapter2.seekCalls, [const Duration(seconds: 3)]);
      adapter2.emitPosition(Duration.zero);
      await flushEvents();
      expect(positions2, [Duration.zero]);

      await handle.dispose();
      await handle2.dispose();
      await backend.dispose();
      await backend2.dispose();
    });

    test('startAt=0 不做 0 值守卫', () async {
      final adapter = FakeAdapter();
      final backend = MediaKitAudioBackend(playerFactory: () => adapter);
      final handle = await backend.open(
        const FileAudioSource('/a'),
        autoplay: false,
        startAt: Duration.zero,
      );
      final positions = <Duration>[];
      handle.events.listen((event) {
        if (event is AudioPositionChanged) positions.add(event.position);
      });
      adapter.emitPosition(Duration.zero);
      await flushEvents();
      expect(positions, [Duration.zero]);
      await handle.dispose();
      await backend.dispose();
    });

    test('setVolume 夹到 [0,1] 转 0..100，生效活跃句柄并被新句柄继承', () async {
      final adapters = <FakeAdapter>[];
      final backend = MediaKitAudioBackend(
        playerFactory: () {
          final adapter = FakeAdapter();
          adapters.add(adapter);
          return adapter;
        },
      );
      final h1 = await backend.open(
        const FileAudioSource('/a'),
        autoplay: false,
        startAt: Duration.zero,
      );
      expect(adapters[0].volume, 100);

      await backend.setVolume(0.3);
      expect(adapters[0].volume, closeTo(30, 1e-9));

      final h2 = await backend.open(
        const FileAudioSource('/b'),
        autoplay: false,
        startAt: Duration.zero,
      );
      expect(adapters[1].volume, closeTo(30, 1e-9));

      await backend.setVolume(1.7);
      expect(adapters[0].volume, 100);
      expect(adapters[1].volume, 100);

      await backend.setVolume(-2);
      expect(adapters[0].volume, 0);
      expect(adapters[1].volume, 0);

      await backend.setVolume(double.nan);
      expect(adapters[0].volume, closeTo(80, 1e-9));
      expect(adapters[1].volume, closeTo(80, 1e-9));

      await h1.dispose();
      await h2.dispose();
      await backend.dispose();
    });

    test('handle.dispose 幂等：取消订阅、close 流、stop+dispose，后续安全 no-op', () async {
      final adapter = FakeAdapter();
      final backend = MediaKitAudioBackend(playerFactory: () => adapter);
      final handle = await backend.open(
        const FileAudioSource('/a'),
        autoplay: false,
        startAt: Duration.zero,
      );
      final events = <AudioEvent>[];
      var done = false;
      handle.events.listen(events.add, onDone: () => done = true);

      await handle.dispose();
      await handle.dispose();
      expect(adapter.stopCalls, 1);
      expect(adapter.disposeCalls, 1);

      final callsBefore = List<String>.of(adapter.calls);
      await handle.play();
      await handle.pause();
      await handle.seek(const Duration(seconds: 1));
      expect(adapter.calls, callsBefore);
      expect(adapter.playCalls, 0);
      expect(adapter.pauseCalls, 0);
      expect(adapter.seekCalls, isEmpty);

      adapter.emitPlaying(true);
      adapter.emitPosition(const Duration(seconds: 2));
      adapter.emitError('boom');
      await flushEvents();
      expect(events, isEmpty);
      expect(done, isTrue);

      await backend.dispose();
    });

    test('backend.dispose 释放全部活跃句柄且幂等', () async {
      final adapters = <FakeAdapter>[];
      final backend = MediaKitAudioBackend(
        playerFactory: () {
          final adapter = FakeAdapter();
          adapters.add(adapter);
          return adapter;
        },
      );
      final h1 = await backend.open(
        const FileAudioSource('/a'),
        autoplay: false,
        startAt: Duration.zero,
      );
      final h2 = await backend.open(
        const FileAudioSource('/b'),
        autoplay: false,
        startAt: Duration.zero,
      );
      await h1.dispose();
      expect(adapters[0].stopCalls, 1);
      expect(adapters[0].disposeCalls, 1);

      await backend.dispose();
      await backend.dispose();
      expect(adapters[0].stopCalls, 1);
      expect(adapters[0].disposeCalls, 1);
      expect(adapters[1].stopCalls, 1);
      expect(adapters[1].disposeCalls, 1);

      // 已 dispose 的句柄再次 dispose 不再重复调用底层
      await h2.dispose();
      expect(adapters[1].stopCalls, 1);
      expect(adapters[1].disposeCalls, 1);
    });
  });
}
