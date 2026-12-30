import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../bridge/api.dart' as bridge;

/// Android 原生路径通道（见 `MainActivity.kt`，返回 `dataDir` 与 `cacheBaseDir`）。
const String androidPathsChannelName = 'dev.slimmusic.app/paths';
const String androidPathsMethodName = 'getAppPaths';

const MethodChannel _androidPathsChannel = MethodChannel(
  androidPathsChannelName,
);

/// 解析后的应用路径：严格对齐 Tauri 2 存量布局。
///
/// - 桌面端：`dataDir == cacheBaseDir`（由 Rust `default_desktop_paths()` 给出，
///   位于 `dev.slimmusic.app` 应用标识目录下）；
/// - Android：`dataDir` 为 `applicationInfo.dataDir`（不是 `filesDir`），
///   `cacheBaseDir` 为 `cacheDir`（其下再派生 `cache/` 与 `local_covers/`）。
class AppPaths {
  const AppPaths({required this.dataDir, required this.cacheBaseDir});

  final String dataDir;
  final String cacheBaseDir;

  /// 解析当前平台的应用数据与缓存基准目录。
  static Future<AppPaths> resolve() async {
    if (Platform.isAndroid) {
      try {
        final raw = await _androidPathsChannel.invokeMapMethod<String, dynamic>(
          androidPathsMethodName,
        );
        final dataDir = raw?['dataDir'];
        final cacheBaseDir = raw?['cacheBaseDir'] ?? raw?['cacheDir'];
        if (dataDir is! String ||
            dataDir.isEmpty ||
            cacheBaseDir is! String ||
            cacheBaseDir.isEmpty) {
          throw StateError('Android 路径通道返回无效结果: $raw');
        }
        return AppPaths(dataDir: dataDir, cacheBaseDir: cacheBaseDir);
      } on PlatformException catch (e) {
        throw StateError('读取 Android 应用目录失败: ${e.message ?? e.code}');
      } on MissingPluginException {
        throw StateError('Android 路径通道 $androidPathsChannelName 未注册');
      }
    }

    final dto = await bridge.defaultDesktopPaths();
    return AppPaths(dataDir: dto.dataDir, cacheBaseDir: dto.cacheBaseDir);
  }
}

/// 顶层便捷入口：供启动流程直接调用。
Future<AppPaths> resolveAppPaths() => AppPaths.resolve();
