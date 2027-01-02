// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:media_kit/media_kit.dart';

import 'audio/audio_backend.dart';
import 'audio/media_kit_audio_backend.dart';
import 'bridge/frb_generated.dart';
import 'core/core_api.dart';
import 'core/rust_core_api.dart';
import 'diagnostics/play_log_service.dart';
import 'library/android_local_source.dart';
import 'library/library_controller.dart';
import 'platform/android_bridge.dart';
import 'platform/app_paths.dart';
import 'platform/desktop_bridge.dart';
import 'platform/desktop_update_installer.dart';
import 'platform/system_media_bridge.dart';
import 'platform/system_media_sync.dart';
import 'platform/update_service.dart';
import 'playback/playback_controller.dart';
import 'session/session_controller.dart';
import 'widgets/cover_art.dart';

/// Rust 桥幂等初始化门：并发调用复用同一在途 Future，成功后永久保留，
/// 仅当前失败 Future 会被清除以允许后续重试。
@visibleForTesting
class RustLibInitGate {
  RustLibInitGate({
    bool Function()? isInitialized,
    Future<void> Function()? init,
  }) : _isInitialized = isInitialized ?? (() => RustLib.instance.initialized),
       _init = init ?? RustLib.init;

  final bool Function() _isInitialized;
  final Future<void> Function() _init;
  Future<void>? _initialization;

  Future<void> ensureInitialized() {
    if (_isInitialized()) return Future<void>.value();
    final existing = _initialization;
    if (existing != null) return existing;

    late final Future<void> future;
    future = Future<void>.sync(_init).then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_initialization, future)) {
          _initialization = null;
        }
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _initialization = future;
    return future;
  }
}

final RustLibInitGate _rustLibInitGate = RustLibInitGate();

/// 应用运行时容器：集中装配核心端口、音频后端、会话、曲库、播放状态机、平台桥接与更新服务，
/// 并在关闭时按依赖逆序释放资源。
class AppRuntime {
  AppRuntime._({
    required this.core,
    required this.libraryCore,
    required this.audioBackend,
    required this.session,
    required this.playback,
    required this.library,
    required this.playLog,
    required VoidCallback playbackListener,
    this.androidBridge,
    this.desktopBridge,
    this.systemMediaSync,
    this.updateService,
  }) : _playbackListener = playbackListener;

  final CoreApi core;
  final LibraryCoreApi libraryCore;
  final AudioBackend audioBackend;
  final SessionController session;
  final PlaybackController playback;
  final LibraryController library;
  final PlayLogService playLog;
  final AndroidBridge? androidBridge;
  final DesktopBridge? desktopBridge;
  final SystemMediaSync? systemMediaSync;
  final UpdateService? updateService;
  final VoidCallback _playbackListener;

  bool _disposed = false;

