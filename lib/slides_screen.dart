// Interfaccia delle presentazioni (PowerPoint).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'models.dart';
import 'office_common.dart';
import 'office_extras.dart';
import 'more_features2.dart' show QrImage2;
import 'search_index.dart';
import 'slides_model.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'sync.dart';

class SlidesScreen extends StatefulWidget {
  const SlidesScreen({super.key, required this.notebookId, this.initialSlide = 0});
  final String notebookId;
  final int initialSlide;

  @override
  State<SlidesScreen> createState() => _SlidesScreenState();
}

enum _Mode { select, pen, highlighter, eraser }

class _SlidesScreenState extends State<SlidesScreen> {
  Notebook? _nb;
  Deck? _deck;
  String _dir = '';
  int _cur = 0;
  String? _sel;
  Map<String, ui.Image> _images = {};
  final List<String> _undo = [], _redo = [];
  Timer? _saveTimer;
  StreamSubscription? _remote;
  _Mode _mode = _Mode.select;
  int _penColor = 0xFFC62828;
  List<double> _pts = [];
  Stroke? _live;
  final TextEditingController _notes = TextEditingController();
  bool _showNotes = false;
  int _tab = 0;

  // trascinamento
  String _drag = ''; // move, resize
  Offset _dragStart = Offset.zero;
  Rect _startRect = Rect.zero;
  int _corner = 0;

  Slide get _slide => _deck!.slides[_cur.clamp(0, _deck!.slides.length - 1)];
  SlideItem? get _item => _sel == null ? null : _slide.items.where((i) => i.id == _sel).firstOrNull;

  @override
  void initState() {
    super.initState();
    _load();
    _remote = SyncService.instance.remoteChanges.stream.listen((id) async {
      if (id != widget.notebookId || _drag.isNotEmpty) return;
      final d = await Storage.instance.loadOffice(id);
      if (!mounted || d.isEmpty) return;
      final deck = Deck.fromJson(d);
      final imgs = await loadDeckImages(deck, _dir, _images);
      if (!mounted) return;
      setState(() {
        _deck = deck;
        _images = imgs;
        _cur = _cur.clamp(0, deck.slides.length - 1);
      });
    });
  }

  Future<void> _load() async {
    final nb = await Storage.instance.load(widget.notebookId);
    final d = await Storage.instance.loadOffice(widget.notebookId);
    final dir = (await Storage.instance.dirOf(widget.notebookId)).path;
    final deck = d.isEmpty ? (Deck()..slides.add(Deck().newSlide('title'))) : Deck.fromJson(d);
    final imgs = await loadDeckImages(deck, dir);
    if (!mounted) return;
    setState(() {
      _nb = nb;
      _deck = deck;
      _dir = dir;
      _images = imgs;
      _cur = widget.initialSlide.clamp(0, deck.slides.length - 1);
    });
    _notes.text = _slide.notes;
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _remote?.cancel();
    if (_nb != null && _deck != null) {
      _slide.notes = _notes.text;
      Storage.instance.saveOffice(_nb!, _deck!.toJson());
    }
    _notes.dispose();
    super.dispose();
  }

