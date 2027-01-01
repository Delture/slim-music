import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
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
  static final ThemeData _bootLightTheme = buildSlimTheme(
    brightness: Brightness.light,
    accent: AccentId.terracotta,
  );
  static final ThemeData _bootDarkTheme = buildSlimTheme(
    brightness: Brightness.dark,
    accent: AccentId.terracotta,
  );

  AppRuntime? _runtime;
  Object? _initError;
  int _bootGen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(LiquidGlassProgram.ensureLoaded());
    unawaited(_boot());
  }

  Future<void> _boot() async {
    final generation = ++_bootGen;
    try {
      final loader = widget.runtimeLoader ?? AppRuntime.openProduction;
      final runtime = await loader();
      if (!mounted || generation != _bootGen) {
        try {
          await runtime.dispose();
        } catch (_) {
          // 过期启动结果释放失败不影响当前启动流程。
        }
        return;
      }
      setState(() {
        _runtime = runtime;
        _initError = null;
      });
    } catch (error) {
      if (!mounted || generation != _bootGen) return;
      setState(() {
        _initError = error;
      });
    }
  }

  void _retry() {
    if (_runtime != null) return;
    setState(() {
      _initError = null;
    });
    unawaited(_boot());
  }

  @override
  void dispose() {
    _bootGen++;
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
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _bootLightTheme,
      darkTheme: _bootDarkTheme,
      themeMode: ThemeMode.system,
      home: Builder(
        builder: (context) {
          final theme = Theme.of(context);
          final palette = theme.extension<SlimPalette>();
          final canvas =
              palette?.canvas ??
              (theme.brightness == Brightness.dark
                  ? const Color(0xFF1F1F1F)
                  : const Color(0xFFF5F5F7));
          final isLight = theme.brightness == Brightness.light;
          final overlayStyle =
              (isLight ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light)
                  .copyWith(
                    statusBarColor: Colors.transparent,
                    systemNavigationBarColor: canvas,
                    systemNavigationBarIconBrightness: isLight
                        ? Brightness.dark
                        : Brightness.light,
                  );
          final error = _initError;
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlayStyle,
            child: Scaffold(
              backgroundColor: canvas,
              body: error == null
                  ? const SizedBox.expand()
                  : Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              size: 32,
                              color: palette?.textSecondary,
                            ),
                            const SizedBox(height: 12),
                            Text('启动失败：$error', textAlign: TextAlign.center),
                            const SizedBox(height: 16),
                            TextButton(
                              onPressed: _retry,
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          );
        },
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
  late AccentId _lastAccent;
  late ThemeAppearance _lastThemeAppearance;

  AccentId? _cachedAccent;
  GlassRenderMode? _cachedGlassMode;
  TargetPlatform? _cachedPlatform;
  ThemeData? _lightTheme;
  ThemeData? _darkTheme;

  @override
  void initState() {
    super.initState();
    _glassMode = widget.initialGlassMode;
    _bindSession();
  }

  @override
  void didUpdateWidget(covariant SlimMusicShellApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime != widget.runtime) {
      oldWidget.runtime.session.removeListener(_onSessionChanged);
      _bindSession();
      _cachedAccent = null;
      _cachedGlassMode = null;
      _cachedPlatform = null;
      _lightTheme = null;
      _darkTheme = null;
    }
  }

  @override
  void dispose() {
    widget.runtime.session.removeListener(_onSessionChanged);
    super.dispose();
  }

  void _bindSession() {
    final settings = widget.runtime.session.settings;
    _lastAccent = settings.accent;
    _lastThemeAppearance = settings.themeAppearance;
    widget.runtime.session.addListener(_onSessionChanged);
  }

  /// 仅主题外观/强调色变化才需重建 MaterialApp；歌词、红心、资料等高频通知不触发整树重建。
  void _onSessionChanged() {
    final settings = widget.runtime.session.settings;
    if (settings.accent == _lastAccent &&
        settings.themeAppearance == _lastThemeAppearance) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _lastAccent = settings.accent;
      _lastThemeAppearance = settings.themeAppearance;
    });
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

  void _ensureThemes(AccentId accent) {
    final platform = defaultTargetPlatform;
    if (_lightTheme != null &&
        _darkTheme != null &&
        _cachedAccent == accent &&
        _cachedGlassMode == _glassMode &&
        _cachedPlatform == platform) {
      return;
    }
    _cachedAccent = accent;
    _cachedGlassMode = _glassMode;
    _cachedPlatform = platform;
    _lightTheme = buildSlimTheme(
      brightness: Brightness.light,
      accent: accent,
      glassMode: _glassMode,
    );
    _darkTheme = buildSlimTheme(
      brightness: Brightness.dark,
      accent: accent,
      glassMode: _glassMode,
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.runtime.session.settings;
    _ensureThemes(settings.accent);

    return MaterialApp(
      title: 'SlimMusic',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _lightTheme,
      darkTheme: _darkTheme,
      themeMode: themeModeFor(settings.themeAppearance),
      home: Builder(
        builder: (innerContext) {
          _syncAndroidSystemBar(Theme.of(innerContext).brightness);
          return SlimMusicWorkspace(
            runtime: widget.runtime,
            glassMode: _glassMode,
            desktopChromeOverride: widget.desktopChromeOverride,
            enableSilentUpdateCheck: widget.enableSilentUpdateCheck,
            onGlassModeChanged: (mode) {
              if (_glassMode == mode) return;
              setState(() => _glassMode = mode);
            },
          );
        },
      ),
    );
  }
}