  /// 生产启动：并行初始化 Rust 桥接、应用路径与目标平台桥接，再打开核心并极速恢复本地缓存态。
  static Future<AppRuntime> openProduction({
    bool watchLocalFolders = true,
  }) async {
    // 扩大图片内存缓存容量，减少歌单/首页/播放页反复解码卡顿。
    final imageCache = PaintingBinding.instance.imageCache;
    if (Platform.isAndroid || Platform.isIOS) {
      imageCache.maximumSize = 180;
      imageCache.maximumSizeBytes = 80 * 1024 * 1024;
    } else {
      imageCache.maximumSize = 300;
      imageCache.maximumSizeBytes = 128 * 1024 * 1024;
    }

    AndroidBridge? androidBridge;
    DesktopBridge? desktopBridge;
    SystemMediaBridge? systemMediaBridge;
    AndroidLocalSource? androidLocalSource;
    ContentLyricReader? contentLyricReader;
    UpdateService? updateService;
    RustCoreApi? core;

    Future<void> closeBridges() async {
      updateService?.dispose();
      updateService = null;
      final createdAndroid = androidBridge;
      androidBridge = null;
      if (createdAndroid != null) {
        try {
          await createdAndroid.close();
        } catch (_) {}
      }
      final createdDesktop = desktopBridge;
      desktopBridge = null;
      if (createdDesktop != null) {
        try {
          await createdDesktop.close();
        } catch (_) {}
      }
    }

    try {
      late final AppPaths paths;
      if (Platform.isAndroid) {
        final bridge = MethodChannelAndroidBridge();
        androidBridge = bridge;
        final rustInit = _rustLibInitGate
            .ensureInitialized()
            .then<Object?>((_) => null);
        final pathsFuture = resolveAppPaths().then<Object?>((value) => value);
        final connectFuture = bridge.connect().then<Object?>((_) => null);
        // 任一并发步骤失败时，Future.wait 仍会等待其余在途步骤结束再抛出。
        final results = await Future.wait<Object?>(<Future<Object?>>[
          rustInit,
          pathsFuture,
          connectFuture,
        ]);
        paths = results[1]! as AppPaths;
        systemMediaBridge = AndroidSystemMediaBridge(bridge);
        androidLocalSource = AndroidLocalLibrarySource(bridge);
        contentLyricReader = (String uri) async {
          final raw = await bridge.readLrc(uri);
          if (raw.lrcB64.isEmpty) return null;
          return (
            lrcB64: raw.lrcB64,
            tlyricB64: raw.tlyricB64.isEmpty ? null : raw.tlyricB64,
          );
        };
        updateService = UpdateService(
          platform: UpdatePlatform.androidArm64,
          readCurrentVersion: bridge.getAppVersion,
          androidBridge: bridge,
        );
      } else if (Platform.isMacOS || Platform.isWindows) {
        final bridge = MethodChannelDesktopBridge();
        desktopBridge = bridge;
        final rustInit = _rustLibInitGate.ensureInitialized();
        final connectFuture = bridge.connect().then<Object?>((_) => null);
        // 桌面路径解析依赖 Rust 桥，必须等 Rust 桥初始化完成后才能发起。
        final pathsFuture = rustInit.then<Object?>(
          (_) => resolveAppPaths().then<Object?>((value) => value),
        );
        final results = await Future.wait<Object?>(<Future<Object?>>[
          connectFuture,
          pathsFuture,
        ]);
        paths = results[1]! as AppPaths;
        systemMediaBridge = DesktopSystemMediaBridge(bridge);
        updateService = UpdateService(
          platform: Platform.isMacOS
              ? UpdatePlatform.macosArm64
              : UpdatePlatform.windowsX64,
          readCurrentVersion: bridge.getAppVersion,
          desktopBridge: bridge,
          desktopInstaller: FrbDesktopUpdateInstaller(desktopBridge: bridge),
          artifactDownloader: HttpUpdateArtifactDownloader(),
        );
      } else {
        await _rustLibInitGate.ensureInitialized();
        paths = await resolveAppPaths();
      }

      CoverArtDiskCache.configure(paths.cacheBaseDir);
      // 延后到并行桥接完成后再初始化 MediaKit，缩短前期冷启动阻塞。
      MediaKit.ensureInitialized();

      core = await RustCoreApi.open(
        dataDir: paths.dataDir,
        cacheBaseDir: paths.cacheBaseDir,
        watchLocalFolders: !Platform.isAndroid && watchLocalFolders,
        readContentLyric: contentLyricReader,
      );
      final audioBackend = MediaKitAudioBackend();
      return await create(
        core: core,
        libraryCore: core,
        audioBackend: audioBackend,
        androidBridge: androidBridge,
        desktopBridge: desktopBridge,
        systemMediaBridge: systemMediaBridge,
        androidLocalSource: androidLocalSource,
        updateService: updateService,
      );
    } catch (_) {
      updateService?.dispose();
      updateService = null;
      final createdCore = core;
      core = null;
      if (createdCore != null) {
        try {
          await createdCore.dispose();
        } catch (_) {}
      }
      await closeBridges();
      rethrow;
    }
  }

