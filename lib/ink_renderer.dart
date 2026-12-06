import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';

/// Disegna i tratti. Ogni tipo di penna ha il suo comportamento.
/// Il canvas deve essere già scalato in coordinate pagina.
class InkRenderer {
  static void paintStroke(Canvas canvas, Stroke s) {
    final n = s.length;
    if (n == 0) return;
    final pts = _prepare(s);
    switch (s.type) {
      case PenType.highlighter:
        _paintHighlighter(canvas, s, pts);
        break;
      case PenType.calligraphy:
        _paintCalligraphy(canvas, s, pts);
        break;
      case PenType.pencil:
        _paintPencil(canvas, s, pts);
        break;
      default:
        _paintOutline(canvas, s, pts);
    }
  }

  // ---------------------------------------------------------------------------
  // Preparazione: levigatura dei punti e calcolo della velocità

  static List<_P> _prepare(Stroke s) {
    final n = s.length;
    final raw = List<_P>.generate(
        n, (i) => _P(s.x(i), s.y(i), s.p(i), s.tilt(i), s.t(i)));
    if (n < 3) {
      for (final p in raw) {
        p.speed = 0;
      }
      return raw;
    }
    // Levigatura leggera della posizione (media su 3 punti) e della pressione (5 punti).
    final out = <_P>[];
    for (var i = 0; i < n; i++) {
      if (i == 0 || i == n - 1) {
        out.add(raw[i].copy());
        continue;
      }
      final a = raw[i - 1], b = raw[i], c = raw[i + 1];
      double pSum = 0;
      int pCnt = 0;
      for (var k = math.max(0, i - 2); k <= math.min(n - 1, i + 2); k++) {
        pSum += raw[k].p;
        pCnt++;
      }
      out.add(_P(
        (a.x + 2 * b.x + c.x) / 4,
        (a.y + 2 * b.y + c.y) / 4,
        pSum / pCnt,
        b.tilt,
        b.t,
      ));
    }
    // Velocità in punti pagina per millisecondo, levigata.
    for (var i = 0; i < n; i++) {
      final j = i == 0 ? 1 : i;
      final dt = math.max(1.0, out[j].t - out[j - 1].t);
      final d = _dist(out[j], out[j - 1]);
      out[i].speed = d / dt;
    }
    for (var i = 1; i < n; i++) {
      out[i].speed = out[i - 1].speed * 0.6 + out[i].speed * 0.4;
    }
    return out;
  }

  static double _dist(_P a, _P b) {
    final dx = a.x - b.x, dy = a.y - b.y;
    return math.sqrt(dx * dx + dy * dy);
  }

  // ---------------------------------------------------------------------------
  // Larghezza per tipo di penna

  static double _widthAt(Stroke s, List<_P> pts, int i) {
    final p = pts[i].p.clamp(0.0, 1.0);
    final w = s.width;
    final speed = pts[i].speed;
    switch (s.type) {
      case PenType.ballpoint:
        return w * (0.85 + 0.3 * p);
      case PenType.gel:
        return w * (0.8 + 0.4 * p);
      case PenType.technical:
        return w;
      case PenType.marker:
        return w * (0.9 + 0.2 * p);
      case PenType.fountain:
        final vf = (1.15 - speed * 0.22).clamp(0.55, 1.15);
        return w * (0.35 + 1.1 * p) * vf;
      case PenType.brush:
        final vf = (1.2 - speed * 0.3).clamp(0.4, 1.2);
        final taper = _taper(i, pts.length, 8);
        return w * (0.08 + 1.9 * math.pow(p, 1.3)) * vf * taper;
      default:
        return w;
    }
  }

  static double _taper(int i, int n, int len) {
    if (n < len * 2) return 1;
    if (i < len) return 0.35 + 0.65 * (i / len);
    if (i > n - 1 - len) return 0.35 + 0.65 * ((n - 1 - i) / len);
    return 1;
  }

