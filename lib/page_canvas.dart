import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'editor_controller.dart';
import 'ink_renderer.dart';
import 'media_cache.dart';
import 'models.dart';
import 'layers.dart';
import 'pdf_cache.dart';
import 'extras.dart';
import 'dart:ui' as ui;
import 'paths.dart';
import 'equations.dart';
import 'office_extras.dart' show WordHelp, ocrWordAt, rowsToSheet;
import 'folio_plus.dart' show FolioLink, FolioOpen;
import 'more_features.dart' show PenSettings;
import 'more_features2.dart' show HandTable;
import 'study_hospital.dart' show Deadlines;
import 'sheet_model.dart' show Workbook;
import 'storage.dart';
import 'io.dart';
import 'shapes.dart';
import 'smart_ink.dart';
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
    this.onLongPress,
    this.splitDrag = false,
  });

  /// Schermo diviso: la selezione si può trascinare nell'altro quaderno.
  final bool splitDrag;

  final PageModel page;
  final EditorController controller;
  final double displayWidth;
  final bool visible;
  final double zoom;
  final MediaCache media;
  final void Function(PageModel page, PageItem item) onOpenItem;

  /// Dito fermo a lungo su una pagina PDF mentre il dito scrive (es. iPhone).
  final VoidCallback? onLongPress;

  @override
  State<PageCanvas> createState() => _PageCanvasState();
}

