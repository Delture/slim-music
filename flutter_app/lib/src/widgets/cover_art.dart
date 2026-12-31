import 'dart:io';

import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../theme/slim_theme.dart';

/// 统一圆角封面组件：兼容网络 URL 与本地文件绝对路径，失败/缺失时展示克制音符占位。
class CoverArt extends StatelessWidget {
  const CoverArt({
    super.key,
    required this.source,
    required this.size,
    this.borderRadius = 10,
    this.placeholderIcon = Icons.music_note_rounded,
    this.showBorder = true,
    this.heroTag,
  });

  final String? source;
  final double size;
  final double borderRadius;
  final IconData placeholderIcon;
  final bool showBorder;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final cachePx = (size * dpr).round().clamp(48, 1024);

    Widget inner = _buildImage(palette, cachePx);
    inner = ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            inner,
            if (showBorder)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(borderRadius),
                    border: Border.all(color: palette.borderSubtle, width: 0.8),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (heroTag != null) {
      return Hero(tag: heroTag!, child: inner);
    }
    return inner;
  }

  Widget _buildImage(SlimPalette palette, int cachePx) {
    final raw = source?.trim();
    if (raw == null || raw.isEmpty) {
      return _PlaceholderBox(
        palette: palette,
        icon: placeholderIcon,
        size: size,
      );
    }

    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      final url = raw.startsWith('http://') ? 'https://${raw.substring(7)}' : raw;
      return Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: cachePx,
        cacheHeight: cachePx,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => _PlaceholderBox(
          palette: palette,
          icon: placeholderIcon,
          size: size,
        ),
      );
    }

    if (raw.startsWith('content://')) {
      return _PlaceholderBox(
        palette: palette,
        icon: placeholderIcon,
        size: size,
      );
    }

    final file = File(raw);
    return Image.file(
      file,
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: cachePx,
      cacheHeight: cachePx,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => _PlaceholderBox(
        palette: palette,
        icon: placeholderIcon,
        size: size,
      ),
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
      decoration: BoxDecoration(
        color: palette.surfaceRaised,
      ),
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