  void _snapshot() {
    _undo.add(jsonEncode(_deck!.toJson()));
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  void _changed() {
    setState(() {});
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), () {
      if (_nb != null) Storage.instance.saveOffice(_nb!, _deck!.toJson());
    });
  }

  void _mutate(void Function() f) {
    _snapshot();
    f();
    _changed();
  }

  void _undoAct() {
    if (_undo.isEmpty) return;
    _redo.add(jsonEncode(_deck!.toJson()));
    _deck = Deck.fromJson(jsonDecode(_undo.removeLast()) as Map<String, dynamic>);
    _cur = _cur.clamp(0, _deck!.slides.length - 1);
    _changed();
  }

  void _redoAct() {
    if (_redo.isEmpty) return;
    _undo.add(jsonEncode(_deck!.toJson()));
    _deck = Deck.fromJson(jsonDecode(_redo.removeLast()) as Map<String, dynamic>);
    _changed();
  }

  void _goTo(int i) {
    _slide.notes = _notes.text;
    setState(() {
      _cur = i.clamp(0, _deck!.slides.length - 1);
      _sel = null;
    });
    _notes.text = _slide.notes;
  }

  // ---------------------------------------------------------------------------
  // Diapositive

  Future<void> _newSlide() async {
    final v = await pickFrom(context, 'Nuova diapositiva', {
      'content': 'Titolo e contenuto',
      'title': 'Titolo',
      'two': 'Due colonne',
      'section': 'Sezione',
      'image': 'Titolo e immagine',
      'blank': 'Vuota',
    });
    if (v == null) return;
    _mutate(() {
      _deck!.slides.insert(_cur + 1, _deck!.newSlide(v));
    });
    _goTo(_cur + 1);
    if (v == 'image') await _insertImage();
  }

  void _duplicate() {
    _mutate(() => _deck!.slides.insert(_cur + 1, _slide.copy()));
    _goTo(_cur + 1);
  }

  void _delete() {
    if (_deck!.slides.length < 2) return;
    _mutate(() => _deck!.slides.removeAt(_cur));
    _goTo(math.min(_cur, _deck!.slides.length - 1));
  }

  void _move(int d) {
    final j = _cur + d;
    if (j < 0 || j >= _deck!.slides.length) return;
    _mutate(() {
      final s = _deck!.slides.removeAt(_cur);
      _deck!.slides.insert(j, s);
    });
    _goTo(j);
  }

  // ---------------------------------------------------------------------------
  // Elementi

  void _addText() {
    final it = SlideItem(
        id: newId(), kind: 'text', x: _deck!.w * 0.2, y: _deck!.h * 0.4, w: _deck!.w * 0.6, h: 60, text: 'Testo', size: 24, color: _deck!.th.text);
    _mutate(() => _slide.items.add(it));
    setState(() {
      _sel = it.id;
      _mode = _Mode.select;
    });
    _editText(it);
  }

  Future<void> _addShape() async {
    final g = await pickFrom(context, 'Forma', {
      'rect': 'Rettangolo',
      'round': 'Rettangolo arrotondato',
      'ellipse': 'Ellisse',
      'triangle': 'Triangolo',
      'arrow': 'Freccia',
      'star': 'Stella',
      'line': 'Linea',
    });
    if (g == null) return;
    final it = SlideItem(
      id: newId(),
      kind: 'shape',
      x: _deck!.w * 0.35,
      y: _deck!.h * 0.35,
      w: g == 'line' ? 240 : 200,
      h: g == 'line' ? 3 : 120,
      geom: g,
      fill: _deck!.th.accent,
      color: 0xFFFFFFFF,
      align: 'c',
      valign: 'c',
      size: 20,
    );
    _mutate(() => _slide.items.add(it));
    setState(() {
      _sel = it.id;
      _mode = _Mode.select;
    });
  }

  Future<void> _insertImage() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2400);
    if (x == null) return;
    final ext = x.path.split('.').last.toLowerCase();
    final name = 'img_${newId()}.${['png', 'jpg', 'jpeg', 'gif', 'webp'].contains(ext) ? ext : 'jpg'}';
    await File(x.path).copy('$_dir/$name');
    final codec = await ui.instantiateImageCodec(await File('$_dir/$name').readAsBytes());
    final img = (await codec.getNextFrame()).image;
    final ar = img.width / img.height;
    var w = _deck!.w * 0.5, h = w / ar;
    if (h > _deck!.h * 0.65) {
      h = _deck!.h * 0.65;
      w = h * ar;
    }
    final it = SlideItem(id: newId(), kind: 'image', x: (_deck!.w - w) / 2, y: _deck!.h * 0.25, w: w, h: h, file: name);
    _images[name] = img;
    _mutate(() {
      _slide.items.add(it);
      _deck!.media.add(name);
    });
    setState(() => _sel = it.id);
  }

  Future<void> _editText(SlideItem it) async {
    final c = TextEditingController(text: it.text);
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Testo'),
        content: SizedBox(
          width: 520,
          child: TextField(controller: c, autofocus: true, minLines: 3, maxLines: 12, decoration: const InputDecoration(border: OutlineInputBorder(), helperText: 'Ogni riga è un paragrafo')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    if (t == null) return;
    _mutate(() => it.text = t);
  }

  void _itemStyle(void Function(SlideItem it) f) {
    final it = _item;
    if (it == null) {
      _snack('Seleziona prima un elemento della diapositiva');
      return;
    }
    _mutate(() => f(it));
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 2)));

  // ---------------------------------------------------------------------------
  // Tocchi sulla diapositiva

  Offset _toSlide(Offset local, Size size) => local * (_deck!.w / size.width);

  void _down(PointerDownEvent e, Size size) {
    final p = _toSlide(e.localPosition, size);
    if (_mode == _Mode.pen || _mode == _Mode.highlighter) {
      if (e.kind == PointerDeviceKind.touch && e.buttons == 0) return;
      _pts = [p.dx, p.dy, e.pressure <= 0 ? 0.5 : e.pressure, 0, 0];
      _updateLive();
      return;
    }
    if (_mode == _Mode.eraser) {
      _eraseAt(p);
      return;
    }
    final it = _item;
    if (it != null) {
      final k = _deck!.w / size.width;
      final corners = [it.rect.topLeft, it.rect.topRight, it.rect.bottomLeft, it.rect.bottomRight];
      for (var i = 0; i < 4; i++) {
        if ((corners[i] - p).distance < 22 * k) {
          _drag = 'resize';
          _corner = i;
          _dragStart = p;
          _startRect = it.rect;
          _snapshot();
          return;
        }
      }
      if (it.rect.inflate(6 * k).contains(p)) {
        _drag = 'move';
        _dragStart = p;
        _startRect = it.rect;
        _snapshot();
        return;
      }
    }
    String? hit;
    for (final x in _slide.items.reversed) {
      if (x.rect.inflate(4).contains(p)) {
        hit = x.id;
        break;
      }
    }
    setState(() => _sel = hit);
    if (hit != null) {
      final x = _item!;
      _drag = 'move';
      _dragStart = p;
      _startRect = x.rect;
      _snapshot();
    }
  }

  void _move2(PointerMoveEvent e, Size size) {
    final p = _toSlide(e.localPosition, size);
    if (_pts.isNotEmpty) {
      _pts.addAll([p.dx, p.dy, e.pressure <= 0 ? 0.5 : e.pressure, 0, e.timeStamp.inMilliseconds.toDouble()]);
      _updateLive();
      return;
    }
    if (_mode == _Mode.eraser) {
      _eraseAt(p);
      return;
    }
    final it = _item;
    if (it == null || _drag.isEmpty) return;
    final d = p - _dragStart;
    setState(() {
      if (_drag == 'move') {
        var nx = _startRect.left + d.dx, ny = _startRect.top + d.dy;
        // si aggancia al centro della diapositiva
        if ((nx + it.w / 2 - _deck!.w / 2).abs() < 6) nx = _deck!.w / 2 - it.w / 2;
        if ((ny + it.h / 2 - _deck!.h / 2).abs() < 6) ny = _deck!.h / 2 - it.h / 2;
        it.x = nx;
        it.y = ny;
      } else {
        var r = _startRect;
        switch (_corner) {
          case 0:
            r = Rect.fromLTRB(r.left + d.dx, r.top + d.dy, r.right, r.bottom);
            break;
          case 1:
            r = Rect.fromLTRB(r.left, r.top + d.dy, r.right + d.dx, r.bottom);
            break;
          case 2:
            r = Rect.fromLTRB(r.left + d.dx, r.top, r.right, r.bottom + d.dy);
            break;
          default:
            r = Rect.fromLTRB(r.left, r.top, r.right + d.dx, r.bottom + d.dy);
        }
        if (it.kind == 'image' && _startRect.height > 0) {
          final ar = _startRect.width / _startRect.height;
          r = Rect.fromLTWH(r.left, r.top, r.width, r.width / ar);
        }
        it.x = math.min(r.left, r.right);
        it.y = math.min(r.top, r.bottom);
        it.w = math.max(10, r.width.abs());
        it.h = math.max(it.geom == 'line' ? 1 : 10, r.height.abs());
      }
    });
  }

  void _up(PointerUpEvent e) {
    if (_pts.isNotEmpty) {
      final s = _live;
      _pts = [];
      _live = null;
      if (s != null) _mutate(() => _slide.ink.add(s));
      return;
    }
    if (_drag.isNotEmpty) {
      _drag = '';
      _changed();
    }
  }

  void _updateLive() {
    setState(() {
      _live = Stroke(
        id: _live?.id ?? newId(),
        type: _mode == _Mode.highlighter ? PenType.highlighter : PenType.ballpoint,
        color: _mode == _Mode.highlighter ? 0xFFFFEB3B : _penColor,
        width: _mode == _Mode.highlighter ? 16 : 3,
        opacity: _mode == _Mode.highlighter ? 0.45 : 1,
        pts: List.of(_pts),
      );
    });
  }

  void _eraseAt(Offset p) {
    final before = _slide.ink.length;
    final keep = _slide.ink.where((s) {
      for (var i = 0; i < s.length; i++) {
        if ((Offset(s.x(i), s.y(i)) - p).distance < 14) return false;
      }
      return true;
    }).toList();
    if (keep.length != before) _mutate(() => _slide.ink = keep);
  }

  // ---------------------------------------------------------------------------
  // Esportazione

  Future<String> _pptxPath() async {
    _slide.notes = _notes.text;
    final f = File('${(await getTemporaryDirectory()).path}/${safeName(_nb!.title)}.pptx');
    await f.writeAsBytes(await PptxExport.build(_deck!, _dir));
    return f.path;
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'pptx':
        final p = await withProgress(context, 'Preparo il file PowerPoint…', _pptxPath);
        if (p != null) await Share.shareXFiles([XFile(p)]);
        break;
      case 'pdf':
        var steps = false;
        if (_deck!.slides.any((x) => x.steps > 0)) {
          final v = await pickFrom(context, 'Animazioni nel PDF', {
            'steps': 'Una pagina per ogni clic (come in presentazione)',
            'final': 'Solo la diapositiva completa',
          });
          if (v == null) return;
          steps = v == 'steps';
        }
        if (!mounted) return;
        final p = await withProgress(context, 'Preparo il PDF…', () async {
          final f = File('${(await getTemporaryDirectory()).path}/${safeName(_nb!.title)}.pdf');
          await f.writeAsBytes(await deckToPdf(_deck!, _dir, steps: steps));
          return f.path;
        });
        if (p != null) await Share.shareXFiles([XFile(p)]);
        break;
      case 'print':
        final p = await withProgress(context, 'Preparo la stampa…', () async {
          final f = File('${(await getTemporaryDirectory()).path}/${safeName(_nb!.title)}.pdf');
          await f.writeAsBytes(await deckToPdf(_deck!, _dir));
          return f.path;
        });
        if (p != null && mounted) await printPdf(context, p, _nb!.title);
        break;
      case 'history':
        final content = await OfficeHistory.show(context, _nb!);
        if (content == null || !mounted) return;
        final deck = Deck.fromJson(Map<String, dynamic>.from((jsonDecode(content) as List).first as Map));
        final imgs = await loadDeckImages(deck, _dir, _images);
        _mutate(() {
          _deck = deck;
          _images = imgs;
          _cur = _cur.clamp(0, deck.slides.length - 1);
          _sel = null;
        });
        break;
      case 'png':
        final png = await renderSlidePng(_deck!, _slide, _images, scale: 2);
        if (png == null) return;
        final f = File('${(await getTemporaryDirectory()).path}/${safeName(_nb!.title)} ${_cur + 1}.png');
        await f.writeAsBytes(png);
        await Share.shareXFiles([XFile(f.path)]);
        break;
      case 'rename':
        final n = await askText(context, 'Rinomina', _nb!.title);
        if (n != null && n.trim().isNotEmpty) {
          _nb!.title = n.trim();
          await Storage.instance.saveOffice(_nb!, _deck!.toJson());
          setState(() {});
        }
        break;
      case 'ai':
        await _aiSlides();
        break;
      case 'second':
        _slide.notes = _notes.text;
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PresenterScreen(deck: _deck!, images: _images, deckId: widget.notebookId, title: _nb!.title, start: _cur)));
        break;
      case 'present0':
        await _present(start: 0);
        break;
      case 'record':
        await _present(start: 0, record: true);
        break;
      case 'recs':
        await _recordings();
        break;
      case 'remote':
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RemoteScreen()));
        break;
    }
  }

  Future<void> _present({int? start, bool record = false}) async {
    _slide.notes = _notes.text;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PresentScreen(
        deck: _deck!,
        images: _images,
        start: start ?? _cur,
        deckId: widget.notebookId,
        title: _nb!.title,
        dir: _dir,
        record: record,
        onRecorded: (rec) {
          final d = DateTime.now();
          rec['title'] = 'Registrazione del ${d.day}/${d.month} alle ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
          _mutate(() {
            _deck!.recordings.add(rec);
            _deck!.media.add('${rec['file']}');
          });
        },
      ),
    ));
  }

  Future<void> _recordings() async {
    final recs = _deck!.recordings;
    if (recs.isEmpty) {
      _snack('Nessuna registrazione: usa "Registra la presentazione con la voce"');
      return;
    }
    final pick = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => ScrollSheet(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Registrazioni', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final r in recs.reversed)
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: Text('${r['title'] ?? 'Registrazione'}'),
              subtitle: Text('${((r['dur'] as num? ?? 0) / 60000).toStringAsFixed(1)} minuti'),
              onTap: () => Navigator.pop(ctx, r),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: 'Esporta come video',
                  icon: const Icon(Icons.movie_creation_outlined),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _exportVideo(r);
                  },
                ),
                IconButton(
                  tooltip: 'Elimina',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _mutate(() => _deck!.recordings.remove(r));
                  },
                ),
              ]),
            ),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    if (!await File('$_dir/${pick['file']}').exists()) {
      _snack('L\'audio non è ancora arrivato su questo dispositivo: riprova tra poco');
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => PresentScreen(deck: _deck!, images: _images, start: 0, deckId: widget.notebookId, title: _nb!.title, dir: _dir, playback: pick)));
  }

  Future<void> _exportVideo(Map<String, dynamic> rec) async {
    if (!await File('$_dir/${rec['file']}').exists()) {
      _snack('L\'audio non è ancora arrivato su questo dispositivo: riprova tra poco');
      return;
    }
    if (!mounted) return;
    final durMin = ((rec['dur'] as num?)?.toInt() ?? 0) / 60000;
    final q = await pickFrom(context, 'Qualità del video', {
      '720': '720p (HD)',
      '1080': '1080p (Full HD)',
      '1440': '1440p (2K)',
      '2160': '2160p (4K)',
    });
    if (q == null || !mounted) return;
    final h = int.parse(q);
    final base = {720: 4.0, 1080: 8.0, 1440: 14.0, 2160: 30.0}[h]!; // Mbit/s
    String mb(double f) => '${(base * f * durMin * 60 / 8 * 0.35).clamp(1, 99999).toStringAsFixed(0)} MB';
    final c = await pickFrom(context, 'Compressione', {
      '1': 'Nessuna, massima qualità (circa ${mb(1)})',
      '0.5': 'Media (circa ${mb(0.5)})',
      '0.2': 'Alta, file piccolo (circa ${mb(0.2)})',
      '0.08': 'Massima, per WhatsApp o email (circa ${mb(0.08)})',
    });
    if (c == null || !mounted) return;
    final bitrate = (base * double.parse(c) * 1000000).round();
    final progress = ValueNotifier<double>(0);
    var cancelled = false;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Creo il video…'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
            LinearProgressIndicator(value: v),
            const SizedBox(height: 10),
            Text('${(v * 100).round()}%'),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              Navigator.pop(ctx);
            },
            child: const Text('Annulla'),
          ),
        ],
      ),
    );
    String? out;
    try {
      out = await VideoExport.build(_deck!, _images, rec, _dir, _nb!.title, height: h, bitrate: bitrate,
          onProgress: (v) => progress.value = v, isCancelled: () => cancelled);
    } catch (e) {
      if (mounted && !cancelled) {
        Navigator.of(context).pop();
        _snack('Video non riuscito: $e');
      }
      return;
    }
    if (!mounted || cancelled || out == null) return;
    Navigator.of(context).pop();
    final size = (await File(out).length()) / 1048576;
    _snack('Video pronto (${size.toStringAsFixed(1)} MB)');
    await Share.shareXFiles([XFile(out)]);
  }

  Future<void> _insertQr() async {
    final t = await askText(context, 'Codice QR', '', hint: 'Link o testo, es. il link di sola lettura della presentazione');
    if (t == null || t.trim().isEmpty) return;
    final png = await QrImage2.png(t.trim());
    if (png == null) return;
    final name = 'qr_${newId()}.png';
    await File('$_dir/$name').writeAsBytes(png);
    final img = await decodeImageFromList(png);
    _images[name] = img;
    final sz = _deck!.h * 0.5;
    final it = SlideItem(id: newId(), kind: 'image', x: (_deck!.w - sz) / 2, y: (_deck!.h - sz) / 2, w: sz, h: sz, file: name);
    _mutate(() {
      _slide.items.add(it);
      _deck!.media.add(name);
    });
    setState(() => _sel = it.id);
  }

  Future<void> _slidesFromFile() async {
    final all = (await Storage.instance.list()).where((m) => !m.isSlides && !m.isSheet && !m.locked).toList();
    if (!mounted) return;
    final m = await showModalBottomSheet<NotebookMeta>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(title: Text('Da quale file?', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final x in all) ListTile(leading: Icon(x.isDoc ? Icons.description_outlined : Icons.menu_book_outlined), title: Text(x.title), onTap: () => Navigator.pop(ctx, x)),
        ]),
      ),
    );
    if (m == null || !mounted) return;
    final out = await withProgress(context, 'Preparo le diapositive…', () async {
      var text = m.isDoc
          ? (await Storage.instance.loadDoc(m.id)).map((op) => (op as Map)['insert']).whereType<String>().join()
          : (await SearchIndex.texts(m.id)).values.join('\n');
      if (text.length > 40000) text = text.substring(0, 40000);
      return AiQuick.ask('Crei presentazioni chiare e accurate in italiano a partire da un testo. Rispondi SOLO in JSON.',
          'Trasforma il testo in una presentazione (8-15 diapositive). Formato: [{"titolo": "...", "punti": ["..."], "note": "cosa dire"}]. '
              'Massimo 5 punti brevi per diapositiva, niente invenzioni.\n\n$text');
    });
    if (out == null || !mounted) return;
    try {
      final json = jsonDecode(out.substring(out.indexOf('['), out.lastIndexOf(']') + 1)) as List;
      _mutate(() {
        for (final s in json) {
          final mm = s as Map;
          final slide = _deck!.newSlide('content');
          slide.items[0].text = '${mm['titolo'] ?? ''}';
          slide.items[1].text = ((mm['punti'] as List?) ?? []).join('\n');
          slide.notes = '${mm['note'] ?? ''}';
          _deck!.slides.add(slide);
        }
      });
      _snack('${json.length} diapositive aggiunte in fondo, con le note del relatore');
    } catch (_) {
      _snack('Non sono riuscito a creare le diapositive, riprova');
    }
  }

  Future<void> _aiSlides() async {
    final q = await askText(context, 'Crea diapositive con l\'AI', '', hint: 'Argomento, es. "Gestione della via aerea difficile, 6 slide"');
    if (q == null || q.trim().isEmpty || !mounted) return;
    final out = await withProgress(context, 'Preparo le diapositive…', () => AiQuick.ask(
        'Crei presentazioni chiare e accurate in italiano. Rispondi SOLO in JSON.',
        'Crea una presentazione su: $q. Formato: [{"titolo": "...", "punti": ["...", "..."], "note": "..."}]. Massimo 5 punti brevi per diapositiva.'));
    if (out == null || !mounted) return;
    try {
      final json = jsonDecode(out.substring(out.indexOf('['), out.lastIndexOf(']') + 1)) as List;
      _mutate(() {
        for (final s in json) {
          final m = s as Map;
          final slide = _deck!.newSlide('content');
          slide.items[0].text = '${m['titolo'] ?? ''}';
          slide.items[1].text = ((m['punti'] as List?) ?? []).join('\n');
          slide.notes = '${m['note'] ?? ''}';
          _deck!.slides.add(slide);
        }
      });
      _snack('${json.length} diapositive aggiunte in fondo');
    } catch (_) {
      _snack('Non sono riuscito a creare le diapositive, riprova');
    }
  }

  // ---------------------------------------------------------------------------
  // UI

  @override
  Widget build(BuildContext context) {
    final deck = _deck;
    if (deck == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final cs = Theme.of(context).colorScheme;
    final wide = MediaQuery.of(context).size.width >= 900;
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark ? const Color(0xFF101216) : const Color(0xFFE9E6E1),
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: const Color(0xFFC43E1C), borderRadius: BorderRadius.circular(6)),
            child: const Text('P', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(_nb!.title, overflow: TextOverflow.ellipsis)),
        ]),
        actions: [
          IconButton(tooltip: 'Annulla', icon: const Icon(Icons.undo), onPressed: _undo.isEmpty ? null : _undoAct),
          IconButton(tooltip: 'Ripeti', icon: const Icon(Icons.redo), onPressed: _redo.isEmpty ? null : _redoAct),
          IconButton(
            tooltip: 'Presenta',
            icon: const Icon(Icons.slideshow_rounded),
            onPressed: () => _present(),
          ),
          PresenceBar(nb: _nb!, where: () => 'Diapositiva ${_cur + 1}'),
          ClaudeButton(fileFor: _pptxPath),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'pptx', child: Text('Esporta PowerPoint (.pptx)')),
              PopupMenuItem(value: 'pdf', child: Text('Esporta PDF')),
              PopupMenuItem(value: 'print', child: Text('Stampa')),
              PopupMenuItem(value: 'history', child: Text('Versioni precedenti')),
              PopupMenuItem(value: 'png', child: Text('Diapositiva come immagine')),
              PopupMenuItem(value: 'ai', child: Text('Crea diapositive con l\'AI')),
              PopupMenuItem(value: 'present0', child: Text('Presenta dall\'inizio')),
              if (Platform.isWindows) PopupMenuItem(value: 'second', child: Text('Presenta su un secondo schermo (vista relatore)')),
              PopupMenuItem(value: 'record', child: Text('Registra la presentazione con la voce')),
              PopupMenuItem(value: 'recs', child: Text('Registrazioni salvate')),
              PopupMenuItem(value: 'remote', child: Text('Telecomando (su questo telefono)')),
              PopupMenuItem(value: 'rename', child: Text('Rinomina')),
            ],
          ),
        ],
      ),
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoAct,
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoAct,
          const SingleActivator(LogicalKeyboardKey.pageDown): () => _goTo(_cur + 1),
          const SingleActivator(LogicalKeyboardKey.pageUp): () => _goTo(_cur - 1),
          const SingleActivator(LogicalKeyboardKey.delete): () {
            if (_sel != null) _mutate(() => _slide.items.removeWhere((i) => i.id == _sel));
          },
        },
        child: Focus(
          autofocus: true,
          child: Column(children: [
            _ribbon(cs),
            Expanded(
              child: Row(children: [
                if (wide) SizedBox(width: 190, child: _thumbs(cs, vertical: true)),
                Expanded(
                  child: Column(children: [
                    Expanded(child: Center(child: Padding(padding: const EdgeInsets.all(14), child: _canvas()))),
                    if (_showNotes)
                      Container(
                        color: cs.surface,
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                        child: TextField(
                          controller: _notes,
                          minLines: 2,
                          maxLines: 5,
                          decoration: const InputDecoration(labelText: 'Note del relatore (le vedi solo tu mentre presenti)', border: OutlineInputBorder()),
                          onChanged: (_) {
                            _slide.notes = _notes.text;
                            _changed();
                          },
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
            if (!wide) SizedBox(height: 92, child: _thumbs(cs, vertical: false)),
          ]),
        ),
      ),
    );
  }

  Widget _canvas() {
    return AspectRatio(
      aspectRatio: _deck!.w / _deck!.h,
      child: LayoutBuilder(builder: (context, cons) {
        final size = cons.biggest;
        return DecoratedBox(
          decoration: BoxDecoration(boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.18), blurRadius: 14, offset: const Offset(0, 4))]),
          child: GestureDetector(
            onDoubleTap: () {
              final it = _item;
              if (it != null && it.kind != 'image') _editText(it);
            },
            child: Listener(
              onPointerDown: (e) => _down(e, size),
              onPointerMove: (e) => _move2(e, size),
              onPointerUp: _up,
              child: CustomPaint(
                size: size,
                painter: SlidePainter(_deck!, _slide, _dir, images: _images, selected: _mode == _Mode.select ? _sel : null, liveInk: _live, badges: true),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _thumbs(ColorScheme cs, {required bool vertical}) {
    final deck = _deck!;
    return Container(
      color: cs.surfaceContainerLow,
      child: ReorderableListView.builder(
        scrollDirection: vertical ? Axis.vertical : Axis.horizontal,
        padding: const EdgeInsets.all(8),
        itemCount: deck.slides.length + 1,
        buildDefaultDragHandles: false,
        onReorder: (a, b) {
          if (a >= deck.slides.length) return;
          if (b > deck.slides.length) b = deck.slides.length;
          _mutate(() {
            final s = deck.slides.removeAt(a);
            deck.slides.insert(b > a ? b - 1 : b, s);
          });
        },
        itemBuilder: (_, i) {
          if (i == deck.slides.length) {
            return Padding(
              key: const ValueKey('add'),
              padding: const EdgeInsets.all(6),
              child: OutlinedButton(onPressed: _newSlide, child: const Icon(Icons.add)),
            );
          }
          final s = deck.slides[i];
          final w = vertical ? 160.0 : 120.0;
          return ReorderableDelayedDragStartListener(
            key: ValueKey(s.id),
            index: i,
            child: GestureDetector(
              onTap: () => _goTo(i),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (vertical) SizedBox(width: 18, child: Text('${i + 1}', style: const TextStyle(fontSize: 11))),
                  Opacity(
                    opacity: s.hidden ? 0.4 : 1,
                    child: Container(
                      width: w,
                      height: w * deck.h / deck.w,
                      decoration: BoxDecoration(border: Border.all(color: i == _cur ? const Color(0xFFC43E1C) : cs.outlineVariant, width: i == _cur ? 2.5 : 1)),
                      child: CustomPaint(painter: SlidePainter(deck, s, _dir, images: _images)),
                    ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _ribbon(ColorScheme cs) {
    const tabs = ['Home', 'Inserisci', 'Formato', 'Disegna', 'Design'];
    Widget b(IconData i, String tip, VoidCallback? f, {bool on = false, String? label}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1),
          child: label == null
              ? IconButton(
                  tooltip: tip,
                  style: IconButton.styleFrom(backgroundColor: on ? cs.primaryContainer : null),
                  icon: Icon(i, size: 21),
                  onPressed: f)
              : TextButton.icon(onPressed: f, icon: Icon(i, size: 19), label: Text(label)),
        );
    final it = _item;
    final items = switch (_tab) {
      0 => [
          b(Icons.add_box_outlined, 'Nuova diapositiva', _newSlide, label: 'Nuova'),
          b(Icons.copy_all_outlined, 'Duplica', _duplicate, label: 'Duplica'),
          b(Icons.delete_outline, 'Elimina diapositiva', _delete, label: 'Elimina'),
          b(Icons.arrow_upward, 'Sposta prima', () => _move(-1)),
          b(Icons.arrow_downward, 'Sposta dopo', () => _move(1)),
          b(_slide.hidden ? Icons.visibility : Icons.visibility_off_outlined, 'Nascondi in presentazione',
              () => _mutate(() => _slide.hidden = !_slide.hidden), label: _slide.hidden ? 'Mostra' : 'Nascondi'),
          b(Icons.speaker_notes_outlined, 'Note del relatore', () => setState(() => _showNotes = !_showNotes), on: _showNotes, label: 'Note'),
          b(Icons.animation, 'Transizione', () async {
            final v = await pickFrom(context, 'Transizione d\'ingresso', {'': 'Nessuna', 'fade': 'Dissolvenza', 'slide': 'Scorrimento', 'zoom': 'Zoom'});
            if (v == null) return;
            final all = await pickFrom(context, 'Applica a', {'one': 'Questa diapositiva', 'all': 'Tutte le diapositive'});
            if (all == null) return;
            _mutate(() {
              for (final x in all == 'all' ? _deck!.slides : [_slide]) {
                x.transition = v;
              }
            });
          }, label: switch (_slide.transition) { 'fade' => 'Dissolvenza', 'slide' => 'Scorrimento', 'zoom' => 'Zoom', _ => 'Transizione' }),
        ],
      1 => [
          b(Icons.text_fields, 'Casella di testo', _addText, label: 'Testo'),
          b(Icons.category_outlined, 'Forma', _addShape, label: 'Forma'),
          b(Icons.image_outlined, 'Immagine', _insertImage, label: 'Immagine'),
          b(Icons.auto_awesome, 'Diapositive con l\'AI', _aiSlides, label: 'AI'),
          b(Icons.article_outlined, 'Diapositive da un documento o quaderno', _slidesFromFile, label: 'Da un file'),
          b(Icons.qr_code_2, 'Codice QR', _insertQr, label: 'QR'),
        ],
      2 => [
          b(Icons.auto_awesome_motion, 'Animazione: compare al clic', () => _itemStyle((x) {
                x.anim = x.anim > 0 ? 0 : _slide.steps + 1;
              }), on: (it?.anim ?? 0) > 0, label: (it?.anim ?? 0) > 0 ? 'Clic ${it!.anim}' : 'Animazione'),
          b(Icons.edit_note, 'Modifica testo', it == null || it.kind == 'image' ? null : () => _editText(it), label: 'Modifica'),
          b(Icons.format_bold, 'Grassetto', () => _itemStyle((x) => x.bold = !x.bold), on: it?.bold == true),
          b(Icons.format_italic, 'Corsivo', () => _itemStyle((x) => x.italic = !x.italic), on: it?.italic == true),
          b(Icons.format_underline, 'Sottolineato', () => _itemStyle((x) => x.underline = !x.underline), on: it?.underline == true),
          b(Icons.text_decrease, 'Più piccolo', () => _itemStyle((x) => x.size = math.max(8, x.size - 2))),
          b(Icons.text_increase, 'Più grande', () => _itemStyle((x) => x.size = math.min(120, x.size + 2))),
          b(Icons.format_color_text, 'Colore testo', () async {
            final c = await pickColor(context, 'Colore del testo');
            if (c != null && c != 0) _itemStyle((x) => x.color = c);
          }),
          b(Icons.format_color_fill, 'Riempimento', () async {
            final c = await pickColor(context, 'Riempimento');
            if (c != null) _itemStyle((x) => x.fill = c == 0 ? null : c);
          }),
          b(Icons.border_style, 'Bordo', () async {
            final c = await pickColor(context, 'Bordo');
            if (c != null) _itemStyle((x) => x.line = c == 0 ? null : c);
          }),
          b(Icons.format_align_left, 'Sinistra', () => _itemStyle((x) => x.align = 'l'), on: it?.align == 'l'),
          b(Icons.format_align_center, 'Centro', () => _itemStyle((x) => x.align = 'c'), on: it?.align == 'c'),
          b(Icons.format_align_right, 'Destra', () => _itemStyle((x) => x.align = 'r'), on: it?.align == 'r'),
          b(Icons.vertical_align_center, 'Centra in verticale', () => _itemStyle((x) => x.valign = x.valign == 'c' ? 't' : 'c'), on: it?.valign == 'c'),
          b(Icons.format_list_bulleted, 'Elenco puntato', () => _itemStyle((x) => x.bullets = !x.bullets), on: it?.bullets == true),
          b(Icons.flip_to_front, 'Porta in primo piano', () => _itemStyle((x) {
                _slide.items.remove(x);
                _slide.items.add(x);
              })),
          b(Icons.flip_to_back, 'Porta in fondo', () => _itemStyle((x) {
                _slide.items.remove(x);
                _slide.items.insert(0, x);
              })),
          b(Icons.control_point_duplicate, 'Duplica elemento', () => _itemStyle((x) {
                final c = x.copy(id: newId())
                  ..x += 20
                  ..y += 20;
                _slide.items.add(c);
                _sel = c.id;
              })),
          b(Icons.align_horizontal_center, 'Centra nella diapositiva', () => _itemStyle((x) => x.x = (_deck!.w - x.w) / 2)),
          b(Icons.delete_outline, 'Elimina elemento', it == null ? null : () => _mutate(() {
                _slide.items.remove(it);
                _sel = null;
              })),
        ],
      3 => [
          b(Icons.near_me_outlined, 'Seleziona', () => setState(() => _mode = _Mode.select), on: _mode == _Mode.select, label: 'Seleziona'),
          b(Icons.edit, 'Penna', () => setState(() => _mode = _Mode.pen), on: _mode == _Mode.pen),
          b(Icons.border_color, 'Evidenziatore', () => setState(() => _mode = _Mode.highlighter), on: _mode == _Mode.highlighter),
          b(Icons.cleaning_services_outlined, 'Gomma', () => setState(() => _mode = _Mode.eraser), on: _mode == _Mode.eraser),
          for (final c in const [0xFFC62828, 0xFF1B2A4A, 0xFF1D6F42, 0xFF2B579A, 0xFF000000])
            GestureDetector(
              onTap: () => setState(() {
                _penColor = c;
                _mode = _Mode.pen;
              }),
              child: Container(
                width: 24,
                height: 24,
                margin: const EdgeInsets.symmetric(horizontal: 4),
                decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: _penColor == c ? Colors.amber : Colors.transparent, width: 3)),
              ),
            ),
          b(Icons.layers_clear_outlined, 'Cancella tutto l\'inchiostro', () => _mutate(() => _slide.ink.clear()), label: 'Pulisci'),
        ],
      _ => [
          for (var i = 0; i < slideThemes.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: InkWell(
                onTap: () => _mutate(() => _deck!.applyTheme(i)),
                child: Container(
                  width: 74,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Color(slideThemes[i].bg),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: _deck!.theme == i ? Colors.amber : Colors.black26, width: _deck!.theme == i ? 2.5 : 1),
                  ),
                  child: Text(slideThemes[i].name, style: TextStyle(fontSize: 11, color: Color(slideThemes[i].title), fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          b(Icons.format_paint_outlined, 'Colore di sfondo', () async {
            final c = await pickColor(context, 'Sfondo della diapositiva');
            if (c != null) _mutate(() => _slide.bg = c == 0 ? null : c);
          }, label: 'Sfondo'),
          b(Icons.wallpaper, 'Applica lo sfondo a tutte', () => _mutate(() {
                for (final s in _deck!.slides) {
                  s.bg = _slide.bg;
                }
              }), label: 'A tutte'),
          b(Icons.aspect_ratio, 'Formato', () async {
            final v = await pickFrom(context, 'Formato', {'169': '16:9 (panoramico)', '43': '4:3 (standard)'});
            if (v == null) return;
            _mutate(() {
              final nh = v == '169' ? _deck!.w * 9 / 16 : _deck!.w * 3 / 4;
              final k = nh / _deck!.h;
              for (final s in _deck!.slides) {
                for (final it in s.items) {
                  it.y *= k;
                  it.h *= k;
                }
              }
              _deck!.h = nh;
            });
          }, label: 'Formato'),
        ],
    };
    return Container(
      color: cs.surface,
      child: Column(children: [
        SizedBox(
          height: 36,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
            for (var i = 0; i < tabs.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 4),
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(tabs[i]),
                  selected: _tab == i,
                  selectedColor: const Color(0xFFC43E1C).withOpacity(0.18),
                  onSelected: (_) => setState(() => _tab = i),
                ),
              ),
          ]),
        ),
        SizedBox(
          height: 46,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 6), children: [for (final w in items) Center(child: w)]),
        ),
        const Divider(height: 1),
      ]),
    );
  }
}

// -----------------------------------------------------------------------------
// Presentazione (con transizioni, animazioni, telecomando e registrazione)

class PresentScreen extends StatefulWidget {
  const PresentScreen({
    super.key,
    required this.deck,
    required this.images,
    this.start = 0,
    this.deckId = '',
    this.title = '',
    this.dir = '',
    this.record = false,
    this.playback,
    this.onRecorded,
  });
  final Deck deck;
  final Map<String, ui.Image> images;
  final int start;
  final String deckId, title, dir;
  final bool record;
  final Map<String, dynamic>? playback;
  final void Function(Map<String, dynamic> rec)? onRecorded;

  @override
  State<PresentScreen> createState() => _PresentScreenState();
}

class _PresentScreenState extends State<PresentScreen> {
  late List<Slide> _slides;
  int _i = 0, _step = 0;
  bool _notes = false, _pen = false, _black = false;
  final List<(Offset, int)> _laser = [];
  Timer? _laserTimer;
  final Map<String, List<Stroke>> _ink = {};
  List<double> _pts = [];
  int _hoverButtons = 0;
  final FocusNode _focus = FocusNode();
  DateTime _startTime = DateTime.now();
  Timer? _clock;
  StreamSubscription? _remote;
  // registrazione
  AudioRecorder? _rec;
  String _recFile = '';
  final List<List<dynamic>> _marks = [];
  final List<List<dynamic>> _inkEv = []; // [ms, slideId, 'add'|'clear', [x,y,...]]
  final List<List<dynamic>> _laserEv = []; // [ms, x, y]
  int _lastLaserRec = 0;
  // riproduzione
  AudioPlayer? _player;
  StreamSubscription? _posSub;
  Duration _pos = Duration.zero, _dur = Duration.zero;
  bool _playing = false;

  bool get _playback => widget.playback != null;
  Slide get _slide => _slides[_i];

  @override
  void initState() {
    super.initState();
    _slides = widget.deck.slides.where((s) => !s.hidden).toList();
    if (_slides.isEmpty) _slides = widget.deck.slides;
    final start = widget.deck.slides[widget.start.clamp(0, widget.deck.slides.length - 1)];
    _i = math.max(0, _slides.indexOf(start));
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    if (_playback) {
      _startPlayback();
    } else {
      _remote = RemoteControl.listenCommands((cmd, n) {
        switch (cmd) {
          case 'next':
            _next();
            break;
          case 'prev':
            _prev();
            break;
          case 'first':
            _goSlide(0);
            break;
          case 'black':
            setState(() => _black = !_black);
            break;
        }
      });
      _publish();
      if (widget.record) _startRecording();
    }
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _laserTimer?.cancel();
    _clock?.cancel();
    _remote?.cancel();
    _posSub?.cancel();
    _player?.dispose();
    if (!_playback) {
      RemoteControl.publish(deck: widget.deckId, title: widget.title, slide: _i, total: _slides.length, notes: '', on: false);
    }
    _focus.dispose();
    super.dispose();
  }

  void _publish() {
    if (_playback) return;
    RemoteControl.publish(deck: widget.deckId, title: widget.title, slide: _i, total: _slides.length, notes: _slide.notes, on: true);
  }

  void _mark() {
    if (_rec != null) _marks.add([DateTime.now().difference(_startTime).inMilliseconds, _slide.id, _step]);
  }

  void _goSlide(int i, {int step = 0}) {
    setState(() {
      _i = i.clamp(0, _slides.length - 1);
      _step = step;
    });
    _publish();
    _mark();
  }

  void _next() {
    if (_black) {
      setState(() => _black = false);
      return;
    }
    if (_step < _slide.steps) {
      setState(() => _step++);
      _mark();
    } else if (_i < _slides.length - 1) {
      _goSlide(_i + 1);
    }
  }

  void _prev() {
    if (_step > 0) {
      setState(() => _step--);
      _mark();
    } else if (_i > 0) {
      _goSlide(_i - 1, step: _slides[_i - 1].steps);
    }
  }

  Future<void> _startRecording() async {
    final r = AudioRecorder();
    if (!await r.hasPermission()) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Serve il permesso del microfono per registrare')));
      return;
    }
    _recFile = 'registrazione_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await r.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000), path: '${widget.dir}/$_recFile');
    _rec = r;
    _startTime = DateTime.now();
    _mark();
    setState(() {});
  }

  Future<void> _stopRecording() async {
    final r = _rec;
    if (r == null) return;
    _rec = null;
    await r.stop();
    await r.dispose();
    final dur = DateTime.now().difference(_startTime).inMilliseconds;
    widget.onRecorded?.call({
      'file': _recFile,
      'dur': dur,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'marks': _marks,
      if (_inkEv.isNotEmpty) 'ink': _inkEv,
      if (_laserEv.isNotEmpty) 'laser': _laserEv,
    });
  }

  Future<void> _startPlayback() async {
    final p = AudioPlayer();
    _player = p;
    _dur = Duration(milliseconds: (widget.playback!['dur'] as num?)?.toInt() ?? 0);
    final marks = ((widget.playback!['marks'] as List?) ?? []).map((e) => e as List).toList();
    final inkEv = ((widget.playback!['ink'] as List?) ?? []).map((e) => e as List).toList();
    final laserEv = ((widget.playback!['laser'] as List?) ?? []).map((e) => e as List).toList();
    _posSub = p.onPositionChanged.listen((d) {
      _pos = d;
      final ms = d.inMilliseconds;
      _ink.clear();
      for (final e in inkEv) {
        if ((e[0] as num) > ms) break;
        final id = '${e[1]}';
        if (e[2] == 'clear') {
          _ink.remove(id);
        } else {
          final xy = (e[3] as List).map((v) => (v as num).toDouble()).toList();
          (_ink[id] ??= []).add(Stroke(id: newId(), type: PenType.marker, color: 0xFFE53935, width: 4, opacity: 1, pts: [
            for (var j = 0; j + 1 < xy.length; j += 2) ...[xy[j], xy[j + 1], 0.5, 0, 0]
          ]));
        }
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      _laser
        ..clear()
        ..addAll([
          for (final e in laserEv)
            if ((e[0] as num) <= ms && ms - (e[0] as num) < 800)
              (Offset((e[1] as num).toDouble(), (e[2] as num).toDouble()), now - (ms - (e[0] as num).toInt()))
        ]);
      List? cur;
      for (final m in marks) {
        if ((m[0] as num) <= d.inMilliseconds) cur = m;
      }
      if (cur != null) {
        final idx = _slides.indexWhere((s) => s.id == cur![1]);
        if (idx >= 0 && (idx != _i || _step != (cur[2] as num).toInt())) {
          _i = idx;
          _step = (cur[2] as num).toInt();
        }
      }
      if (mounted) setState(() {});
    });
    p.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = false);
    });
    await p.play(DeviceFileSource('${widget.dir}/${widget.playback!['file']}'));
    if (mounted) setState(() => _playing = true);
  }

  int get _recMs => DateTime.now().difference(_startTime).inMilliseconds;

  void _addLaser(Offset p) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_rec != null && now - _lastLaserRec >= 30) {
      _lastLaserRec = now;
      _laserEv.add([_recMs, (p.dx * 10).round() / 10, (p.dy * 10).round() / 10]);
    }
    _laser.add((p, now));
    _laserTimer ??= Timer.periodic(const Duration(milliseconds: 33), (_) {
      final n = DateTime.now().millisecondsSinceEpoch;
      _laser.removeWhere((e) => n - e.$2 > 800);
      if (_laser.isEmpty) {
        _laserTimer?.cancel();
        _laserTimer = null;
      }
      if (mounted) setState(() {});
    });
  }

  Future<void> _exit() async {
    if (_rec != null) await _stopRecording();
    if (mounted) Navigator.pop(context);
  }

  Widget _transition(Widget child, Animation<double> a) {
    switch (_slide.transition) {
      case 'fade':
        return FadeTransition(opacity: a, child: child);
      case 'slide':
        return SlideTransition(position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: child);
      case 'zoom':
        return ScaleTransition(scale: Tween(begin: 0.85, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: FadeTransition(opacity: a, child: child));
      default:
        return child;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _slide;
    final elapsed = _playback ? _pos : DateTime.now().difference(_startTime);
    return PopScope(
      canPop: false,
      onPopInvoked: (did) {
        if (!did) _exit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: KeyboardListener(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: (e) {
            if (e is! KeyDownEvent || _playback) return;
            final k = e.logicalKey;
            if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.pageDown || k == LogicalKeyboardKey.enter) _next();
            if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.pageUp || k == LogicalKeyboardKey.backspace) _prev();
            if (k == LogicalKeyboardKey.keyB || k == LogicalKeyboardKey.period) setState(() => _black = !_black);
            if (k == LogicalKeyboardKey.escape) _exit();
          },
          child: Listener(
            onPointerHover: (e) {
              // tasto della S Pen: avanti
              final b = e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton);
              if (b != 0 && _hoverButtons == 0 && !_playback) _next();
              _hoverButtons = b;
            },
            child: Stack(children: [
              Center(
                child: AspectRatio(
                  aspectRatio: widget.deck.w / widget.deck.h,
                  child: LayoutBuilder(builder: (context, cons) {
                    final k = widget.deck.w / cons.maxWidth;
                    return GestureDetector(
                      onTapUp: (d) {
                        if (_pen || _playback) return;
                        d.localPosition.dx > cons.maxWidth * 0.35 ? _next() : _prev();
                      },
                      onHorizontalDragEnd: (d) {
                        if (_pen || _playback) return;
                        if ((d.primaryVelocity ?? 0) < -200) _next();
                        if ((d.primaryVelocity ?? 0) > 200) _prev();
                      },
                      onLongPressMoveUpdate: _pen ? null : (d) => _addLaser(d.localPosition * k),
                      onLongPressStart: _pen ? null : (d) => _addLaser(d.localPosition * k),
                      child: Listener(
                        onPointerDown: (e) {
                          if (!_pen) return;
                          final p = e.localPosition * k;
                          _pts = [p.dx, p.dy, 0.5, 0, 0];
                        },
                        onPointerMove: (e) {
                          if (!_pen || _pts.isEmpty) return;
                          final p = e.localPosition * k;
                          setState(() => _pts.addAll([p.dx, p.dy, 0.5, 0, 0]));
                        },
                        onPointerUp: (_) {
                          if (!_pen || _pts.isEmpty) return;
                          if (_rec != null) {
                            _inkEv.add([
                              _recMs,
                              s.id,
                              'add',
                              [for (var j = 0; j + 1 < _pts.length; j += 5) ...[(_pts[j] * 10).round() / 10, (_pts[j + 1] * 10).round() / 10]]
                            ]);
                          }
                          setState(() {
                            (_ink[s.id] ??= []).add(Stroke(id: newId(), type: PenType.marker, color: 0xFFE53935, width: 4, opacity: 1, pts: _pts));
                            _pts = [];
                          });
                        },
                        child: AnimatedSwitcher(
                          duration: Duration(milliseconds: s.transition.isEmpty ? 0 : 450),
                          transitionBuilder: _transition,
                          child: CustomPaint(
                            key: ValueKey(s.id),
                            painter: _PresentPainter(widget.deck, s, widget.images, _ink[s.id] ?? const [], _pts, _laser, _step),
                            size: Size.infinite,
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
              if (_black) const Positioned.fill(child: ColoredBox(color: Colors.black)),
              Positioned(
                left: 12,
                right: 12,
                bottom: 10,
                child: Row(children: [
                  _pill('${_i + 1} / ${_slides.length}'),
                  const SizedBox(width: 8),
                  _pill('${elapsed.inMinutes}:${(elapsed.inSeconds % 60).toString().padLeft(2, '0')}'
                      '${_playback ? ' / ${_dur.inMinutes}:${(_dur.inSeconds % 60).toString().padLeft(2, '0')}' : ''}'),
                  if (_rec != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(color: const Color(0xCCC62828), borderRadius: BorderRadius.circular(16)),
                      child: const Text('● REC', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                    ),
                  ],
                  const Spacer(),
                  if (_playback)
                    _btn(_playing ? Icons.pause : Icons.play_arrow, _playing ? 'Pausa' : 'Riprendi', () async {
                      if (_playing) {
                        await _player?.pause();
                      } else {
                        await _player?.resume();
                      }
                      setState(() => _playing = !_playing);
                    }),
                  if (!_playback) ...[
                    _btn(Icons.speaker_notes_outlined, 'Note', () => setState(() => _notes = !_notes), on: _notes),
                    _btn(Icons.edit, 'Penna', () => setState(() => _pen = !_pen), on: _pen),
                    _btn(Icons.layers_clear_outlined, 'Pulisci', () {
                      if (_rec != null) _inkEv.add([_recMs, s.id, 'clear', const []]);
                      setState(() => _ink.remove(s.id));
                    }),
                    _btn(Icons.dark_mode_outlined, 'Schermo nero (B)', () => setState(() => _black = !_black), on: _black),
                    _btn(Icons.replay, 'Azzera il tempo', () => setState(() => _startTime = DateTime.now())),
                  ],
                  _btn(Icons.close, _rec != null ? 'Termina e salva la registrazione' : 'Esci', _exit),
                ]),
              ),
              if (_notes)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 56,
                  child: Container(
                    constraints: const BoxConstraints(maxHeight: 180),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: const Color(0xE6202228), borderRadius: BorderRadius.circular(12)),
                    child: SingleChildScrollView(
                      child: Text(s.notes.isEmpty ? 'Nessuna nota per questa diapositiva' : s.notes,
                          style: const TextStyle(color: Colors.white, fontSize: 16, height: 1.35)),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _pill(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: const Color(0x99202228), borderRadius: BorderRadius.circular(16)),
        child: Text(t, style: const TextStyle(color: Colors.white70)),
      );

  Widget _btn(IconData i, String tip, VoidCallback f, {bool on = false}) => IconButton(
        tooltip: tip,
        onPressed: f,
        icon: Icon(i, color: on ? const Color(0xFFD4B47E) : Colors.white70),
      );
}

class _PresentPainter extends CustomPainter {
  _PresentPainter(this.deck, this.slide, this.images, this.ink, this.pts, this.laser, this.step);
  final Deck deck;
  final Slide slide;
  final Map<String, ui.Image> images;
  final List<Stroke> ink;
  final List<double> pts;
  final List<(Offset, int)> laser;
  final int step;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / deck.w;
    canvas.save();
    canvas.scale(k);
    paintSlide(canvas, deck, slide, images, step: step);
    final p = Paint()
      ..color = const Color(0xFFE53935)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    void line(List<double> v) {
      final path = Path();
      for (var i = 0; i + 1 < v.length; i += 5) {
        i == 0 ? path.moveTo(v[i], v[i + 1]) : path.lineTo(v[i], v[i + 1]);
      }
      canvas.drawPath(path, p);
    }

    for (final s in ink) {
      line(s.pts);
    }
    line(pts);
    final now = DateTime.now().millisecondsSinceEpoch;
    for (var i = 1; i < laser.length; i++) {
      final a = (1 - (now - laser[i].$2) / 800).clamp(0.0, 1.0);
      canvas.drawLine(laser[i - 1].$1, laser[i].$1, Paint()
        ..color = const Color(0xFFFF3B3B).withOpacity(a * 0.5)
        ..strokeWidth = 14
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
      canvas.drawLine(laser[i - 1].$1, laser[i].$1, Paint()
        ..color = const Color(0xFFFF5A5A).withOpacity(a)
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}


// -----------------------------------------------------------------------------
// Esportazione della registrazione come video MP4

class VideoExport {
  static const _ch = MethodChannel('folio/video');

  static Future<String?> build(Deck deck, Map<String, ui.Image> images, Map<String, dynamic> rec, String dir, String title,
      {required int height, required int bitrate, required void Function(double) onProgress, required bool Function() isCancelled}) async {
    // dimensioni multiple di 16, stesse proporzioni delle diapositive
    final h = (height ~/ 16) * 16;
    final w = ((h * deck.w / deck.h) / 16).round() * 16;
    final dur = (rec['dur'] as num?)?.toInt() ?? 0;
    List<List> listOf(String k) => ((rec[k] as List?) ?? []).map((e) => e as List).toList()
      ..sort((a, b) => (a[0] as num).compareTo(b[0] as num));
    final marks = listOf('marks');
    final inkEv = listOf('ink');
    final laserEv = listOf('laser');
    if (marks.isEmpty) marks.add([0, deck.slides.first.id, 0]);
    final out = '${(await getTemporaryDirectory()).path}/${safeName(title)}.mp4';
    if (await File(out).exists()) await File(out).delete();
    await _ch.invokeMethod('start', {'path': out, 'w': w, 'h': h, 'bitrate': bitrate, 'audio': '$dir/${rec['file']}'});

    Slide? slideOf(String id) => deck.slides.where((s) => s.id == id).firstOrNull;
    final k = w / deck.w;
    final inkPaint = Paint()
      ..color = const Color(0xFFE53935)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    // stato all'istante t
    Slide cur = slideOf('${marks.first[1]}') ?? deck.slides.first;
    var step = (marks.first[2] as num).toInt();
    final ink = <String, List<List<double>>>{};
    var mi = 0, ii = 0;
    void advance(int t) {
      while (mi < marks.length && (marks[mi][0] as num) <= t) {
        final s = slideOf('${marks[mi][1]}');
        if (s != null) {
          cur = s;
          step = (marks[mi][2] as num).toInt();
        }
        mi++;
      }
      while (ii < inkEv.length && (inkEv[ii][0] as num) <= t) {
        final e = inkEv[ii];
        if (e[2] == 'clear') {
          ink.remove('${e[1]}');
        } else {
          (ink['${e[1]}'] ??= []).add((e[3] as List).map((v) => (v as num).toDouble()).toList());
        }
        ii++;
      }
    }

    void drawSlide(Canvas c, Slide s, int st, {double opacity = 1, Offset shift = Offset.zero, double scale = 1, int? t}) {
      c.save();
      if (opacity < 1) c.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, opacity));
      c.translate(shift.dx + w * (1 - scale) / 2, shift.dy + h * (1 - scale) / 2);
      c.scale(k * scale);
      paintSlide(c, deck, s, images, step: st);
      for (final xy in ink[s.id] ?? const <List<double>>[]) {
        final path = Path();
        for (var j = 0; j + 1 < xy.length; j += 2) {
          j == 0 ? path.moveTo(xy[j], xy[j + 1]) : path.lineTo(xy[j], xy[j + 1]);
        }
        c.drawPath(path, inkPaint);
      }
      if (t != null) {
        final trail = [for (final e in laserEv) if ((e[0] as num) <= t && t - (e[0] as num) < 800) e];
        for (var j = 1; j < trail.length; j++) {
          final a = (1 - (t - (trail[j][0] as num)) / 800).clamp(0.0, 1.0);
          final p0 = Offset((trail[j - 1][1] as num).toDouble(), (trail[j - 1][2] as num).toDouble());
          final p1 = Offset((trail[j][1] as num).toDouble(), (trail[j][2] as num).toDouble());
          if ((p1 - p0).distance > 120) continue;
          c.drawLine(p0, p1, Paint()
            ..color = const Color(0xFFFF3B3B).withOpacity(a * 0.5)
            ..strokeWidth = 14
            ..strokeCap = StrokeCap.round
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
          c.drawLine(p0, p1, Paint()
            ..color = const Color(0xFFFF5A5A).withOpacity(a)
            ..strokeWidth = 5
            ..strokeCap = StrokeCap.round);
        }
      }
      if (opacity < 1) c.restore();
      c.restore();
    }

    Future<Uint8List> render(void Function(Canvas c) paint) async {
      final r = ui.PictureRecorder();
      final c = Canvas(r);
      c.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = Colors.black);
      paint(c);
      final img = await r.endRecording().toImage(w, h);
      final b = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      return b!.buffer.asUint8List();
    }

    // istanti in cui l'immagine cambia
    final times = <int>{0};
    for (final m in marks) {
      times.add((m[0] as num).toInt());
    }
    for (final e in inkEv) {
      times.add((e[0] as num).toInt());
    }
    for (final e in laserEv) {
      final t0 = ((e[0] as num).toInt() ~/ 67) * 67;
      for (var x = t0; x <= t0 + 870; x += 67) {
        times.add(x);
      }
    }
    final sorted = times.where((t) => t >= 0 && t <= dur).toList()..sort();
    final markTimes = {for (final m in marks) (m[0] as num).toInt()};

    var t = -1;
    Slide? shown;
    var blockedUntil = -1;
    try {
      for (final at in sorted) {
        if (isCancelled()) throw 'annullato';
        if (at <= t || at < blockedUntil) continue;
        // fotogrammi ripetuti ogni secondo nel tempo fermo
        for (var x = t + 1000; t >= 0 && x < at; x += 1000) {
          await _ch.invokeMethod('frame', {'rgba': null, 'pts': x});
        }
        final before = shown;
        advance(at);
        final s = cur, st = step;
        if (markTimes.contains(at) && before != null && before.id != s.id && s.transition.isNotEmpty) {
          const n = 12; // 450 ms a ~25 fps
          for (var f = 0; f <= n; f++) {
            final a = Curves.easeOutCubic.transform(f / n);
            final rgba = await render((c) {
              switch (s.transition) {
                case 'slide':
                  drawSlide(c, before, 1 << 20, shift: Offset(-w * a, 0));
                  drawSlide(c, s, st, shift: Offset(w * (1 - a), 0));
                  break;
                case 'zoom':
                  drawSlide(c, before, 1 << 20);
                  drawSlide(c, s, st, opacity: a, scale: 0.85 + 0.15 * a);
                  break;
                default:
                  drawSlide(c, before, 1 << 20);
                  drawSlide(c, s, st, opacity: a);
              }
            });
            await _ch.invokeMethod('frame', {'rgba': rgba, 'pts': at + f * 37});
          }
          t = at + 12 * 37;
          blockedUntil = t;
        } else {
          final rgba = await render((c) => drawSlide(c, s, st, t: at));
          await _ch.invokeMethod('frame', {'rgba': rgba, 'pts': at});
          t = at;
        }
        shown = s;
        onProgress(dur == 0 ? 1 : (at / dur).clamp(0.0, 0.98));
      }
      for (var x = t + 1000; x < dur; x += 1000) {
        if (isCancelled()) throw 'annullato';
        await _ch.invokeMethod('frame', {'rgba': null, 'pts': x});
      }
      await _ch.invokeMethod('finish', {'end': math.max(dur, t + 100)});
      onProgress(1);
      return out;
    } catch (e) {
      await _ch.invokeMethod('cancel').catchError((_) => null);
      if (isCancelled()) return null;
      rethrow;
    }
  }
}


// -----------------------------------------------------------------------------
// Secondo schermo: vista relatore qui, diapositive a schermo intero sul proiettore

class PresenterScreen extends StatefulWidget {
  const PresenterScreen({super.key, required this.deck, required this.images, required this.deckId, required this.title, this.start = 0});
  final Deck deck;
  final Map<String, ui.Image> images;
  final String deckId, title;
  final int start;
  @override
  State<PresenterScreen> createState() => _PresenterScreenState();
}

class _PresenterScreenState extends State<PresenterScreen> {
  ServerSocket? _server;
  Socket? _client;
  Process? _child;
  late List<Slide> _slides;
  int _i = 0, _step = 0;
  bool _black = false;
  final DateTime _start = DateTime.now();
  Timer? _clock;
  StreamSubscription? _remote;
  final FocusNode _focus = FocusNode();
  String _status = 'Apro la finestra del pubblico…';

  Slide get _slide => _slides[_i];

  @override
  void initState() {
    super.initState();
    _slides = widget.deck.slides.where((s) => !s.hidden).toList();
    if (_slides.isEmpty) _slides = widget.deck.slides;
    final st = widget.deck.slides[widget.start.clamp(0, widget.deck.slides.length - 1)];
    _i = math.max(0, _slides.indexOf(st));
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    _remote = RemoteControl.listenCommands((cmd, n) {
      if (cmd == 'next') _next();
      if (cmd == 'prev') _prev();
      if (cmd == 'black') _toggleBlack();
      if (cmd == 'first') _go(0);
    });
    _open();
  }

  Future<void> _open() async {
    try {
      final srv = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      _server = srv;
      srv.listen((c) {
        _client = c;
        if (mounted) setState(() => _status = 'Finestra del pubblico collegata');
        _send();
        c.listen((_) {}, onDone: () {
          if (mounted) setState(() => _status = 'La finestra del pubblico è stata chiusa');
          _client = null;
        }, onError: (_) {});
      });
      _child = await Process.start(Platform.resolvedExecutable, ['--folio-present', '--port=${srv.port}', '--deck=${widget.deckId}']);
    } catch (e) {
      if (mounted) setState(() => _status = 'Non riesco ad aprire la seconda finestra: $e');
    }
  }

  void _send() {
    final idx = widget.deck.slides.indexOf(_slide);
    try {
      _client?.write('${jsonEncode({'i': idx, 'st': _step, 'b': _black})}\n');
    } catch (_) {}
    RemoteControl.publish(deck: widget.deckId, title: widget.title, slide: _i, total: _slides.length, notes: _slide.notes, on: true);
  }

  void _go(int i, {int step = 0}) {
    setState(() {
      _i = i.clamp(0, _slides.length - 1);
      _step = step;
    });
    _send();
  }

  void _next() {
    if (_black) return _toggleBlack();
    if (_step < _slide.steps) {
      setState(() => _step++);
      _send();
    } else if (_i < _slides.length - 1) {
      _go(_i + 1);
    }
  }

  void _prev() {
    if (_step > 0) {
      setState(() => _step--);
      _send();
    } else if (_i > 0) {
      _go(_i - 1, step: _slides[_i - 1].steps);
    }
  }

  void _toggleBlack() {
    setState(() => _black = !_black);
    _send();
  }

  @override
  void dispose() {
    try {
      _client?.write('${jsonEncode({'q': 1})}\n');
      _client?.destroy();
    } catch (_) {}
    _server?.close();
    Future.delayed(const Duration(seconds: 2), () => _child?.kill());
    _clock?.cancel();
    _remote?.cancel();
    RemoteControl.publish(deck: widget.deckId, title: widget.title, slide: _i, total: _slides.length, notes: '', on: false);
    _focus.dispose();
    super.dispose();
  }

  Widget _slideView(Slide s, int step) => AspectRatio(
        aspectRatio: widget.deck.w / widget.deck.h,
        child: Container(
          decoration: BoxDecoration(border: Border.all(color: Colors.white24)),
          child: CustomPaint(painter: _PresentPainter(widget.deck, s, widget.images, const [], const [], const [], step)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final e = DateTime.now().difference(_start);
    final next = _step < _slide.steps ? (_slide, _step + 1) : (_i + 1 < _slides.length ? (_slides[_i + 1], 0) : null);
    return Scaffold(
      backgroundColor: const Color(0xFF15171C),
      appBar: AppBar(
        backgroundColor: const Color(0xFF15171C),
        foregroundColor: Colors.white,
        title: Text('Vista relatore · ${widget.title}'),
        actions: [
          Center(child: Text(_status, style: const TextStyle(color: Colors.white54, fontSize: 12))),
          const SizedBox(width: 12),
          IconButton(tooltip: 'Termina', icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
        ],
      ),
      body: KeyboardListener(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: (k) {
          if (k is! KeyDownEvent) return;
          final key = k.logicalKey;
          if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.enter) _next();
          if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.pageUp || key == LogicalKeyboardKey.backspace) _prev();
          if (key == LogicalKeyboardKey.keyB || key == LogicalKeyboardKey.period) _toggleBlack();
          if (key == LogicalKeyboardKey.escape) Navigator.pop(context);
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              flex: 3,
              child: Column(children: [
                Expanded(child: Center(child: Stack(children: [
                  _slideView(_slide, _step),
                  if (_black) const Positioned.fill(child: ColoredBox(color: Color(0xCC000000), child: Center(child: Text('Schermo nero', style: TextStyle(color: Colors.white70))))),
                ]))),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: FilledButton.tonal(onPressed: _prev, child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.chevron_left, size: 32)))),
                  const SizedBox(width: 10),
                  Expanded(
                      flex: 2,
                      child: FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC43E1C)),
                          onPressed: _next,
                          child: const Padding(padding: EdgeInsets.all(10), child: Icon(Icons.chevron_right, size: 40)))),
                  const SizedBox(width: 10),
                  OutlinedButton.icon(onPressed: _toggleBlack, icon: const Icon(Icons.dark_mode_outlined), label: const Text('Nero')),
                ]),
              ]),
            ),
            const SizedBox(width: 16),
            Expanded(
              flex: 2,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${e.inMinutes}:${(e.inSeconds % 60).toString().padLeft(2, '0')}   ·   ${_i + 1} / ${_slides.length}',
                    style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                const Text('Successiva', style: TextStyle(color: Colors.white54)),
                const SizedBox(height: 6),
                if (next != null) SizedBox(height: 170, child: _slideView(next.$1, next.$2)) else const Text('Fine', style: TextStyle(color: Colors.white70)),
                const SizedBox(height: 16),
                const Text('Note', style: TextStyle(color: Colors.white54)),
                const SizedBox(height: 6),
                Expanded(
                  child: SingleChildScrollView(
                    child: Text(_slide.notes.isEmpty ? 'Nessuna nota' : _slide.notes,
                        style: const TextStyle(color: Colors.white, fontSize: 20, height: 1.4)),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Finestra del pubblico (processo separato, a schermo intero sul secondo monitor).
class AudienceScreen extends StatefulWidget {
  const AudienceScreen({super.key, required this.port, required this.deckId});
  final int port;
  final String deckId;
  @override
  State<AudienceScreen> createState() => _AudienceScreenState();
}

class _AudienceScreenState extends State<AudienceScreen> {
  Deck? _deck;
  Map<String, ui.Image> _images = {};
  int _i = 0, _step = 0;
  bool _black = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final d = await Storage.instance.loadOffice(widget.deckId);
      final dir = (await Storage.instance.dirOf(widget.deckId)).path;
      final deck = Deck.fromJson(d);
      final imgs = await loadDeckImages(deck, dir);
      setState(() {
        _deck = deck;
        _images = imgs;
      });
      final s = await Socket.connect(InternetAddress.loopbackIPv4, widget.port);
      s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
        final m = jsonDecode(line) as Map;
        if (m['q'] == 1) exit(0);
        if (!mounted) return;
        setState(() {
          _i = (m['i'] as num?)?.toInt() ?? _i;
          _step = (m['st'] as num?)?.toInt() ?? 0;
          _black = m['b'] == true;
        });
      }, onDone: () => exit(0), onError: (_) => exit(0));
    } catch (_) {
      exit(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _deck;
    if (d == null || d.slides.isEmpty) return const Scaffold(backgroundColor: Colors.black);
    final s = d.slides[_i.clamp(0, d.slides.length - 1)];
    return Scaffold(
      backgroundColor: Colors.black,
      body: _black
          ? const SizedBox.expand()
          : Center(
              child: AspectRatio(
                aspectRatio: d.w / d.h,
                child: AnimatedSwitcher(
                  duration: Duration(milliseconds: s.transition.isEmpty ? 0 : 450),
                  transitionBuilder: (child, a) => switch (s.transition) {
                    'slide' => SlideTransition(
                        position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: child),
                    'zoom' => ScaleTransition(
                        scale: Tween(begin: 0.85, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
                        child: FadeTransition(opacity: a, child: child)),
                    _ => FadeTransition(opacity: a, child: child),
                  },
                  child: CustomPaint(
                    key: ValueKey(s.id),
                    painter: _PresentPainter(d, s, _images, const [], const [], const [], _step),
                    size: Size.infinite,
                  ),
                ),
              ),
            ),
    );
  }
}
