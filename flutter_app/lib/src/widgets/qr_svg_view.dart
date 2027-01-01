import 'package:material_ui/material_ui.dart' hide RepeatMode;

/// 轻量纯 Dart 二维码 SVG 渲染器：
/// 直接解析 `slim-core` 中 `qrcode` crate 输出的标准 `<svg>`（`viewBox` + `<path>`/`<rect>`），
/// 零额外依赖即可矢量绘制清晰锐利的登录二维码。
class QrSvgView extends StatefulWidget {
  const QrSvgView({
    super.key,
    required this.svg,
    this.size = 180,
  });

  final String svg;
  final double size;

  @override
  State<QrSvgView> createState() => _QrSvgViewState();
}

class _QrSvgViewState extends State<QrSvgView> {
  _ParsedQrSvg? _parsed;

  @override
  void initState() {
    super.initState();
    _parsed = _ParsedQrSvg.parse(widget.svg);
  }

  @override
  void didUpdateWidget(covariant QrSvgView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.svg != widget.svg) {
      _parsed = _ParsedQrSvg.parse(widget.svg);
    }
  }

  @override
  Widget build(BuildContext context) {
    final parsed = _parsed;
    return Container(
      width: widget.size,
      height: widget.size,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: parsed == null
          ? const Center(
              child: Icon(
                Icons.qr_code_2_rounded,
                size: 48,
                color: Color(0xFF18181B),
              ),
            )
          : CustomPaint(
              size: Size.square(widget.size - 20),
              painter: _QrSvgPainter(parsed),
            ),
    );
  }
}

class _ParsedQrSvg {
  const _ParsedQrSvg({
    required this.viewBoxWidth,
    required this.viewBoxHeight,
    required this.paths,
    required this.rects,
  });

  final double viewBoxWidth;
  final double viewBoxHeight;
  final List<Path> paths;
  final List<Rect> rects;

  static final RegExp _viewBoxRe = RegExp(
    r'viewBox="([\d.+-]+)\s+([\d.+-]+)\s+([\d.+-]+)\s+([\d.+-]+)"',
  );
  static final RegExp _pathTagRe = RegExp(r'<path\b([^>]*)/?>');
  static final RegExp _rectTagRe = RegExp(r'<rect\b([^>]*)/?>');
  static final RegExp _attrRe = RegExp(r'([a-zA-Z0-9_-]+)="([^"]*)"');
  static final RegExp _tokenRe = RegExp(r'[MmLlHhVvZz]|-?(?:\d+\.?\d*|\.\d+)');

  static _ParsedQrSvg? parse(String raw) {
    if (raw.trim().isEmpty) return null;
    double vbW = 180;
    double vbH = 180;
    final vb = _viewBoxRe.firstMatch(raw);
    if (vb != null) {
      vbW = double.tryParse(vb.group(3)!) ?? 180;
      vbH = double.tryParse(vb.group(4)!) ?? 180;
    }
    if (vbW <= 0 || vbH <= 0) return null;

    final paths = <Path>[];
    for (final m in _pathTagRe.allMatches(raw)) {
      final attrs = _parseAttrs(m.group(1) ?? '');
      final fill = (attrs['fill'] ?? '').toLowerCase();
      if (fill == '#ffffff' || fill == '#fff' || fill == 'white' || fill == 'none') {
        continue;
      }
      final d = attrs['d'];
      if (d != null && d.isNotEmpty) {
        final path = _parsePathData(d);
        if (path != null) paths.add(path);
      }
    }

    final rects = <Rect>[];
    for (final m in _rectTagRe.allMatches(raw)) {
      final attrs = _parseAttrs(m.group(1) ?? '');
      final fill = (attrs['fill'] ?? '').toLowerCase();
      if (fill == '#ffffff' || fill == '#fff' || fill == 'white' || fill == 'none') {
        continue;
      }
      final x = double.tryParse(attrs['x'] ?? '0') ?? 0;
      final y = double.tryParse(attrs['y'] ?? '0') ?? 0;
      final w = double.tryParse(attrs['width'] ?? '0') ?? 0;
      final h = double.tryParse(attrs['height'] ?? '0') ?? 0;
      if (w > 0 && h > 0 && !(w >= vbW * 0.99 && h >= vbH * 0.99)) {
        rects.add(Rect.fromLTWH(x, y, w, h));
      }
    }

    if (paths.isEmpty && rects.isEmpty) return null;
    return _ParsedQrSvg(
      viewBoxWidth: vbW,
      viewBoxHeight: vbH,
      paths: paths,
      rects: rects,
    );
  }

