import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'editor_controller.dart';
import 'ink_renderer.dart';
import 'media_cache.dart';
import 'models.dart';
import 'pdf_cache.dart';
import 'shapes.dart';
import 'templates.dart';
import 'tool_sheets.dart';

/// Una pagina del quaderno: sfondo (PDF o modello), tratti, elementi,
/// tratto in corso, gomma, lazo e testo.
class PageCanvas extends StatefulWidget {
  const PageCanvas({
    super.key,
    required this.page,
    required this.controller,
    required this.displayWidth,
    required this.visible,
    required this.zoom,
    required this.media,
    required this.onOpenItem,
  });

  final PageModel page;
  final EditorController controller;
  final double displayWidth;
  final bool visible;
  final double zoom;
  final MediaCache media;
  final void Function(PageModel page, PageItem item) onOpenItem;

  @override
  State<PageCanvas> createState() => _PageCanvasState();
}

enum _Mode { none, ink, erase, lasso, move, scale, text, pdfText, redact }

class _PageCanvasState extends State<PageCanvas> {
  final ValueNotifier<Stroke?> _live = ValueNotifier(null);
  final ValueNotifier<Offset?> _eraserCursor = ValueNotifier(null);
  final ValueNotifier<List<Offset>> _lasso = ValueNotifier(const []);
  final ValueNotifier<Rect?> _redact = ValueNotifier(null);
  Offset? _redactStart;

  _Mode _mode = _Mode.none;
  List<double> _pts = [];
  int _t0 = 0;
  int _st = 0;
  PenPreset? _preset;
  List<Stroke>? _eraseBefore;
  Offset? _lastErase;

  Timer? _holdTimer;
  Offset? _holdAnchor;
  bool _shapeLocked = false;

  Set<String> _selStrokes = {};
  Set<String> _selItems = {};
  Rect? _selBounds;
  Offset? _dragStart;
  PageSnap? _dragBase;
  Rect? _dragBounds;

  PageModel get page => widget.page;
  EditorController get ctl => widget.controller;
  double get _toPage => page.w / widget.displayWidth;
  double get _pxToPage => _toPage / widget.zoom;