  /// 可注入依赖的装配入口：便于集成测试与极简外壳复用同一启动链路。
  static Future<AppRuntime> create({
    required CoreApi core,
    required LibraryCoreApi libraryCore,
    required AudioBackend audioBackend,
    AndroidBridge? androidBridge,
    DesktopBridge? desktopBridge,
    SystemMediaBridge? systemMediaBridge,
    AndroidLocalSource? androidLocalSource,
    UpdateService? updateService,
    bool awaitRestore = false,
  }) async {
    final playLog = PlayLogService(core: libraryCore);
    SessionController? session;
    PlaybackController? playback;
    LibraryController? library;
    SystemMediaSync? systemMediaSync;
    VoidCallback? playbackListener;

    try {
      late final PlaybackController playbackRef;
      var sessionInitialized = false;
      final sessionController = SessionController(
        core: core,
        onPlaybackPrefs: (volume, shuffle, repeat) {
          if (!sessionInitialized) return;
          final cur = playbackRef.state;
          if (cur.volume != volume) {
            unawaited(playbackRef.setVolume(volume, persist: false));
          }
          if (cur.shuffle != shuffle || cur.repeat != repeat) {
            playbackRef.applyPlaybackPrefs(shuffle: shuffle, repeat: repeat);
          }
        },
      );
      session = sessionController;

      final playbackController = PlaybackController(
        core: core,
        audioBackend: audioBackend,
        onPlaybackPrefsChanged: ({volume, shuffle, repeat}) {
          sessionController.updatePlaybackPrefs(
            volume: volume,
            shuffle: shuffle,
            repeat: repeat,
          );
        },
        diagnosticLogger: playLog.log,
      );
      playbackRef = playbackController;
      playback = playbackController;
      updateService?.attachBeforeDesktopInstall(() async {
        if (playbackController.state.playing) {
          await playbackController.pause();
        }
      });

      String? lastLyricTrackId;
      void onPlaybackChanged() {
        final current = playbackController.state.current;
        final currentId = current?.id;
        if (currentId == lastLyricTrackId) return;
        lastLyricTrackId = currentId;
        unawaited(sessionController.loadLyricForTrack(current));
      }

      playbackListener = onPlaybackChanged;
      playbackController.addListener(onPlaybackChanged);

      final libraryController = LibraryController(
        core: libraryCore,
        libraryUpdates: core.libraryUpdates,
        sessionChanges: sessionController,
        readProfile: () => sessionController.profile,
        refreshProfile: sessionController.refreshProfile,
        clearLyricCache: sessionController.clearLyricCache,
        androidLocalSource: androidLocalSource,
      );
      library = libraryController;
      // 本地曲库缓存/歌单、设置、本地磁盘缓存的账号资料与上次播放会话并行预热：
      // - 命中本地磁盘缓存耗时 < 5ms，首帧直接完整展示已登录态、歌单墙、每日推荐与上次曲目；
      // - 未命中缓存需要走网络时，受 80ms 短上限约束绝不阻塞首帧，剩余任务在后台无缝完成。
      final libraryInitFuture = _runBackground(libraryController.init);
      final profileFuture = _runBackground(sessionController.refreshProfile);

      await Future.wait<void>(<Future<void>>[
        sessionController.init(),
        _waitUpTo(libraryInitFuture, const Duration(milliseconds: 60)),
        _waitUpTo(profileFuture, const Duration(milliseconds: 80)),
      ]);
      sessionInitialized = true;
      await playbackController.setVolume(
        sessionController.settings.volume,
        persist: false,
      );
      playbackController.applyPlaybackPrefs(
        shuffle: sessionController.settings.shuffle,
        repeat: sessionController.settings.repeat,
      );

      if (systemMediaBridge != null) {
        systemMediaSync = SystemMediaSync(
          playback: playbackController,
          bridge: systemMediaBridge,
        );
        systemMediaSync.start();
      }

      final runtime = AppRuntime._(
        core: core,
        libraryCore: libraryCore,
        audioBackend: audioBackend,
        session: sessionController,
        playback: playbackController,
        library: libraryController,
        playLog: playLog,
        playbackListener: onPlaybackChanged,
        androidBridge: androidBridge,
        desktopBridge: desktopBridge,
        systemMediaSync: systemMediaSync,
        updateService: updateService,
      );

      // 账号登录态若在首帧窗口内已就绪（命中本地 profile 缓存），并行在 60ms 内预热磁盘歌单与每日推荐；
      // 否则等 profileFuture 在后台完成后自动加载，彻底消除 Windows 打开先卡在未登录态的跳变。
      final neteaseContentFuture = _runBackground(() async {
        await profileFuture;
        if (runtime._disposed || !sessionController.state.isLoggedIn) {
          return;
        }
        await Future.wait<void>(<Future<void>>[
          _runBackground(() => libraryController.loadMyPlaylists()),
          _runBackground(() => libraryController.loadDailyRecommend()),
        ]);
      });

      final restoreFuture = _runBackground(playbackController.restoreSession);
      if (awaitRestore) {
        await restoreFuture;
      } else {
        await Future.wait<void>(<Future<void>>[
          _waitUpTo(restoreFuture, const Duration(milliseconds: 50)),
          if (sessionController.state.isLoggedIn)
            _waitUpTo(neteaseContentFuture, const Duration(milliseconds: 60)),
        ]);
      }

      // 桌面本地目录扫描留在首帧渲染后静默执行，不阻塞 UI。
      unawaited(
        _runBackground(() async {
          await libraryInitFuture;
          if (runtime._disposed ||
              libraryController.usesAndroidLocalSource ||
              sessionController.settings.localFolders.isEmpty) {
            return;
          }
          await libraryController.scanLocal(quiet: true);
        }),
      );

      return runtime;
    } catch (_) {
      final createdSync = systemMediaSync;
      if (createdSync != null) {
        try {
          await createdSync.detach();
        } catch (_) {}
      }
      final listener = playbackListener;
      final createdPlayback = playback;
      if (listener != null && createdPlayback != null) {
        createdPlayback.removeListener(listener);
      }
      if (createdPlayback != null) {
        await createdPlayback.dispose();
      }
      if (createdSync != null) {
        try {
          await createdSync.dispose();
        } catch (_) {}
      }
      library?.dispose();
      await playLog.dispose();
      session?.dispose();
      rethrow;
    }
  }

