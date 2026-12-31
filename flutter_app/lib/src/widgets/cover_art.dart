import 'dart:io';

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_motion.dart';
import '../theme/slim_theme.dart';

/// 网易云图片 CDN 所需请求头：补齐浏览器 UA 与音乐站 Referer，避免节点 403。
const Map<String, String> _neteaseImageHeaders = <String, String>{
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36',
  'Referer': 'https://music.163.com/',
};

/// 若 [url] 属于网易云图片 CDN，则返回所需请求头，否则返回 null。
Map<String, String>? neteaseImageHeadersFor(String url) {
  return isNeteaseImageUrl(url) ? _neteaseImageHeaders : null;
}

/// 判定是否为网易云图片域名（`music.126.net` 及 `*.music.126.net`）。
bool isNeteaseImageUrl(String url) {
  final raw = url.trim();
  if (raw.isEmpty) return false;
  final uri = raw.startsWith('//')
      ? Uri.tryParse('https:$raw')
      : Uri.tryParse(raw);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == 'music.126.net' || host.endsWith('.music.126.net');
}

/// 解析封面主 URL 与单次回退原图 URL。
///
/// 仅改写网易云图片域名：升级为 https，并按两档尺寸写入 `param`
/// （缩略图 `300y300`，大图 `640y640`），保留其他查询参数；
/// 回退 URL 为去掉 `param` 后的原图地址，无差异时返回 null。
({String primary, String? fallback}) resolveCoverArtUrls(
  String source, {
  bool preferLarge = false,
}) {
  final raw = source.trim();
  if (!isNeteaseImageUrl(raw)) {
    return (primary: raw, fallback: null);
  }
  final upgraded = raw.startsWith('http://')
      ? 'https://${raw.substring('http://'.length)}'
      : (raw.startsWith('//') ? 'https:$raw' : raw);
  final sizeParam = preferLarge ? '640y640' : '300y300';
  final primary = _rewriteQueryParam(upgraded, 'param', sizeParam);
  final fallback = _rewriteQueryParam(upgraded, 'param', null);
  return (primary: primary, fallback: fallback == primary ? null : fallback);
}

String _rewriteQueryParam(String url, String key, String? value) {
  final hashIndex = url.indexOf('#');
  final fragment = hashIndex >= 0 ? url.substring(hashIndex) : '';
  final body = hashIndex >= 0 ? url.substring(0, hashIndex) : url;
  final queryIndex = body.indexOf('?');
  final base = queryIndex >= 0 ? body.substring(0, queryIndex) : body;
  final query = queryIndex >= 0 ? body.substring(queryIndex + 1) : '';
  final entries = query.isEmpty ? const <String>[] : query.split('&');
  final rebuilt = <String>[];
  var replaced = false;
  for (final entry in entries) {
    if (entry.isEmpty) continue;
    final eqIndex = entry.indexOf('=');
    final name = eqIndex >= 0 ? entry.substring(0, eqIndex) : entry;
    if (name == key) {
      if (value != null && !replaced) {
        rebuilt.add('$key=$value');
        replaced = true;
      }
      continue;
    }
    rebuilt.add(entry);
  }
  if (value != null && !replaced) {
    rebuilt.add('$key=$value');
  }
  final newQuery = rebuilt.join('&');
  return newQuery.isEmpty ? '$base$fragment' : '$base?$newQuery$fragment';
}

/// 统一圆角封面组件：兼容网络 URL 与本地文件绝对路径，失败/缺失时展示克制音符占位。
class CoverArt extends StatefulWidget {
  const CoverArt({
    super.key,
    required this.source,
    required this.size,
    this.borderRadius = 10,
    this.placeholderIcon = Icons.music_note_rounded,
    this.showBorder = true,
    this.heroTag,
    this.preferLarge = false,
  });

  final String? source;
  final double size;
  final double borderRadius;
  final IconData placeholderIcon;
  final bool showBorder;
  final Object? heroTag;

  /// 是否优先大图档（全屏封面等大尺寸场景）；`size >= 200` 也会自动使用大图档。
  final bool preferLarge;

  @override
  State<CoverArt> createState() => _CoverArtState();
}

class _CoverArtState extends State<CoverArt> {
  int _requestGeneration = 0;
  bool _usingFallback = false;
  bool _lockedPlaceholder = false;
  bool _fallbackScheduled = false;
  bool _lockScheduled = false;

  bool get _large => widget.preferLarge || widget.size >= 200;

