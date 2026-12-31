import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/session/session_controller.dart';

import 'fake_core_api.dart';

enum _OpKind { like, profile, likedIds, lyric, logout }

class _PendingOp {
  _PendingOp(this.kind, this.completer, {this.id});

  final _OpKind kind;
  final Completer<Object?> completer;
  final String? id;
}

Track _ncmTrack(int id) => Track(
      id: 'ncm:$id',
      source: TrackSource.netease,
      title: '云歌曲$id',
      artists: const ['云歌手'],
      album: '云专辑',
      durationMs: 200000,
      ncmId: id,
    );

Track _localTrack(String path) => Track(
      id: 'local:$path',
      source: TrackSource.local,
      title: '本地歌曲',
      artists: const ['本地歌手'],
      album: '本地专辑',
      durationMs: 180000,
      path: path,
    );

LyricPayload _lyric(String tag, int seq) => LyricPayload(
      lines: [LyricLine(time: Duration.zero, text: '$tag-$seq')],
      raw: '$tag-$seq',
    );

void _expectLyricInvariant(SessionController controller) {
  final s = controller.state;
  expect(
    s.displayedLyric == null || s.displayedLyricTrackId == s.activeLyricTrackId,
    isTrue,
  );
  if (s.displayedLyric != null) {
    final text = s.displayedLyric!.lines.first.text;
    if (s.displayedLyricTrackId == 'ncm:1') {
      expect(text.startsWith('A-'), isTrue, reason: 'displayed=$text');
    } else if (s.displayedLyricTrackId == 'local:/music/b.mp3') {
      expect(text.startsWith('B-'), isTrue, reason: 'displayed=$text');
    } else {
      fail('未知歌词归属: ${s.displayedLyricTrackId}');
    }
  }
}

void _attach<T>(Future<T> future) {
  future.then<void>((_) {}, onError: (Object _) {});
}

