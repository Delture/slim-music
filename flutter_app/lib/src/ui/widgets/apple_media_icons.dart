import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RepeatMode;

/// Apple Music 风格粗实矢量媒体图标（对标 SF Symbols `play.fill` / `pause.fill` /
/// `forward.fill` / `backward.fill`）：
/// 饱满圆润、笔画厚实、重心对齐，解决 Material 默认播控图标偏瘦淡的问题。

/// 粗实圆角三角形播放图标（带轻微视觉重心右偏校正）。
class ApplePlayIcon extends StatelessWidget {
  const ApplePlayIcon({
    super.key,
    required this.size,
    required this.color,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _ApplePlayPainter(color: color),
    );
  }
}

/// 粗实圆角双柱暂停图标。
class ApplePauseIcon extends StatelessWidget {
  const ApplePauseIcon({
    super.key,
    required this.size,
    required this.color,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _ApplePausePainter(color: color),
    );
  }
}

/// Apple Music 风格双实心粗三角下一首图标（SF Symbols `forward.fill` 轮廓）。
class AppleSkipNextIcon extends StatelessWidget {
  const AppleSkipNextIcon({
    super.key,
    required this.size,
    required this.color,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size * 1.18, size),
      painter: _AppleSkipPainter(color: color, reverse: false),
    );
  }
}

/// Apple Music 风格双实心粗三角上一首图标（SF Symbols `backward.fill` 轮廓）。
class AppleSkipPrevIcon extends StatelessWidget {
  const AppleSkipPrevIcon({
    super.key,
    required this.size,
    required this.color,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size * 1.18, size),
      painter: _AppleSkipPainter(color: color, reverse: true),
    );
  }
}

Path _roundedTrianglePath(
  Offset a,
  Offset b,
  Offset c,
  double cornerRadius,
) {
  final pts = <Offset>[a, b, c];
  final path = Path();
  for (var i = 0; i < 3; i++) {
    final prev = pts[(i + 2) % 3];
    final curr = pts[i];
    final next = pts[(i + 1) % 3];

    final v1 = prev - curr;
    final v2 = next - curr;
    final len1 = v1.distance;
    final len2 = v2.distance;
    final r = math.min(cornerRadius, math.min(len1, len2) * 0.35);

    final start = curr + (v1 / len1) * r;
    final end = curr + (v2 / len2) * r;

    if (i == 0) {
      path.moveTo(start.dx, start.dy);
    } else {
      path.lineTo(start.dx, start.dy);
    }
    path.quadraticBezierTo(curr.dx, curr.dy, end.dx, end.dy);
  }
  path.close();
  return path;
}

class _ApplePlayPainter extends CustomPainter {
  const _ApplePlayPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // 略向右微移重心，使实心三角形在视觉上严格居中
    final left = w * 0.22;
    final right = w * 0.87;
    final top = h * 0.13;
    final bottom = h * 0.87;
    final path = _roundedTrianglePath(
      Offset(left, top),
      Offset(right, h * 0.5),
      Offset(left, bottom),
      w * 0.11,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _ApplePlayPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _ApplePausePainter extends CustomPainter {
  const _ApplePausePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final barW = w * 0.26;
    final barH = h * 0.72;
    final gap = w * 0.16;
    final startX = (w - barW * 2 - gap) * 0.5;
    final topY = (h - barH) * 0.5;
    final radius = Radius.circular(barW * 0.36);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(startX, topY, barW, barH), radius),
      paint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(startX + barW + gap, topY, barW, barH),
        radius,
      ),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _ApplePausePainter oldDelegate) =>
      oldDelegate.color != color;
}

class _AppleSkipPainter extends CustomPainter {
  const _AppleSkipPainter({required this.color, required this.reverse});

  final Color color;
  final bool reverse;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    canvas.save();
    if (reverse) {
      canvas.translate(w, 0);
      canvas.scale(-1, 1);
    }

    final top = h * 0.19;
    final bottom = h * 0.81;
    final midY = h * 0.5;
    final cornerR = h * 0.095;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    // 左三角（略微压入右三角，形成 Apple Music 经典饱满双箭头体量）
    final first = _roundedTrianglePath(
      Offset(w * 0.06, top),
      Offset(w * 0.55, midY),
      Offset(w * 0.06, bottom),
      cornerR,
    );
    final second = _roundedTrianglePath(
      Offset(w * 0.48, top),
      Offset(w * 0.96, midY),
      Offset(w * 0.48, bottom),
      cornerR,
    );

    canvas.drawPath(first, paint);
    canvas.drawPath(second, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AppleSkipPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.reverse != reverse;
}