  static String? _normalizedSource(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  @override
  void didUpdateWidget(covariant CoverArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sourceChanged =
        _normalizedSource(oldWidget.source) != _normalizedSource(widget.source);
    final largeChanged =
        (oldWidget.preferLarge || oldWidget.size >= 200) != _large;
    if (sourceChanged || largeChanged) {
      _resetRequestState();
    }
  }

  void _resetRequestState() {
    _requestGeneration++;
    _usingFallback = false;
    _lockedPlaceholder = false;
    _fallbackScheduled = false;
    _lockScheduled = false;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final cachePx = (widget.size * dpr).round().clamp(48, 1024);

    Widget inner = _buildImage(palette, cachePx);
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            inner,
            if (widget.showBorder)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.borderRadius),
                    border: Border.all(color: palette.borderSubtle, width: 0.8),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (widget.heroTag != null) {
      return Hero(tag: widget.heroTag!, child: inner);
    }
    return inner;
  }

  Widget _placeholder(SlimPalette palette) {
    return _PlaceholderBox(
      palette: palette,
      icon: widget.placeholderIcon,
      size: widget.size,
    );
  }

  void _handleImageError({
    required int generation,
    required bool hasFallback,
    required bool usingFallback,
  }) {
    if (generation != _requestGeneration) return;
    if (!usingFallback && hasFallback) {
      if (_fallbackScheduled) return;
      _fallbackScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != _requestGeneration) return;
        if (_usingFallback || _lockedPlaceholder) return;
        setState(() {
          _usingFallback = true;
          _fallbackScheduled = false;
        });
      });
      return;
    }
    if (_lockScheduled || _lockedPlaceholder) return;
    _lockScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _lockedPlaceholder = true;
        _lockScheduled = false;
      });
    });
  }

  Widget _buildFrame(
    BuildContext context,
    SlimPalette palette,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    if (wasSynchronouslyLoaded) {
      return child;
    }
    if (frame == null) {
      return ColoredBox(color: palette.surfaceRaised);
    }
    if (SlimMotion.reducedMotion(context)) {
      return child;
    }
    return DecoratedBox(
      decoration: BoxDecoration(color: palette.surfaceRaised),
      child: _FirstFrameFadeIn(child: child),
    );
  }

  Widget _buildImage(SlimPalette palette, int cachePx) {
    final raw = widget.source?.trim();
    if (raw == null || raw.isEmpty) {
      return _placeholder(palette);
    }

    final urls = resolveCoverArtUrls(raw, preferLarge: _large);
    final isNetwork =
        urls.primary.startsWith('http://') ||
        urls.primary.startsWith('https://');
    if (!isNetwork) {
      if (raw.startsWith('content://')) {
        return _placeholder(palette);
      }

      final file = File(raw);
      return Image.file(
        file,
        width: widget.size,
        height: widget.size,
        fit: BoxFit.cover,
        cacheWidth: cachePx,
        cacheHeight: cachePx,
        filterQuality: FilterQuality.medium,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
            _buildFrame(context, palette, child, frame, wasSynchronouslyLoaded),
        errorBuilder: (_, _, _) => _placeholder(palette),
      );
    }

    if (_lockedPlaceholder) {
      return _placeholder(palette);
    }

    final fallback = urls.fallback;
    final useFallback = _usingFallback && fallback != null;
    final url = useFallback ? fallback : urls.primary;
    final generation = _requestGeneration;
    final headers = isNeteaseImageUrl(url) ? _neteaseImageHeaders : null;
    return Image.network(
      url,
      width: widget.size,
      height: widget.size,
      fit: BoxFit.cover,
      cacheWidth: cachePx,
      cacheHeight: cachePx,
      filterQuality: FilterQuality.medium,
      headers: headers,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) =>
          _buildFrame(context, palette, child, frame, wasSynchronouslyLoaded),
      errorBuilder: (_, _, _) {
        _handleImageError(
          generation: generation,
          hasFallback: fallback != null && fallback != urls.primary,
          usingFallback: useFallback,
        );
        return _placeholder(palette);
      },
    );
  }
}

/// 封面首帧异步解码完成时平滑淡入（缓存命中路径不经过此组件，零闪烁）。
class _FirstFrameFadeIn extends StatefulWidget {
  const _FirstFrameFadeIn({required this.child});

  final Widget child;

  @override
  State<_FirstFrameFadeIn> createState() => _FirstFrameFadeInState();
}

class _FirstFrameFadeInState extends State<_FirstFrameFadeIn>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: SlimMotion.imageFade,
    )..forward();
    _opacity = CurvedAnimation(
      parent: _controller,
      curve: SlimMotion.easeOut,
    );
  }

  @override
  void dispose() {
    _opacity.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: widget.child,
    );
  }
}

class _PlaceholderBox extends StatelessWidget {
  const _PlaceholderBox({
    required this.palette,
    required this.icon,
    required this.size,
  });

  final SlimPalette palette;
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: palette.surfaceRaised),
      child: Center(
        child: Icon(
          icon,
          size: (size * 0.36).clamp(16.0, 48.0),
          color: palette.textTertiary,
        ),
      ),
    );
  }
}
