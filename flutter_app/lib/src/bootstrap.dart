// ignore_for_file: prefer_initializing_formals

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'audio/audio_backend.dart';
import 'audio/media_kit_audio_backend.dart';
import 'bridge/frb_generated.dart';
import 'core/core_api.dart';
import 'core/rust_core_api.dart';
import 'diagnostics/play_log_service.dart';
import 'library/library_controller.dart';
import 'platform/app_paths.dart';
import 'playback/playback_controller.dart';
import 'session/session_controller.dart';

/// 应用运行时容器：集中装配核心端口、音频后端、会话、曲库与播放状态机，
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
  }) : _playbackListener = playbackListener;

  final CoreApi core;
  final LibraryCoreApi libraryCore;
  final AudioBackend audioBackend;
  final SessionController session;
  final PlaybackController playback;
  final LibraryController library;
  final PlayLogService playLog;
  final VoidCallback _playbackListener;

  bool _disposed = false;

  /// 生产启动：初始化 Rust 桥接与 media_kit，按平台存量路径打开核心并恢复会话。
  static Future<AppRuntime> openProduction({
    bool watchLocalFolders = true,
  }) async {
    MediaKit.ensureInitialized();
    await RustLib.init();
    final paths = await resolveAppPaths();
    final core = await RustCoreApi.open(
      dataDir: paths.dataDir,
      cacheBaseDir: paths.cacheBaseDir,
      watchLocalFolders: watchLocalFolders,
    );
    try {
      final audioBackend = MediaKitAudioBackend();
      return await create(
        core: core,
        libraryCore: core,
        audioBackend: audioBackend,
      );
    } catch (_) {
      await core.dispose();
      rethrow;
    }
  }

  /// 可注入依赖的装配入口：便于集成测试与极简外壳复用同一启动链路。
  static Future<AppRuntime> create({
    required CoreApi core,
    required LibraryCoreApi libraryCore,
    required AudioBackend audioBackend,
    bool awaitRestore = false,
  }) async {
    final playLog = PlayLogService(core: libraryCore);
    SessionController? session;
    PlaybackController? playback;
    LibraryController? library;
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
      );
      library = libraryController;
      await libraryController.init();

      final restoreFuture = playbackController.restoreSession();
      if (awaitRestore) {
        await restoreFuture;
      } else {
        unawaited(restoreFuture);
      }

      if (sessionController.settings.localFolders.isNotEmpty) {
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
      );
    } catch (_) {
      final listener = playbackListener;
      final createdPlayback = playback;
      if (listener != null && createdPlayback != null) {
        createdPlayback.removeListener(listener);
      }
      if (createdPlayback != null) {
        await createdPlayback.dispose();
      }
      library?.dispose();
      await playLog.dispose();
      session?.dispose();
      rethrow;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    playback.removeListener(_playbackListener);
    await playback.dispose();
    library.dispose();
    await playLog.dispose();
    session.dispose();
    await core.dispose();
  }
}