  // ---------------------------------------------------------------------------
  // Penne "a contorno": stilografica, biro, gel, pennello, pennarello, tecnica

  static void _paintOutline(Canvas canvas, Stroke s, List<_P> pts) {
    final paint = Paint()
      ..color = Color(s.color).withOpacity(s.opacity.clamp(0.05, 1.0))
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final n = pts.length;
    if (n == 1) {
      canvas.drawCircle(
          Offset(pts[0].x, pts[0].y), _widthAt(s, pts, 0) / 2, paint);
      return;
    }
    final widths = List<double>.generate(n, (i) => _widthAt(s, pts, i));
    final path = buildVariablePath(pts.map((p) => Offset(p.x, p.y)).toList(),
        widths);
    canvas.drawPath(path, paint);
  }

  /// Costruisce il contorno di un tratto a spessore variabile.
  static Path buildVariablePath(List<Offset> pts, List<double> widths) {
    final n = pts.length;
    final left = <Offset>[];
    final right = <Offset>[];
    for (var i = 0; i < n; i++) {
      final a = pts[math.max(0, i - 1)];
      final b = pts[math.min(n - 1, i + 1)];
      var dx = b.dx - a.dx, dy = b.dy - a.dy;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-6) {
        dx = 1;
        dy = 0;
      } else {
        dx /= len;
        dy /= len;
      }
      final hw = widths[i] / 2;
      final nx = -dy * hw, ny = dx * hw;
      left.add(Offset(pts[i].dx + nx, pts[i].dy + ny));
      right.add(Offset(pts[i].dx - nx, pts[i].dy - ny));
    }
    final path = Path()..fillType = PathFillType.nonZero;
    path.moveTo(left[0].dx, left[0].dy);
    for (var i = 1; i < n; i++) {
      path.lineTo(left[i].dx, left[i].dy);
    }
    path.arcToPoint(right[n - 1],
        radius: Radius.circular(math.max(0.01, widths[n - 1] / 2)),
        clockwise: true);
    for (var i = n - 2; i >= 0; i--) {
      path.lineTo(right[i].dx, right[i].dy);
    }
    path.arcToPoint(left[0],
        radius: Radius.circular(math.max(0.01, widths[0] / 2)),
        clockwise: true);
    path.close();
    // Cappucci rotondi pieni alle estremità.
    path.addOval(Rect.fromCircle(center: pts[0], radius: widths[0] / 2));
    path.addOval(
        Rect.fromCircle(center: pts[n - 1], radius: widths[n - 1] / 2));
    return path;
  }

  // ---------------------------------------------------------------------------
  // Evidenziatore: punta a scalpello, trasparente, si scurisce sovrapponendosi

  static void _paintHighlighter(Canvas canvas, Stroke s, List<_P> pts) {
    final paint = Paint()
      ..color = Color(s.color).withOpacity(s.opacity.clamp(0.1, 1.0))
      ..style = PaintingStyle.stroke
      ..strokeWidth = s.width
      ..strokeCap = StrokeCap.square
      ..strokeJoin = StrokeJoin.round
      ..blendMode = BlendMode.multiply
      ..isAntiAlias = true;
    final path = Path()..moveTo(pts[0].x, pts[0].y);
    if (pts.length == 1) {
      path.lineTo(pts[0].x + 0.1, pts[0].y);
    }
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].x, pts[i].y);
    }
    canvas.drawPath(path, paint);
  }

  // ---------------------------------------------------------------------------
  // Calligrafica: pennino piatto inclinato a 45°

  static void _paintCalligraphy(Canvas canvas, Stroke s, List<_P> pts) {
    final color = Color(s.color);
    final layerPaint = Paint()
      ..color = Colors.black.withOpacity(s.opacity.clamp(0.05, 1.0));
    final b = s.bounds();
    canvas.saveLayer(Rect.fromLTRB(b[0], b[1], b[2], b[3]), layerPaint);
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    const angle = -math.pi / 4;
    final ca = math.cos(angle), sa = math.sin(angle);
    Offset nib(int i) {
      final hw = s.width / 2 * (0.7 + 0.6 * pts[i].p.clamp(0.0, 1.0));
      return Offset(ca * hw, sa * hw);
    }

    if (pts.length == 1) {
      final o = Offset(pts[0].x, pts[0].y), v = nib(0);
      canvas.drawLine(o - v, o + v,
          Paint()
            ..color = color
            ..strokeWidth = s.width * 0.15);
    }
    for (var i = 1; i < pts.length; i++) {
      final p0 = Offset(pts[i - 1].x, pts[i - 1].y);
      final p1 = Offset(pts[i].x, pts[i].y);
      final n0 = nib(i - 1), n1 = nib(i);
      final quad = Path()
        ..moveTo((p0 + n0).dx, (p0 + n0).dy)
        ..lineTo((p1 + n1).dx, (p1 + n1).dy)
        ..lineTo((p1 - n1).dx, (p1 - n1).dy)
        ..lineTo((p0 - n0).dx, (p0 - n0).dy)
        ..close();
      canvas.drawPath(quad, fill);
    }
    // Filo sottile per i tratti paralleli al pennino.
    final hair = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(0.3, s.width * 0.12)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path()..moveTo(pts[0].x, pts[0].y);
    for (var i = 1; i < pts.length; i++) {
      path.lineTo(pts[i].x, pts[i].y);
    }
    canvas.drawPath(path, hair);
    canvas.restore();
  }

  // ---------------------------------------------------------------------------
  // Matita: grana, pressione = intensità, inclinazione = tratto largo e chiaro

  static void _paintPencil(Canvas canvas, Stroke s, List<_P> pts) {
    final color = Color(s.color);
    final seed = s.id.hashCode;
    final n = pts.length;
    for (var i = 0; i < n; i++) {
      final a = pts[i == 0 ? 0 : i - 1];
      final b = pts[i];
      final p = b.p.clamp(0.0, 1.0);
      final tilt = (b.tilt / (math.pi / 2)).clamp(0.0, 1.0);
      final w = s.width * (0.75 + 0.45 * p) * (1 + tilt * 2.2);
      final alpha =
          (s.opacity * (0.30 + 0.55 * p) * (1 - tilt * 0.45)).clamp(0.04, 1.0);
      final base = Paint()
        ..color = color.withOpacity(alpha * 0.55)
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round
        ..isAntiAlias = true;
      canvas.drawLine(Offset(a.x, a.y), Offset(b.x, b.y), base);
      // Grana: fili sottili spostati in modo pseudo-casuale ma stabile.
      for (var k = 0; k < 3; k++) {
        final ox = (_noise(seed, i, k) - 0.5) * w * 0.8;
        final oy = (_noise(seed, i, k + 7) - 0.5) * w * 0.8;
        final g = Paint()
          ..color = color.withOpacity(alpha * (0.35 + 0.4 * _noise(seed, i, k + 13)))
          ..strokeWidth = math.max(0.25, w * 0.28)
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(
            Offset(a.x + ox, a.y + oy), Offset(b.x + ox, b.y + oy), g);
      }
    }
  }

  static double _noise(int seed, int i, int k) {
    var h = seed ^ (i * 374761393) ^ (k * 668265263);
    h = (h ^ (h >> 13)) * 1274126177;
    h = h ^ (h >> 16);
    return (h & 0xFFFF) / 0xFFFF;
  }

  // ---------------------------------------------------------------------------
  // Geometria per l'esportazione in PDF

  /// Punti levigati del tratto.
  static List<Offset> smoothPoints(Stroke s) =>
      _prepare(s).map((p) => Offset(p.x, p.y)).toList();

  /// Contorno chiuso del tratto a spessore variabile (senza cappucci).
  static List<Offset> outlinePolygon(Stroke s) {
    final pts = _prepare(s);
    final n = pts.length;
    if (n < 2) return const [];
    final left = <Offset>[], right = <Offset>[];
    for (var i = 0; i < n; i++) {
      final a = pts[math.max(0, i - 1)], b = pts[math.min(n - 1, i + 1)];
      var dx = b.x - a.x, dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      if (len < 1e-6) {
        dx = 1;
        dy = 0;
      } else {
        dx /= len;
        dy /= len;
      }
      final hw = widthAt(s, pts, i) / 2;
      left.add(Offset(pts[i].x - dy * hw, pts[i].y + dx * hw));
      right.add(Offset(pts[i].x + dy * hw, pts[i].y - dx * hw));
    }
    return [...left, ...right.reversed];
  }

  /// Larghezza alle estremità (per i cappucci rotondi).
  static (double, double) endWidths(Stroke s) {
    final pts = _prepare(s);
    if (pts.isEmpty) return (s.width, s.width);
    return (widthAt(s, pts, 0), widthAt(s, pts, pts.length - 1));
  }

  static double widthAt(Stroke s, List<_P> pts, int i) {
    if (s.type == PenType.pencil) {
      final p = pts[i].p.clamp(0.0, 1.0);
      final tilt = (pts[i].tilt / (math.pi / 2)).clamp(0.0, 1.0);
      return s.width * (0.75 + 0.45 * p) * (1 + tilt * 2.2);
    }
    if (s.type == PenType.calligraphy) return s.width * 0.3;
    return _widthAt(s, pts, i);
  }

  /// Quadrilateri del pennino calligrafico.
  static List<List<Offset>> calligraphyQuads(Stroke s) {
    final pts = _prepare(s);
    const angle = -math.pi / 4;
    final ca = math.cos(angle), sa = math.sin(angle);
    Offset nib(int i) {
      final hw = s.width / 2 * (0.7 + 0.6 * pts[i].p.clamp(0.0, 1.0));
      return Offset(ca * hw, sa * hw);
    }

    final out = <List<Offset>>[];
    for (var i = 1; i < pts.length; i++) {
      final p0 = Offset(pts[i - 1].x, pts[i - 1].y);
      final p1 = Offset(pts[i].x, pts[i].y);
      final n0 = nib(i - 1), n1 = nib(i);
      out.add([p0 + n0, p1 + n1, p1 - n1, p0 - n0]);
    }
    return out;
  }

  // ---------------------------------------------------------------------------
  // Tratto di esempio per le anteprime nei menu.

  static Stroke sampleStroke(PenPreset preset, double w, double h) {
    final pts = <double>[];
    const steps = 60;
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final x = 8 + t * (w - 16);
      final y = h / 2 + math.sin(t * math.pi * 2) * h * 0.25;
      final p = 0.25 + 0.75 * math.sin(t * math.pi);
      pts.addAll([x, y, p, 0.0, t * 600]);
    }
    return Stroke(
      id: 'preview-${preset.type.name}',
      type: preset.type,
      color: preset.color,
      width: preset.width,
      opacity: preset.opacity,
      pts: pts,
    );
  }
}

class _P {
  _P(this.x, this.y, this.p, this.tilt, this.t);
  double x, y, p, tilt, t;
  double speed = 0;
  _P copy() => _P(x, y, p, tilt, t)..speed = speed;
}

/// Anteprima di un tipo di penna (usata nei menu).
class StrokePreview extends StatelessWidget {
  const StrokePreview({super.key, required this.preset, this.height = 44});
  final PenPreset preset;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: CustomPaint(
        painter: _PreviewPainter(preset.copy()),
        size: Size.infinite,
      ),
    );
  }
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.preset);
  final PenPreset preset;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final s = InkRenderer.sampleStroke(preset, size.width, size.height);
    InkRenderer.paintStroke(canvas, s);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PreviewPainter old) =>
      old.preset.type != preset.type ||
      old.preset.color != preset.color ||
      old.preset.width != preset.width ||
      old.preset.opacity != preset.opacity;
}
