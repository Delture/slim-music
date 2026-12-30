import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/playback/playback_core.dart';

Track mkTrack(String id, {String? title, int durationMs = 200000}) {
  final isLocal = id.startsWith('local:');
  return Track(
    id: id,
    source: isLocal ? TrackSource.local : TrackSource.netease,
    title: title ?? 'Title $id',
    artists: const ['Artist'],
    album: 'Album',
    durationMs: durationMs,
    path: isLocal ? '/music/$id.flac' : null,
    ncmId: id.startsWith('ncm:') ? int.tryParse(id.substring(4)) ?? 1 : null,
  );
}

String randomAscii(math.Random rng, int maxLength) {
  final length = rng.nextInt(maxLength + 1);
  final units = List.generate(length, (_) => rng.nextInt(128));
  return String.fromCharCodes(units);
}

String randomAnyString(math.Random rng, int maxLength) {
  final length = rng.nextInt(maxLength + 1);
  final units = List.generate(length, (_) {
    final roll = rng.nextInt(4);
    if (roll == 0) return 0x4e00 + rng.nextInt(0x2000);
    if (roll == 1) return 0x20 + rng.nextInt(0x5f);
    return rng.nextInt(0x10000);
  });
  return String.fromCharCodes(units);
}

void main() {
  group('playback_core 属性与不变量', () {
    test('maxSavedQueue = 500', () {
      expect(maxSavedQueue, 500);
    });

    test('computeOrder 对任意长度（含 0）均产生严格双射与合法 pos（多种子 260 次）', () {
      for (var seed = 0; seed < 13; seed++) {
        final rng = math.Random(1000 + seed);
        for (var iter = 0; iter < 20; iter++) {
          final len = rng.nextInt(31);
          final startIndex = rng.nextInt(41) - 5;
          final shuffle = rng.nextBool();
          final computed = computeOrder(
            len,
            startIndex,
            shuffle: shuffle,
            random: math.Random(rng.nextInt(1 << 31)),
          );
          expect(computed.order.length, len);
          expect(
            [...computed.order]..sort(),
            List<int>.generate(len, (i) => i),
          );
          if (len == 0) {
            expect(computed.pos, -1);
            expect(computed.order, isEmpty);
          } else {
            final expectedStart = startIndex < 0
                ? 0
                : (startIndex >= len ? len - 1 : startIndex);
            if (shuffle) {
              expect(computed.pos, 0);
              expect(computed.order[0], expectedStart);
              expect(computed.order.sublist(1).contains(expectedStart), isFalse);
            } else {
              expect(computed.pos, expectedStart);
              expect(computed.order[computed.pos], expectedStart);
              expect(computed.order, List<int>.generate(len, (i) => i));
            }
          }
        }
      }
    });

    test('computeMoveQueue 重复曲目下按槽位移动游标（多种子 220 次）', () {
      for (var seed = 0; seed < 11; seed++) {
        final rng = math.Random(2000 + seed);
        for (var iter = 0; iter < 20; iter++) {
          final n = 2 + rng.nextInt(9);
          final pool = {
            for (var id = 1; id <= 3; id++) id: mkTrack('ncm:$id'),
          };
          final list = List.generate(n, (_) => pool[1 + rng.nextInt(3)]!);
          final pos = rng.nextInt(n);
          final from = rng.nextInt(n);
          final to = rng.nextInt(n);
          if (from == to) continue;
          final slotTags = List<int>.generate(n, (i) => i);
          final movedTag = slotTags.removeAt(from);
          slotTags.insert(to, movedTag);
          final truePos = slotTags.indexOf(pos);

          final res = computeMoveQueue(list, pos, from, to)!;
          expect(res, isNotNull);
          expect(res.list.length, n);
          expect(res.pos, truePos);
          expect(res.list.map((t) => t.id).toList(), [
            for (final slot in slotTags) list[slot].id,
          ]);
        }
      }
      final list = [mkTrack('ncm:1'), mkTrack('ncm:2')];
      expect(computeMoveQueue(list, 0, 0, 0), isNull);
      expect(computeMoveQueue(list, 0, -1, 1), isNull);
      expect(computeMoveQueue(list, 0, 2, 1), isNull);
      expect(computeMoveQueue(list, 0, 0, 2), isNull);
      final invalidPos = computeMoveQueue(list, 5, 0, 1)!;
      expect(invalidPos.pos, -1);
    });

    test('computeRemoveQueue 维护长度、pos 与重载语义（多种子 220 次）', () {
      for (var seed = 0; seed < 11; seed++) {
        final rng = math.Random(3000 + seed);
        for (var iter = 0; iter < 20; iter++) {
          final n = 1 + rng.nextInt(12);
          final list = List.generate(
            n,
            (i) => mkTrack('ncm:${1 + rng.nextInt(500)}', title: 'T$i'),
          );
          final curPos = rng.nextInt(n);
          final rmIdx = rng.nextInt(n);
          final res = computeRemoveQueue(list, curPos, rmIdx)!;
          expect(res, isNotNull);
          expect(res.list.length, n - 1);
          final expected = List<Track>.of(list)..removeAt(rmIdx);
          expect(
            res.list.map((t) => t.id).toList(),
            expected.map((t) => t.id).toList(),
          );
          if (res.list.isEmpty) {
            expect(res.pos, -1);
            expect(res.shouldReload, isFalse);
            expect(res.autoplayNext, isFalse);
          } else if (rmIdx == curPos) {
            expect(res.removingCurrent, isTrue);
            expect(res.shouldReload, isTrue);
            expect(res.pos, math.min(rmIdx, res.list.length - 1));
            expect(res.autoplayNext, rmIdx < res.list.length);
          } else {
            expect(res.removingCurrent, isFalse);
            expect(res.shouldReload, isFalse);
            expect(res.autoplayNext, isFalse);
            expect(res.list[res.pos].id, list[curPos].id);
          }
        }
      }
      final list = [mkTrack('ncm:1')];
      expect(computeRemoveQueue(list, 0, -1), isNull);
      expect(computeRemoveQueue(list, 0, 1), isNull);
    });

    test('snapshot 500 截断保当前曲，restore 净化双射且 wasPlaying=false（多种子 240 次）', () {
      for (var seed = 0; seed < 12; seed++) {
        final rng = math.Random(4000 + seed);
        for (var iter = 0; iter < 20; iter++) {
          final n = 1 + rng.nextInt(12);
          final maxQ = 1 + rng.nextInt(6);
          final queue = List.generate(
            n,
            (i) => mkTrack('ncm:${i + 1}', title: 'T${i + 1}'),
          );
          final order = List.generate(n, (i) => n - 1 - i);
          final pos = rng.nextInt(n);
          final curTimeMs = rng.nextInt(300001);
          final curTrackId = queue[order[pos]].id;
          final snap = buildSessionSnapshot(
            queue: queue,
            order: order,
            pos: pos,
            currentTime: Duration(milliseconds: curTimeMs),
            maxQueue: maxQ,
          );
          expect(snap.wasPlaying, isFalse);
          expect(snap.queue.length, lessThanOrEqualTo(maxQ));
          expect(snap.currentTime, Duration(milliseconds: curTimeMs));

          final restored = normalizeRestoredSession(
            snap,
            shuffle: rng.nextBool(),
            random: math.Random(seed * 100 + iter),
          );
          expect(restored, isNotNull);
          expect(restored!.wasPlaying, isFalse);
          expect(
            [...restored.order]..sort(),
            List<int>.generate(restored.queue.length, (i) => i),
          );
          expect(restored.queue.length, snap.queue.length);
          expect(
            restored.queue[restored.order[restored.pos]].id,
            curTrackId,
          );
          expect(restored.seekTo, Duration(milliseconds: curTimeMs));
        }
      }

      expect(
        buildSessionSnapshot(
          queue: [mkTrack('ncm:1')],
          order: [0],
          pos: 0,
          currentTime: const Duration(seconds: 10),
          maxQueue: 0,
        ),
        const PlaybackSession(
          queue: [],
          order: [],
          pos: -1,
          currentTime: Duration.zero,
          wasPlaying: false,
        ),
      );
      final negative = buildSessionSnapshot(
        queue: [],
        order: [],
        pos: -1,
        currentTime: const Duration(seconds: -3),
      );
      expect(negative.pos, -1);
      expect(negative.currentTime, Duration.zero);
      expect(negative.wasPlaying, isFalse);
    });

    test('normalizeRestoredSession 去重补全 order 并保持原当前曲映射', () {
      final queue = [mkTrack('ncm:1'), mkTrack('ncm:2'), mkTrack('ncm:3')];
      final restored = normalizeRestoredSession(
        PlaybackSession(
          queue: queue,
          order: const [0, 0, 0],
          pos: 2,
          currentTime: const Duration(seconds: 12),
          wasPlaying: true,
        ),
        shuffle: false,
      );
      expect(restored, isNotNull);
      expect(restored!.wasPlaying, isFalse);
      expect([...restored.order]..sort(), [0, 1, 2]);
      expect(restored.pos, 0);
      expect(restored.queue[restored.order[restored.pos]].id, 'ncm:1');
      expect(restored.seekTo, const Duration(seconds: 12));

      final shuffled = normalizeRestoredSession(
        PlaybackSession(
          queue: List.generate(4, (i) => mkTrack('ncm:${i + 1}')),
          order: const [2, 0, 3, 1],
          pos: 2,
          currentTime: Duration.zero,
          wasPlaying: true,
        ),
        shuffle: true,
        random: math.Random(7),
      )!;
      expect([...shuffled.order]..sort(), [0, 1, 2, 3]);
      expect(shuffled.queue[shuffled.order[shuffled.pos]].id, 'ncm:4');

      final deduped = normalizeRestoredSession(
        PlaybackSession(
          queue: List.generate(4, (i) => mkTrack('ncm:${i + 1}')),
          order: const [2, 0, 2, 1],
          pos: 2,
          currentTime: const Duration(seconds: -5),
          wasPlaying: true,
        ),
        shuffle: false,
      )!;
      expect(deduped.order, [2, 0, 1, 3]);
      expect(deduped.pos, 0);
      expect(deduped.queue[deduped.order[deduped.pos]].id, 'ncm:3');
      expect(deduped.seekTo, Duration.zero);

      final emptyOrder = normalizeRestoredSession(
        PlaybackSession(
          queue: List.generate(4, (i) => mkTrack('ncm:${i + 1}')),
          order: const [],
          pos: 2,
          currentTime: const Duration(seconds: 1),
          wasPlaying: true,
        ),
        shuffle: true,
        random: math.Random(11),
      )!;
      expect(emptyOrder.order.length, 4);
      expect(emptyOrder.order[0], 2);
      expect(emptyOrder.pos, 0);
      expect(emptyOrder.wasPlaying, isFalse);

      expect(normalizeRestoredSession(null, shuffle: false), isNull);
      expect(
        normalizeRestoredSession(
          const PlaybackSession(
            queue: [],
            order: [],
            pos: -1,
            currentTime: Duration.zero,
            wasPlaying: true,
          ),
          shuffle: false,
        ),
        isNull,
      );
    });

    test('clampRatio 恒落 [0,1] 且对 NaN/Inf/非正宽度安全', () {
      final rng = math.Random(5000);
      for (var i = 0; i < 260; i++) {
        double nextDouble() {
          final roll = rng.nextInt(12);
          if (roll == 0) return double.nan;
          if (roll == 1) return double.infinity;
          if (roll == 2) return double.negativeInfinity;
          return (rng.nextDouble() * 2000) - 1000;
        }

        final x = nextDouble();
        final left = nextDouble();
        final width = nextDouble();
        final r = clampRatio(x, left, width);
        expect(r.isFinite, isTrue);
        expect(r, inInclusiveRange(0, 1));
        if (!(width > 0) || !x.isFinite || !left.isFinite) {
          expect(r, 0);
        } else {
          final expected = ((x - left) / width).clamp(0.0, 1.0);
          expect(r, expected);
        }
      }
      expect(clampRatio(5, 0, 10), 0.5);
      expect(clampRatio(100, 0, 10), 1);
      expect(clampRatio(-100, 0, 10), 0);
      expect(clampRatio(5, 0, -1), 0);
      expect(clampRatio(5, 0, 0), 0);
    });

    test('clampVolume 恒落 [0,1] 且 NaN/Inf 回退默认', () {
      final rng = math.Random(6000);
      for (var i = 0; i < 240; i++) {
        num? v;
        final roll = rng.nextInt(8);
        if (roll == 0) {
          v = null;
        } else if (roll == 1) {
          v = double.nan;
        } else if (roll == 2) {
          v = double.infinity;
        } else if (roll == 3) {
          v = double.negativeInfinity;
        } else {
          v = (rng.nextDouble() * 6) - 3;
        }
        final out = clampVolume(v, fallback: 0.7);
        expect(out.isFinite, isTrue);
        expect(out, inInclusiveRange(0, 1));
        if (v == null || !v.isFinite) {
          expect(out, 0.7);
        }
      }
      expect(clampVolume(0.5), 0.5);
      expect(clampVolume(2), 1);
      expect(clampVolume(-1), 0);
      expect(clampVolume(double.nan), 0.8);
      expect(clampVolume(double.infinity), 0.8);
      expect(clampVolume(3, fallback: 0.2), 1);
      expect(clampVolume(double.nan, fallback: 0.2), 0.2);
    });

    test('formatTime 对任意浮点/Duration 恒输出非负 m:ss 格式', () {
      final rng = math.Random(7000);
      for (var i = 0; i < 260; i++) {
        final double sec;
        final roll = rng.nextInt(8);
        if (roll == 0) {
          sec = double.nan;
        } else if (roll == 1) {
          sec = double.infinity;
        } else if (roll == 2) {
          sec = double.negativeInfinity;
        } else if (roll == 3) {
          sec = -(rng.nextDouble() * 1000);
        } else if (roll == 4) {
          sec = rng.nextDouble() * 1e12;
        } else {
          sec = rng.nextDouble() * 10000;
        }
        final text = formatTime(sec);
        expect(text, matches(RegExp(r'^\d+:\d{2}$')));
        final parts = text.split(':');
        final ss = int.parse(parts[1]);
        expect(ss, inInclusiveRange(0, 59));
        expect(int.parse(parts[0]), greaterThanOrEqualTo(0));
      }
      expect(formatTime(0), '0:00');
      expect(formatTime(59.9), '0:59');
      expect(formatTime(60), '1:00');
      expect(formatTime(3599.999), '59:59');
      expect(formatTime(-10), '0:00');
      expect(formatTime(double.nan), '0:00');
      expect(formatTime(double.infinity), '0:00');
      expect(formatTime(const Duration(minutes: 2, seconds: 5)), '2:05');
      expect(formatTime(const Duration(seconds: -1)), '0:00');
      expect(formatTime(359999999), '5999999:59');
    });

    test('isTransientPlayError 与 friendlyPlayError 归类稳定且不泄漏英文/堆栈', () {
      expect(isTransientPlayError('Invalid parameter'), isTrue);
      expect(isTransientPlayError('取直链失败 id=1 level=exhigh'), isTrue);
      expect(isTransientPlayError('NetworkError when attempting to fetch'), isTrue);
      expect(isTransientPlayError('failed to fetch'), isTrue);
      expect(isTransientPlayError('timeout'), isTrue);
      expect(isTransientPlayError('api error'), isTrue);
      expect(isTransientPlayError('random error'), isFalse);
      expect(isTransientPlayError(null), isFalse);

      expect(
        friendlyPlayError('Invalid parameter', title: '夜曲'),
        '暂时无法播放「夜曲」，请稍后重试',
      );
      expect(
        friendlyPlayError('failed to fetch'),
        '暂时无法播放，请稍后重试',
      );
      expect(
        friendlyPlayError('authentication required'),
        '登录已过期，请到「设置」重新扫码登录',
      );
      expect(
        friendlyPlayError('301 Moved Permanently'),
        '登录已过期，请到「设置」重新扫码登录',
      );
      expect(
        friendlyPlayError('登录状态已过期'),
        '登录已过期，请到「设置」重新扫码登录',
      );
      expect(
        friendlyPlayError('无版权', title: '晴天'),
        '无法播放「晴天」（无版权或需要 VIP）',
      );
      expect(
        friendlyPlayError('需要VIP'),
        '无法播放（无版权或需要 VIP）',
      );
      expect(
        friendlyPlayError('Copyright blocked'),
        '无法播放（无版权或需要 VIP）',
      );
      expect(
        friendlyPlayError('rate limited'),
        '请求过于频繁，请稍后再试',
      );
      expect(
        friendlyPlayError('503 Service Unavailable'),
        '请求过于频繁，请稍后再试',
      );
      expect(friendlyPlayError('Something broke'), '播放出错');
      expect(
        friendlyPlayError('Something broke', title: '七里香'),
        '播放出错：七里香',
      );
      expect(friendlyPlayError(null, title: '晴天'), '播放出错：晴天');
      expect(friendlyPlayError('播放失败，请检查音频文件'), '播放失败，请检查音频文件');

      final rng = math.Random(8000);
      for (var i = 0; i < 240; i++) {
        final raw = i.isEven
            ? randomAscii(rng, 200)
            : randomAnyString(rng, 200);
        final title = rng.nextBool() ? randomAnyString(rng, 20) : null;
        final msg = friendlyPlayError(raw, title: title);
        expect(msg, isNotEmpty);
        expect(msg.length, lessThanOrEqualTo(60));
        expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(msg), isTrue);
      }
    });

    test('isNearEnd 精确界定曲末 0.85s 窗口', () {
      expect(isNearEnd(const Duration(seconds: 10), Duration.zero), isFalse);
      expect(
        isNearEnd(const Duration(seconds: 10), const Duration(seconds: -1)),
        isFalse,
      );
      expect(
        isNearEnd(const Duration(milliseconds: 9150), const Duration(seconds: 10)),
        isTrue,
      );
      expect(
        isNearEnd(const Duration(milliseconds: 9149), const Duration(seconds: 10)),
        isFalse,
      );
      final rng = math.Random(9000);
      for (var i = 0; i < 240; i++) {
        final t = Duration(milliseconds: rng.nextInt(600001));
        final d = Duration(milliseconds: rng.nextInt(600001));
        final expected = d > Duration.zero &&
            t >= d - const Duration(milliseconds: 850);
        expect(isNearEnd(t, d), expected);
      }
    });

    test('sameTrackIds 满足自反性、对称性与顺序敏感性', () {
      final rng = math.Random(10000);
      for (var i = 0; i < 220; i++) {
        final a = List.generate(
          rng.nextInt(16),
          (_) => mkTrack('ncm:${rng.nextInt(10000)}'),
        );
        final b = List.generate(
          rng.nextInt(16),
          (_) => mkTrack('ncm:${rng.nextInt(10000)}'),
        );
        expect(sameTrackIds(a, a), isTrue);
        expect(sameTrackIds(a, b), sameTrackIds(b, a));
        if (a.length >= 2 && a[0].id != a[1].id) {
          final swapped = [a[1], a[0], ...a.sublist(2)];
          expect(sameTrackIds(a, swapped), isFalse);
        }
      }
      expect(sameTrackIds(const [], const []), isTrue);
      expect(
        sameTrackIds(
          [mkTrack('ncm:1', title: 'A')],
          [mkTrack('ncm:1', title: 'B')],
        ),
        isTrue,
      );
      expect(sameTrackIds([mkTrack('ncm:1')], [mkTrack('ncm:2')]), isFalse);
    });

    test('findActiveLyricIndex 与线性参考完全一致（多种子 260 次）', () {
      for (var seed = 0; seed < 13; seed++) {
        final rng = math.Random(11000 + seed);
        for (var iter = 0; iter < 20; iter++) {
          final rawTimes = List.generate(
            rng.nextInt(61),
            (_) => rng.nextInt(300001),
          )..sort();
          final lines = [
            for (final ms in rawTimes)
              LyricLine(time: Duration(milliseconds: ms), text: 'line'),
          ];
          final curMs = rng.nextInt(312001) - 100;
          var ref = -1;
          for (var i = 0; i < lines.length; i++) {
            if (lines[i].time.inMilliseconds <= curMs) {
              ref = i;
            } else {
              break;
            }
          }
          expect(
            findActiveLyricIndex(lines, Duration(milliseconds: curMs)),
            ref,
          );
        }
      }
      expect(findActiveLyricIndex(const [], Duration.zero), -1);
      final lines = [
        LyricLine(time: Duration.zero, text: 'a'),
        LyricLine(time: const Duration(seconds: 5), text: 'b'),
        LyricLine(time: const Duration(seconds: 5), text: 'c'),
      ];
      expect(findActiveLyricIndex(lines, const Duration(seconds: -1)), -1);
      expect(findActiveLyricIndex(lines, Duration.zero), 0);
      expect(findActiveLyricIndex(lines, const Duration(seconds: 5)), 2);
      expect(findActiveLyricIndex(lines, const Duration(seconds: 6)), 2);
    });
  });
}
