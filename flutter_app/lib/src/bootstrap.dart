// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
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
import 'platform/system_media_bridge.dart';
import 'platform/system_media_sync.dart';
import 'platform/update_service.dart';
import 'playback/playback_controller.dart';
import 'session/session_controller.dart';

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

  /// 生产启动：初始化 Rust 桥接、media_kit 与目标平台桥接，按存量路径打开核心并恢复会话。
  static Future<AppRuntime> openProduction({
    bool watchLocalFolders = true,
  }) async {
    MediaKit.ensureInitialized();
    await RustLib.init();
    final paths = await resolveAppPaths();

    AndroidBridge? androidBridge;
    DesktopBridge? desktopBridge;
    SystemMediaBridge? systemMediaBridge;
    AndroidLocalSource? androidLocalSource;
    ContentLyricReader? contentLyricReader;
    UpdateService? updateService;

    try {
      if (Platform.isAndroid) {
        final bridge = MethodChannelAndroidBridge();
        await bridge.connect();
        androidBridge = bridge;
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
        await bridge.connect();
        desktopBridge = bridge;
        systemMediaBridge = DesktopSystemMediaBridge(bridge);
        updateService = UpdateService(
          platform: Platform.isMacOS
              ? UpdatePlatform.macosArm64
              : UpdatePlatform.windowsX64,
          readCurrentVersion: bridge.getAppVersion,
          desktopBridge: bridge,
        );
      }
    } catch (_) {
      updateService?.dispose();
      if (androidBridge != null) {
        try {
          await androidBridge.close();
        } catch (_) {}
      }
      if (desktopBridge != null) {
        try {
          await desktopBridge.close();
        } catch (_) {}
      }
      rethrow;
    }

    RustCoreApi? core;
    try {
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
      if (core != null) {
        try {
          await core.dispose();
        } catch (_) {}
      }
      if (androidBridge != null) {
        try {
          await androidBridge.close();
        } catch (_) {}
      }
      if (desktopBridge != null) {
        try {
          await desktopBridge.close();
        } catch (_) {}
      }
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
      var backendVolumeSynced = false;
      final sessionController = SessionController(
        core: core,
        onPlaybackPrefs: (volume, shuffle, repeat) {
          final cur = playbackRef.state;
          if (!backendVolumeSynced || cur.volume != volume) {
            backendVolumeSynced = true;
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

      // 先加载设置并同步音量/随机/循环到播放器，再装配曲库与恢复播放会话。
      await sessionController.init();
      if (!backendVolumeSynced) {
        backendVolumeSynced = true;
        await playbackController.setVolume(
          sessionController.settings.volume,
          persist: false,
        );
      }
      playbackController.applyPlaybackPrefs(
        shuffle: sessionController.settings.shuffle,
        repeat: sessionController.settings.repeat,
      );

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
      await libraryController.init();

      if (systemMediaBridge != null) {
        systemMediaSync = SystemMediaSync(
          playback: playbackController,
          bridge: systemMediaBridge,
        );
        systemMediaSync.start();
      }

      final restoreFuture = playbackController.restoreSession();
      if (awaitRestore) {
        await restoreFuture;
      } else {
        unawaited(restoreFuture);
      }

      if (androidLocalSource == null &&
          sessionController.settings.localFolders.isNotEmpty) {
        unawaited(libraryController.scanLocal(quiet: true));
      }
      if (sessionController.state.isLoggedIn) {
        unawaited(libraryController.loadMyPlaylists());
        unawaited(libraryController.loadDailyRecommend());
      }

      return AppRuntime._(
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