  /// 等待异步任务最多 [limit]：本地磁盘命中直接瞬时完成，慢网络超时后静默退居后台不阻塞首帧。
  static Future<void> _waitUpTo(Future<void> future, Duration limit) async {
    try {
      await future.timeout(limit);
    } on TimeoutException {
      unawaited(future);
    } catch (_) {}
  }

  /// 消化后台初始化异常，避免任何非阻塞任务产生未捕获异步错误。
  static Future<void> _runBackground(Future<void> Function() task) async {
    try {
      await task();
    } catch (_) {
      // 后台任务失败不阻断启动，对应控制器负责维护自身错误状态。
    }
  }

  /// 按依赖逆序释放：
  /// 1) 停止系统媒体同步监听 -> 2) 释放播放器停止真实音频 ->
  /// 3) 清理原生媒体会话 -> 4) 释放更新服务 -> 5) 释放曲库、日志与会话 ->
  /// 6) 释放 Rust 核心 -> 7) 关闭共享平台桥。
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await systemMediaSync?.detach();
    playback.removeListener(_playbackListener);
    await playback.dispose();
    await systemMediaSync?.dispose();
    updateService?.dispose();
    library.dispose();
    await playLog.dispose();
    session.dispose();
    await core.dispose();
    await androidBridge?.close();
    await desktopBridge?.close();
  }
}
