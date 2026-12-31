import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';
import 'package:slim_music/src/session/session_controller.dart';

import 'fake_core_api.dart';

Track ncmTrack(int id, {String? title}) => Track(
      id: 'ncm:$id',
      source: TrackSource.netease,
      title: title ?? '云歌曲$id',
      artists: const ['云歌手'],
      album: '云专辑',
      durationMs: 200000,
      ncmId: id,
    );

Track localTrack(String path) => Track(
      id: 'local:$path',
      source: TrackSource.local,
      title: '本地歌曲',
      artists: const ['本地歌手'],
      album: '本地专辑',
      durationMs: 180000,
      path: path,
    );

LyricPayload lyricPayload(String text, {int timeMs = 0}) => LyricPayload(
      lines: [LyricLine(time: Duration(milliseconds: timeMs), text: text)],
      raw: text,
    );

void expectLyricInvariant(SessionController controller) {
  final state = controller.state;
  expect(
    state.displayedLyric == null ||
        state.displayedLyricTrackId == state.activeLyricTrackId,
    isTrue,
    reason:
        'displayedLyricTrackId=${state.displayedLyricTrackId} active=${state.activeLyricTrackId}',
  );
  expect(
    (state.displayedLyric == null) == (state.displayedLyricTrackId == null),
    isTrue,
    reason: 'displayedLyric 与 displayedLyricTrackId 必须同时为空或同时非空',
  );
}

