import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../bootstrap.dart';
import '../../domain/models.dart';
import '../../library/library_query.dart';
import '../../platform/update_service.dart';
import '../../theme/slim_motion.dart';
import '../../theme/slim_theme.dart';
import '../../widgets/cover_art.dart';
import '../../widgets/qr_svg_view.dart';
import '../../widgets/track_tile.dart';

/// 设置页：平铺分组卡片式布局，覆盖网易云扫码登录、音质、主题与强调色、
/// Liquid Glass 材质模式、本地音乐目录、磁盘缓存管理与播放诊断日志。
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.runtime,
    required this.glassMode,
    required this.onGlassModeChanged,
  });

  final AppRuntime runtime;
  final GlassRenderMode glassMode;
  final ValueChanged<GlassRenderMode> onGlassModeChanged;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const _qualityLabels = <AudioQuality, String>{
    AudioQuality.standard: '标准 128k',
    AudioQuality.higher: '较高 192k',
    AudioQuality.exhigh: '极高 320k',
    AudioQuality.lossless: '无损 FLAC',
    AudioQuality.hires: 'Hi-Res',
  };

  static const _cachePresets = <(int, String)>[
    (512, '512 MB'),
    (1024, '1 GB'),
    (2048, '2 GB'),
    (5120, '5 GB'),
    (10240, '10 GB'),
  ];

  QrKey? _qrKey;
  String _qrStatus = '';
  bool _qrLoading = false;
  bool _qrChecking = false;
  Timer? _qrPollTimer;
  bool _logBusy = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.runtime.library.refreshCacheStats());
  }

  @override
  void dispose() {
    _stopQrPoll();
    super.dispose();
  }

  void _stopQrPoll() {
    _qrPollTimer?.cancel();
    _qrPollTimer = null;
    _qrChecking = false;
  }

  Future<void> _startQrLogin() async {
    _stopQrPoll();
    setState(() {
      _qrLoading = true;
      _qrStatus = '正在获取登录二维码…';
    });
    try {
      final qr = await widget.runtime.library.requestQrKey();
      if (!mounted) return;
      setState(() {
        _qrKey = qr;
        _qrLoading = false;
        _qrStatus = '请使用网易云音乐 App 扫码确认';
      });
      _qrPollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(_pollQrStatus(qr.key)),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _qrLoading = false;
        _qrStatus = '获取二维码失败：$error';
      });
    }
  }

  Future<void> _pollQrStatus(String key) async {
    if (_qrChecking || !mounted) return;
    _qrChecking = true;
    try {
      final code = await widget.runtime.library.checkQrLogin(key);
      if (!mounted) return;
      switch (code) {
        case 802:
          setState(() => _qrStatus = '已扫码，请在手机上点击确认');
        case 800:
          _stopQrPoll();
          setState(() => _qrStatus = '二维码已过期，请重新获取');
        case 803:
          _stopQrPoll();
          setState(() {
            _qrKey = null;
            _qrStatus = '';
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('网易云音乐登录成功')),
          );
      }
    } catch (_) {
      // 网络瞬时波动保持轮询
    } finally {
      _qrChecking = false;
    }
  }

  Future<void> _logout() async {
    _stopQrPoll();
    setState(() {
      _qrKey = null;
      _qrStatus = '';
    });
    try {
      await widget.runtime.session.logout();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('退出登录失败：$error')),
      );
    }
  }

  Future<void> _saveSettings(
    Settings next, {
    bool foldersChanged = false,
  }) async {
    try {
      await widget.runtime.session.saveSettings(next);
      if (foldersChanged) {
        unawaited(
          widget.runtime.library.syncLocalAfterFoldersChanged(
            hasFolders: next.localFolders.isNotEmpty,
          ),
        );
      } else {
        unawaited(widget.runtime.library.refreshCacheStats());
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存设置失败：$error')),
      );
    }
  }

  Future<void> _addFolder() async {
    String? picked;
    final desktopBridge = widget.runtime.desktopBridge;
    if (desktopBridge != null) {
      try {
        picked = await desktopBridge.pickFolder();
        // 用户主动取消原生目录选择对话框时直接静默返回，不弹回退输入框。
        if (picked == null) return;
      } catch (_) {
        // 原生目录选择器不可用时降级为手动输入路径。
        picked = null;
      }
    }
    if (picked == null) {
      if (!mounted) return;
      picked = await showTextInputDialog(
        context: context,
        title: '添加本地音乐目录',
        hintText: '输入本地音乐文件夹绝对路径（如 /home/user/Music）',
        confirmText: '添加',
      );
      if (picked == null) return;
    }
    final trimmed = picked.trim();
    if (trimmed.isEmpty) return;
    final current = widget.runtime.session.settings;
    if (current.localFolders.contains(trimmed)) return;
    final next = current.copyWith(
      localFolders: [...current.localFolders, trimmed],
    );
    await _saveSettings(next, foldersChanged: true);
  }

  Future<void> _removeFolder(int index) async {
    final current = widget.runtime.session.settings;
    final folders = List<String>.of(current.localFolders)..removeAt(index);
    final next = current.copyWith(localFolders: folders);
    await _saveSettings(next, foldersChanged: true);
  }

  Future<void> _clearCache() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空磁盘缓存'),
        content: const Text('将清空歌单元数据、歌词与音频缓存，不会删除本地曲库索引、本地歌单与用户音频原件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.runtime.library.clearCache();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已清空缓存')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('清空缓存失败：$error')),
      );
    }
  }

  Future<void> _copyPlayLog() async {
    setState(() => _logBusy = true);
    try {
      final text = await widget.runtime.playLog.readText();
      if (!mounted) return;
      if (text.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂无播放诊断日志')),
        );
      } else {
        await Clipboard.setData(ClipboardData(text: text));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已复制播放诊断日志到剪贴板')),
        );
      }
    } finally {
      if (mounted) setState(() => _logBusy = false);
    }
  }

  Future<void> _clearPlayLog() async {
    setState(() => _logBusy = true);
    try {
      await widget.runtime.playLog.clearAll();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已清空播放诊断日志')),
      );
    } finally {
      if (mounted) setState(() => _logBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final updater = widget.runtime.updateService;
    final listenable = Listenable.merge([
      widget.runtime.session,
      widget.runtime.library,
      ?updater,
    ]);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);

        return ListenableBuilder(
          listenable: listenable,
          builder: (context, _) {
            final session = widget.runtime.session.state;
            final settings = session.settings;
            final profile = session.profile;
            final library = widget.runtime.library;
            final palette = context.palette;

            return ListView(
              padding: EdgeInsets.fromLTRB(
                horizontalPad,
                8,
                horizontalPad,
                116,
              ),
              children: [
                // 1. 账号与播放
                const _GroupHeading('账号与播放'),
                _SettingsGroup(
                  children: [
                    _SettingsRow(
                      leading: profile != null
                          ? CoverArt(
                              source: profile.avatar,
                              size: 40,
                              borderRadius: 20,
                              placeholderIcon: Icons.person_rounded,
                            )
                          : null,
                      title: profile != null ? profile.nickname : '网易云音乐账号',
                      subtitle: profile != null
                          ? '已登录 · 同步歌单、红心与每日推荐'
                          : '扫码登录以同步每日推荐与个人歌单',
                      trailing: profile != null
                          ? OutlinedButton(
                              onPressed: _logout,
                              child: const Text('退出登录'),
                            )
                          : FilledButton(
                              onPressed: _qrLoading ? null : _startQrLogin,
                              child: Text(_qrKey == null ? '扫码登录' : '刷新二维码'),
                            ),
                    ),
                    if (_qrKey != null || _qrStatus.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: palette.surfaceRaised,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: palette.borderSubtle),
                          ),
                          child: Row(
                            children: [
                              if (_qrKey != null) ...[
                                QrSvgView(svg: _qrKey!.svg, size: 156),
                                const SizedBox(width: 18),
                              ],
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _qrStatus.isEmpty
                                          ? '请使用网易云音乐 App 扫码'
                                          : _qrStatus,
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      '登录凭据仅保存在本机应用数据目录，不上传第三方。',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: palette.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    OutlinedButton(
                                      onPressed: () {
                                        _stopQrPoll();
                                        setState(() {
                                          _qrKey = null;
                                          _qrStatus = '';
                                        });
                                      },
                                      child: const Text('关闭'),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    _SettingsRow(
                      title: '在线音质',
                      subtitle: '网易云播放与磁盘缓存优先请求的音质档位',
                      trailing: _OptionPillGroup<AudioQuality>(
                        values: AudioQuality.values,
                        selected: settings.quality,
                        labelOf: (q) => _qualityLabels[q]!,
                        onSelected: (q) => unawaited(
                          _saveSettings(settings.copyWith(quality: q)),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                // 2. 外观与光学材质
                const _GroupHeading('外观与材质'),
                _SettingsGroup(
                  children: [
                    _SettingsRow(
                      title: '主题模式',
                      subtitle: '深色采用纯中性灰 #1F1F1F，浅色采用 #F5F5F7',
                      trailing: SlimSegmentedPill<ThemeAppearance>(
                        values: ThemeAppearance.values,
                        selected: settings.themeAppearance,
                        labelOf: SlimPalette.themeLabel,
                        onSelected: (appearance) => unawaited(
                          widget.runtime.session.updateAppearance(
                            themeAppearance: appearance,
                          ),
                        ),
                      ),
                    ),
                    _SettingsRow(
                      title: '强调色',
                      subtitle: '应用于 MD3 色彩角色、播放进度与高亮图标',
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final accent in AccentId.values)
                            Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: _AccentSwatchChip(
                                accent: accent,
                                selected: settings.accent == accent,
                                onTap: () => unawaited(
                                  widget.runtime.session.updateAppearance(
                                    accent: accent,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    _SettingsRow(
                      title: 'Liquid Glass 材质',
                      subtitle: 'macOS/Android 启用 GLSL 折射，不支持环境自动降级；纯色模式适合高对比度',
                      trailing: SlimSegmentedPill<GlassRenderMode>(
                        values: GlassRenderMode.values,
                        selected: widget.glassMode,
                        labelOf: SlimPalette.glassModeLabel,
                        onSelected: widget.onGlassModeChanged,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                // 3. 本地音乐
                const _GroupHeading('本地音乐'),
                _SettingsGroup(
                  children: [
                    if (library.usesAndroidLocalSource)
                      _SettingsRow(
                        title: '设备媒体库（MediaStore）',
                        subtitle: library.localNeedsPermission
                            ? '尚未授予音频读取权限，授权后自动同步本机音频与专辑封面'
                            : '已索引 ${library.localTracks.length} 首本地曲目，新增或删除音频时自动刷新',
                        trailing: FilledButton.icon(
                          onPressed: library.localScanning
                              ? null
                              : () => unawaited(
                                  library.scanLocal(requestPermission: true),
                                ),
                          icon: Icon(
                            library.localNeedsPermission
                                ? Icons.lock_open_rounded
                                : Icons.refresh_rounded,
                            size: 16,
                          ),
                          label: Text(
                            library.localScanning
                                ? '扫描中…'
                                : (library.localNeedsPermission
                                    ? '授权并扫描'
                                    : '重新扫描'),
                          ),
                        ),
                      )
                    else ...[
                      _SettingsRow(
                        title: '本地音乐目录',
                        subtitle: '自动增量索引标签与封面，并实时监听文件增删变化',
                        trailing: Wrap(
                          spacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: library.localScanning
                                  ? null
                                  : () => unawaited(library.scanLocal()),
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: Text(
                                library.localScanning ? '扫描中…' : '重新扫描',
                              ),
                            ),
                            FilledButton.icon(
                              onPressed: _addFolder,
                              icon: const Icon(
                                Icons.create_new_folder_outlined,
                                size: 16,
                              ),
                              label: const Text('添加目录'),
                            ),
                          ],
                        ),
                      ),
                      if (settings.localFolders.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Text(
                            '尚未添加任何本地目录',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.textTertiary,
                            ),
                          ),
                        )
                      else
                        for (var i = 0; i < settings.localFolders.length; i++)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 12, 10),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: palette.surfaceRaised,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: palette.borderSubtle),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.folder_outlined,
                                    size: 18,
                                    color: palette.textSecondary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          localBaseName(
                                            settings.localFolders[i],
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                            color: palette.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          settings.localFolders[i],
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: palette.textTertiary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '移除目录',
                                    icon: Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                      color: palette.textTertiary,
                                    ),
                                    onPressed: () =>
                                        unawaited(_removeFolder(i)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                    ],
                  ],
                ),

                const SizedBox(height: 24),

                // 4. 磁盘缓存与诊断
                const _GroupHeading('存储与诊断'),
                _SettingsGroup(
                  children: [
                    _SettingsRow(
                      title: '启用磁盘缓存',
                      subtitle: _cacheSummary(library.cacheStats),
                      trailing: Switch(
                        value: settings.cacheEnabled,
                        onChanged: (enabled) => unawaited(
                          _saveSettings(
                            settings.copyWith(cacheEnabled: enabled),
                          ),
                        ),
                      ),
                    ),
                    _SettingsRow(
                      title: '音频缓存上限',
                      subtitle: '超出上限时按访问时间 LRU 自动淘汰旧缓存',
                      trailing: _OptionPillGroup<int>(
                        values: _cachePresets.map((e) => e.$1).toList(),
                        selected: settings.audioCacheMaxMb,
                        labelOf: (mb) {
                          for (final p in _cachePresets) {
                            if (p.$1 == mb) return p.$2;
                          }
                          return '$mb MB';
                        },
                        onSelected: (mb) => unawaited(
                          _saveSettings(
                            settings.copyWith(audioCacheMaxMb: mb),
                          ),
                        ),
                      ),
                    ),
                    _SettingsRow(
                      title: '清空缓存',
                      subtitle: '清除歌单元数据、歌词与音频缓存文件',
                      trailing: OutlinedButton(
                        onPressed: library.cacheBusy ? null : _clearCache,
                        child: Text(library.cacheBusy ? '清理中…' : '清空缓存'),
                      ),
                    ),
                    _SettingsRow(
                      title: '播放诊断日志',
                      subtitle: '已自动脱敏凭据与签名直链，便于排查播放异常',
                      trailing: Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton(
                            onPressed: _logBusy ? null : _copyPlayLog,
                            child: const Text('复制日志'),
                          ),
                          OutlinedButton(
                            onPressed: _logBusy ? null : _clearPlayLog,
                            child: const Text('清空日志'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                if (updater != null) ...[
                  const SizedBox(height: 24),

                  // 5. 关于与更新
                  const _GroupHeading('关于与更新'),
                  _SettingsGroup(
                    children: [
                      _SettingsRow(
                        title: updater.currentVersion.isNotEmpty
                            ? 'SlimMusic v${updater.currentVersion}'
                            : 'SlimMusic 应用更新',
                        subtitle: _updateSubtitle(updater),
                        trailing: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton(
                              key: const Key('settings-check-update-btn'),
                              onPressed: updater.checking || updater.downloading
                                  ? null
                                  : () => unawaited(updater.checkUpdate()),
                              child: Text(updater.checking ? '检查中…' : '检查更新'),
                            ),
                            if (updater.available)
                              FilledButton(
                                key: const Key('settings-install-update-btn'),
                                onPressed: updater.downloading
                                    ? null
                                    : () => unawaited(updater.installUpdate()),
                                child: Text(
                                  updater.downloading
                                      ? (updater.platform ==
                                              UpdatePlatform.androidArm64
                                          ? '下载中…'
                                          : '正在打开…')
                                      : (updater.platform ==
                                              UpdatePlatform.androidArm64
                                          ? '下载并安装'
                                          : '下载新版本'),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (updater.downloading &&
                          updater.platform == UpdatePlatform.androidArm64)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LinearProgressIndicator(
                                value: updater.progress >= 0
                                    ? updater.progress.clamp(0.0, 1.0)
                                    : null,
                                minHeight: 4,
                                borderRadius: BorderRadius.circular(2),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                updater.progress >= 0
                                    ? '下载进度 ${(updater.progress * 100).round()}%'
                                    : '正在下载安装包…',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: palette.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (updater.error.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Text(
                            updater.error,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        )
                      else if (updater.installMessage.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Text(
                            updater.installMessage,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: palette.accent,
                            ),
                          ),
                        )
                      else if (updater.available &&
                          updater.releaseNotes.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: palette.surfaceRaised,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: palette.borderSubtle),
                            ),
                            child: Text(
                              updater.releaseNotes.trim(),
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.45,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }

  static String _updateSubtitle(UpdateService updater) {
    if (updater.checking) return '正在从 GitHub Releases 检查最新版本…';
    if (updater.available && updater.latestVersion.isNotEmpty) {
      return '发现新版本 v${updater.latestVersion}，点击即可前往更新';
    }
    if (updater.latestVersion.isNotEmpty) {
      return '当前已是最新版本';
    }
    return '通过 GitHub Releases latest.json 检查桌面或 Android 更新';
  }

  static String _cacheSummary(CacheStats? stats) {
    if (stats == null) return '缓存歌单列表、歌词与已播放音轨';
    final files = stats.audioFiles > 0 ? ' · ${stats.audioFiles} 个音频' : '';
    return '已占用 ${_formatBytes(stats.totalBytes)}$files';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}

class _GroupHeading extends StatelessWidget {
  const _GroupHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 10),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: palette.textTertiary,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            children[i],
            if (i < children.length - 1)
              Divider(
                height: 1,
                indent: 16,
                endIndent: 16,
                color: palette.borderSubtle,
              ),
          ],
        ],
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    this.leading,
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  final Widget? leading;
  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackVertically = constraints.maxWidth < 560;
          final meta = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (leading != null) ...[
                leading!,
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );

          if (stackVertically) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                meta,
                const SizedBox(height: 10),
                trailing,
              ],
            );
          }

          return Row(
            children: [
              Expanded(child: meta),
              const SizedBox(width: 16),
              Flexible(child: Align(alignment: Alignment.centerRight, child: trailing)),
            ],
          );
        },
      ),
    );
  }
}

class _OptionPillGroup<T> extends StatelessWidget {
  const _OptionPillGroup({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
  });

  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final duration = SlimMotion.resolveDuration(context, SlimMotion.micro);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final value in values)
          SlimPressable(
            pressedScale: 0.96,
            child: Material(
              type: MaterialType.transparency,
              borderRadius: BorderRadius.circular(999),
              child: InkWell(
                onTap: () => onSelected(value),
                borderRadius: BorderRadius.circular(999),
                child: AnimatedContainer(
                  duration: duration,
                  curve: SlimMotion.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 6.5,
                  ),
                  decoration: BoxDecoration(
                    color: value == selected
                        ? palette.accentSoft
                        : palette.surfaceRaised,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: value == selected
                          ? palette.accent.withValues(alpha: 0.5)
                          : palette.borderSubtle,
                    ),
                  ),
                  child: Text(
                    labelOf(value),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight:
                          value == selected ? FontWeight.w600 : FontWeight.w500,
                      color: value == selected
                          ? palette.accent
                          : palette.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _AccentSwatchChip extends StatelessWidget {
  const _AccentSwatchChip({
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  final AccentId accent;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final swatch = SlimPalette.accentSeed(accent);
    final duration = SlimMotion.resolveDuration(context, SlimMotion.micro);
    return SlimPressable(
      pressedScale: 0.96,
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: AnimatedContainer(
            duration: duration,
            curve: SlimMotion.easeOut,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6.5),
            decoration: BoxDecoration(
              color: selected ? palette.accentSoft : palette.surfaceRaised,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected ? swatch : palette.borderSubtle,
                width: selected ? 1.3 : 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Text(
                  SlimPalette.accentLabel(accent),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? palette.accent : palette.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
