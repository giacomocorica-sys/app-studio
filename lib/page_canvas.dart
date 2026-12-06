import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'editor_controller.dart';
import 'ink_renderer.dart';
import 'models.dart';
import 'pdf_cache.dart';

/// Una pagina del quaderno: sfondo (PDF o modello), tratti salvati,
/// tratto in corso e gomma.
class PageCanvas extends StatefulWidget {
  const PageCanvas({
    super.key,
    required this.page,
    required this.controller,
    required this.displayWidth,
    required this.visible,
    required this.zoom,
    required this.cache,
  });

  final PageModel page;
  final EditorController controller;
  final double displayWidth;
  final bool visible;
  final double zoom;
  final PdfPageCache? cache;

  @override
  State<PageCanvas> createState() => _PageCanvasState();
}

enum _Mode { none, ink, erase }

class _PageCanvasState extends State<PageCanvas> {
  final ValueNotifier<Stroke?> _live = ValueNotifier(null);
  final ValueNotifier<Offset?> _eraserCursor = ValueNotifier(null);

  _Mode _mode = _Mode.none;
  List<double> _pts = [];
  int _t0 = 0;
  PenPreset? _preset;
  List<Stroke>? _eraseBefore;
  Offset? _lastErase;

  PageModel get page => widget.page;
  EditorController get ctl => widget.controller;
  double get _toPage => page.w / widget.displayWidth;