  static Map<String, String> _parseAttrs(String tagBody) {
    final map = <String, String>{};
    for (final m in _attrRe.allMatches(tagBody)) {
      map[m.group(1)!] = m.group(2)!;
    }
    return map;
  }

  static Path? _parsePathData(String d) {
    final tokens = _tokenRe.allMatches(d).map((m) => m.group(0)!).toList();
    if (tokens.isEmpty) return null;
    final path = Path();
    var idx = 0;
    var cmd = '';
    var cx = 0.0;
    var cy = 0.0;
    var sx = 0.0;
    var sy = 0.0;

    bool isCommand(String s) =>
        s.length == 1 && 'MmLlHhVvZz'.contains(s);

    double? readNum() {
      if (idx >= tokens.length || isCommand(tokens[idx])) return null;
      return double.tryParse(tokens[idx++]);
    }

    while (idx < tokens.length) {
      if (isCommand(tokens[idx])) {
        cmd = tokens[idx++];
      }
      switch (cmd) {
        case 'M':
          final x = readNum();
          final y = readNum();
          if (x == null || y == null) return path;
          cx = x;
          cy = y;
          sx = cx;
          sy = cy;
          path.moveTo(cx, cy);
          cmd = 'L';
        case 'm':
          final dx = readNum();
          final dy = readNum();
          if (dx == null || dy == null) return path;
          cx += dx;
          cy += dy;
          sx = cx;
          sy = cy;
          path.moveTo(cx, cy);
          cmd = 'l';
        case 'L':
          final x = readNum();
          final y = readNum();
          if (x == null || y == null) return path;
          cx = x;
          cy = y;
          path.lineTo(cx, cy);
        case 'l':
          final dx = readNum();
          final dy = readNum();
          if (dx == null || dy == null) return path;
          cx += dx;
          cy += dy;
          path.lineTo(cx, cy);
        case 'H':
          final x = readNum();
          if (x == null) return path;
          cx = x;
          path.lineTo(cx, cy);
        case 'h':
          final dx = readNum();
          if (dx == null) return path;
          cx += dx;
          path.lineTo(cx, cy);
        case 'V':
          final y = readNum();
          if (y == null) return path;
          cy = y;
          path.lineTo(cx, cy);
        case 'v':
          final dy = readNum();
          if (dy == null) return path;
          cy += dy;
          path.lineTo(cx, cy);
        case 'Z':
        case 'z':
          path.close();
          cx = sx;
          cy = sy;
          cmd = '';
        default:
          idx++;
      }
    }
    return path;
  }
}

class _QrSvgPainter extends CustomPainter {
  const _QrSvgPainter(this.parsed);

  final _ParsedQrSvg parsed;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / parsed.viewBoxWidth;
    final sy = size.height / parsed.viewBoxHeight;
    final scale = sx < sy ? sx : sy;
    final paint = Paint()
      ..color = const Color(0xFF111113)
      ..style = PaintingStyle.fill
      ..isAntiAlias = false;

    canvas.save();
    canvas.scale(scale, scale);
    for (final p in parsed.paths) {
      canvas.drawPath(p, paint);
    }
    for (final r in parsed.rects) {
      canvas.drawRect(r, paint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _QrSvgPainter oldDelegate) =>
      oldDelegate.parsed != parsed;
}