void main() {
  group('设置唯一事实来源与持久化', () {
    test('init 归一化非法音量与未知枚举并同步应用外部队列', () {
      fakeAsync((async) {
        final cases = <({Settings loaded, Settings expected})>[
          (
            loaded: const Settings(volume: 1.8),
            expected: const Settings(volume: 1.0),
          ),
          (
            loaded: const Settings(volume: -0.5),
            expected: const Settings(volume: 0.0),
          ),
          (
            loaded: const Settings(volume: double.nan),
            expected: const Settings(volume: 0.8),
          ),
          (
            loaded: const Settings(
              quality: AudioQuality.lossless,
              localFolders: ['/music'],
              volume: 0.42,
              shuffle: true,
              repeat: RepeatMode.one,
              cacheEnabled: false,
              audioCacheMaxMb: 256,
              accent: AccentId.terracotta,
              themeAppearance: ThemeAppearance.dark,
            ),
            expected: const Settings(
              quality: AudioQuality.lossless,
              localFolders: ['/music'],
              volume: 0.42,
              shuffle: true,
              repeat: RepeatMode.one,
              cacheEnabled: false,
              audioCacheMaxMb: 256,
              accent: AccentId.terracotta,
              themeAppearance: ThemeAppearance.dark,
            ),
          ),
        ];

        for (final entry in cases) {
          final fake = FakeCoreApi()
            ..loadedSettings = entry.loaded
            ..profile = const Profile(userId: 7, nickname: '小明')
            ..likedIds = [11, 22];
          final applied = <(double, bool, RepeatMode)>[];
          final controller = SessionController(
            core: fake,
            onPlaybackPrefs: (v, s, r) => applied.add((v, s, r)),
          );
          var done = false;
          controller.init().then((_) => done = true);
          async.flushMicrotasks();

          expect(done, isTrue);
          final settings = controller.state.settings;
          expect(settings.quality, entry.expected.quality);
          expect(settings.localFolders, entry.expected.localFolders);
          expect(settings.volume, closeTo(entry.expected.volume, 1e-9));
          expect(settings.shuffle, entry.expected.shuffle);
          expect(settings.repeat, entry.expected.repeat);
          expect(settings.cacheEnabled, entry.expected.cacheEnabled);
          expect(settings.audioCacheMaxMb, entry.expected.audioCacheMaxMb);
          expect(settings.accent, entry.expected.accent);
          expect(
            settings.themeAppearance,
            entry.expected.themeAppearance,
          );
          expect(
            applied,
            [
              (
                entry.expected.volume,
                entry.expected.shuffle,
                entry.expected.repeat,
              ),
            ],
          );
          expect(fake.profileCalls, isEmpty);
          expect(controller.state.profile, isNull);
          expect(controller.state.likedIds, isEmpty);

          var refreshed = false;
          controller.refreshProfile().then((_) => refreshed = true);
          async.flushMicrotasks();
          expect(refreshed, isTrue);
          expect(
            controller.state.profile,
            const Profile(userId: 7, nickname: '小明'),
          );
          expect(controller.state.likedIds, {11, 22});
          controller.dispose();
          async.flushMicrotasks();
        }
      });
    });

    test('init 不触发资料网络请求，未登录与资料读取失败均保持空用户态', () {
      fakeAsync((async) {
        final fake = FakeCoreApi()
          ..onLoadProfile = () => Future<Profile?>.error(
                const CoreException('network down'),
              );
        final controller = SessionController(core: fake);
        var done = false;
        controller.init().then((_) => done = true);
        async.flushMicrotasks();
        expect(done, isTrue);
        expect(fake.profileCalls, isEmpty);
        expect(controller.state.profile, isNull);
        expect(controller.state.likedIds, isEmpty);

        var refreshDone = false;
        controller.refreshProfile().then((_) => refreshDone = true);
        async.flushMicrotasks();
        expect(refreshDone, isTrue);
        expect(controller.state.profile, isNull);
        expect(controller.state.likedIds, isEmpty);
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('updatePlaybackPrefs 250ms 防抖且只落盘最新快照', () {
      fakeAsync((async) {
        final fake = FakeCoreApi();
        final applied = <(double, bool, RepeatMode)>[];
        final controller = SessionController(
          core: fake,
          onPlaybackPrefs: (v, s, r) => applied.add((v, s, r)),
        );
        controller.init();
        async.flushMicrotasks();
        applied.clear();

        controller.updatePlaybackPrefs(volume: 0.25, shuffle: true);
        expect(applied.single.$1, closeTo(0.25, 1e-9));
        expect(applied.single.$2, isTrue);
        expect(controller.state.settings.volume, closeTo(0.25, 1e-9));
        expect(controller.state.settings.shuffle, isTrue);

        async.elapse(const Duration(milliseconds: 249));
        async.flushMicrotasks();
        expect(fake.saveAttempts, isEmpty);

        controller.updatePlaybackPrefs(
          volume: 2.0,
          repeat: RepeatMode.all,
        );
        expect(controller.state.settings.volume, 1.0);
        expect(controller.state.settings.shuffle, isTrue);
        expect(controller.state.settings.repeat, RepeatMode.all);

        async.elapse(const Duration(milliseconds: 249));
        async.flushMicrotasks();
        expect(fake.saveAttempts, isEmpty);

        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(fake.saveAttempts.length, 1);
        expect(fake.saveAttempts.single.volume, 1.0);
        expect(fake.saveAttempts.single.shuffle, isTrue);
        expect(fake.saveAttempts.single.repeat, RepeatMode.all);
        expect(fake.completedSaves.single.volume, 1.0);
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('updateAppearance 与 saveSettings 立即落盘且取消挂起防抖', () {
      fakeAsync((async) {
        final fake = FakeCoreApi();
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();

        controller.updatePlaybackPrefs(volume: 0.3);
        expect(fake.saveAttempts, isEmpty);

        var appearanceDone = false;
        controller
            .updateAppearance(themeAppearance: ThemeAppearance.dark)
            .then<void>((_) {
          appearanceDone = true;
        });
        async.flushMicrotasks();
        expect(appearanceDone, isTrue);
        expect(fake.completedSaves.length, 1);
        expect(fake.completedSaves.single.volume, 0.3);
        expect(
          fake.completedSaves.single.themeAppearance,
          ThemeAppearance.dark,
        );

        // 已取消的 250ms 防抖不应再次落盘。
        async.elapse(const Duration(milliseconds: 500));
        async.flushMicrotasks();
        expect(fake.saveAttempts.length, 1);

        var saveDone = false;
        const next = Settings(
          quality: AudioQuality.hires,
          volume: 0.55,
          shuffle: true,
          repeat: RepeatMode.one,
          accent: AccentId.terracotta,
        );
        controller.saveSettings(next).then<void>((_) {
          saveDone = true;
        });
        async.flushMicrotasks();
        expect(saveDone, isTrue);
        expect(controller.state.settings, next);
        expect(fake.completedSaves.length, 2);
        expect(fake.completedSaves.last, next);
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('保存严格串行排队：旧快照先落盘、新快照后落盘且前一个失败不阻塞后续', () {
      fakeAsync((async) {
        final fake = FakeCoreApi();
        final started = <Settings>[];
        final pending = <Completer<void>>[];
        fake.onSaveSettings = (settings) {
          started.add(settings);
          final completer = Completer<void>();
          pending.add(completer);
          return completer.future.then((_) {
            fake.loadedSettings = settings;
          });
        };
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();

        const s1 = Settings(volume: 0.1);
        const s2 = Settings(volume: 0.2);
        const s3 = Settings(volume: 0.3);

        Object? error1;
        var done1 = false;
        controller.saveSettings(s1).then<void>(
          (_) {
            done1 = true;
          },
          onError: (Object e) {
            done1 = true;
            error1 = e;
          },
        );
        async.flushMicrotasks();
        expect(started.length, 1);
        expect(started.single, s1);
        expect(fake.saveInFlight, 1);

        Object? error2;
        var done2 = false;
        controller.saveSettings(s2).then<void>(
          (_) {
            done2 = true;
          },
          onError: (Object e) {
            done2 = true;
            error2 = e;
          },
        );
        async.flushMicrotasks();
        expect(started.length, 1, reason: '第二个快照必须等待第一个写完成');
        expect(controller.state.settings, s2);
        expect(fake.saveInFlight, 1);

        pending[0].completeError(const CoreException('disk full'));
        async.flushMicrotasks();
        expect(done1, isTrue);
        expect(error1, isA<CoreException>());
        expect(started.length, 2);
        expect(started[1], s2);
        expect(fake.maxSaveInFlight, 1);

        Object? error3;
        var done3 = false;
        controller.saveSettings(s3).then<void>(
          (_) {
            done3 = true;
          },
          onError: (Object e) {
            done3 = true;
            error3 = e;
          },
        );
        async.flushMicrotasks();
        expect(started.length, 2);

        pending[1].complete();
        async.flushMicrotasks();
        expect(done2, isTrue);
        expect(error2, isNull);
        expect(started.length, 3);
        expect(started[2], s3);

        pending[2].complete();
        async.flushMicrotasks();
        expect(done3, isTrue);
        expect(error3, isNull);
        expect(fake.completedSaves.map((s) => s.volume), [0.2, 0.3]);
        expect(fake.loadedSettings.volume, 0.3);
        expect(fake.maxSaveInFlight, 1);
        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('红心并发安全', () {
    test('并发 toggleLike(A) 失败只回滚 A，不破坏并发成功的 B', () {
      fakeAsync((async) {
        final fake = FakeCoreApi()
          ..profile = const Profile(userId: 1, nickname: 'U');
        final likeCompleters = <int, Completer<void>>{};
        fake.onLikeTrack = (ncmId, liked) {
          final completer = Completer<void>();
          likeCompleters[ncmId] = completer;
          return completer.future;
        };
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();

        Object? errorA;
        var doneA = false;
        controller.toggleLike(101).then<void>(
          (_) {
            doneA = true;
          },
          onError: (Object e) {
            doneA = true;
            errorA = e;
          },
        );
        async.flushMicrotasks();
        expect(controller.state.likedIds, {101});

        bool? resultB;
        var doneB = false;
        controller.toggleLike(202).then(
          (value) {
            doneB = true;
            resultB = value;
          },
          onError: (Object _) {
            doneB = true;
          },
        );
        async.flushMicrotasks();
        expect(controller.state.likedIds, {101, 202});

        likeCompleters[202]!.complete();
        async.flushMicrotasks();
        expect(resultB, isTrue);
        expect(controller.state.likedIds, {101, 202});

        likeCompleters[101]!.completeError(
          const CoreException('like failed'),
        );
        async.flushMicrotasks();
        expect(doneA, isTrue);
        expect(errorA, isA<CoreException>());
        expect(doneB, isTrue);
        expect(controller.state.likedIds, {202});
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('同曲连续两次 toggleLike，先发请求晚失败不覆盖第二次成功', () {
      fakeAsync((async) {
        final fake = FakeCoreApi()
          ..profile = const Profile(userId: 1, nickname: 'U');
        final pending = <Completer<void>>[];
        fake.onLikeTrack = (ncmId, liked) {
          final completer = Completer<void>();
          pending.add(completer);
          return completer.future;
        };
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();

        Object? error1;
        var done1 = false;
        bool? result2;
        Object? error2;
        var done2 = false;
        controller.toggleLike(101).then<void>(
          (_) {
            done1 = true;
          },
          onError: (Object e) {
            done1 = true;
            error1 = e;
          },
        );
        controller.toggleLike(101).then(
          (value) {
            done2 = true;
            result2 = value;
          },
          onError: (Object e) {
            done2 = true;
            error2 = e;
          },
        );
        async.flushMicrotasks();
        expect(pending.length, 2);
        expect(controller.state.likedIds, isEmpty);

        pending[1].complete();
        async.flushMicrotasks();
        expect(done2, isTrue);
        expect(result2, isFalse);
        expect(error2, isNull);
        expect(controller.state.likedIds, isEmpty);

        pending[0].completeError(const CoreException('stale failure'));
        async.flushMicrotasks();
        expect(done1, isTrue);
        expect(error1, isA<CoreException>());
        expect(controller.state.likedIds, isEmpty);
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('取消红心失败按单曲回滚并恢复红心状态', () {
      fakeAsync((async) {
        final fake = FakeCoreApi()
          ..profile = const Profile(userId: 1, nickname: 'U')
          ..likedIds = [101];
        fake.onLikeTrack = (ncmId, liked) =>
            Future<void>.error(const CoreException('unlike failed'));
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();
        controller.refreshProfile();
        async.flushMicrotasks();
        expect(controller.state.likedIds, {101});

        Object? error;
        controller.toggleLike(101).then(
          (_) {},
          onError: (Object e) {
            error = e;
          },
        );
        async.flushMicrotasks();
        expect(error, isA<CoreException>());
        expect(controller.state.likedIds, {101});
        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('登出语义', () {
    test('logout 立即清空用户态并作废在途 refreshProfile/toggleLike/loadLyric', () {
      fakeAsync((async) {
        final fake = FakeCoreApi()
          ..profile = const Profile(userId: 1, nickname: '用户')
          ..likedIds = [101]
          ..neteaseLyrics[1] = lyricPayload('旧歌词');
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();
        controller.refreshProfile();
        async.flushMicrotasks();

        final track = ncmTrack(1);
        controller.loadLyricForTrack(track);
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('旧歌词'));

        final profileCompleter = Completer<Profile?>();
        final likeCompleter = Completer<void>();
        final lyricCompleter = Completer<LyricPayload>();
        final logoutCompleter = Completer<void>();
        fake.onLoadProfile = () => profileCompleter.future;
        fake.onLikeTrack = (ncmId, liked) => likeCompleter.future;
        fake.onLoadNeteaseLyric = (ncmId) => lyricCompleter.future;
        fake.onLogout = () => logoutCompleter.future;

        controller.refreshProfile();
        async.flushMicrotasks();
        Object? likeError;
        controller.toggleLike(202).then(
          (_) {},
          onError: (Object e) {
            likeError = e;
          },
        );
        async.flushMicrotasks();
        expect(controller.state.likedIds, {101, 202});

        // 同曲刷新保留当前显示歌词，同时制造在途歌词请求。
        controller.loadLyricForTrack(track, forceRefresh: true);
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('旧歌词'));

        var logoutDone = false;
        Object? logoutError;
        controller.logout().then<void>(
          (_) {
            logoutDone = true;
          },
          onError: (Object e) {
            logoutError = e;
          },
        );
        // 登出清理在 await core.logout() 之前同步完成。
        expect(controller.state.profile, isNull);
        expect(controller.state.likedIds, isEmpty);
        expect(controller.state.displayedLyric, isNull);
        expect(controller.state.displayedLyricTrackId, isNull);
        expect(controller.state.activeLyricTrackId, isNull);
        expect(fake.logoutCalls.length, 1);

        profileCompleter.complete(
          const Profile(userId: 999, nickname: '晚到资料'),
        );
        likeCompleter.complete();
        lyricCompleter.complete(lyricPayload('晚到歌词'));
        async.flushMicrotasks();
        expect(likeError, isNull);
        expect(controller.state.profile, isNull);
        expect(controller.state.likedIds, isEmpty);
        expect(controller.state.displayedLyric, isNull);
        expect(controller.state.displayedLyricTrackId, isNull);
        expect(controller.state.activeLyricTrackId, isNull);

        logoutCompleter.complete();
        async.flushMicrotasks();
        expect(logoutDone, isTrue);
        expect(logoutError, isNull);

        // 晚到歌词不得写入缓存：再次加载应重新请求后端。
        final callsBefore = fake.neteaseLyricCalls.length;
        fake.onLoadNeteaseLyric = null;
        fake.neteaseLyrics[1] = lyricPayload('重新读取');
        controller.loadLyricForTrack(track);
        async.flushMicrotasks();
        expect(fake.neteaseLyricCalls.length, callsBefore + 1);
        expect(controller.state.displayedLyric, lyricPayload('重新读取'));
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('core.logout 抛出异常仍保持已清空且异常向上抛出', () {
      fakeAsync((async) {
        final fake = FakeCoreApi()
          ..profile = const Profile(userId: 1, nickname: '用户')
          ..likedIds = [101]
          ..neteaseLyrics[1] = lyricPayload('旧歌词');
        final controller = SessionController(core: fake);
        controller.init();
        async.flushMicrotasks();
        controller.refreshProfile();
        async.flushMicrotasks();
        controller.loadLyricForTrack(ncmTrack(1));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, isNotNull);

        final likeCompleter = Completer<void>();
        fake.onLikeTrack = (ncmId, liked) => likeCompleter.future;
        controller.toggleLike(303).then(
          (_) {},
          onError: (Object _) {},
        );
        async.flushMicrotasks();

        fake.onLogout = () =>
            Future<void>.error(const CoreException('logout failed'));
        Object? error;
        controller.logout().then(
          (_) {},
          onError: (Object e) {
            error = e;
          },
        );
        async.flushMicrotasks();
        expect(error, isA<CoreException>());
        expect((error! as CoreException).message, contains('logout failed'));
        expect(controller.state.profile, isNull);
        expect(controller.state.likedIds, isEmpty);
        expect(controller.state.displayedLyric, isNull);
        expect(controller.state.displayedLyricTrackId, isNull);
        expect(controller.state.activeLyricTrackId, isNull);

        likeCompleter.completeError(const CoreException('late like failure'));
        async.flushMicrotasks();
        expect(controller.state.likedIds, isEmpty);
        expect(controller.state.profile, isNull);
        controller.dispose();
        async.flushMicrotasks();
      });
    });
  });

  group('歌词竞态与缓存', () {
    test('切歌时旧曲歌词晚到被丢弃，始终满足歌词归属不变量与缓存语义', () {
      fakeAsync((async) {
        final fake = FakeCoreApi();
        final neteaseCompleters = <int, List<Completer<LyricPayload>>>{};
        final localCompleters = <String, List<Completer<LyricPayload>>>{};
        fake.onLoadNeteaseLyric = (id) {
          final completer = Completer<LyricPayload>();
          neteaseCompleters.putIfAbsent(id, () => []).add(completer);
          return completer.future;
        };
        fake.onLoadLocalLyric = (path) {
          final completer = Completer<LyricPayload>();
          localCompleters.putIfAbsent(path, () => []).add(completer);
          return completer.future;
        };
        final controller = SessionController(core: fake);
        final trackA = ncmTrack(1);
        const pathB = '/music/b.mp3';
        final trackB = localTrack(pathB);

        controller.loadLyricForTrack(trackA);
        async.flushMicrotasks();
        expect(controller.state.activeLyricTrackId, trackA.id);
        expect(controller.state.displayedLyric, isNull);
        expectLyricInvariant(controller);

        controller.loadLyricForTrack(trackB);
        async.flushMicrotasks();
        expect(controller.state.activeLyricTrackId, trackB.id);
        expect(controller.state.displayedLyric, isNull);
        expectLyricInvariant(controller);

        neteaseCompleters[1]!.single.complete(lyricPayload('A'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, isNull, reason: '旧曲响应必须丢弃');
        expect(controller.state.displayedLyricTrackId, isNull);
        expectLyricInvariant(controller);

        localCompleters[pathB]!.single.complete(lyricPayload('B'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('B'));
        expect(controller.state.displayedLyricTrackId, trackB.id);
        expectLyricInvariant(controller);

        // 缓存命中：不再请求后端。
        final callsBefore = fake.localLyricCalls.length;
        controller.loadLyricForTrack(trackB);
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, callsBefore);
        expect(controller.state.displayedLyric, lyricPayload('B'));

        // forceRefresh 跳过缓存，旧显示保留至新响应返回。
        controller.loadLyricForTrack(trackB, forceRefresh: true);
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, callsBefore + 1);
        expect(controller.state.displayedLyric, lyricPayload('B'));
        localCompleters[pathB]!.last.complete(lyricPayload('B2'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('B2'));
        expectLyricInvariant(controller);

        // 切歌到 A 后立即清空旧显示歌词，再传 null 作废在途请求。
        controller.loadLyricForTrack(trackA);
        async.flushMicrotasks();
        expect(controller.state.activeLyricTrackId, trackA.id);
        expect(controller.state.displayedLyric, isNull);
        expectLyricInvariant(controller);

        controller.loadLyricForTrack(null);
        async.flushMicrotasks();
        expect(controller.state.activeLyricTrackId, isNull);
        expect(controller.state.displayedLyric, isNull);
        expect(controller.state.displayedLyricTrackId, isNull);
        expectLyricInvariant(controller);

        neteaseCompleters[1]!.last.complete(lyricPayload('A-late'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, isNull);
        expectLyricInvariant(controller);

        // 无可用歌词源的曲目：切歌清空后不抛错。
        final noSource = const Track(
          id: 'local:no-path',
          source: TrackSource.local,
          title: '无路径',
          artists: [],
          album: '',
          durationMs: 0,
        );
        controller.loadLyricForTrack(trackB, forceRefresh: true);
        async.flushMicrotasks();
        localCompleters[pathB]!.last.complete(lyricPayload('B3'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('B3'));
        controller.loadLyricForTrack(noSource);
        async.flushMicrotasks();
        expect(controller.state.activeLyricTrackId, noSource.id);
        expect(controller.state.displayedLyric, isNull);
        expectLyricInvariant(controller);
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('libraryUpdates 清理本地歌词缓存；正在显示时触发防竞态刷新', () {
      fakeAsync((async) {
        final fake = FakeCoreApi();
        const path = '/music/song.mp3';
        final track = localTrack(path);
        fake.localLyrics[path] = lyricPayload('旧本地歌词');
        final controller = SessionController(core: fake);

        controller.loadLyricForTrack(track);
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('旧本地歌词'));
        expect(fake.localLyricCalls.length, 1);

        // 非当前曲目更新：只清理缓存，不触发新的请求。
        controller.loadLyricForTrack(null);
        async.flushMicrotasks();
        fake.localLyrics[path] = lyricPayload('刷新后的歌词');
        fake.emitLibraryUpdate(
          const LibraryUpdate(libraryChanged: false, lyricsChanged: [path]),
        );
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, 1);
        expect(controller.state.displayedLyric, isNull);

        // 缓存已失效：再次加载必须重新请求后端。
        controller.loadLyricForTrack(track);
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, 2);
        expect(controller.state.displayedLyric, lyricPayload('刷新后的歌词'));

        // 正在显示时更新：触发 forceRefresh，并丢弃更早的在途请求。
        final pending = <Completer<LyricPayload>>[];
        fake.onLoadLocalLyric = (p) {
          final completer = Completer<LyricPayload>();
          pending.add(completer);
          return completer.future;
        };
        controller.loadLyricForTrack(track, forceRefresh: true);
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, 3);
        expect(pending.length, 1);

        fake.emitLibraryUpdate(
          const LibraryUpdate(libraryChanged: false, lyricsChanged: [path]),
        );
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, 4);
        expect(pending.length, 2);

        pending[1].complete(lyricPayload('最新歌词'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('最新歌词'));
        expect(controller.state.displayedLyricTrackId, track.id);
        expectLyricInvariant(controller);

        pending[0].complete(lyricPayload('过期刷新'));
        async.flushMicrotasks();
        expect(controller.state.displayedLyric, lyricPayload('最新歌词'));
        expectLyricInvariant(controller);

        // 刷新结果写入内存缓存，非强制加载直接命中。
        final callsAfterRefresh = fake.localLyricCalls.length;
        controller.loadLyricForTrack(track);
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, callsAfterRefresh);

        // 无歌词变化列表不触发刷新。
        fake.emitLibraryUpdate(
          const LibraryUpdate(libraryChanged: true, lyricsChanged: []),
        );
        async.flushMicrotasks();
        expect(fake.localLyricCalls.length, callsAfterRefresh);
        controller.dispose();
        async.flushMicrotasks();
      });
    });

    test('dispose 取消防抖定时器与曲库更新订阅', () {
      fakeAsync((async) {
        final fake = FakeCoreApi();
        final controller = SessionController(core: fake);
        expect(fake.hasLibraryListener, isTrue);
        controller.updatePlaybackPrefs(volume: 0.1);
        controller.dispose();
        async.flushMicrotasks();
        expect(fake.hasLibraryListener, isFalse);
        async.elapse(const Duration(milliseconds: 500));
        async.flushMicrotasks();
        expect(fake.saveAttempts, isEmpty);
      });
    });
  });
}