  @override
  void dispose() {
    _live.dispose();
    _eraserCursor.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Input

  bool _allow(PointerDownEvent e) {
    if (ctl.tool == Tool.hand) return false;
    final isStylus = e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus;
    if (isStylus) return true;
    if (e.kind == PointerDeviceKind.mouse) return true;
    if (ctl.fingerDraw && e.kind == PointerDeviceKind.touch) return true;
    return false;
  }

  bool _wantsEraser(PointerEvent e) {
    if (e.kind == PointerDeviceKind.invertedStylus) return true;
    if (e.kind == PointerDeviceKind.stylus &&
        (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) != 0) {
      return true;
    }
    return ctl.tool == Tool.eraser;
  }

  double _pressure(PointerEvent e) {
    final isStylus = e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus;
    if (!isStylus) return 0.5;
    final range = e.pressureMax - e.pressureMin;
    final v = range > 0 ? (e.pressure - e.pressureMin) / range : e.pressure;
    return v.clamp(0.0, 1.0);
  }

  Offset _pagePos(Offset local) => local * _toPage;

  void _onStart(PointerDownEvent e) {
    if (_wantsEraser(e)) {
      _mode = _Mode.erase;
      _eraseBefore = List<Stroke>.from(page.strokes);
      _lastErase = null;
      _erase(_pagePos(e.localPosition));
      _eraserCursor.value = e.localPosition;
      return;
    }
    _mode = _Mode.ink;
    _preset = ctl.activePreset.copy();
    _t0 = e.timeStamp.inMilliseconds;
    _pts = [];
    _addPoint(e);
  }

  void _onUpdate(PointerEvent e) {
    if (_mode == _Mode.erase) {
      _erase(_pagePos(e.localPosition));
      _eraserCursor.value = e.localPosition;
    } else if (_mode == _Mode.ink) {
      _addPoint(e);
    }
  }

  void _onEnd() {
    if (_mode == _Mode.erase) {
      final before = _eraseBefore;
      if (before != null && !_sameList(before, page.strokes)) {
        ctl.replaceStrokes(page, before, List<Stroke>.from(page.strokes));
      }
      _eraseBefore = null;
      _eraserCursor.value = null;
    } else if (_mode == _Mode.ink) {
      final s = _live.value;
      if (s != null && s.length > 0) ctl.addStroke(page, s);
      _live.value = null;
    }
    _mode = _Mode.none;
  }

  void _onCancel() {
    if (_mode == _Mode.erase) {
      final before = _eraseBefore;
      if (before != null) ctl.previewStrokes(page, before);
      _eraserCursor.value = null;
    }
    _live.value = null;
    _mode = _Mode.none;
  }

  void _addPoint(PointerEvent e) {
    final pos = _pagePos(e.localPosition);
    final p = _pressure(e);
    final t = (e.timeStamp.inMilliseconds - _t0).toDouble();
    final preset = _preset!;
    final straight =
        preset.type == PenType.highlighter && ctl.highlighterStraight;
    if (straight && _pts.length >= Stroke.stride) {
      // Linea dritta: tengo solo il primo e l'ultimo punto.
      _pts = [..._pts.sublist(0, Stroke.stride), pos.dx, pos.dy, p, e.tilt, t];
    } else {
      if (_pts.length >= Stroke.stride) {
        final lx = _pts[_pts.length - Stroke.stride];
        final ly = _pts[_pts.length - Stroke.stride + 1];
        final d = (Offset(lx, ly) - pos).distance;
        if (d < 0.25 * _toPage) return; // punti troppo vicini
      }
      _pts.addAll([pos.dx, pos.dy, p, e.tilt, t]);
    }
    _live.value = Stroke(
      id: _live.value?.id ?? newId(),
      type: preset.type,
      color: preset.color,
      width: preset.width,
      opacity: preset.opacity,
      pts: List<double>.from(_pts),
    );
  }

  // ---------------------------------------------------------------------------
  // Gomma

  double get _eraserRadius =>
      (ctl.eraserSize / 2) / (widget.displayWidth / page.w * widget.zoom);

  void _erase(Offset p) {
    final last = _lastErase;
    final r = _eraserRadius;
    final samples = <Offset>[];
    if (last == null) {
      samples.add(p);
    } else {
      final d = (p - last).distance;
      final steps = math.max(1, (d / (r * 0.5)).ceil());
      for (var i = 1; i <= steps; i++) {
        samples.add(Offset.lerp(last, p, i / steps)!);
      }
    }
    _lastErase = p;
    var strokes = page.strokes;
    var changed = false;
    for (final s in samples) {
      final next = _eraseOnce(strokes, s, r);
      if (!identical(next, strokes)) {
        strokes = next;
        changed = true;
      }
    }
    if (changed) ctl.previewStrokes(page, strokes);
  }

  List<Stroke> _eraseOnce(List<Stroke> strokes, Offset p, double r) {
    List<Stroke>? out;
    for (var i = 0; i < strokes.length; i++) {
      final s = strokes[i];
      final skip = ctl.eraserHighlighterOnly && s.type != PenType.highlighter;
      if (skip || !_hitBounds(s, p, r)) {
        out?.add(s);
        continue;
      }
      if (ctl.eraserMode == EraserMode.stroke) {
        if (_hits(s, p, r)) {
          out ??= strokes.sublist(0, i);
          continue; // rimosso
        }
        out?.add(s);
      } else {
        final parts = _split(s, p, r);
        if (parts == null) {
          out?.add(s);
        } else {
          out ??= strokes.sublist(0, i);
          out.addAll(parts);
        }
      }
    }
    return out ?? strokes;
  }

  bool _hitBounds(Stroke s, Offset p, double r) {
    final b = s.bounds();
    return p.dx >= b[0] - r &&
        p.dx <= b[2] + r &&
        p.dy >= b[1] - r &&
        p.dy <= b[3] + r;
  }

  bool _hits(Stroke s, Offset p, double r) {
    final rr = r + s.width / 2;
    if (s.length == 1) return (Offset(s.x(0), s.y(0)) - p).distance <= rr;
    for (var i = 1; i < s.length; i++) {
      if (_segDist(p, Offset(s.x(i - 1), s.y(i - 1)), Offset(s.x(i), s.y(i))) <=
          rr) {
        return true;
      }
    }
    return false;
  }

  /// Divide il tratto togliendo i punti sotto la gomma. null = nessuna modifica.
  List<Stroke>? _split(Stroke s, Offset p, double r) {
    final rr = r + s.width / 2;
    final keep = List<bool>.generate(
        s.length, (i) => (Offset(s.x(i), s.y(i)) - p).distance > rr);
    if (keep.every((k) => k)) return null;
    final parts = <Stroke>[];
    var run = <double>[];
    for (var i = 0; i < s.length; i++) {
      if (keep[i]) {
        run.addAll(s.pts.sublist(i * Stroke.stride, (i + 1) * Stroke.stride));
      } else {
        if (run.length >= Stroke.stride * 2) {
          parts.add(s.copyWithPoints(run, newId()));
        }
        run = <double>[];
      }
    }
    if (run.length >= Stroke.stride * 2) parts.add(s.copyWithPoints(run, newId()));
    return parts;
  }

  static double _segDist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    var t = ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2;
    t = t.clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }

