import 'package:flutter_test/flutter_test.dart';
import 'package:slim_music/src/app_shell.dart';
import 'package:slim_music/src/bootstrap.dart';
import 'package:slim_music/src/core/core_api.dart';
import 'package:slim_music/src/domain/models.dart';

import 'playback/support/fakes.dart';

class _ShellCoreApi extends FakeCoreApi {
  Profile? mockProfile;

  @override
  Future<Profile?> loadProfile() async => mockProfile;
}

void main() {
  test('AppRuntime 装配后同步初始音量、双向偏好无回环且切歌自动加载歌词', () async {
    final core = _ShellCoreApi()
      ..settings = const Settings(
        volume: 0.65,
        shuffle: true,
        repeat: RepeatMode.all,
      )
      ..session = PlaybackSession(
        queue: [
          localTrack('a', title: '曲目 A'),
          neteaseTrack(101, title: '曲目 B'),
        ],
        order: const [0, 1],
        pos: 0,
        currentTime: const Duration(seconds: 12),
        wasPlaying: false,
      );
    final backend = FakeAudioBackend();

    final runtime = await AppRuntime.create(
      core: core,
      audioBackend: backend,
      awaitRestore: true,
    );
    addTearDown(runtime.dispose);

    expect(runtime.playback.state.volume, closeTo(0.65, 1e-9));
    expect(runtime.playback.state.shuffle, isTrue);
    expect(runtime.playback.state.repeat, RepeatMode.all);
    expect(backend.volumeCalls, [0.65]);
    expect(runtime.playback.state.playing, isFalse);
    expect(runtime.playback.state.position, const Duration(seconds: 12));

    // 播放器改音量：同步到 Session，但不反向重复调用 audioBackend.setVolume。
    await runtime.playback.setVolume(0.4);
    expect(runtime.session.settings.volume, closeTo(0.4, 1e-9));
    expect(backend.volumeCalls, [0.65, 0.4]);

    // 恢复首曲已驱动歌词加载目标指向当前曲目。
    expect(runtime.session.activeLyricTrackId, 'local:a');
  });

  testWidgets('SlimMusicBootstrapApp 外壳可渲染并响应播控切换', (tester) async {
    final core = _ShellCoreApi()
      ..mockProfile = const Profile(userId: 7, nickname: '测试用户')
      ..loadSourceHandler = ((id, refresh) async =>
          UrlPlaySource('https://example.com/$id.mp3', fromCache: false))
      ..session = PlaybackSession(
        queue: [neteaseTrack(42, title: '夜曲')],
        order: const [0],
        pos: 0,
        currentTime: Duration.zero,
        wasPlaying: false,
      );
    final backend = FakeAudioBackend();

    await tester.pumpWidget(
      SlimMusicBootstrapApp(
        runtimeLoader: () => AppRuntime.create(
          core: core,
          audioBackend: backend,
          awaitRestore: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('已登录：测试用户'), findsOneWidget);
    expect(find.text('夜曲'), findsOneWidget);
    expect(find.byTooltip('播放'), findsOneWidget);

    await tester.tap(find.byTooltip('播放'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('暂停'), findsOneWidget);
  });
}