  @override
  void didUpdateWidget(covariant PageCanvas old) {
    super.didUpdateWidget(old);
    if (_editing != null && ctl.tool != Tool.text) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _commitInline());
    }
    if (ctl.tool != Tool.lasso && _selBounds != null) {
      _selStrokes = {};
      _selItems = {};
      _selBounds = null;
    }
  }

  @override
  void dispose() {
    if (_editing != null) _commitInline();
    _textCtl.dispose();
    _textFocus.dispose();
    _holdTimer?.cancel();
    _live.dispose();
    _eraserCursor.dispose();
    _lasso.dispose();
    _redact.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Input

  bool _allow(PointerDownEvent e) {
    if (ctl.tool == Tool.hand) return false;
    if (_editing != null) {
      // I tocchi sul testo in scrittura vanno alla casella (cursore, selezione).
      final box = _editorKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final local = box.globalToLocal(e.position);
        if ((Offset.zero & box.size).inflate(8).contains(local)) return false;
      }
    }
    final isStylus = e.kind == PointerDeviceKind.stylus ||
        e.kind == PointerDeviceKind.invertedStylus;
    if (isStylus) return true;
    if (e.kind == PointerDeviceKind.mouse) return true;
    if (e.kind == PointerDeviceKind.touch) {
      if (ctl.fingerDraw) return true;
      if (ctl.tool == Tool.lasso ||
          ctl.tool == Tool.text ||
          ctl.tool == Tool.pdfText ||
          ctl.tool == Tool.redact) {
        return true;
      }
    }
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
    final pos = _pagePos(e.localPosition);
    if (_wantsEraser(e)) {
      _mode = _Mode.erase;
      _eraseBefore = List<Stroke>.from(page.strokes);
      _lastErase = null;
      _erase(pos);
      _eraserCursor.value = e.localPosition;
      return;
    }
    if (ctl.tool == Tool.lasso) {
      _lassoStart(pos);
      return;
    }
    if (ctl.tool == Tool.text) {
      _mode = _Mode.text;
      return;
    }
    if (ctl.tool == Tool.pdfText) {
      _mode = _Mode.pdfText;
      return;
    }
    if (ctl.tool == Tool.redact) {
      _mode = _Mode.redact;
      _redactStart = pos;
      _redact.value = Rect.fromPoints(pos, pos);
      return;
    }
    _mode = _Mode.ink;
    _preset = ctl.activePreset.copy();
    _t0 = e.timeStamp.inMilliseconds;
    _st = DateTime.now().millisecondsSinceEpoch;
    _pts = [];
    _live.value = null;
    _shapeLocked = false;
    _holdAnchor = e.localPosition;
    _addPoint(e);
    _armHold();
  }

  void _onUpdate(PointerEvent e) {
    final pos = _pagePos(e.localPosition);
    switch (_mode) {
      case _Mode.erase:
        _erase(pos);
        _eraserCursor.value = e.localPosition;
        break;
      case _Mode.ink:
        if (_shapeLocked) return;
        _addPoint(e);
        final a = _holdAnchor;
        if (a == null || (e.localPosition - a).distance > 3) {
          _holdAnchor = e.localPosition;
          _armHold();
        }
        break;
      case _Mode.lasso:
        _lasso.value = [..._lasso.value, pos];
        break;
      case _Mode.move:
      case _Mode.scale:
        _dragUpdate(pos);
        break;
      case _Mode.redact:
        _redact.value = Rect.fromPoints(_redactStart!, pos);
        break;
      default:
        break;
    }
  }

  void _onEnd() {
    _holdTimer?.cancel();
    switch (_mode) {
      case _Mode.erase:
        final before = _eraseBefore;
        if (before != null && !_sameList(before, page.strokes)) {
          ctl.replaceStrokes(page, before, List<Stroke>.from(page.strokes));
        }
        _eraseBefore = null;
        _eraserCursor.value = null;
        break;
      case _Mode.ink:
        final s = _live.value;
        if (s != null && s.length > 0) {
          if (s.type == PenType.highlighter && ctl.highlighterSnap && page.isPdf) {
            _snapHighlight(s);
          } else {
            ctl.addStroke(page, s);
            _live.value = null;
          }
        } else {
          _live.value = null;
        }
        break;
      case _Mode.redact:
        final r = _redact.value;
        _redact.value = null;
        if (r != null && r.width > 3 && r.height > 3) {
          ctl.addItem(
              page,
              PageItem(
                  id: newId(), kind: 'redact', x: r.left, y: r.top, w: r.width, h: r.height,
                  color: 0xFF000000));
        }
        break;
      case _Mode.lasso:
        _lassoEnd();
        break;
      case _Mode.move:
      case _Mode.scale:
        _dragEnd();
        break;
      default:
        break;
    }
    if (_mode != _Mode.text && _mode != _Mode.pdfText) _mode = _Mode.none;
  }

  void _onTap(Offset local) {
    if (_mode == _Mode.text) {
      _mode = _Mode.none;
      _textTap(_pagePos(local));
    } else if (_mode == _Mode.pdfText) {
      _mode = _Mode.none;
      _pdfTextTap(_pagePos(local));
    }
  }

  // ---------------------------------------------------------------------------
  // Evidenziatore agganciato al testo del PDF

  Future<void> _snapHighlight(Stroke s) async {
    final lines = await widget.media.pdfLines(page.src, page.pdfIndex);
    final out = <Stroke>[];
    final pts = [for (var i = 0; i < s.length; i++) Offset(s.x(i), s.y(i))];
    for (final l in lines) {
      double? x0, x1;
      for (final w in l.words) {
        final r = w.bounds.inflate(1.5);
        final hit = pts.any(r.contains) ||
            (pts.length >= 2 && _segHitsRect(pts, r));
        if (hit) {
          x0 = x0 == null ? w.bounds.left : math.min(x0, w.bounds.left);
          x1 = x1 == null ? w.bounds.right : math.max(x1, w.bounds.right);
        }
      }
      if (x0 != null && x1 != null) {
        final yc = l.bounds.center.dy;
        final hgt = l.bounds.height * 1.05;
        out.add(Stroke(
          id: newId(),
          type: PenType.highlighter,
          color: s.color,
          width: hgt,
          opacity: s.opacity,
          pts: [x0, yc, 0.5, 0, 0, x1, yc, 0.5, 0, 10],
          st: s.st,
        ));
      }
    }
    _live.value = null;
    if (out.isEmpty) {
      ctl.addStroke(page, s);
    } else {
      final before = ctl.snap(page);
      page.strokes = [...page.strokes, ...out];
      ctl.commit(page, before);
    }
  }

  static bool _segHitsRect(List<Offset> pts, Rect r) {
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final steps = math.max(1, ((b - a).distance / 2).ceil());
      for (var k = 0; k <= steps; k++) {
        if (r.contains(Offset.lerp(a, b, k / steps)!)) return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Modifica del testo esistente del PDF

  Future<void> _pdfTextTap(Offset pos) async {
    // Prima: una modifica già fatta?
    for (final it in page.items.reversed) {
      if (it.kind == 'textedit' && Rect.fromLTWH(it.x, it.y, it.w, it.h).contains(pos)) {
        await _editPdfLine(it.text, Rect.fromLTWH(it.x, it.y, it.w, it.h), it.fontSize, existing: it);
        return;
      }
    }
    if (!page.isPdf) {
      _snack('Questa pagina non è un PDF: usa lo strumento Testo');
      return;
    }
    final lines = await widget.media.pdfLines(page.src, page.pdfIndex);
    PdfLineInfo? hit;
    for (final l in lines) {
      if (l.bounds.inflate(2).contains(pos)) {
        hit = l;
        break;
      }
    }
    if (hit == null) {
      _snack('Tocca una riga di testo del PDF');
      return;
    }
    await _editPdfLine(hit.text, hit.bounds, hit.fontSize);
  }

  Future<void> _editPdfLine(String text, Rect bounds, double fontSize, {PageItem? existing}) async {
    final c = TextEditingController(text: text);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Modifica testo del PDF'),
        content: SizedBox(
          width: 460,
          child: TextField(controller: c, autofocus: true, maxLines: 4, minLines: 1),
        ),
        actions: [
          if (existing != null)
            TextButton(
                onPressed: () => Navigator.pop(ctx, '\u0000restore'),
                child: const Text('Ripristina originale')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Sostituisci')),
        ],
      ),
    );
    if (res == null) return;
    if (res == '\u0000restore' && existing != null) {
      ctl.removeItem(page, existing.id);
      return;
    }
    final fs = fontSize <= 0 ? bounds.height * 0.8 : fontSize;
    final tp = TextPainter(
      text: TextSpan(text: res, style: TextStyle(fontSize: fs, fontFamily: 'sans-serif')),
      textDirection: TextDirection.ltr,
    )..layout();
    final w = math.max(bounds.width, tp.width + 2);
    final item = (existing?.copyWith() ??
        PageItem(id: newId(), kind: 'textedit', x: bounds.left - 1, y: bounds.top - 1, w: w + 2, h: bounds.height + 2))
      ..text = res
      ..fontSize = fs
      ..w = w + 2
      ..color = 0xFF000000;
    if (existing == null) {
      ctl.addItem(page, item);
    } else {
      ctl.updateItem(page, item);
    }
  }

  void _snack(String s) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(s), duration: const Duration(milliseconds: 1600)));
  }

  void _onCancel() {
    _holdTimer?.cancel();
    if (_mode == _Mode.erase) {
      final before = _eraseBefore;
      if (before != null) ctl.previewStrokes(page, before);
      _eraserCursor.value = null;
    }
    if (_mode == _Mode.move || _mode == _Mode.scale) {
      final base = _dragBase;
      if (base != null) {
        page.strokes = List.of(base.strokes);
        page.items = base.items.map((i) => i.copyWith()).toList();
        ctl.preview(page);
      }
    }
    _live.value = null;
    _lasso.value = const [];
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
      _pts = [..._pts.sublist(0, Stroke.stride), pos.dx, pos.dy, p, e.tilt, t];
    } else {
      if (_pts.length >= Stroke.stride) {
        final lx = _pts[_pts.length - Stroke.stride];
        final ly = _pts[_pts.length - Stroke.stride + 1];
        if ((Offset(lx, ly) - pos).distance < 0.25 * _toPage) return;
      }
      _pts.addAll([pos.dx, pos.dy, p, e.tilt, t]);
    }
    _publishLive();
  }

  void _publishLive() {
    final preset = _preset!;
    _live.value = Stroke(
      id: _live.value?.id ?? newId(),
      type: preset.type,
      color: preset.color,
      width: preset.width,
      opacity: preset.opacity,
      pts: List<double>.from(_pts),
      st: _st,
    );
  }

  // ---------------------------------------------------------------------------
  // Forme automatiche: tieni ferma la penna a fine tratto

  void _armHold() {
    _holdTimer?.cancel();
    if (!ctl.shapeRecognition) return;
    _holdTimer = Timer(const Duration(milliseconds: 650), _snapShape);
  }

  void _snapShape() {
    if (_mode != _Mode.ink || _shapeLocked) return;
    final n = _pts.length ~/ Stroke.stride;
    if (n < 6) return;
    final offs = [
      for (var i = 0; i < n; i++)
        Offset(_pts[i * Stroke.stride], _pts[i * Stroke.stride + 1])
    ];
    final shape = ShapeRecognizer.recognize(offs);
    if (shape == null) return;
    double pSum = 0;
    for (var i = 0; i < n; i++) {
      pSum += _pts[i * Stroke.stride + 2];
    }
    final p = (pSum / n).clamp(0.3, 0.8);
    final out = <double>[];
    for (var i = 0; i < shape.length; i++) {
      out.addAll([shape[i].dx, shape[i].dy, p, 0, i * 4.0]);
    }
    _pts = out;
    _shapeLocked = true;
    _publishLive();
  }

  // ---------------------------------------------------------------------------
  // Gomma

  double get _eraserRadius => (ctl.eraserSize / 2) * _pxToPage;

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
          continue;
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
  // Lazo

  double get _handleR => 16 * _pxToPage;

  void _lassoStart(Offset pos) {
    final b = _selBounds;
    if (b != null) {
      if ((pos - b.bottomRight).distance <= _handleR * 1.6) {
        _mode = _Mode.scale;
      } else if (b.inflate(_handleR * 0.5).contains(pos)) {
        _mode = _Mode.move;
      }
      if (_mode == _Mode.scale || _mode == _Mode.move) {
        _dragStart = pos;
        _dragBase = ctl.snap(page);
        _dragBounds = b;
        return;
      }
    }
    _clearSelection();
    _mode = _Mode.lasso;
    _lasso.value = [pos];
  }

  void _lassoEnd() {
    final poly = _lasso.value;
    _lasso.value = const [];
    if (poly.length < 3) {
      _clearSelection();
      return;
    }
    final selS = <String>{};
    for (final s in page.strokes) {
      var inside = 0;
      for (var i = 0; i < s.length; i++) {
        if (_inPoly(Offset(s.x(i), s.y(i)), poly)) inside++;
      }
      if (s.length > 0 && inside / s.length >= 0.5) selS.add(s.id);
    }
    final selI = <String>{};
    for (final it in page.items) {
      if (_inPoly(Offset(it.x + it.w / 2, it.y + it.h / 2), poly)) selI.add(it.id);
    }
    setState(() {
      _selStrokes = selS;
      _selItems = selI;
      _selBounds = _computeBounds();
    });
  }

  Rect? _computeBounds() {
    Rect? r;
    for (final s in page.strokes) {
      if (!_selStrokes.contains(s.id)) continue;
      final b = s.bounds();
      final rect = Rect.fromLTRB(b[0], b[1], b[2], b[3]);
      r = r == null ? rect : r.expandToInclude(rect);
    }
    for (final it in page.items) {
      if (!_selItems.contains(it.id)) continue;
      final rect = Rect.fromLTWH(it.x, it.y, it.w, it.h);
      r = r == null ? rect : r.expandToInclude(rect);
    }
    return r;
  }

  void _clearSelection() {
    if (_selBounds == null && _selStrokes.isEmpty && _selItems.isEmpty) return;
    setState(() {
      _selStrokes = {};
      _selItems = {};
      _selBounds = null;
    });
  }

  static bool _inPoly(Offset p, List<Offset> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) &&
          p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  void _dragUpdate(Offset pos) {
    final base = _dragBase!, b0 = _dragBounds!, start = _dragStart!;
    Offset Function(Offset) f;
    double ws = 1;
    if (_mode == _Mode.move) {
      final d = pos - start;
      f = (o) => o + d;
    } else {
      final w0 = math.max(1.0, b0.width), h0 = math.max(1.0, b0.height);
      final sc = math
          .max((pos.dx - b0.left) / w0, (pos.dy - b0.top) / h0)
          .clamp(0.1, 10.0);
      ws = sc;
      f = (o) => b0.topLeft + (o - b0.topLeft) * sc;
    }
    page.strokes = [
      for (final s in base.strokes)
        _selStrokes.contains(s.id) ? _transformStroke(s, f, ws) : s
    ];
    page.items = [
      for (final it in base.items)
        _selItems.contains(it.id) ? _transformItem(it, f, ws) : it.copyWith()
    ];
    ctl.preview(page);
    setState(() => _selBounds = _computeBounds());
  }

  void _dragEnd() {
    final base = _dragBase;
    if (base != null) ctl.commit(page, base);
    _dragBase = null;
    setState(() => _selBounds = _computeBounds());
  }

  static Stroke _transformStroke(
      Stroke s, Offset Function(Offset) f, double widthScale) {
    final pts = List<double>.from(s.pts);
    for (var i = 0; i < s.length; i++) {
      final o = f(Offset(pts[i * Stroke.stride], pts[i * Stroke.stride + 1]));
      pts[i * Stroke.stride] = o.dx;
      pts[i * Stroke.stride + 1] = o.dy;
    }
    return Stroke(
      id: s.id,
      type: s.type,
      color: s.color,
      width: s.width * widthScale,
      opacity: s.opacity,
      pts: pts,
      st: s.st,
    );
  }

  static PageItem _transformItem(
      PageItem it, Offset Function(Offset) f, double scale) {
    final tl = f(Offset(it.x, it.y));
    return it.copyWith()
      ..x = tl.dx
      ..y = tl.dy
      ..w = it.w * scale
      ..h = it.h * scale
      ..fontSize = it.fontSize * scale;
  }

  void _deleteSelection() {
    final before = ctl.snap(page);
    page.strokes =
        page.strokes.where((s) => !_selStrokes.contains(s.id)).toList();
    page.items = page.items.where((i) => !_selItems.contains(i.id)).toList();
    ctl.commit(page, before);
    _clearSelection();
  }

  void _duplicateSelection() {
    final before = ctl.snap(page);
    final d = Offset(16 * _pxToPage, 16 * _pxToPage);
    final newS = <String>{}, newI = <String>{};
    final addS = <Stroke>[];
    for (final s in page.strokes) {
      if (!_selStrokes.contains(s.id)) continue;
      final moved = _transformStroke(s, (o) => o + d, 1);
      final copy = moved.copyWithPoints(moved.pts, newId());
      newS.add(copy.id);
      addS.add(copy);
    }
    final addI = <PageItem>[];
    for (final it in page.items) {
      if (!_selItems.contains(it.id)) continue;
      final c = it.copyWith(id: newId())
        ..x = it.x + d.dx
        ..y = it.y + d.dy;
      newI.add(c.id);
      addI.add(c);
    }
    page.strokes = [...page.strokes, ...addS];
    page.items = [...page.items, ...addI];
    ctl.commit(page, before);
    setState(() {
      _selStrokes = newS;
      _selItems = newI;
      _selBounds = _computeBounds();
    });
  }

  Future<void> _recolorSelection() async {
    final c = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Colore della selezione'),
        content: SizedBox(
          width: 360,
          child: ColorChooser(
            selected: 0,
            recent: ctl.recentColors,
            initialCategory: 2,
            onSelected: (v) => Navigator.pop(ctx, v),
          ),
        ),
      ),
    );
    if (c == null) return;
    final before = ctl.snap(page);
    page.strokes = [
      for (final s in page.strokes)
        _selStrokes.contains(s.id)
            ? Stroke(
                id: s.id,
                type: s.type,
                color: c,
                width: s.width,
                opacity: s.opacity,
                pts: s.pts,
                st: s.st)
            : s
    ];
    page.items = [
      for (final it in page.items)
        _selItems.contains(it.id) && it.kind == 'text'
            ? (it.copyWith()..color = c)
            : it
    ];
    ctl.commit(page, before);
  }

  // ---------------------------------------------------------------------------
  // Testo

  // Testo scritto direttamente sul foglio

  PageItem? _editing;
  PageSnap? _editBefore;
  final TextEditingController _textCtl = TextEditingController();
  final FocusNode _textFocus = FocusNode();
  final GlobalKey _editorKey = GlobalKey();

  static const double _flowMargin = 56;

  void _textTap(Offset pos) {
    if (_editing != null) {
      _commitInline();
      return;
    }
    if (ctl.textFlowMode) {
      // Come in Word: un unico testo che parte dall'inizio del foglio.
      final body = page.items.where((i) => i.kind == 'text' && i.id.startsWith('body_')).firstOrNull;
      _startInline(
        body,
        body == null ? const Offset(_flowMargin, 64) : Offset(body.x, body.y),
        flow: true,
      );
      return;
    }
    PageItem? hit;
    for (final it in page.items.reversed) {
      if (it.kind == 'text' &&
          Rect.fromLTWH(it.x, it.y, it.w, it.h).inflate(4).contains(pos)) {
        hit = it;
        break;
      }
    }
    _startInline(hit, pos);
  }

  void _startInline(PageItem? existing, Offset pos, {bool flow = false}) {
    _editBefore = ctl.snap(page);
    final w = flow
        ? page.w - 2 * _flowMargin
        : math.max(120.0, math.min(page.w - pos.dx - 16, 420.0));
    final item = existing?.copyWith() ??
        PageItem(
          id: flow ? 'body_${newId()}' : newId(),
          kind: 'text',
          x: pos.dx,
          y: pos.dy - (flow ? 0 : ctl.textSize * 0.6),
          w: w,
          h: ctl.textSize * 1.4,
          fontSize: ctl.textSize,
          color: ctl.textColor,
        );
    if (existing != null) {
      page.items = page.items.where((i) => i.id != existing.id).toList();
      ctl.preview(page);
    }
    _textCtl.text = item.text;
    _textCtl.selection = TextSelection.collapsed(offset: item.text.length);
    setState(() => _editing = item);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _textFocus.requestFocus();
    });
  }

  void _commitInline() {
    final it = _editing;
    final before = _editBefore;
    if (it == null || before == null) return;
    final text = _textCtl.text;
    _editing = null;
    _editBefore = null;
    if (text.trim().isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: TextStyle(fontSize: it.fontSize)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: it.w);
      it
        ..text = text
        ..h = tp.height + 4;
      page.items = [...page.items, it];
    }
    final changed = text != (before.items.where((i) => i.id == it.id).firstOrNull?.text ?? '');
    if (changed) {
      ctl.commit(page, before);
    } else {
      page.items = before.items.map((i) => i.copyWith()).toList();
      ctl.preview(page);
    }
    if (mounted) setState(() {});
  }

  Widget _inlineEditor(double k) {
    final it = _editing!;
    final cs = Theme.of(context).colorScheme;
    const colors = [0xFF111111, 0xFF1F3A8A, 0xFFD62828, 0xFF1E8C3A, 0xFF6F2DBD, 0xFFB08D57];
    return Positioned(
      left: it.x * k,
      top: it.y * k,
      width: it.w * k,
      child: Column(
        key: _editorKey,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _textCtl,
            focusNode: _textFocus,
            maxLines: null,
            keyboardType: TextInputType.multiline,
            cursorColor: Color(it.color),
            style: TextStyle(
                fontSize: it.fontSize * k, color: Color(it.color), height: 1.25),
            decoration: InputDecoration(
              isCollapsed: true,
              filled: false,
              contentPadding: EdgeInsets.zero,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: ctl.textFlowMode ? 'Scrivi…' : 'Testo',
              hintStyle: TextStyle(
                  fontSize: it.fontSize * k, color: Color(it.color).withOpacity(0.3)),
            ),
            onTapOutside: (_) {},
          ),
          const SizedBox(height: 6),
          Transform.scale(
            scale: 1 / widget.zoom,
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 6,
              color: cs.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(22),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Più piccolo',
                      icon: const Icon(Icons.text_decrease_rounded, size: 20),
                      onPressed: () => setState(() {
                        it.fontSize = math.max(6, it.fontSize - 2);
                        ctl.textSize = it.fontSize;
                        ctl.settingsChanged();
                      }),
                    ),
                    IconButton(
                      tooltip: 'Più grande',
                      icon: const Icon(Icons.text_increase_rounded, size: 20),
                      onPressed: () => setState(() {
                        it.fontSize = math.min(72, it.fontSize + 2);
                        ctl.textSize = it.fontSize;
                        ctl.settingsChanged();
                      }),
                    ),
                    for (final c in colors)
                      GestureDetector(
                        onTap: () => setState(() {
                          it.color = c;
                          ctl.textColor = c;
                          ctl.settingsChanged();
                        }),
                        child: Container(
                          width: 22,
                          height: 22,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          decoration: BoxDecoration(
                            color: Color(c),
                            shape: BoxShape.circle,
                            border: Border.all(
                                color: it.color == c ? cs.primary : Colors.transparent, width: 2.5),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Elimina',
                      icon: const Icon(Icons.delete_outline_rounded, size: 20),
                      onPressed: () {
                        _textCtl.clear();
                        _commitInline();
                      },
                    ),
                    IconButton(
                      tooltip: 'Fatto',
                      icon: Icon(Icons.check_rounded, size: 22, color: cs.primary),
                      onPressed: _commitInline,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final h = widget.displayWidth * page.h / page.w;
    final dpr = MediaQuery.of(context).devicePixelRatio;
    final wantPx =
        PdfPageCache.bucketFor(widget.displayWidth * dpr * widget.zoom);
    if (page.isPdf && widget.visible) {
      widget.media.pdf(page.src).request(page.pdfIndex, wantPx);
    }
    final k = widget.displayWidth / page.w;
    final sel = _selBounds;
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
            DrawRecognizer:
                GestureRecognizerFactoryWithHandlers<DrawRecognizer>(
              () => DrawRecognizer(),
              (r) {
                r
                  ..allow = _allow
                  ..palmGuard = (() => !ctl.fingerDraw)
                  ..onStart = _onStart
                  ..onUpdate = _onUpdate
                  ..onEnd = _onEnd
                  ..onTap = _onTap
                  ..onCancel = _onCancel;
              },
            ),
          },
          child: Stack(
            clipBehavior: Clip.none,
            fit: StackFit.expand,
            children: [
              RepaintBoundary(
                child: CustomPaint(
                  painter: PagePainter(
                    page: page,
                    version: ctl.versionOf(page.id),
                    visible: widget.visible,
                    media: widget.media,
                    wantPx: wantPx,
                    playback: ctl.playback,
                  ),
                ),
              ),
              CustomPaint(
                painter: _LivePainter(
                  live: _live,
                  cursor: _eraserCursor,
                  lasso: _lasso,
                  redact: _redact,
                  page: page,
                  eraserRadiusPx: ctl.eraserSize / 2 / widget.zoom,
                  selection: sel,
                  handleR: 16 / widget.zoom,
                ),
              ),
              for (final it in page.items)
                if (it.kind == 'video' || it.kind == 'audio')
                  Positioned(
                    left: it.x * k,
                    top: it.y * k,
                    width: it.w * k,
                    height: it.h * k,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => widget.onOpenItem(page, it),
                    ),
                  ),
              if (_editing != null) _inlineEditor(k),
              if (sel != null)
                Positioned(
                  left: (sel.left * k)
                      .clamp(0.0, math.max(0.0, widget.displayWidth - 200)),
                  top: math.max(0.0, sel.top * k - 52 / widget.zoom),
                  child: Transform.scale(
                    scale: 1 / widget.zoom,
                    alignment: Alignment.topLeft,
                    child: Material(
                      elevation: 4,
                      borderRadius: BorderRadius.circular(24),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                              tooltip: 'Elimina',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: _deleteSelection),
                          IconButton(
                              tooltip: 'Duplica',
                              icon: const Icon(Icons.copy_all_outlined),
                              onPressed: _duplicateSelection),
                          IconButton(
                              tooltip: 'Colore',
                              icon: const Icon(Icons.palette_outlined),
                              onPressed: _recolorSelection),
                          IconButton(
                              tooltip: 'Deseleziona',
                              icon: const Icon(Icons.close),
                              onPressed: _clearSelection),
                        ],
                      ),
                    ),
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
  void Function(Offset local)? onTap;

  static int _activeStylus = 0;
  int? _drawingPointer;
  final Set<int> _ignored = {};
  bool _isStylus = false;
  Offset? _downLocal;
  double _moved = 0;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (allow?.call(event) ?? false) return true;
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
    _downLocal = event.localPosition;
    _moved = 0;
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
      final d = _downLocal;
      if (d != null) {
        _moved = math.max(_moved, (event.localPosition - d).distance);
      }
      onUpdate?.call(event);
    } else if (event is PointerUpEvent) {
      onUpdate?.call(event);
      final tap = _moved < 10 ? _downLocal : null;
      _finish();
      onEnd?.call();
      if (tap != null) onTap?.call(tap);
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

class PagePainter extends CustomPainter {
  PagePainter({
    required this.page,
    required this.version,
    required this.visible,
    required this.media,
    required this.wantPx,
    this.playback,
  }) : super(repaint: playback == null ? media : Listenable.merge([media, playback]));

  final PageModel page;
  final int version;
  final bool visible;
  final MediaCache media;
  final int wantPx;
  final ValueNotifier<PlaybackState?>? playback;

  @override
  void paint(Canvas canvas, Size size) {
    paintPage(canvas, size, page, media, wantPx,
        visible: visible, playback: playback?.value);
  }

  /// Disegna una pagina intera; usato anche per le miniature.
  static void paintPage(
      Canvas canvas, Size size, PageModel page, MediaCache media, int wantPx,
      {bool visible = true, PlaybackState? playback}) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / page.w);
    final pageRect = Rect.fromLTWH(0, 0, page.w, page.h);
    canvas.drawRect(
        pageRect, Paint()..color = Color(page.isPdf ? 0xFFFFFFFF : page.paper));
    if (!visible) {
      canvas.restore();
      return;
    }
    if (page.isPdf) {
      final img = media.pdf(page.src).best(page.pdfIndex, wantPx);
      if (img != null) {
        canvas.drawImageRect(
          img,
          Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
          pageRect,
          Paint()..filterQuality = FilterQuality.medium,
        );
      }
    } else {
      TemplatePainter.paint(
          canvas, page.template, page.paper, page.w, page.h, page.date);
    }
    for (final it in page.items) {
      _paintItem(canvas, it, media);
    }
    for (final st in page.strokes) {
      if (playback != null && playback.isFuture(st.st)) {
        // Durante l'ascolto, i tratti non ancora "scritti" appaiono sbiaditi.
        final b = st.bounds();
        canvas.saveLayer(Rect.fromLTRB(b[0], b[1], b[2], b[3]),
            Paint()..color = const Color(0x2E000000));
        InkRenderer.paintStroke(canvas, st);
        canvas.restore();
      } else {
        InkRenderer.paintStroke(canvas, st);
      }
    }
    canvas.restore();
  }

  static void _paintItem(Canvas canvas, PageItem it, MediaCache media) {
    final r = Rect.fromLTWH(it.x, it.y, it.w, it.h);
    switch (it.kind) {
      case 'text':
        final tp = TextPainter(
          text: TextSpan(
              text: it.text,
              style: TextStyle(fontSize: it.fontSize, color: Color(it.color))),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(10, it.w));
        tp.paint(canvas, Offset(it.x, it.y));
        break;
      case 'redact':
        canvas.drawRect(r, Paint()..color = const Color(0xFF000000));
        break;
      case 'textedit':
        canvas.drawRect(r, Paint()..color = const Color(0xFFFFFFFF));
        final tp2 = TextPainter(
          text: TextSpan(
              text: it.text,
              style: TextStyle(fontSize: it.fontSize, color: Color(it.color), height: 1.0)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp2.paint(canvas, Offset(it.x + 1, it.y + (it.h - tp2.height) / 2));
        break;
      case 'image':
        final img = media.image(it.file);
        if (img == null) {
          canvas.drawRect(r, Paint()..color = const Color(0x22000000));
        } else {
          canvas.drawImageRect(
            img,
            Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
            r,
            Paint()..filterQuality = FilterQuality.medium,
          );
        }
        break;
      case 'video':
        final rr = RRect.fromRectAndRadius(r, const Radius.circular(8));
        canvas.drawRRect(rr, Paint()..color = const Color(0xFF1F2328));
        _playBadge(canvas, r.center, math.min(r.width, r.height) * 0.18);
        final tp = TextPainter(
          text: TextSpan(
              text: 'Video',
              style: TextStyle(
                  fontSize: math.max(8, r.height * 0.08),
                  color: Colors.white70)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(r.left + 8, r.bottom - tp.height - 6));
        break;
      case 'audio':
        final rr = RRect.fromRectAndRadius(r, Radius.circular(r.height / 2));
        canvas.drawRRect(rr, Paint()..color = const Color(0xFFFFE9B0));
        canvas.drawRRect(
            rr,
            Paint()
              ..color = const Color(0xFFE0A800)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1);
        _playBadge(canvas, Offset(r.left + r.height / 2, r.center.dy),
            r.height * 0.32,
            color: const Color(0xFFE0A800));
        final secs = (it.duration / 1000).round();
        final tp = TextPainter(
          text: TextSpan(
            text:
                'Nota vocale  ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}',
            style: TextStyle(
                fontSize: r.height * 0.36, color: const Color(0xFF5A4300)),
          ),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(10, r.width - r.height));
        tp.paint(
            canvas, Offset(r.left + r.height, r.center.dy - tp.height / 2));
        break;
    }
  }

  static void _playBadge(Canvas canvas, Offset c, double rad,
      {Color color = const Color(0xCCFFFFFF)}) {
    canvas.drawCircle(c, rad, Paint()..color = color);
    final tri = Path()
      ..moveTo(c.dx - rad * 0.35, c.dy - rad * 0.5)
      ..lineTo(c.dx + rad * 0.55, c.dy)
      ..lineTo(c.dx - rad * 0.35, c.dy + rad * 0.5)
      ..close();
    canvas.drawPath(tri, Paint()..color = const Color(0xFF1F2328));
  }

  @override
  bool shouldRepaint(covariant PagePainter old) =>
      old.page != page ||
      old.version != version ||
      old.visible != visible ||
      old.wantPx != wantPx;
}

class _LivePainter extends CustomPainter {
  _LivePainter({
    required this.live,
    required this.cursor,
    required this.lasso,
    required this.redact,
    required this.page,
    required this.eraserRadiusPx,
    required this.selection,
    required this.handleR,
  }) : super(repaint: Listenable.merge([live, cursor, lasso, redact]));

  final ValueNotifier<Rect?> redact;

  final ValueNotifier<Stroke?> live;
  final ValueNotifier<Offset?> cursor;
  final ValueNotifier<List<Offset>> lasso;
  final PageModel page;
  final double eraserRadiusPx;
  final Rect? selection;
  final double handleR;

  static const Color _accent = Color(0xFF233D9C);

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / page.w;
    final s = live.value;
    if (s != null) {
      canvas.save();
      canvas.clipRect(Offset.zero & size);
      canvas.scale(k);
      InkRenderer.paintStroke(canvas, s);
      canvas.restore();
    }
    final l = lasso.value;
    if (l.length > 1) {
      final path = Path()..moveTo(l[0].dx * k, l[0].dy * k);
      for (final p in l.skip(1)) {
        path.lineTo(p.dx * k, p.dy * k);
      }
      _dashed(canvas, path);
    }
    final rd = redact.value;
    if (rd != null) {
      canvas.drawRect(
          Rect.fromLTRB(rd.left * k, rd.top * k, rd.right * k, rd.bottom * k),
          Paint()..color = const Color(0xAA000000));
    }
    final sel = selection;
    if (sel != null) {
      final r = Rect.fromLTRB(
          sel.left * k, sel.top * k, sel.right * k, sel.bottom * k);
      canvas.drawRect(r, Paint()..color = const Color(0x14233D9C));
      _dashed(canvas, Path()..addRect(r));
      canvas.drawCircle(r.bottomRight, handleR, Paint()..color = _accent);
      canvas.drawCircle(
          r.bottomRight, handleR * 0.45, Paint()..color = Colors.white);
    }
    final c = cursor.value;
    if (c != null) {
      canvas.drawCircle(
          c, eraserRadiusPx, Paint()..color = Colors.white.withOpacity(0.5));
      canvas.drawCircle(
          c,
          eraserRadiusPx,
          Paint()
            ..color = Colors.black54
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1);
    }
  }

  static void _dashed(Canvas canvas, Path path) {
    final paint = Paint()
      ..color = _accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, math.min(d + 6, m.length)), paint);
        d += 10;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LivePainter old) =>
      old.page != page ||
      old.eraserRadiusPx != eraserRadiusPx ||
      old.selection != selection ||
      old.handleR != handleR;
}

/// Disegna i modelli di pagina sullo schermo.
class TemplatePainter {
  static void paint(Canvas canvas, PageTemplate t, int paper, double w,
      double h, [int date = 0]) {
    drawTemplate(CanvasSink(canvas), t, paper, w, h, date);
  }
}