  static bool _sameList(List<Stroke> a, List<Stroke> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final h = widget.displayWidth * page.h / page.w;
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final wantPx =
        PdfPageCache.bucketFor(widget.displayWidth * dpr * widget.zoom);
    if (page.isPdf && widget.visible && widget.cache != null) {
      widget.cache!.request(page.pdfIndex, wantPx);
    }
    return SizedBox(
      width: widget.displayWidth,
      height: h,
      child: DecoratedBox(
        decoration: BoxDecoration(
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.12),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: RawGestureDetector(
          behavior: HitTestBehavior.opaque,
          gestures: {
            DrawRecognizer: GestureRecognizerFactoryWithHandlers<DrawRecognizer>(
              () => DrawRecognizer(),
              (r) {
                r
                  ..allow = _allow
                  ..palmGuard = (() => !ctl.fingerDraw)
                  ..onStart = _onStart
                  ..onUpdate = _onUpdate
                  ..onEnd = _onEnd
                  ..onCancel = _onCancel;
              },
            ),
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CustomPaint(
                  painter: _PagePainter(
                    page: page,
                    version: ctl.versionOf(page.id),
                    strokeCount: page.strokes.length,
                    visible: widget.visible,
                    cache: widget.cache,
                    wantPx: wantPx,
                  ),
                ),
              ),
              CustomPaint(
                painter: _LivePainter(
                  live: _live,
                  cursor: _eraserCursor,
                  page: page,
                  eraserRadiusPx: ctl.eraserSize / 2 / widget.zoom,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Riconoscitore che "prende" subito la penna, così la pagina non scorre
/// mentre si scrive. Con la penna attiva ignora anche il palmo.
class DrawRecognizer extends OneSequenceGestureRecognizer {
  bool Function(PointerDownEvent e)? allow;
  bool Function()? palmGuard;
  void Function(PointerDownEvent e)? onStart;
  void Function(PointerEvent e)? onUpdate;
  VoidCallback? onEnd;
  VoidCallback? onCancel;

  static int _activeStylus = 0;
  int? _drawingPointer;
  final Set<int> _ignored = {};
  bool _isStylus = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (allow?.call(event) ?? false) return true;
    // Palmo appoggiato mentre si scrive con la penna: lo blocchiamo.
    if (event.kind == PointerDeviceKind.touch &&
        _activeStylus > 0 &&
        (palmGuard?.call() ?? true)) {
      return true;
    }
    return false;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
    final drawable = allow?.call(event) ?? false;
    if (!drawable || _drawingPointer != null) {
      _ignored.add(event.pointer);
      return;
    }
    _drawingPointer = event.pointer;
    _isStylus = event.kind == PointerDeviceKind.stylus ||
        event.kind == PointerDeviceKind.invertedStylus;
    if (_isStylus) _activeStylus++;
    onStart?.call(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (_ignored.contains(event.pointer)) {
      if (event is PointerUpEvent || event is PointerCancelEvent) {
        _ignored.remove(event.pointer);
        stopTrackingPointer(event.pointer);
      }
      return;
    }
    if (event.pointer != _drawingPointer) return;
    if (event is PointerMoveEvent) {
      onUpdate?.call(event);
    } else if (event is PointerUpEvent) {
      onUpdate?.call(event);
      _finish();
      onEnd?.call();
      stopTrackingPointer(event.pointer);
    } else if (event is PointerCancelEvent) {
      _finish();
      onCancel?.call();
      stopTrackingPointer(event.pointer);
    }
  }

  void _finish() {
    if (_isStylus && _activeStylus > 0) _activeStylus--;
    _isStylus = false;
    _drawingPointer = null;
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer == _drawingPointer) {
      _finish();
      onCancel?.call();
    }
    _ignored.remove(pointer);
    stopTrackingPointer(pointer);
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'draw';
}

// -----------------------------------------------------------------------------
// Disegno della pagina

class _PagePainter extends CustomPainter {
  _PagePainter({
    required this.page,
    required this.version,
    required this.strokeCount,
    required this.visible,
    required this.cache,
    required this.wantPx,
  }) : super(repaint: cache);

  final PageModel page;
  final int version;
  final int strokeCount;
  final bool visible;
  final PdfPageCache? cache;
  final int wantPx;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final s = size.width / page.w;
    canvas.save();
    canvas.scale(s);
    final pageRect = Rect.fromLTWH(0, 0, page.w, page.h);
    canvas.drawRect(
        pageRect, Paint()..color = Color(page.isPdf ? 0xFFFFFFFF : page.paper));
    if (!visible) {
      canvas.restore();
      return;
    }
    if (page.isPdf) {
      final img = cache?.best(page.pdfIndex, wantPx);
      if (img != null) {
        canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          pageRect,
          Paint()..filterQuality = FilterQuality.medium,
        );
      }
    } else {
      TemplatePainter.paint(canvas, page.template, page.paper, page.w, page.h);
    }
    for (final st in page.strokes) {
      InkRenderer.paintStroke(canvas, st);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PagePainter old) =>
      old.page != page ||
      old.version != version ||
      old.strokeCount != strokeCount ||
      old.visible != visible ||
      old.wantPx != wantPx ||
      old.page.template != page.template ||
      old.page.paper != page.paper;
}

class _LivePainter extends CustomPainter {
  _LivePainter({
    required this.live,
    required this.cursor,
    required this.page,
    required this.eraserRadiusPx,
  }) : super(repaint: Listenable.merge([live, cursor]));

  final ValueNotifier<Stroke?> live;
  final ValueNotifier<Offset?> cursor;
  final PageModel page;
  final double eraserRadiusPx;

  @override
  void paint(Canvas canvas, Size size) {
    final s = live.value;
    if (s != null) {
      canvas.save();
      canvas.clipRect(Offset.zero & size);
      canvas.scale(size.width / page.w);
      InkRenderer.paintStroke(canvas, s);
      canvas.restore();
    }
    final c = cursor.value;
    if (c != null) {
      canvas.drawCircle(
          c,
          eraserRadiusPx,
          Paint()
            ..color = Colors.white.withOpacity(0.5)
            ..style = PaintingStyle.fill);
      canvas.drawCircle(
          c,
          eraserRadiusPx,
          Paint()
            ..color = Colors.black54
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(covariant _LivePainter old) =>
      old.page != page || old.eraserRadiusPx != eraserRadiusPx;
}

/// Disegna i modelli di pagina (righe, quadretti, puntini, Cornell).
class TemplatePainter {
  static void paint(
      Canvas canvas, PageTemplate t, int paper, double w, double h) {
    final dark = Color(paper).computeLuminance() < 0.4;
    final line = Paint()
      ..color = dark ? const Color(0x33FFFFFF) : const Color(0x3D3A6EA5)
      ..strokeWidth = 0.6;
    final margin = Paint()
      ..color = dark ? const Color(0x55FF8A80) : const Color(0x66E05A5A)
      ..strokeWidth = 0.8;
    switch (t) {
      case PageTemplate.plain:
        return;
      case PageTemplate.lines:
      case PageTemplate.narrowLines:
        final gap = t == PageTemplate.lines ? 28.0 : 21.0;
        for (var y = 72.0; y < h - 24; y += gap) {
          canvas.drawLine(Offset(0, y), Offset(w, y), line);
        }
        canvas.drawLine(const Offset(64, 0), Offset(64, h), margin);
        return;
      case PageTemplate.grid:
      case PageTemplate.smallGrid:
        final gap = t == PageTemplate.grid ? 20.0 : 14.17;
        for (var y = gap; y < h; y += gap) {
          canvas.drawLine(Offset(0, y), Offset(w, y), line);
        }
        for (var x = gap; x < w; x += gap) {
          canvas.drawLine(Offset(x, 0), Offset(x, h), line);
        }
        return;
      case PageTemplate.dots:
        final dot = Paint()
          ..color = line.color.withOpacity(dark ? 0.45 : 0.55);
        for (var y = 20.0; y < h; y += 20) {
          for (var x = 20.0; x < w; x += 20) {
            canvas.drawCircle(Offset(x, y), 0.9, dot);
          }
        }
        return;
      case PageTemplate.cornell:
        for (var y = 100.0; y < h - 170; y += 26) {
          canvas.drawLine(Offset(150, y), Offset(w, y), line);
        }
        final strong = Paint()
          ..color = line.color.withOpacity(0.6)
          ..strokeWidth = 1.2;
        canvas.drawLine(const Offset(0, 74), Offset(w, 74), strong);
        canvas.drawLine(const Offset(150, 74), Offset(150, h - 160), strong);
        canvas.drawLine(Offset(0, h - 160), Offset(w, h - 160), strong);
        return;
    }
  }
}
