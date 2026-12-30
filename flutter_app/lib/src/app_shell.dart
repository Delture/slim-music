import 'dart:async';

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import 'bootstrap.dart';
import 'domain/models.dart';
import 'playback/playback_core.dart';

/// Stage 2 极简启动外壳：仅用于验证依赖装配与播放/会话状态机闭环，
/// 完整 MD3 × Liquid Glass 视觉与布局由 Stage 3 承接。
class SlimMusicBootstrapApp extends StatefulWidget {
  const SlimMusicBootstrapApp({super.key, this.runtimeLoader});

  final Future<AppRuntime> Function()? runtimeLoader;

  @override
  State<SlimMusicBootstrapApp> createState() => _SlimMusicBootstrapAppState();
}

class _SlimMusicBootstrapAppState extends State<SlimMusicBootstrapApp> {
  AppRuntime? _runtime;
  Object? _initError;

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    try {
      final loader = widget.runtimeLoader ?? AppRuntime.openProduction;
      final runtime = await loader();
      if (!mounted) {
        await runtime.dispose();
        return;
      }
      setState(() {
        _runtime = runtime;
        _initError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _initError = error;
      });
    }
  }

  @override
  void dispose() {
    final runtime = _runtime;
    _runtime = null;
    if (runtime != null) {
      unawaited(runtime.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final runtime = _runtime;
    if (runtime != null) {
      return SlimMusicShellApp(runtime: runtime);
    }
    return MaterialApp(
      title: 'SlimMusic',
      debugShowCheckedModeBanner: false,
      theme: _stage2Theme(Brightness.dark),
      home: Scaffold(
        body: Center(
          child: _initError == null
              ? const Text('正在初始化 SlimMusic 核心…')
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('启动失败：$_initError'),
                ),
        ),
      ),
    );
  }
}

class SlimMusicShellApp extends StatelessWidget {
  const SlimMusicShellApp({super.key, required this.runtime});

  final AppRuntime runtime;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SlimMusic',
      debugShowCheckedModeBanner: false,
      theme: _stage2Theme(Brightness.dark),
      home: _Stage2ShellHome(runtime: runtime),
    );
  }
}

ThemeData _stage2Theme(Brightness brightness) {
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    scaffoldBackgroundColor: const Color(0xFF1F1F1F),
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFFD97757),
      brightness: brightness,
    ),
  );
}

class _Stage2ShellHome extends StatelessWidget {
  const _Stage2ShellHome({required this.runtime});

  final AppRuntime runtime;

  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge([runtime.session, runtime.playback]);
    return Scaffold(
      appBar: AppBar(
        title: const Text('SlimMusic v2'),
        backgroundColor: const Color(0xFF1F1F1F),
      ),
      body: ListenableBuilder(
        listenable: listenable,
        builder: (context, _) {
          final session = runtime.session.state;
          final playback = runtime.playback.state;
          final track = playback.current;
          final profile = session.profile;

          return Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile == null ? '未登录网易云' : '已登录：${profile.nickname}',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                Text(
                  track == null ? '当前队列为空' : track.title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (track != null && track.artists.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(track.artists.join(' / ')),
                ],
                const SizedBox(height: 12),
                Text(
                  '${formatTime(playback.position)} / ${formatTime(playback.duration)}'
                  ' · 队列 ${playback.queue.length} 首'
                  ' · ${_repeatLabel(playback.repeat)}'
                  '${playback.shuffle ? ' · 随机' : ''}',
                ),
                if (playback.error.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    playback.error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  children: [
                    IconButton(
                      tooltip: '上一首',
                      onPressed: playback.queue.isEmpty
                          ? null
                          : runtime.playback.prev,
                      icon: const Icon(Icons.skip_previous),
                    ),
                    IconButton(
                      tooltip: playback.playing ? '暂停' : '播放',
                      onPressed: playback.queue.isEmpty
                          ? null
                          : runtime.playback.togglePlay,
                      icon: Icon(
                        playback.playing ? Icons.pause : Icons.play_arrow,
                      ),
                    ),
                    IconButton(
                      tooltip: '下一首',
                      onPressed: playback.queue.isEmpty
                          ? null
                          : () => runtime.playback.next(),
                      icon: const Icon(Icons.skip_next),
                    ),
                    IconButton(
                      tooltip: '切换随机',
                      onPressed: runtime.playback.toggleShuffle,
                      icon: Icon(
                        Icons.shuffle,
                        color: playback.shuffle
                            ? const Color(0xFFD97757)
                            : null,
                      ),
                    ),
                    IconButton(
                      tooltip: '切换循环',
                      onPressed: runtime.playback.cycleRepeat,
                      icon: Icon(
                        playback.repeat == RepeatMode.one
                            ? Icons.repeat_one
                            : Icons.repeat,
                        color: playback.repeat == RepeatMode.off
                            ? null
                            : const Color(0xFFD97757),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  static String _repeatLabel(RepeatMode mode) => switch (mode) {
        RepeatMode.off => '顺序',
        RepeatMode.all => '列表循环',
        RepeatMode.one => '单曲循环',
      };
}
