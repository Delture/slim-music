import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import 'audio/audio_backend.dart';
import 'audio/media_kit_audio_backend.dart';
import 'bridge/frb_generated.dart';
import 'core/core_api.dart';
import 'core/rust_core_api.dart';
import 'platform/app_paths.dart';
import 'playback/playback_controller.dart';
import 'session/session_controller.dart';

/// 应用运行时容器：集中装配核心端口、音频后端、会话与播放状态机，
/// 并在关闭时按依赖逆序释放资源。
class AppRuntime {
  AppRuntime._({
    required this.core,
    required this.audioBackend,
    required this.session,
    required this.playback,
    required VoidCallback playbackListener,
  }) : _playbackListener = playbackListener; // ignore: prefer_initializing_formals

  final CoreApi core;
  final AudioBackend audioBackend;
  final SessionController session;
  final PlaybackController playback;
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
      return await create(core: core, audioBackend: audioBackend);
    } catch (_) {
      await core.dispose();
      rethrow;
    }
  }

  /// 可注入依赖的装配入口：便于集成测试与极简外壳复用同一启动链路。
  static Future<AppRuntime> create({
    required CoreApi core,
    required AudioBackend audioBackend,
    bool awaitRestore = false,
  }) async {
    late final SessionController session;
    late final PlaybackController playback;

    var backendVolumeSynced = false;
    session = SessionController(
      core: core,
      onPlaybackPrefs: (volume, shuffle, repeat) {
        final cur = playback.state;
        if (!backendVolumeSynced || cur.volume != volume) {
          backendVolumeSynced = true;
          unawaited(playback.setVolume(volume, persist: false));
        }
        if (cur.shuffle != shuffle || cur.repeat != repeat) {
          playback.applyPlaybackPrefs(shuffle: shuffle, repeat: repeat);
        }
      },
    );

    playback = PlaybackController(
      core: core,
      audioBackend: audioBackend,
      onPlaybackPrefsChanged: ({volume, shuffle, repeat}) {
        session.updatePlaybackPrefs(
          volume: volume,
          shuffle: shuffle,
          repeat: repeat,
        );
      },
    );

    String? lastLyricTrackId;
    void onPlaybackChanged() {
      final current = playback.state.current;
      final currentId = current?.id;
      if (currentId == lastLyricTrackId) return;
      lastLyricTrackId = currentId;
      unawaited(session.loadLyricForTrack(current));
    }

    playback.addListener(onPlaybackChanged);

    try {
      // 先加载设置并同步音量/随机/循环到播放器，再异步恢复播放会话。
      await session.init();
      if (!backendVolumeSynced) {
        backendVolumeSynced = true;
        await playback.setVolume(session.settings.volume, persist: false);
      }
      playback.applyPlaybackPrefs(
        shuffle: session.settings.shuffle,
        repeat: session.settings.repeat,
      );

      final restoreFuture = playback.restoreSession();
      if (awaitRestore) {
        await restoreFuture;
      } else {
        unawaited(restoreFuture);
      }

      return AppRuntime._(
        core: core,
        audioBackend: audioBackend,
        session: session,
        playback: playback,
        playbackListener: onPlaybackChanged,
      );
    } catch (_) {
      playback.removeListener(onPlaybackChanged);
      await playback.dispose();
      session.dispose();
      rethrow;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    playback.removeListener(_playbackListener);
    await playback.dispose();
    session.dispose();
    await core.dispose();
  }
}
