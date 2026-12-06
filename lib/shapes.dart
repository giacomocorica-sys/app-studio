import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Riconoscimento forme: se tieni ferma la penna alla fine del tratto,
/// linee, cerchi/ellissi, rettangoli e triangoli diventano perfetti.
class ShapeRecognizer {
  /// Restituisce i punti della forma perfetta oppure null.
  static List<Offset>? recognize(List<Offset> pts) {
    if (pts.length < 6) return null;
    double len = 0;
    for (var i = 1; i < pts.length; i++) {
      len += (pts[i] - pts[i - 1]).distance;
    }
    if (len < 20) return null;
    final first = pts.first, last = pts.last;
    final closed = (first - last).distance < len * 0.18;

    if (!closed) {
      final chord = (last - first).distance;
      if (chord < 10) return null;
      double maxDev = 0;
      for (final p in pts) {
        maxDev = math.max(maxDev, _lineDist(p, first, last));
      }
      if (maxDev / chord < 0.07) return _densify([first, last], false);
      return null;
    }

    final bounds = _bounds(pts);
    final diag = math.sqrt(bounds.width * bounds.width + bounds.height * bounds.height);
    if (diag < 15) return null;
    final simp = _rdp(pts, diag * 0.07);
    // Rimuove il punto finale che coincide con il primo.
    final verts = List<Offset>.from(simp);
    if (verts.length > 2 && (verts.first - verts.last).distance < diag * 0.15) {
      verts.removeLast();
    }

    if (verts.length == 3) return _densify(verts, true);
    if (verts.length == 4) {
      if (_isAxisAligned(verts)) {
        return _densify([
          bounds.topLeft,
          bounds.topRight,
          bounds.bottomRight,
          bounds.bottomLeft,
        ], true);
      }
      return _densify(verts, true);
    }

    // Ellisse: confronto con l'ellisse inscritta nel rettangolo.
    final c = bounds.center;
    final rx = bounds.width / 2, ry = bounds.height / 2;
    if (rx < 3 || ry < 3) return null;
    double err = 0;
    for (final p in pts) {
      final dx = (p.dx - c.dx) / rx, dy = (p.dy - c.dy) / ry;
      err += (math.sqrt(dx * dx + dy * dy) - 1).abs();
    }
    err /= pts.length;
    if (err < 0.16) {
      final out = <Offset>[];
      const steps = 72;
      for (var i = 0; i <= steps; i++) {
        final a = i / steps * math.pi * 2;
        out.add(Offset(c.dx + rx * math.cos(a), c.dy + ry * math.sin(a)));
      }
      return out;
    }
    return null;
  }

  static bool _isAxisAligned(List<Offset> v) {
    for (var i = 0; i < 4; i++) {
      final a = v[i], b = v[(i + 1) % 4];
      final ang = math.atan2((b.dy - a.dy).abs(), (b.dx - a.dx).abs());
      final off = math.min(ang, (math.pi / 2 - ang).abs());
      if (off > 0.22) return false;
    }
    return true;
  }

  static Rect _bounds(List<Offset> pts) {
    double l = double.infinity, t = double.infinity;
    double r = -double.infinity, b = -double.infinity;
    for (final p in pts) {
      l = math.min(l, p.dx);
      t = math.min(t, p.dy);
      r = math.max(r, p.dx);
      b = math.max(b, p.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  static double _lineDist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    var t = ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2;
    t = t.clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  static List<Offset> _rdp(List<Offset> pts, double eps) {
    if (pts.length < 3) return List.of(pts);
    double maxD = 0;
    var idx = 0;
    for (var i = 1; i < pts.length - 1; i++) {
      final d = _lineDist(pts[i], pts.first, pts.last);
      if (d > maxD) {
        maxD = d;
        idx = i;
      }
    }
    if (maxD > eps) {
      final a = _rdp(pts.sublist(0, idx + 1), eps);
      final b = _rdp(pts.sublist(idx), eps);
      return [...a.sublist(0, a.length - 1), ...b];
    }
    return [pts.first, pts.last];
  }

  static List<Offset> _densify(List<Offset> verts, bool close) {
    final out = <Offset>[];
    final n = close ? verts.length : verts.length - 1;
    for (var i = 0; i < n; i++) {
      final a = verts[i], b = verts[(i + 1) % verts.length];
      final steps = math.max(2, ((b - a).distance / 3).ceil());
      for (var k = 0; k < steps; k++) {
        out.add(Offset.lerp(a, b, k / steps)!);
      }
    }
    out.add(close ? verts.first : verts.last);
    return out;
  }
}
