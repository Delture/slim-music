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
import '../../widgets/smooth_scroll.dart';
import '../../widgets/track_tile.dart';

/// 设置页：桌面居中限宽（720px）、移动端原生紧凑分组，
/// 仅保留必要标签与动态状态，所有按钮与选择器统一两头圆胶囊形态。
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
  late Listenable _listenable;

  @override
  void initState() {
    super.initState();
    _listenable = _createListenable();
    // 缓存统计涉及磁盘遍历，推迟到首帧之后避免阻塞设置页首屏。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(widget.runtime.library.refreshCacheStats());
    });
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.runtime != widget.runtime) {
      _listenable = _createListenable();
    }
  }

  Listenable _createListenable() {
    final updater = widget.runtime.updateService;
    return Listenable.merge([
      widget.runtime.session,
      widget.runtime.library,
      ?updater,
    ]);
  }

  final SlimScrollController _scrollController = SlimScrollController();

  @override
  void dispose() {
    _stopQrPoll();
    _scrollController.dispose();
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
      _qrStatus = '正在获取二维码…';
    });
    try {
      final qr = await widget.runtime.library.requestQrKey();
      if (!mounted) return;
      setState(() {
        _qrKey = qr;
        _qrLoading = false;
        _qrStatus = '使用网易云音乐 App 扫码确认';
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
          setState(() => _qrStatus = '已扫码，请在手机确认');
        case 800:
          _stopQrPoll();
          setState(() => _qrStatus = '二维码已过期，请刷新');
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
        content: const Text('将清空歌单元数据、歌词与音频缓存，不会影响本地曲库与音频原件。'),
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
          const SnackBar(content: Text('暂无诊断日志')),
        );
      } else {
        await Clipboard.setData(ClipboardData(text: text));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已复制诊断日志')),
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
        const SnackBar(content: Text('已清空诊断日志')),
      );
    } finally {
      if (mounted) setState(() => _logBusy = false);
    }
  }

  ButtonStyle _compactFilledStyle(BuildContext context) {
    final palette = context.palette;
    final base = Theme.of(context).textTheme.labelLarge ?? const TextStyle();
    return FilledButton.styleFrom(
      shape: const StadiumBorder(),
      minimumSize: const Size(0, 34),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: base.copyWith(
        fontSize: 12.5,
        fontWeight: palette.uiButtonWeight,
      ),
    );
  }

  ButtonStyle _compactOutlinedStyle(BuildContext context) {
    final base = Theme.of(context).textTheme.labelLarge ?? const TextStyle();
    return OutlinedButton.styleFrom(
      shape: const StadiumBorder(),
      minimumSize: const Size(0, 34),
      padding: const EdgeInsets.symmetric(horizontal: 13),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      textStyle: base.copyWith(
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final updater = widget.runtime.updateService;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final horizontalPad = width >= 960 ? 36.0 : (width >= 640 ? 24.0 : 16.0);
        final isCompact = width < 520;

        return ListenableBuilder(
          listenable: _listenable,
          builder: (context, _) {
            final session = widget.runtime.session.state;
            final settings = session.settings;
            final profile = session.profile;
            final library = widget.runtime.library;
            final palette = context.palette;

            String cacheLabelOf(int mb) {
              for (final p in _cachePresets) {
                if (p.$1 == mb) return p.$2;
              }
              return '$mb MB';
            }

            return ListView(
              controller: _scrollController,
              padding: EdgeInsets.fromLTRB(
                horizontalPad,
                topInset + 8,
                horizontalPad,
                116,
              ),
              children: [
                Center(
                  child: ConstrainedBox(
                    key: const Key('settings-content-container'),
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 1. 账号与播放
                        const _GroupHeading('账号与播放'),
                        _SettingsGroup(
                          children: [
                            // 账号行与展开二维码收在同一子区块，避免多余分割线
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _SettingsRow(
                                  leading: profile != null
                                      ? CoverArt(
                                          source: profile.avatar,
                                          size: 38,
                                          borderRadius: 19,
                                          placeholderIcon: Icons.person_rounded,
                                        )
                                      : null,
                                  title: profile != null
                                      ? profile.nickname
                                      : '网易云音乐',
                                  subtitle: profile != null ? '已登录' : '未登录',
                                  trailing: profile != null
                                      ? OutlinedButton(
                                          style: _compactOutlinedStyle(context),
                                          onPressed: _logout,
                                          child: const Text('退出登录'),
                                        )
                                      : FilledButton(
                                          style: _compactFilledStyle(context),
                                          onPressed: _qrLoading
                                              ? null
                                              : _startQrLogin,
                                          child: Text(
                                            _qrKey == null ? '扫码登录' : '刷新二维码',
                                          ),
                                        ),
                                ),
                                if (_qrKey != null || _qrStatus.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      16,
                                      0,
                                      16,
                                      14,
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.all(14),
                                      decoration: BoxDecoration(
                                        color: palette.surfaceRaised,
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(
                                          color: palette.borderSubtle,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          if (_qrKey != null) ...[
                                            QrSvgView(
                                              svg: _qrKey!.svg,
                                              size: isCompact ? 124 : 144,
                                            ),
                                            const SizedBox(width: 16),
                                          ],
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  _qrStatus.isEmpty
                                                      ? '使用网易云音乐 App 扫码'
                                                      : _qrStatus,
                                                  style: TextStyle(
                                                    fontSize: 13.5,
                                                    fontWeight:
                                                        palette.uiTitleWeight,
                                                    color: palette.textPrimary,
                                                  ),
                                                ),
                                                const SizedBox(height: 12),
                                                OutlinedButton(
                                                  style: _compactOutlinedStyle(
                                                    context,
                                                  ),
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
                              ],
                            ),
                            _SettingsRow(
                              title: '在线音质',
                              trailing: _CapsulePickerButton<AudioQuality>(
                                key: const Key('settings-quality-picker'),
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

                        const SizedBox(height: 22),

                        // 2. 外观与材质
                        const _GroupHeading('外观与材质'),
                        _SettingsGroup(
                          children: [
                            _SettingsRow(
                              title: '主题',
                              stackOnNarrow: true,
                              narrowThreshold: 420,
                              trailing: SlimSegmentedPill<ThemeAppearance>(
                                values: ThemeAppearance.values,
                                selected: settings.themeAppearance,
                                labelOf: SlimPalette.themeLabel,
                                compact: isCompact,
                                onSelected: (appearance) => unawaited(
                                  widget.runtime.session.updateAppearance(
                                    themeAppearance: appearance,
                                  ),
                                ),
                              ),
                            ),
                            _SettingsRow(
                              title: '强调色',
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (var i = 0;
                                      i < AccentId.values.length;
                                      i++) ...[
                                    if (i > 0) const SizedBox(width: 8),
                                    _AccentSwatchChip(
                                      accent: AccentId.values[i],
                                      selected:
                                          settings.accent == AccentId.values[i],
                                      onTap: () => unawaited(
                                        widget.runtime.session.updateAppearance(
                                          accent: AccentId.values[i],
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            _SettingsRow(
                              title: '界面材质',
                              stackOnNarrow: true,
                              narrowThreshold: 460,
                              trailing: SlimSegmentedPill<GlassRenderMode>(
                                values: GlassRenderMode.values,
                                selected: widget.glassMode,
                                labelOf: SlimPalette.glassModeLabel,
                                compact: isCompact,
                                onSelected: widget.onGlassModeChanged,
                              ),
                            ),
                          ],
                        ),

                        const SizedBox(height: 22),

                        // 3. 本地音乐
                        const _GroupHeading('本地音乐'),
                        _SettingsGroup(
                          key: const Key('settings-local-group'),
                          children: [
                            if (library.usesAndroidLocalSource)
                              _SettingsRow(
                                title: '设备媒体库',
                                subtitle: library.localNeedsPermission
                                    ? '未授权音频读取权限'
                                    : '已索引 ${library.localTracks.length} 首',
                                trailing: FilledButton.icon(
                                  style: _compactFilledStyle(context),
                                  onPressed: library.localScanning
                                      ? null
                                      : () => unawaited(
                                          library.scanLocal(
                                            requestPermission: true,
                                          ),
                                        ),
                                  icon: Icon(
                                    library.localNeedsPermission
                                        ? Icons.lock_open_rounded
                                        : Icons.refresh_rounded,
                                    size: 15,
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
                            else
                              // 头部操作行与目录列表归入同一子区块，彻底消除目录圆角框上方的多余横线
                              Column(
                                key: const Key('settings-local-folders-block'),
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _SettingsRow(
                                    title: '本地目录',
                                    subtitle: library.localTracks.isNotEmpty
                                        ? '已索引 ${library.localTracks.length} 首'
                                        : (settings.localFolders.isEmpty
                                            ? '未添加目录'
                                            : '${settings.localFolders.length} 个目录'),
                                    stackOnNarrow: true,
                                    narrowThreshold: 420,
                                    trailing: Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        OutlinedButton.icon(
                                          style: _compactOutlinedStyle(context),
                                          onPressed: library.localScanning
                                              ? null
                                              : () => unawaited(
                                                  library.scanLocal(),
                                                ),
                                          icon: const Icon(
                                            Icons.refresh_rounded,
                                            size: 15,
                                          ),
                                          label: Text(
                                            library.localScanning
                                                ? '扫描中…'
                                                : '重新扫描',
                                          ),
                                        ),
                                        FilledButton.icon(
                                          style: _compactFilledStyle(context),
                                          onPressed: _addFolder,
                                          icon: const Icon(
                                            Icons.create_new_folder_outlined,
                                            size: 15,
                                          ),
                                          label: const Text('添加目录'),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (settings.localFolders.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        14,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          for (var i = 0;
                                              i < settings.localFolders.length;
                                              i++) ...[
                                            if (i > 0)
                                              const SizedBox(height: 8),
                                            _FolderCard(
                                              path: settings.localFolders[i],
                                              onRemove: () =>
                                                  unawaited(_removeFolder(i)),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                          ],
                        ),

                        const SizedBox(height: 22),

                        // 4. 存储与诊断
                        const _GroupHeading('存储与诊断'),
                        _SettingsGroup(
                          children: [
                            _SettingsRow(
                              title: '磁盘缓存',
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
                              title: '缓存上限',
                              trailing: _CapsulePickerButton<int>(
                                key: const Key('settings-cache-limit-picker'),
                                values: _cachePresets.map((e) => e.$1).toList(),
                                selected: settings.audioCacheMaxMb,
                                labelOf: cacheLabelOf,
                                onSelected: (mb) => unawaited(
                                  _saveSettings(
                                    settings.copyWith(audioCacheMaxMb: mb),
                                  ),
                                ),
                              ),
                            ),
                            _SettingsRow(
                              title: '清理缓存',
                              trailing: OutlinedButton(
                                style: _compactOutlinedStyle(context),
                                onPressed:
                                    library.cacheBusy ? null : _clearCache,
                                child: Text(library.cacheBusy ? '清理中…' : '清空'),
                              ),
                            ),
                            _SettingsRow(
                              title: '诊断日志',
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  OutlinedButton(
                                    style: _compactOutlinedStyle(context),
                                    onPressed: _logBusy ? null : _copyPlayLog,
                                    child: const Text('复制'),
                                  ),
                                  const SizedBox(width: 8),
                                  OutlinedButton(
                                    style: _compactOutlinedStyle(context),
                                    onPressed: _logBusy ? null : _clearPlayLog,
                                    child: const Text('清空'),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),

                        if (updater != null) ...[
                          const SizedBox(height: 22),

                          // 5. 关于与更新
                          const _GroupHeading('关于与更新'),
                          _SettingsGroup(
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _SettingsRow(
                                    title: updater.currentVersion.isNotEmpty
                                        ? 'SlimMusic v${updater.currentVersion}'
                                        : '应用更新',
                                    subtitle: _updateSubtitle(updater),
                                    stackOnNarrow: updater.available,
                                    narrowThreshold: 420,
                                    trailing: Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        OutlinedButton(
                                          key: const Key(
                                            'settings-check-update-btn',
                                          ),
                                          style: _compactOutlinedStyle(context),
                                          onPressed: updater.checking ||
                                                  updater.downloading ||
                                                  updater.installing
                                              ? null
                                              : () => unawaited(
                                                  updater.checkUpdate(),
                                                ),
                                          child: Text(
                                            updater.checking ? '检查中…' : '检查更新',
                                          ),
                                        ),
                                        if (updater.available)
                                          FilledButton(
                                            key: const Key(
                                              'settings-install-update-btn',
                                            ),
                                            style: _compactFilledStyle(context),
                                            onPressed: updater.downloading ||
                                                    updater.installing
                                                ? null
                                                : () => unawaited(
                                                    updater.installUpdate(),
                                                  ),
                                            child: Text(
                                              updater.installing
                                                  ? '安装中…'
                                                  : (updater.downloading
                                                      ? '下载中…'
                                                      : '下载并安装'),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (updater.downloading || updater.installing)
                                    Padding(
                                      key: const Key('settings-update-progress'),
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        14,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          LinearProgressIndicator(
                                            value: !updater.installing &&
                                                    updater.progress >= 0
                                                ? updater.progress.clamp(
                                                    0.0,
                                                    1.0,
                                                  )
                                                : null,
                                            minHeight: 4,
                                            borderRadius: BorderRadius.circular(
                                              2,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  updater.installing
                                                      ? (updater.installMessage
                                                              .isNotEmpty
                                                          ? updater
                                                              .installMessage
                                                          : '正在校验签名并安装更新…')
                                                      : (updater.progress >= 0
                                                          ? '下载进度 ${(updater.progress * 100).round()}%'
                                                          : '正在下载安装包…'),
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color:
                                                        palette.textSecondary,
                                                  ),
                                                ),
                                              ),
                                              if (updater.canCancelDownload)
                                                OutlinedButton(
                                                  key: const Key(
                                                    'settings-cancel-update-btn',
                                                  ),
                                                  style: _compactOutlinedStyle(
                                                    context,
                                                  ),
                                                  onPressed:
                                                      updater.cancelDownload,
                                                  child: const Text('取消'),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (updater.error.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        14,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            updater.error,
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              color: Theme.of(
                                                context,
                                              ).colorScheme.error,
                                            ),
                                          ),
                                          if (updater.fallbackUrl.isNotEmpty) ...[
                                            const SizedBox(height: 10),
                                            OutlinedButton(
                                              key: const Key(
                                                'settings-fallback-update-btn',
                                              ),
                                              style: _compactOutlinedStyle(
                                                context,
                                              ),
                                              onPressed: () => unawaited(
                                                updater.openFallbackDownload(),
                                              ),
                                              child: Text(
                                                updater.fallbackLabel.isNotEmpty
                                                    ? updater.fallbackLabel
                                                    : '打开发布页',
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    )
                                  else if (!updater.downloading &&
                                      !updater.installing &&
                                      updater.installMessage.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        14,
                                      ),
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
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        0,
                                        16,
                                        14,
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.all(12),
                                        decoration: BoxDecoration(
                                          color: palette.surfaceRaised,
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          border: Border.all(
                                            color: palette.borderSubtle,
                                          ),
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
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  static String? _updateSubtitle(UpdateService updater) {
    if (updater.checking) return '正在检查更新…';
    if (updater.installedPendingRestart && updater.latestVersion.isNotEmpty) {
      return 'v${updater.latestVersion} 已安装，请重新打开应用';
    }
    if (updater.available && updater.latestVersion.isNotEmpty) {
      return '发现新版本 v${updater.latestVersion}';
    }
    if (updater.latestVersion.isNotEmpty) {
      return '已是最新版本';
    }
    return null;
  }

  static String? _cacheSummary(CacheStats? stats) {
    if (stats == null) return null;
    final files = stats.audioFiles > 0 ? ' · ${stats.audioFiles} 个音频' : '';
    return '已占 ${_formatBytes(stats.totalBytes)}$files';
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

class _FolderCard extends StatelessWidget {
  const _FolderCard({
    required this.path,
    required this.onRemove,
  });

  final String path;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: palette.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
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
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  localBaseName(path),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: palette.uiTitleWeight,
                    color: palette.textPrimary,
                  ),
                ),
                Text(
                  path,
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
            visualDensity: VisualDensity.compact,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: palette.textTertiary,
            ),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }
}

class _GroupHeading extends StatelessWidget {
  const _GroupHeading(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.only(left: 6, bottom: 8),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12,
          fontWeight: palette.uiTitleWeight,
          color: palette.textTertiary,
          letterSpacing: 0.25,
        ),
      ),
    );
  }
}

class _SettingsGroup extends StatelessWidget {
  const _SettingsGroup({super.key, required this.children});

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
    this.subtitle,
    required this.trailing,
    this.stackOnNarrow = false,
    this.narrowThreshold = 420,
  });

  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget trailing;
  final bool stackOnNarrow;
  final double narrowThreshold;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final hasSubtitle = subtitle != null && subtitle!.isNotEmpty;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stackVertically =
              stackOnNarrow && constraints.maxWidth < narrowThreshold;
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
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: palette.uiTitleWeight,
                        color: palette.textPrimary,
                      ),
                    ),
                    if (hasSubtitle) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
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
              const SizedBox(width: 12),
              trailing,
            ],
          );
        },
      ),
    );
  }
}

/// 胶囊型轻弹窗选择器：替代 5 项碎片化按钮堆砌，桌面与移动均保持单行齐平。
class _CapsulePickerButton<T> extends StatelessWidget {
  const _CapsulePickerButton({
    super.key,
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
    return PopupMenuButton<T>(
      initialValue: selected,
      onSelected: onSelected,
      itemBuilder: (context) => [
        for (final value in values)
          PopupMenuItem<T>(
            value: value,
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  child: value == selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: palette.accent,
                        )
                      : null,
                ),
                const SizedBox(width: 6),
                Text(labelOf(value)),
              ],
            ),
          ),
      ],
      child: SlimPressable(
        pressedScale: 0.96,
        child: Container(
          height: 34,
          padding: const EdgeInsets.only(left: 13, right: 9),
          decoration: BoxDecoration(
            color: palette.surfaceRaised,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: palette.borderSubtle),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                labelOf(selected),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: palette.uiButtonWeight,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.unfold_more_rounded,
                size: 15,
                color: palette.textTertiary,
              ),
            ],
          ),
        ),
      ),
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
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: selected ? palette.accentSoft : palette.surfaceRaised,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected ? swatch : palette.borderSubtle,
                width: selected ? 1.2 : 1.0,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 11,
                  height: 11,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  SlimPalette.accentLabel(accent),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight:
                        selected ? palette.uiButtonWeight : FontWeight.w400,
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