void main() {
  test('随机交错：歌词归属不变量、登出清理与在途响应不复活用户态', () {
    for (var seed = 0; seed < 20; seed++) {
      fakeAsync((async) {
        final rng = Random(seed);
        final fake = FakeCoreApi()
          ..profile = const Profile(userId: 1, nickname: '用户')
          ..likedIds = [101];
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();
        controller.refreshProfile();
        async.flushMicrotasks();

        final trackA = _ncmTrack(1);
        final trackB = _localTrack('/music/b.mp3');
        final pending = <_PendingOp>[];
        var lyricSeq = 0;

        fake.onLikeTrack = (ncmId, liked) {
          final completer = Completer<Object?>();
          pending.add(
            _PendingOp(_OpKind.like, completer, id: '$ncmId:$liked'),
          );
          return completer.future.then((_) {});
        };
        fake.onLoadProfile = () {
          final completer = Completer<Object?>();
          pending.add(_PendingOp(_OpKind.profile, completer));
          return completer.future.then((value) => value as Profile?);
        };
        fake.onLoadLikedIds = () {
          final completer = Completer<Object?>();
          pending.add(_PendingOp(_OpKind.likedIds, completer));
          return completer.future.then((value) => value! as List<int>);
        };
        fake.onLoadNeteaseLyric = (ncmId) {
          final completer = Completer<Object?>();
          pending.add(_PendingOp(_OpKind.lyric, completer, id: 'ncm:$ncmId'));
          return completer.future.then(
            (value) => value! as LyricPayload,
          );
        };
        fake.onLoadLocalLyric = (path) {
          final completer = Completer<Object?>();
          pending.add(_PendingOp(_OpKind.lyric, completer, id: 'local:$path'));
          return completer.future.then(
            (value) => value! as LyricPayload,
          );
        };
        fake.onLogout = () {
          final completer = Completer<Object?>();
          pending.add(_PendingOp(_OpKind.logout, completer));
          return completer.future.then((_) {});
        };

        void completePending(_PendingOp op) {
          if (op.completer.isCompleted) return;
          switch (op.kind) {
            case _OpKind.like:
              if (rng.nextDouble() < 0.7) {
                op.completer.complete();
              } else {
                op.completer.completeError(
                  const CoreException('random like failure'),
                );
              }
              break;
            case _OpKind.profile:
              if (rng.nextDouble() < 0.7) {
                op.completer.complete(
                  rng.nextBool()
                      ? const Profile(userId: 42, nickname: '随机用户')
                      : null,
                );
              } else {
                op.completer.completeError(
                  const CoreException('random profile failure'),
                );
              }
              break;
            case _OpKind.likedIds:
              if (rng.nextDouble() < 0.7) {
                op.completer.complete([101, 202, 303]);
              } else {
                op.completer.completeError(
                  const CoreException('random likedIds failure'),
                );
              }
              break;
            case _OpKind.lyric:
              if (rng.nextDouble() < 0.75) {
                lyricSeq++;
                final tag = op.id == trackA.id ? 'A' : 'B';
                op.completer.complete(_lyric(tag, lyricSeq));
              } else {
                op.completer.completeError(
                  const CoreException('random lyric failure'),
                );
              }
              break;
            case _OpKind.logout:
              if (rng.nextDouble() < 0.5) {
                op.completer.complete();
              } else {
                op.completer.completeError(
                  const CoreException('random logout failure'),
                );
              }
              break;
          }
        }

        void assertUserStateCleared() {
          final s = controller.state;
          expect(s.profile, isNull);
          expect(s.likedIds, isEmpty);
          expect(s.displayedLyric, isNull);
          expect(s.displayedLyricTrackId, isNull);
          expect(s.activeLyricTrackId, isNull);
        }

        expect(
          () => controller.state.likedIds.add(999),
          throwsUnsupportedError,
        );

        for (var step = 0; step < 150; step++) {
          final action = rng.nextInt(12);
          switch (action) {
            case 0:
              _attach(controller.toggleLike(101));
            case 1:
              _attach(controller.toggleLike(202));
            case 2:
              _attach(controller.refreshProfile());
            case 3:
              _attach(
                controller.loadLyricForTrack(
                  trackA,
                  forceRefresh: rng.nextBool(),
                ),
              );
            case 4:
              _attach(
                controller.loadLyricForTrack(
                  trackB,
                  forceRefresh: rng.nextBool(),
                ),
              );
            case 5:
              _attach(controller.loadLyricForTrack(null));
            case 6:
              fake.emitLibraryUpdate(
                LibraryUpdate(
                  libraryChanged: rng.nextBool(),
                  lyricsChanged: rng.nextBool()
                      ? ['/music/b.mp3']
                      : ['/music/other.mp3'],
                ),
              );
            case 7:
              _attach(controller.logout());
              final oldOps = List<_PendingOp>.of(pending);
              pending.clear();
              assertUserStateCleared();
              oldOps.shuffle(rng);
              for (final op in oldOps) {
                completePending(op);
                async.flushMicrotasks();
                assertUserStateCleared();
              }
            default:
              if (pending.isNotEmpty) {
                final op = pending.removeAt(rng.nextInt(pending.length));
                completePending(op);
              }
          }
          async.flushMicrotasks();
          _expectLyricInvariant(controller);
        }

        // 收尾：完成所有剩余请求，状态仍须满足歌词归属不变量。
        final remaining = List<_PendingOp>.of(pending);
        pending.clear();
        remaining.shuffle(rng);
        for (final op in remaining) {
          completePending(op);
          async.flushMicrotasks();
          _expectLyricInvariant(controller);
        }
        controller.dispose();
        async.flushMicrotasks();
        unawaited(fake.dispose());
        async.flushMicrotasks();
      });
    }
  });

  test('随机交错：设置写入始终串行且最终落盘为最新快照', () {
    for (var seed = 0; seed < 12; seed++) {
      fakeAsync((async) {
        final rng = Random(seed);
        final fake = FakeCoreApi();
        final pendingSaves = <Completer<void>>[];
        fake.onSaveSettings = (settings) {
          final completer = Completer<void>();
          pendingSaves.add(completer);
          return completer.future.then((_) {
            fake.loadedSettings = settings;
          });
        };
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();

        void completeOne({required bool fail}) {
          if (pendingSaves.isEmpty) return;
          final completer = pendingSaves.removeAt(0);
          if (completer.isCompleted) return;
          if (fail) {
            completer.completeError(const CoreException('random save failure'));
          } else {
            completer.complete();
          }
          async.flushMicrotasks();
        }

        for (var step = 0; step < 80; step++) {
          final action = rng.nextInt(7);
          switch (action) {
            case 0:
              controller.updatePlaybackPrefs(
                volume: rng.nextDouble() * 1.2 - 0.1,
              );
            case 1:
              controller.updatePlaybackPrefs(
                shuffle: rng.nextBool(),
                repeat: RepeatMode.values[rng.nextInt(RepeatMode.values.length)],
              );
            case 2:
              _attach(
                controller.updateAppearance(
                  accent: AccentId.values[rng.nextInt(AccentId.values.length)],
                  themeAppearance:
                      ThemeAppearance.values[rng.nextInt(
                    ThemeAppearance.values.length,
                  )],
                ),
              );
            case 3:
              _attach(
                controller.saveSettings(
                  Settings(
                    quality:
                        AudioQuality.values[rng.nextInt(AudioQuality.values.length)],
                    volume: rng.nextDouble(),
                    shuffle: rng.nextBool(),
                    repeat: RepeatMode.values[rng.nextInt(RepeatMode.values.length)],
                    audioCacheMaxMb: 100 + rng.nextInt(4000),
                  ),
                ),
              );
            case 4:
              async.elapse(Duration(milliseconds: rng.nextInt(300)));
            case 5:
              completeOne(fail: rng.nextDouble() < 0.25);
            default:
              if (pendingSaves.isNotEmpty) {
                completeOne(fail: false);
              }
          }
          async.flushMicrotasks();
          expect(
            fake.maxSaveInFlight,
            lessThanOrEqualTo(1),
            reason: 'seed=$seed step=$step 不允许并发 saveSettings',
          );
        }

        // 让防抖定时器触发并全部成功落盘，最终磁盘必须等于最新内存快照。
        async.elapse(const Duration(milliseconds: 300));
        async.flushMicrotasks();
        var guard = 0;
        while (pendingSaves.isNotEmpty && guard < 200) {
          guard++;
          completeOne(fail: false);
        }
        async.flushMicrotasks();
        expect(fake.maxSaveInFlight, lessThanOrEqualTo(1));
        expect(fake.loadedSettings, controller.state.settings);
        controller.dispose();
        async.flushMicrotasks();
        unawaited(fake.dispose());
        async.flushMicrotasks();
      });
    }
  });
}
