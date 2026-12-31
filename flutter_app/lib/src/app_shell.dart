import 'dart:async';

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import 'bootstrap.dart';
import 'domain/models.dart';
import 'theme/slim_theme.dart';
import 'ui/app_workspace.dart';
import 'ui/widgets/desktop_window_chrome.dart';
import 'widgets/liquid_glass_surface.dart';

/// 应用根入口：负责初始化 Rust 核心与音频运行时，并承接完整 MD3 × Liquid Glass 界面。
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
    unawaited(LiquidGlassProgram.ensureLoaded());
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
      theme: buildSlimTheme(
        brightness: Brightness.light,
        accent: AccentId.terracotta,
      ),
      darkTheme: buildSlimTheme(
        brightness: Brightness.dark,
        accent: AccentId.terracotta,
      ),
      themeMode: ThemeMode.dark,
      home: Scaffold(
        body: Center(
          child: _initError == null
              ? const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    ),
                    SizedBox(height: 14),
                    Text('正在初始化 SlimMusic 核心…'),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.error_outline_rounded, size: 32),
                      const SizedBox(height: 12),
                      Text(
                        '启动失败：$_initError',
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

/// 绑定主题状态、强调色、Liquid Glass 材质模式与完整工作区的主壳。
class SlimMusicShellApp extends StatefulWidget {
  const SlimMusicShellApp({
    super.key,
    required this.runtime,
    this.initialGlassMode = GlassRenderMode.auto,
    this.desktopChromeOverride,
    this.enableSilentUpdateCheck = true,
  });

  final AppRuntime runtime;
  final GlassRenderMode initialGlassMode;
  final DesktopChromeStyle? desktopChromeOverride;
  final bool enableSilentUpdateCheck;

  @override
  State<SlimMusicShellApp> createState() => _SlimMusicShellAppState();
}

class _SlimMusicShellAppState extends State<SlimMusicShellApp> {
  late GlassRenderMode _glassMode;
  Brightness? _lastSyncedSystemBarBrightness;

  @override
  void initState() {
    super.initState();
    _glassMode = widget.initialGlassMode;
  }

  void _syncAndroidSystemBar(Brightness brightness) {
    final androidBridge = widget.runtime.androidBridge;
    if (androidBridge == null) return;
    if (_lastSyncedSystemBarBrightness == brightness) return;
    _lastSyncedSystemBarBrightness = brightness;
    final isLight = brightness == Brightness.light;
    final background = isLight ? '#F5F5F7' : '#1F1F1F';
    unawaited(
      androidBridge
          .setSystemBarTheme(background: background, light: isLight)
          .catchError((Object _) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.runtime.session,
      builder: (context, _) {
        final settings = widget.runtime.session.settings;
        return MaterialApp(
          title: 'SlimMusic',
          debugShowCheckedModeBanner: false,
          theme: buildSlimTheme(
            brightness: Brightness.light,
            accent: settings.accent,
            glassMode: _glassMode,
          ),
          darkTheme: buildSlimTheme(
            brightness: Brightness.dark,
            accent: settings.accent,
            glassMode: _glassMode,
          ),
          themeMode: themeModeFor(settings.themeAppearance),
          home: Builder(
            builder: (innerContext) {
              _syncAndroidSystemBar(Theme.of(innerContext).brightness);
              return SlimMusicWorkspace(
                runtime: widget.runtime,
                glassMode: _glassMode,
                desktopChromeOverride: widget.desktopChromeOverride,
                enableSilentUpdateCheck: widget.enableSilentUpdateCheck,
                onGlassModeChanged: (mode) => setState(() => _glassMode = mode),
              );
            },
          ),
        );
      },
    );
  }
}