enum _Mode { none, ink, erase, lasso, move, scale, text, pdfText, redact, laser, tape, dict }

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
  Timer? _lpTimer;
  Offset? _lpStart;
  bool _lpFired = false;
  Offset? _holdAnchor;
  bool _shapeLocked = false;

  // Laser, nastro, righello, gesti
  final ValueNotifier<List<(Offset, int)>> _laser = ValueNotifier(const []);
  Timer? _laserTimer;
  final ValueNotifier<PageItem?> _tapeLive = ValueNotifier(null);
  Offset? _tapeStart;
  int? _rulerEdge;
  Tool? _returnTool;
  Offset? _lastFeel;
  int _lastFeelT = 0;

  // Video, foto e note vocali da spostare o ridimensionare
  String? _mediaEdit;
  PageSnap? _mediaBefore;
  double _lastScale = 1;
  bool _dictating = false;
  String _dictBase = '';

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
    _laser.dispose();
    _laserTimer?.cancel();
    _tapeLive.dispose();
    _redact.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Input

  final _selBarKey = GlobalKey();

  /// I tocchi sulla barra della selezione (elimina, colore, raddrizza…) vanno ai pulsanti.
  bool _onSelBar(PointerDownEvent e) {
    final bar = _selBarKey.currentContext?.findRenderObject() as RenderBox?;
    if (bar == null || !bar.hasSize || !bar.attached) return false;
    final l = bar.globalToLocal(e.position);
    return (Offset.zero & bar.size).inflate(4).contains(l);
  }

  bool _allow(PointerDownEvent e) {
    if (ctl.tool == Tool.hand) return false;
    if (_onSelBar(e)) return false;
    final me = _mediaEdit;
    if (me != null) {
      final it = page.items.where((i) => i.id == me).firstOrNull;
      final box = context.findRenderObject() as RenderBox?;
      if (it != null && box != null) {
        final local = box.globalToLocal(e.position);
        final k = widget.displayWidth / page.w;
        final r = Rect.fromLTWH(it.x * k, it.y * k, it.w * k, it.h * k).inflate(40 / widget.zoom);
        if (r.contains(local)) return false;
      }
    }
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
          ctl.tool == Tool.laser ||
          ctl.tool == Tool.tape ||
          ctl.tool == Tool.text ||
          ctl.tool == Tool.pdfText ||
          ctl.tool == Tool.dict ||
          ctl.tool == Tool.speak ||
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
    final g = PenSettings.gamma;
    return g == 1.0 ? v.clamp(0.0, 1.0) : math.pow(v.clamp(0.0, 1.0), g).toDouble();
  }

  Offset _pagePos(Offset local) => local * _toPage;

  void _onStart(PointerDownEvent e) {
    _lpFired = false; // nuovo tocco: la pressione lunga precedente è finita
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
    if (ctl.tool == Tool.dict || ctl.tool == Tool.speak) {
      _mode = _Mode.dict;
      return;
    }
    if (ctl.tool == Tool.laser) {
      _mode = _Mode.laser;
      _addLaser(pos);
      return;
    }
    if (ctl.tool == Tool.tape) {
      _mode = _Mode.tape;
      _tapeStart = pos;
      return;
    }
    if (ctl.tool == Tool.redact) {
      _mode = _Mode.redact;
      _redactStart = pos;
      _redact.value = Rect.fromPoints(pos, pos);
      return;
    }
    _mode = _Mode.ink;
    _rulerEdge = ctl.ruler.value?.edgeNear(e.position);
    _preset = ctl.activePreset.copy();
    _t0 = e.timeStamp.inMilliseconds;
    _st = DateTime.now().millisecondsSinceEpoch;
    _pts = [];
    _live.value = null;
    _shapeLocked = false;
    _holdAnchor = e.localPosition;
    _lastFeel = e.localPosition;
    _lastFeelT = e.timeStamp.inMicroseconds;
    PaperFeel.strokeStart();
    _addPoint(e);
    _armHold();
    _lpFired = false;
    _lpTimer?.cancel();
    if (e.kind == PointerDeviceKind.touch && page.isPdf && widget.onLongPress != null) {
      _lpStart = e.localPosition;
      _lpTimer = Timer(const Duration(milliseconds: 600), () {
        if (!mounted || _mode != _Mode.ink) return;
        // il dito non si è mosso: non è un tratto, è una pressione lunga
        _holdTimer?.cancel();
        _mode = _Mode.none;
        _live.value = null;
        _pts = [];
        _lpFired = true;
        widget.onLongPress!();
      });
    }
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
        final lf = _lastFeel;
        if (lf != null) {
          final d = (e.localPosition - lf).distance * widget.zoom;
          final dt = (e.timeStamp.inMicroseconds - _lastFeelT) / 1000;
          PaperFeel.strokeMove(d, dt > 0 ? d / dt : 0);
        }
        _lastFeel = e.localPosition;
        _lastFeelT = e.timeStamp.inMicroseconds;
        final ls = _lpStart;
        if (_lpTimer != null && ls != null && (e.localPosition - ls).distance * widget.zoom > 8) {
          _lpTimer!.cancel();
          _lpTimer = null;
        }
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
      case _Mode.laser:
        _addLaser(pos);
        break;
      case _Mode.tape:
        final a = _tapeStart!;
        _tapeLive.value = _tapeItem(a, pos);
        break;
      default:
        break;
    }
  }

  PageItem _tapeItem(Offset a, Offset b) {
    // il nastro si allinea in orizzontale o in verticale se ci sei vicino
    var d = b - a;
    final ang = d.direction;
    for (final t in [0.0, math.pi / 2, math.pi, -math.pi / 2, -math.pi]) {
      if ((ang - t).abs() < 0.07) {
        d = Offset.fromDirection(t, d.distance);
        break;
      }
    }
    return PageItem(
        id: newId(), kind: 'tape', x: a.dx, y: a.dy, w: d.dx, h: d.dy,
        fontSize: 22, color: ctl.tapeColor, text: ctl.tapePattern, duration: 1);
  }

  void _addLaser(Offset p) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _laser.value = [..._laser.value.where((e) => now - e.$2 < 900), (p, now)];
    _laserTimer ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
      final n = DateTime.now().millisecondsSinceEpoch;
      final left = _laser.value.where((e) => n - e.$2 < 900).toList();
      _laser.value = left;
      if (left.isEmpty) {
        _laserTimer?.cancel();
        _laserTimer = null;
      }
    });
  }

  Future<void> _toggleDictation() async {
    if (_dictating) {
      await Dictation.stop();
      if (mounted) setState(() => _dictating = false);
      return;
    }
    _dictBase = _textCtl.text;
    final ok = await Dictation.start((words, done) {
      if (!mounted || _editing == null) return;
      final sep = _dictBase.isEmpty || _dictBase.endsWith('\n') || _dictBase.endsWith(' ') ? '' : ' ';
      _textCtl.text = '$_dictBase$sep$words';
      _textCtl.selection = TextSelection.collapsed(offset: _textCtl.text.length);
      if (done) {
        _dictBase = _textCtl.text;
        setState(() => _dictating = false);
      }
    });
    if (!mounted) return;
    if (!ok) {
      _snack('Dettatura non disponibile su questo dispositivo');
      return;
    }
    setState(() => _dictating = true);
  }

  bool _toggleCheckAt(Offset pos) {
    for (final it in page.items.reversed) {
      if (it.kind == 'check' && it.rect.inflate(4).contains(pos)) {
        ctl.updateItem(page, it.copyWith()..duration = it.duration == 1 ? 0 : 1);
        return true;
      }
    }
    return false;
  }

  void _toggleTapeAt(Offset pos) {
    for (final it in page.items.reversed) {
      if (it.kind == 'tape' && it.rect.contains(pos)) {
        ctl.updateItem(page, it.copyWith()..duration = it.duration == 1 ? 0 : 1);
        return;
      }
    }
  }

  /// Gesto: scarabocchio sopra la scrittura = cancella quello che copre.
  bool _scribbleErase(Stroke sc) {
    final b = sc.bounds();
    final area = Rect.fromLTRB(b[0], b[1], b[2], b[3]).inflate(4);
    final gone = <String>{};
    for (final s in page.strokes) {
      if (s.length == 0) continue;
      var inside = 0;
      for (var i = 0; i < s.length; i++) {
        if (area.contains(Offset(s.x(i), s.y(i)))) inside++;
      }
      if (inside / s.length >= 0.6) gone.add(s.id);
    }
    final goneItems = <String>{
      for (final it in page.items)
        if (it.kind == 'text' && area.contains(it.rect.center) &&
            area.intersect(it.rect).width * area.intersect(it.rect).height >
                0.5 * it.w * it.h)
          it.id
    };
    if (gone.isEmpty && goneItems.isEmpty) return false;
    final before = ctl.snap(page);
    page.strokes = page.strokes.where((s) => !gone.contains(s.id)).toList();
    page.items = page.items.where((i) => !goneItems.contains(i.id)).toList();
    ctl.commit(page, before);
    return true;
  }

  /// La lavagna si allarga quando scrivi vicino al bordo.
  void _growBoard(Stroke s) {
    if (page.kind != 'board') return;
    final b = s.bounds();
    var changed = false;
    if (b[2] > page.w - 300) {
      page.w += 1200;
      changed = true;
    }
    if (b[3] > page.h - 300) {
      page.h += 1200;
      changed = true;
    }
    if (changed) ctl.pagesChanged();
  }

  void _onEnd() {
    _holdTimer?.cancel();
    _lpTimer?.cancel();
    _lpTimer = null;
    if (_mode == _Mode.ink) PaperFeel.strokeEnd();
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
        if (!_shapeLocked && _preset != null && _pts.isNotEmpty) _publishLive();
        final s = _live.value;
        if (s != null && s.length > 0) {
          final sb = s.bounds();
          final isTap = (sb[2] - sb[0]) < 4 && (sb[3] - sb[1]) < 4;
          final mn = !isTap
              ? null
              : page.items.where((i) => i.kind == 'mnote' && i.rect.inflate(6).contains(Offset(sb[0], sb[1]))).firstOrNull;
          if (isTap && page.items.any((i) => i.kind == 'check') && _toggleCheckAt(Offset(sb[0], sb[1]))) {
            _live.value = null;
          } else if (mn != null) {
            _live.value = null; // la apre _onTap
          } else if (ctl.penGestures &&
              !_shapeLocked &&
              _rulerEdge == null &&
              s.type != PenType.highlighter &&
              SmartInk.isScribble(s) &&
              _scribbleErase(s)) {
            _live.value = null;
          } else if (s.type == PenType.highlighter && ctl.highlighterSnap && page.isPdf) {
            _snapHighlight(s);
          } else {
            ctl.addStroke(page, s);
            _live.value = null;
            _growBoard(s);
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
      case _Mode.laser:
        break;
      case _Mode.tape:
        final t = _tapeLive.value;
        _tapeLive.value = null;
        if (t != null && Offset(t.w, t.h).distance > 12) {
          ctl.addItem(page, t);
        } else if (_tapeStart != null) {
          _toggleTapeAt(_tapeStart!);
        }
        _tapeStart = null;
        break;
      case _Mode.move:
      case _Mode.scale:
        _dragEnd();
        break;
      default:
        break;
    }
    if (_mode != _Mode.text && _mode != _Mode.pdfText && _mode != _Mode.dict) _mode = _Mode.none;
  }

  void _onTap(Offset local) {
    if (_lpFired) {
      _lpFired = false;
      return;
    }
    final pp = _pagePos(local);
    final mn = page.items.where((i) => i.kind == 'mnote' && i.rect.inflate(6).contains(pp)).firstOrNull;
    if (mn != null) {
      _mode = _Mode.none;
      widget.onOpenItem(page, mn);
      return;
    }
    if (_mode == _Mode.text) {
      _mode = _Mode.none;
      _textTap(_pagePos(local));
    } else if (_mode == _Mode.pdfText) {
      _mode = _Mode.none;
      _pdfTextTap(_pagePos(local));
    } else if (_mode == _Mode.dict) {
      _mode = _Mode.none;
      _dictTap(_pagePos(local));
    }
  }

  // ---------------------------------------------------------------------------
  // Dizionario: tocca una parola per tradurla

  Future<void> _dictTap(Offset pos) async {
    String? word, sentence;
    if (page.isPdf) {
      final lines = await widget.media.pdfLines(page.src, page.pdfIndex);
      for (final l in lines) {
        if (!l.bounds.inflate(3).contains(pos)) continue;
        for (final w in l.words) {
          if (w.bounds.inflate(2).contains(pos) && w.text.trim().isNotEmpty) {
            word = w.text;
            sentence = l.text;
            break;
          }
        }
        if (word != null) break;
      }
    }
    if (word == null) {
      final r = Rect.fromCenter(center: pos, width: 260, height: 70);
      final png = await SmartInk.renderRegion(page, widget.media, r, maxPx: 1200, pad: 0);
      if (png != null) {
        final rr = r.intersect(Rect.fromLTWH(0, 0, page.w, page.h));
        word = await ocrWordAt(png, Offset((pos.dx - rr.left) / rr.width, (pos.dy - rr.top) / rr.height));
      }
    }
    if (!mounted) return;
    if (word == null || word.trim().isEmpty) {
      _snack('Non trovo una parola qui: tocca il centro della parola');
      return;
    }
    if (ctl.tool == Tool.speak) {
      // pronuncia subito (tedesco austriaco), resta attivo per la parola successiva
      final w = word.replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
      _snack(w);
      await ReadAloud.speakGerman(w);
      return;
    }
    await WordHelp.show(context, word, sentence: sentence ?? '', notebookId: ctl.notebook.id, page: ctl.notebook.pages.indexOf(page));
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
    PaperFeel.strokeEnd();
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
    _tapeLive.value = null;
    _mode = _Mode.none;
  }

  Offset _inputLocal(PointerEvent e) {
    final r = ctl.ruler.value, edge = _rulerEdge;
    if (r == null || edge == null) return e.localPosition;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return e.localPosition;
    return box.globalToLocal(r.project(e.position, edge));
  }

  void _addPoint(PointerEvent e) {
    final pos = _pagePos(_inputLocal(e));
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
    _publishLive(predict: !straight && _rulerEdge == null);
  }

  void _publishLive({bool predict = false}) {
    final preset = _preset!;
    final pts = List<double>.from(_pts);
    if (predict && !_shapeLocked) {
      // Punto previsto: il tratto "anticipa" la penna e sembra più reattivo.
      const st = Stroke.stride;
      final n = pts.length ~/ st;
      if (n >= 3) {
        final x1 = pts[(n - 1) * st], y1 = pts[(n - 1) * st + 1], t1 = pts[(n - 1) * st + 4];
        final x0 = pts[(n - 3) * st], y0 = pts[(n - 3) * st + 1], t0 = pts[(n - 3) * st + 4];
        final dt = t1 - t0;
        if (dt > 0 && dt < 80) {
          final ahead = math.min(20.0, dt);
          var dx = (x1 - x0) / dt * ahead, dy = (y1 - y0) / dt * ahead;
          final lim = 18 * _toPage;
          final d = math.sqrt(dx * dx + dy * dy);
          if (d > lim) {
            dx *= lim / d;
            dy *= lim / d;
          }
          pts.addAll([x1 + dx, y1 + dy, pts[(n - 1) * st + 2], pts[(n - 1) * st + 3], t1 + ahead]);
        }
      }
    }
    _live.value = Stroke(
      id: _live.value?.id ?? newId(),
      type: preset.type,
      color: preset.color,
      width: preset.width,
      opacity: preset.opacity,
      pts: pts,
      st: _st,
    );
  }

  // ---------------------------------------------------------------------------
  // Forme automatiche: tieni ferma la penna a fine tratto

  void _armHold() {
    _holdTimer?.cancel();
    if (!ctl.shapeRecognition && !ctl.penGestures) return;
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
    if (ctl.penGestures && SmartInk.isClosedLoop(offs) && _circleSelect(offs)) return;
    if (!ctl.shapeRecognition) return;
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
      final skip = (ctl.eraserHighlighterOnly && s.type != PenType.highlighter) ||
          (ctl.eraserPenOnly && s.type == PenType.highlighter);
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

  /// Gesto: cerchia qualcosa e tieni ferma la penna = selezione col lazo.
  bool _circleSelect(List<Offset> poly) {
    final selS = <String>{};
    for (final s in page.strokes) {
      var inside = 0;
      for (var i = 0; i < s.length; i++) {
        if (SmartInk.inPoly(Offset(s.x(i), s.y(i)), poly)) inside++;
      }
      if (s.length > 0 && inside / s.length >= 0.6) selS.add(s.id);
    }
    final selI = <String>{
      for (final it in page.items)
        if (SmartInk.inPoly(it.rect.center, poly)) it.id
    };
    if (selS.isEmpty && selI.isEmpty) return false;
    _holdTimer?.cancel();
    _live.value = null;
    _pts = [];
    _mode = _Mode.none;
    _returnTool = ctl.tool;
    ctl.setTool(Tool.lasso);
    setState(() {
      _selStrokes = selS;
      _selItems = selI;
      _selBounds = _computeBounds();
    });
    return true;
  }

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
    if (_returnTool != null) {
      // Selezione nata dal gesto: toccando fuori si torna alla penna.
      _clearSelection();
      _mode = _Mode.none;
      return;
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
      if (_inPoly(it.rect.center, poly)) selI.add(it.id);
    }
    Rect polyBounds() {
      var r = Rect.fromPoints(poly.first, poly.first);
      for (final p in poly) {
        r = r.expandToInclude(Rect.fromPoints(p, p));
      }
      return r;
    }

    setState(() {
      _selStrokes = selS;
      _selItems = selI;
      // su un PDF si può cerchiare anche solo il testo stampato (es. una tabella)
      _selBounds = _computeBounds() ?? (page.isPdf ? polyBounds() : null);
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
      final rect = it.rect;
      r = r == null ? rect : r.expandToInclude(rect);
    }
    return r;
  }

  void _clearSelection() {
    final back = _returnTool;
    _returnTool = null;
    if (back != null && ctl.tool == Tool.lasso) ctl.setTool(back);
    if (_selBounds == null && _selStrokes.isEmpty && _selItems.isEmpty) return;
    setState(() {
      _selStrokes = {};
      _selItems = {};
      _selBounds = null;
    });
  }

  // ---------------------------------------------------------------------------
  // Scrittura → testo e matematica

  Future<void> _convertSelection() async {
    final strokes = page.strokes
        .where((s) => _selStrokes.contains(s.id) && s.type != PenType.highlighter)
        .toList();
    if (strokes.isEmpty) {
      _snack('Seleziona della scrittura a mano');
      return;
    }
    final text = await withProgress(
        context, 'Leggo la scrittura…', () => SmartInk.readHandwriting(strokes, page, widget.media));
    if (text == null || !mounted) return;
    if (text.trim().isEmpty) {
      _snack('Non sono riuscito a leggere la scrittura');
      return;
    }
    final res = await showTextResult(context,
        title: 'Scrittura convertita',
        text: text,
        note: 'Correggi se serve, poi scegli.',
        actions: {'below': 'Aggiungi sotto', 'replace': 'Sostituisci'});
    if (res == null || !mounted) return;
    final b = SmartInk.boundsOf(strokes);
    final lines = math.max(1, res.$2.split('\n').length);
    final fs = (b.height / lines * 0.62).clamp(9.0, 36.0);
    final w = math.max(b.width, 160.0).clamp(40.0, page.w - b.left - 8);
    final tp = TextPainter(
      text: TextSpan(text: res.$2, style: TextStyle(fontSize: fs)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: w);
    final replace = res.$1 == 'replace';
    final item = PageItem(
      id: newId(),
      kind: 'text',
      x: b.left,
      y: replace ? b.top : b.bottom + 8,
      w: w,
      h: tp.height + 4,
      text: res.$2,
      fontSize: fs,
      color: strokes.first.color,
    );
    final before = ctl.snap(page);
    if (replace) {
      final ids = strokes.map((s) => s.id).toSet();
      page.strokes = page.strokes.where((s) => !ids.contains(s.id)).toList();
    }
    page.items = [...page.items, item];
    ctl.commit(page, before);
    _clearSelection();
  }

  Future<void> _clipSelection() async {
    final b = _selBounds;
    if (b == null) return;
    final png = await SmartInk.renderRegion(page, widget.media, b, maxPx: 1800);
    if (png == null) return;
    final r = b.inflate(14).intersect(Rect.fromLTWH(0, 0, page.w, page.h));
    await ClipStore.save(png, r.width, r.height);
    _snack('Ritaglio pronto: in qualsiasi quaderno usa Inserisci → Incolla ritaglio');
    _clearSelection();
  }

  Future<void> _saveSticker() async {
    final b = _selBounds;
    if (b == null) return;
    final c = TextEditingController(text: 'Adesivo');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Salva come adesivo'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Nome')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Salva')),
        ],
      ),
    );
    if (name == null) return;
    await StickerStore.add(
      name.trim().isEmpty ? 'Adesivo' : name.trim(),
      page.strokes.where((s) => _selStrokes.contains(s.id)).toList(),
      page.items.where((i) => _selItems.contains(i.id) && (i.kind == 'text' || i.kind == 'tape')).toList(),
      b,
    );
    _snack('Salvato: lo trovi in Inserisci → Adesivi');
    _clearSelection();
  }

  Future<void> _linkSelection() async {
    final b = _selBounds;
    if (b == null) return;
    final pages = ctl.notebook.pages;
    final target = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, sc) => ListView(
          controller: sc,
          children: [
            const ListTile(title: Text('Collega a…'), subtitle: Text('Toccando il collegamento con il dito ci vai')),
            ListTile(
              leading: const Icon(Icons.link_rounded),
              title: const Text('Un altro file'),
              subtitle: const Text('Quaderno, Word, una cella di Excel o una diapositiva'),
              onTap: () => Navigator.pop(ctx, '@file'),
            ),
            const Divider(height: 1),
            for (var i = 0; i < pages.length; i++)
              if (pages[i].id != page.id)
                ListTile(
                  leading: Icon(pages[i].bookmark.isNotEmpty ? Icons.bookmark_rounded : Icons.description_outlined),
                  title: Text(pages[i].bookmark.isNotEmpty ? pages[i].bookmark : 'Pagina ${i + 1}'),
                  trailing: Text('${i + 1}'),
                  onTap: () => Navigator.pop(ctx, pages[i].id),
                ),
          ],
        ),
      ),
    );
    if (target == null) return;
    var t = target;
    if (t == '@file') {
      if (!mounted) return;
      final l = await FolioLink.pick(context, exclude: ctl.notebook.id);
      if (l == null) return;
      t = l.$1;
      _snack('Collegato a ${l.$2}');
    }
    ctl.addItem(
        page,
        PageItem(
            id: newId(), kind: 'link', x: b.left - 3, y: b.top - 3, w: b.width + 6, h: b.height + 6,
            text: t, color: t.startsWith('folio:') ? 0xFF0F8B8D : 0xFF2B5FD9));
    _clearSelection();
  }

  Future<void> _tableSelection() async {
    final strokes = page.strokes.where((s) => _selStrokes.contains(s.id)).toList();
    final rows = await withProgress(context, 'Leggo la tabella…', () => HandTable.read(strokes, page, widget.media));
    if (!mounted) return;
    if (rows == null || rows.isEmpty) {
      _snack('Non trovo una griglia: disegna linee orizzontali e verticali ben dritte attorno alle celle');
      return;
    }
    final nb = await Storage.instance.createOffice('sheet', 'Tabella da ${ctl.notebook.title}', Workbook([rowsToSheet(rows, 'Tabella')]).toJson(),
        folder: ctl.notebook.folder);
    _clearSelection();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Creato il foglio Excel con ${rows.length} righe'),
      action: SnackBarAction(label: 'Apri', onPressed: () => FolioOpen.open(context, nb.id)),
    ));
  }

  /// Tabella stampata nel PDF (zona cerchiata col lazo) → foglio Excel.
  /// Usa il testo del PDF; se è una scansione la legge l'AI.
  Future<void> _pdfTableSelection() async {
    final b = _selBounds;
    if (b == null) return;
    final rows = await withProgress(context, 'Leggo la tabella…', () async {
      final lines = await widget.media.pdfLines(page.src, page.pdfIndex);
      final words = <(String, Rect)>[
        for (final l in lines)
          for (final w in l.words)
            if (b.inflate(2).contains(w.bounds.center) && w.text.trim().isNotEmpty) (w.text.trim(), w.bounds)
      ];
      if (words.length >= 4) {
        words.sort((a, c) => a.$2.center.dy.compareTo(c.$2.center.dy));
        // righe: parole con centro verticale vicino
        final rowsW = <List<(String, Rect)>>[];
        for (final w in words) {
          if (rowsW.isNotEmpty && (rowsW.last.first.$2.center.dy - w.$2.center.dy).abs() < w.$2.height * 0.6) {
            rowsW.last.add(w);
          } else {
            rowsW.add([w]);
          }
        }
        // colonne: inizi delle celle (spazio grande tra parole) raggruppati su tutta la tabella
        final starts = <double>[];
        final cellsPerRow = <List<(double, String)>>[];
        for (final r in rowsW) {
          r.sort((a, c) => a.$2.left.compareTo(c.$2.left));
          final cells = <(double, String)>[];
          for (final w in r) {
            final gap = cells.isEmpty ? 1e9 : w.$2.left - _lastRight;
            if (cells.isEmpty || gap > math.max(7.0, w.$2.height * 0.9)) {
              cells.add((w.$2.left, w.$1));
            } else {
              cells[cells.length - 1] = (cells.last.$1, '${cells.last.$2} ${w.$1}');
            }
            _lastRight = w.$2.right;
          }
          cellsPerRow.add(cells);
          starts.addAll(cells.map((c) => c.$1));
        }
        starts.sort();
        final cols = <double>[];
        for (final x in starts) {
          if (cols.isEmpty || x - cols.last > 14) cols.add(x);
        }
        int colOf(double x) {
          var best = 0;
          for (var i = 0; i < cols.length; i++) {
            if ((cols[i] - x).abs() < (cols[best] - x).abs()) best = i;
          }
          return best;
        }

        return [
          for (final r in cellsPerRow)
            () {
              final row = List<String>.filled(cols.length, '');
              for (final c in r) {
                final k = colOf(c.$1);
                row[k] = row[k].isEmpty ? c.$2 : '${row[k]} ${c.$2}';
              }
              return row;
            }()
        ];
      }
      // PDF scansionato: legge l'AI dall'immagine
      final png = await SmartInk.renderRegion(page, widget.media, b, maxPx: 1800, pad: 4);
      if (png == null) return <List<String>>[];
      final out = await AiQuick.ask('Trascrivi tabelle da immagini, fedelmente.',
          'Trascrivi la tabella in JSON: una lista di righe, ogni riga una lista di celle (testo). Rispondi solo con il JSON.',
          png: png);
      final st = out.indexOf('['), en = out.lastIndexOf(']');
      if (st < 0 || en <= st) return <List<String>>[];
      return [
        for (final r in jsonDecode(out.substring(st, en + 1)) as List)
          if (r is List) [for (final c in r) '$c']
      ];
    });
    if (!mounted) return;
    if (rows == null || rows.isEmpty) {
      _snack('Non trovo una tabella nella zona cerchiata');
      return;
    }
    final nb = await Storage.instance.createOffice('sheet', 'Tabella da ${ctl.notebook.title}', Workbook([rowsToSheet(rows, 'Tabella')]).toJson(),
        folder: ctl.notebook.folder);
    _clearSelection();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Creato il foglio Excel con ${rows.length} righe'),
      action: SnackBarAction(label: 'Apri', onPressed: () => FolioOpen.open(context, nb.id)),
    ));
  }

  double _lastRight = 0;

  Future<void> _eventSelection() async {
    final strokes = page.strokes.where((s) => _selStrokes.contains(s.id)).toList();
    final text = await withProgress(context, 'Leggo la data…', () => SmartInk.readHandwriting(strokes, page, widget.media));
    if (text == null || !mounted) return;
    final found = Deadlines.find(text.replaceAll('\n', ' '));
    var when = found.isEmpty ? null : found.first.$2;
    final tm = RegExp(r'(\d{1,2})[:.](\d{2})').firstMatch(text);
    if (when != null && tm != null) when = DateTime(when.year, when.month, when.day, int.parse(tm.group(1)!), int.parse(tm.group(2)!));
    when ??= await showDatePicker(context: context, initialDate: DateTime.now(), firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 730)));
    if (when == null || !mounted) return;
    final title = await showDialog<String>(context: context, builder: (ctx) {
      final c = TextEditingController(text: text.replaceAll('\n', ' ').trim());
      return AlertDialog(
        title: Text('Evento del ${when!.day}/${when.month}/${when.year}${when.hour > 0 ? ' alle ${when.hour}:${when.minute.toString().padLeft(2, '0')}' : ''}'),
        content: TextField(controller: c, decoration: const InputDecoration(labelText: 'Titolo')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Crea')),
        ],
      );
    });
    if (title == null) return;
    final ok = await StudyReminder.addEvent(title, when, when.add(const Duration(hours: 1)), allDay: when.hour == 0, notes: 'Da ${ctl.notebook.title}');
    _snack(ok ? 'Evento aggiunto al calendario' : 'Calendario disponibile solo su Android (con il permesso)');
    _clearSelection();
  }

  Future<void> _mathSelection() async {
    final b = _selBounds;
    if (b == null) return;
    final ids = Set<String>.from(_selStrokes);
    final out = await withProgress(context, 'Risolvo con l\'AI…', () async {
      final png = await SmartInk.renderRegion(page, widget.media, b, onlyStrokes: ids.isEmpty ? null : ids);
      if (png == null) return '';
      return AiQuick.ask(
        'Sei un tutor di matematica, fisica e chimica. Rispondi in italiano, in modo conciso.',
        'Riconosci l\'espressione o il problema scritto a mano nell\'immagine. Rispondi esattamente così:\n'
            'LaTeX: <formula in LaTeX>\n'
            'Risultato: <risultato o soluzione>\n'
            'Passaggi:\n<passaggi brevi e numerati>',
        png: png,
      );
    });
    if (out == null || out.isEmpty || !mounted) return;
    final res = await showTextResult(context,
        title: 'Matematica', text: out, actions: {'formula': 'Sostituisci con la formula stampata', 'insert': 'Inserisci sotto'});
    if (res == null || !mounted) return;
    if (res.$1 == 'formula') {
      // la formula scritta a mano diventa una formula stampata (modificabile prima)
      final lm = RegExp(r'LaTeX:\s*(.+)').firstMatch(res.$2);
      var latex = (lm?.group(1) ?? '').trim();
      latex = latex.replaceAll(RegExp(r'^\$+|\$+$'), '').trim();
      final eq = await EquationEditor.edit(context, initial: latex);
      if (eq == null || !mounted) return;
      final tmp = File('${(await getTemporaryDirectory()).path}/formula_${newId()}.png');
      await tmp.writeAsBytes(eq.png);
      final name = await Storage.instance.addMedia(ctl.notebook.id, tmp.path, 'img');
      final codec = await ui.instantiateImageCodec(eq.png);
      final fr = await codec.getNextFrame();
      final ar = fr.image.height / fr.image.width;
      fr.image.dispose();
      final fw = math.min(page.w - b.left - 8, math.max(60.0, b.width));
      final before = ctl.snap(page);
      page.strokes = page.strokes.where((s) => !ids.contains(s.id)).toList();
      page.items = [...page.items, PageItem(id: newId(), kind: 'image', x: b.left, y: b.top, w: fw, h: fw * ar, file: name)];
      ctl.commit(page, before);
      _clearSelection();
      return;
    }
    final w = math.max(220.0, b.width).clamp(60.0, page.w - b.left - 8);
    final tp = TextPainter(
      text: TextSpan(text: res.$2, style: const TextStyle(fontSize: 11)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: w);
    ctl.addItem(
        page,
        PageItem(
            id: newId(), kind: 'text', x: b.left, y: b.bottom + 8, w: w, h: tp.height + 4,
            text: res.$2, fontSize: 11, color: 0xFF1F3A8A));
    _clearSelection();
  }

  // ---------------------------------------------------------------------------
  // Video, foto e note vocali: sposta, ridimensiona, riduci a icona

  void _startMediaEdit(PageItem it) {
    _clearSelection();
    setState(() {
      _mediaEdit = it.id;
      _mediaBefore = ctl.snap(page);
    });
  }

  void _endMediaEdit() {
    final before = _mediaBefore;
    setState(() {
      _mediaEdit = null;
      _mediaBefore = null;
    });
    if (before != null) ctl.commit(page, before);
  }

  PageItem? get _editingMedia =>
      _mediaEdit == null ? null : page.items.where((i) => i.id == _mediaEdit).firstOrNull;

  void _mediaUpdate(PageItem it, {Offset delta = Offset.zero, double scale = 1}) {
    final k = widget.displayWidth / page.w;
    final d = delta / (k * widget.zoom);
    var w = it.w * scale, h = it.h * scale;
    final minW = it.kind == 'audio' ? 90.0 : 30.0;
    if (w < minW) {
      h *= minW / w;
      w = minW;
    }
    if (w > page.w) {
      h *= page.w / w;
      w = page.w;
    }
    final cx = it.x + it.w / 2 + d.dx, cy = it.y + it.h / 2 + d.dy;
    it
      ..w = w
      ..h = h
      ..x = (cx - w / 2).clamp(-w * 0.5, page.w - w * 0.5)
      ..y = (cy - h / 2).clamp(-h * 0.5, page.h - h * 0.5);
    ctl.preview(page);
    setState(() {});
  }

  void _toggleCompact(PageItem it) {
    if (it.compact) {
      final m = RegExp(r'icon:([\d.]+)x([\d.]+)').firstMatch(it.text);
      final w = double.tryParse(m?.group(1) ?? '') ?? 240, h = double.tryParse(m?.group(2) ?? '') ?? 135;
      final cx = it.x + it.w / 2, cy = it.y + it.h / 2;
      it
        ..text = ''
        ..w = w
        ..h = h
        ..x = cx - w / 2
        ..y = cy - h / 2;
    } else {
      it
        ..text = 'icon:${it.w.toStringAsFixed(1)}x${it.h.toStringAsFixed(1)}'
        ..x = it.x + it.w / 2 - 18
        ..y = it.y + it.h / 2 - 18
        ..w = 36
        ..h = 36;
    }
    ctl.preview(page);
    setState(() {});
  }

  Widget _mediaEditor(PageItem it, double k) {
    final cs = Theme.of(context).colorScheme;
    final r = Rect.fromLTWH(it.x * k, it.y * k, it.w * k, it.h * k);
    final handle = 30 / widget.zoom;
    return Positioned.fill(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fromRect(
            rect: r,
            child: RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: {
                EagerScaleRecognizer: GestureRecognizerFactoryWithHandlers<EagerScaleRecognizer>(
                  () => EagerScaleRecognizer(),
                  (g) {
                    g
                      ..onStart = ((_) => _lastScale = 1)
                      ..onUpdate = (d) {
                        final sc = d.pointerCount > 1 && !it.compact ? d.scale / _lastScale : 1.0;
                        _lastScale = d.scale;
                        _mediaUpdate(it, delta: d.focalPointDelta, scale: sc);
                      };
                  },
                ),
              },
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: cs.primary, width: 2 / widget.zoom),
                  color: cs.primary.withOpacity(0.06),
                ),
              ),
            ),
          ),
          if (!it.compact)
            Positioned(
              left: r.right - handle / 2,
              top: r.bottom - handle / 2,
              width: handle,
              height: handle,
              child: RawGestureDetector(
                gestures: {
                  EagerScaleRecognizer: GestureRecognizerFactoryWithHandlers<EagerScaleRecognizer>(
                    () => EagerScaleRecognizer(),
                    (g) {
                      g.onUpdate = (d) {
                        final grow = (d.focalPointDelta.dx + d.focalPointDelta.dy) / 2;
                        final f = (it.w * k * widget.zoom + grow) / (it.w * k * widget.zoom);
                        // ridimensiona tenendo fermo l'angolo in alto a sinistra
                        final x0 = it.x, y0 = it.y;
                        _mediaUpdate(it, scale: f);
                        it
                          ..x = x0
                          ..y = y0;
                      };
                    },
                  ),
                },
                child: Container(
                  decoration: BoxDecoration(
                    color: cs.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2 / widget.zoom),
                  ),
                ),
              ),
            ),
          Positioned(
            left: r.left.clamp(0.0, math.max(0.0, widget.displayWidth - 220 / widget.zoom)),
            top: math.max(0.0, r.top - 54 / widget.zoom),
            child: Transform.scale(
              scale: 1 / widget.zoom,
              alignment: Alignment.topLeft,
              child: Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(24),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (it.kind == 'video')
                      TextButton.icon(
                        icon: Icon(it.compact ? Icons.crop_landscape_rounded : Icons.play_circle_outline_rounded),
                        label: Text(it.compact ? 'Anteprima' : 'Solo icona'),
                        onPressed: () => _toggleCompact(it),
                      ),
                    IconButton(
                      tooltip: 'Elimina',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () {
                        page.items = page.items.where((i) => i.id != it.id).toList();
                        _endMediaEdit();
                      },
                    ),
                    IconButton(
                      tooltip: 'Fatto',
                      icon: Icon(Icons.check_rounded, color: cs.primary),
                      onPressed: _endMediaEdit,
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
      by: s.by,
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

  /// Usa lo stile del primo tratto selezionato come penna attiva.
  void _copyStyle() {
    final st = page.strokes.firstWhere((x) => _selStrokes.contains(x.id));
    final hl = st.type == PenType.highlighter;
    ctl.setTool(hl ? Tool.highlighter : Tool.pen);
    final p = ctl.activePreset;
    p.color = st.color;
    p.width = st.width;
    p.opacity = st.opacity;
    p.type = st.type;
    ctl.settingsChanged();
    _clearSelection();
    _snack('Stile copiato nella penna attiva');
  }

  /// Raddrizza la scrittura storta: ruota i tratti selezionati sulla retta di
  /// regressione dei punti e li appoggia sulla riga più vicina.
  void _straighten() {
    final sel = page.strokes.where((x) => _selStrokes.contains(x.id)).toList();
    var n = 0;
    double sx = 0, sy = 0, sxx = 0, sxy = 0;
    double minX = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
    for (final st in sel) {
      for (var i = 0; i < st.length; i++) {
        final x = st.x(i), y = st.y(i);
        sx += x;
        sy += y;
        sxx += x * x;
        sxy += x * y;
        n++;
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
    }
    if (n < 4 || maxX - minX < 20) {
      _snack('Seleziona almeno una parola scritta in orizzontale');
      return;
    }
    final den = n * sxx - sx * sx;
    final slope = den.abs() < 1e-6 ? 0.0 : (n * sxy - sx * sy) / den;
    final ang = math.atan(slope);
    if (ang.abs() > 0.6) {
      _snack('La scrittura è troppo inclinata per raddrizzarla in automatico');
      return;
    }
    final cx = sx / n, cy = sy / n;
    final ca = math.cos(-ang), sa = math.sin(-ang);
    // dopo la rotazione: appoggio la base sulla riga del modello più vicina (28 pt)
    var lowest = -double.infinity;
    final rotated = <Stroke>[];
    for (final st in sel) {
      final pts = List<double>.of(st.pts);
      for (var i = 0; i < st.length; i++) {
        final dx = st.x(i) - cx, dy = st.y(i) - cy;
        pts[i * Stroke.stride] = cx + dx * ca - dy * sa;
        pts[i * Stroke.stride + 1] = cy + dx * sa + dy * ca;
        if (pts[i * Stroke.stride + 1] > lowest) lowest = pts[i * Stroke.stride + 1];
      }
      rotated.add(st.copyWithPoints(pts, st.id));
    }
    const ruleStep = 28.0;
    final target = (lowest / ruleStep).round() * ruleStep - 3;
    final shift = (target - lowest).abs() < 12 ? target - lowest : 0.0;
    final before = ctl.snap(page);
    final byId = {for (final r in rotated) r.id: r};
    page.strokes = [
      for (final st in page.strokes)
        if (byId.containsKey(st.id))
          () {
            final r = byId[st.id]!;
            final pts = List<double>.of(r.pts);
            for (var i = 0; i < r.length; i++) {
              pts[i * Stroke.stride + 1] += shift;
            }
            return r.copyWithPoints(pts, r.id);
          }()
        else
          st
    ];
    ctl.commit(page, before);
    _clearSelection();
    _snack('Raddrizzata di ${(ang * 180 / math.pi).abs().toStringAsFixed(1)}°');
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
                st: s.st,
                by: s.by)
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
    if (hit == null && ctl.checkMode) {
      // Lista di cose da fare: casella + riga di testo accanto
      final sz = ctl.textSize * 1.05;
      ctl.addItem(
          page,
          PageItem(
              id: newId(), kind: 'check', x: pos.dx, y: pos.dy - sz * 0.75, w: sz, h: sz,
              color: ctl.textColor, duration: 0));
      _startInline(null, Offset(pos.dx + sz + 6, pos.dy));
      return;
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
                      tooltip: _dictating ? 'Ferma la dettatura' : 'Detta: parla e scrivo io',
                      icon: Icon(_dictating ? Icons.mic_rounded : Icons.mic_none_rounded,
                          size: 21, color: _dictating ? Colors.redAccent : null),
                      onPressed: _toggleDictation,
                    ),
                    IconButton(
                      tooltip: 'Scrivi dall\'inizio del foglio',
                      icon: Icon(Icons.vertical_align_top_rounded,
                          size: 21, color: ctl.textFlowMode ? cs.primary : null),
                      onPressed: () {
                        ctl.textFlowMode = !ctl.textFlowMode;
                        ctl.settingsChanged();
                        if (ctl.textFlowMode && !it.id.startsWith('body_')) {
                          _commitInline();
                          _textTap(Offset.zero);
                        } else {
                          setState(() {});
                        }
                      },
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
                  ..exclude = _onSelBar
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
                  laser: _laser,
                  tape: _tapeLive,
                ),
              ),
              for (final it in page.items)
                if ((it.kind == 'video' || it.kind == 'audio' || it.kind == 'image') && it.id != _mediaEdit)
                  Positioned(
                    left: it.x * k,
                    top: it.y * k,
                    width: it.w * k,
                    height: it.h * k,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: it.kind == 'image' ? null : () => widget.onOpenItem(page, it),
                      onLongPress: () => _startMediaEdit(it),
                    ),
                  )
                else if (it.kind == 'mnote')
                  Positioned(
                    left: it.x * k - 8,
                    top: it.y * k - 8,
                    width: it.w * k + 16,
                    height: it.h * k + 16,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => widget.onOpenItem(page, it),
                    ),
                  )
                else if (it.kind == 'check')
                  Positioned(
                    left: it.x * k - 6,
                    top: it.y * k - 6,
                    width: it.w * k + 12,
                    height: it.h * k + 12,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _toggleCheckAt(it.rect.center),
                    ),
                  )
                else if (it.kind == 'link')
                  Positioned(
                    left: it.x * k,
                    top: it.y * k,
                    width: it.w * k,
                    height: it.h * k,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => widget.onOpenItem(page, it),
                    ),
                  )
                else if (it.kind == 'tape')
                  Positioned.fromRect(
                    rect: Rect.fromLTRB(it.rect.left * k, it.rect.top * k, it.rect.right * k, it.rect.bottom * k),
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _toggleTapeAt(it.rect.center),
                    ),
                  ),
              if (_editingMedia != null) _mediaEditor(_editingMedia!, k),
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
                      key: _selBarKey,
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
                          if (_selStrokes.isNotEmpty)
                            IconButton(
                                tooltip: 'Copia lo stile (colore, spessore, penna)',
                                icon: const Icon(Icons.colorize_outlined),
                                onPressed: _copyStyle),
                          if (_selStrokes.isNotEmpty)
                            IconButton(
                                tooltip: 'Raddrizza e allinea la scrittura',
                                icon: const Icon(Icons.straighten_rounded),
                                onPressed: _straighten),
                          if (_selStrokes.isNotEmpty)
                            IconButton(
                                tooltip: 'Converti in testo',
                                icon: const Icon(Icons.text_snippet_outlined),
                                onPressed: _convertSelection),
                          IconButton(
                              tooltip: 'Ritaglia (anche il PDF sotto) da incollare altrove',
                              icon: const Icon(Icons.content_cut_rounded),
                              onPressed: _clipSelection),
                          IconButton(
                              tooltip: 'Salva come adesivo',
                              icon: const Icon(Icons.collections_bookmark_outlined),
                              onPressed: _saveSticker),
                          IconButton(
                              tooltip: 'Collega a una pagina',
                              icon: const Icon(Icons.link_rounded),
                              onPressed: _linkSelection),
                          if (widget.splitDrag && _selBounds != null)
                            Draggable<InkPayload>(
                              data: InkPayload(
                                ctl.notebook.id,
                                page.strokes.where((s) => _selStrokes.contains(s.id)).toList(),
                                page.items.where((i) => _selItems.contains(i.id)).toList(),
                                _selBounds!,
                              ),
                              dragAnchorStrategy: pointerDragAnchorStrategy,
                              feedback: Material(
                                elevation: 6,
                                borderRadius: BorderRadius.circular(20),
                                color: const Color(0xFF2B5FD9),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  child: Text('${_selStrokes.length + _selItems.length} elementi',
                                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                                ),
                              ),
                              child: const Tooltip(
                                message: 'Trascina nell\'altro quaderno',
                                child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.open_with_rounded, color: Color(0xFF2B5FD9))),
                              ),
                            ),
                          if (page.isPdf && _selBounds != null)
                            IconButton(
                                tooltip: 'Tabella del PDF → Excel',
                                icon: const Icon(Icons.grid_on_rounded),
                                onPressed: _pdfTableSelection),
                          if (_selStrokes.isNotEmpty)
                            IconButton(
                                tooltip: 'Tabella disegnata a mano → Excel',
                                icon: const Icon(Icons.table_chart_outlined),
                                onPressed: _tableSelection),
                          if (_selStrokes.isNotEmpty)
                            IconButton(
                                tooltip: 'Data scritta a mano → evento nel calendario',
                                icon: const Icon(Icons.event_available_outlined),
                                onPressed: _eventSelection),
                          if (_selStrokes.isNotEmpty)
                            IconButton(
                                tooltip: 'Matematica: riconosci e risolvi',
                                icon: const Icon(Icons.functions_rounded),
                                onPressed: _mathSelection),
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
  bool Function(PointerDownEvent e)? exclude;

  static int _activeStylus = 0;
  int? _drawingPointer;
  final Set<int> _ignored = {};
  bool _isStylus = false;
  Offset? _downLocal;
  Duration? _downAt;
  Duration? _multiUntil;
  double _moved = 0;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (exclude?.call(event) ?? false) return false;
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
    // Un secondo dito poco dopo il primo: è un gesto (pizzico, tocco a due o tre dita),
    // non scrittura. Annullo il tratto appena iniziato dal primo dito.
    if (event.kind == PointerDeviceKind.touch && _multiUntil != null && event.timeStamp < _multiUntil!) {
      // terzo dito (o successivi) dello stesso gesto
      _multiUntil = event.timeStamp + const Duration(milliseconds: 400);
      _ignored.add(event.pointer);
      return;
    }
    final first = _drawingPointer;
    if (first != null &&
        !_isStylus &&
        event.kind == PointerDeviceKind.touch &&
        _moved < 24 &&
        _downAt != null &&
        event.timeStamp - _downAt! < const Duration(milliseconds: 350)) {
      _finish();
      onCancel?.call();
      _ignored.add(first);
      _ignored.add(event.pointer);
      _multiUntil = event.timeStamp + const Duration(milliseconds: 400);
      return;
    }
    if (!drawable || _drawingPointer != null) {
      _ignored.add(event.pointer);
      return;
    }
    _drawingPointer = event.pointer;
    _downLocal = event.localPosition;
    _downAt = event.timeStamp;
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
      PaperFeel.paintGrain(canvas, pageRect);
    }
    for (final it in page.items) {
      if (!Layers.showItem(it)) continue;
      _paintItem(canvas, it, media);
    }
    for (final st0 in page.strokes) {
      if (!Layers.showStroke(st0)) continue;
      final st = Layers.recolor(st0);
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
              // sul web (iPhone/Mac) uso il carattere incluso: si vede anche offline
              style: TextStyle(fontSize: it.fontSize, color: Color(it.color), fontFamily: kIsWeb ? 'Jakarta' : null)),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: math.max(10, it.w));
        tp.paint(canvas, Offset(it.x, it.y));
        break;
      case 'redact':
        canvas.drawRect(r, Paint()..color = const Color(0xFF000000));
        break;
      case 'mnote':
        // 80. nota a margine: piccola etichetta colorata, il testo è nella colonna laterale
        final rr = RRect.fromRectAndRadius(r, Radius.circular(r.width * 0.22));
        canvas.drawRRect(rr, Paint()..color = Color(it.color));
        final lp = Paint()
          ..color = const Color(0xAA000000)
          ..strokeWidth = r.height * 0.08
          ..strokeCap = StrokeCap.round;
        for (var q = 0; q < 3; q++) {
          final y = r.top + r.height * (0.3 + q * 0.2);
          canvas.drawLine(Offset(r.left + r.width * 0.22, y), Offset(r.right - r.width * (q == 2 ? 0.4 : 0.22), y), lp);
        }
        break;
      case 'tape':
        paintTape(canvas, it);
        break;
      case 'check':
        final c = Color(it.color);
        final box = RRect.fromRectAndRadius(r.deflate(r.width * 0.06), Radius.circular(r.width * 0.18));
        canvas.drawRRect(
            box,
            Paint()
              ..color = c
              ..style = PaintingStyle.stroke
              ..strokeWidth = math.max(0.8, r.width * 0.09));
        if (it.duration == 1) {
          final tick = Path()
            ..moveTo(r.left + r.width * 0.22, r.top + r.height * 0.52)
            ..lineTo(r.left + r.width * 0.43, r.top + r.height * 0.74)
            ..lineTo(r.left + r.width * 0.82, r.top + r.height * 0.26);
          canvas.drawPath(
              tick,
              Paint()
                ..color = const Color(0xFF1F8A5B)
                ..style = PaintingStyle.stroke
                ..strokeCap = StrokeCap.round
                ..strokeJoin = StrokeJoin.round
                ..strokeWidth = math.max(1.0, r.width * 0.14));
        }
        break;
      case 'link':
        final rr = RRect.fromRectAndRadius(r, const Radius.circular(6));
        canvas.drawRRect(rr, Paint()..color = const Color(0x142B5FD9));
        canvas.drawRRect(
            rr,
            Paint()
              ..color = const Color(0x992B5FD9)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1);
        canvas.drawCircle(r.topRight, 6, Paint()..color = const Color(0xFF2B5FD9));
        final lt = TextPainter(
          text: const TextSpan(text: '↗', style: TextStyle(fontSize: 8, color: Colors.white)),
          textDirection: TextDirection.ltr,
        )..layout();
        lt.paint(canvas, r.topRight - Offset(lt.width / 2, lt.height / 2));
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
        if (it.compact) {
          canvas.drawCircle(r.center, r.width / 2, Paint()..color = const Color(0xFF1B2A4A));
          canvas.drawCircle(
              r.center,
              r.width / 2,
              Paint()
                ..color = const Color(0xFFD4B47E)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.5);
          _playBadge(canvas, r.center, r.width * 0.3);
          break;
        }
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
      old.wantPx != wantPx ||
      old._layers != Layers.version.value;

  final int _layers = Layers.version.value;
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
    required this.laser,
    required this.tape,
  }) : super(repaint: Listenable.merge([live, cursor, lasso, redact, laser, tape]));

  final ValueNotifier<List<(Offset, int)>> laser;
  final ValueNotifier<PageItem?> tape;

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
    final tp = tape.value;
    if (tp != null) {
      canvas.save();
      canvas.scale(k);
      paintTape(canvas, tp);
      canvas.restore();
    }
    final lz = laser.value;
    if (lz.length > 1) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (var i = 1; i < lz.length; i++) {
        final a = (1 - (now - lz[i].$2) / 900).clamp(0.0, 1.0);
        final p0 = lz[i - 1].$1 * k, p1 = lz[i].$1 * k;
        canvas.drawLine(
            p0,
            p1,
            Paint()
              ..color = const Color(0xFFFF2D2D).withOpacity(a * 0.45)
              ..strokeWidth = 12
              ..strokeCap = StrokeCap.round
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
        canvas.drawLine(
            p0,
            p1,
            Paint()
              ..color = const Color(0xFFFF5A5A).withOpacity(a)
              ..strokeWidth = 4
              ..strokeCap = StrokeCap.round);
      }
    } else if (lz.length == 1) {
      canvas.drawCircle(lz.first.$1 * k, 5, Paint()..color = const Color(0xFFFF3B3B));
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
