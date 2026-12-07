import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'editor_controller.dart';
import 'ai.dart';
import 'ai_screen.dart';
import 'export.dart';
import 'forms_screen.dart';
import 'main.dart' show AppColors, display;
import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'pages_screen.dart';
import 'storage.dart';
import 'search_index.dart';
import 'smart_ink.dart';
import 'doc_screen.dart';
import 'sync.dart';
import 'tool_sheets.dart';

/// Progetto Claude dedicato all'app, per le modifiche più impegnative.
const String claudeProjectUrl =
    'https://claude.ai/project/01a24c12-1175-7187-8d6f-846f5026922f';

class EditorScreen extends StatefulWidget {
  const EditorScreen(
      {super.key, required this.notebookId, this.initialPage = 0, this.restricted = false});
  final String notebookId;
  final int initialPage;

  /// Nota rapida dalla schermata di blocco: solo la pagina nuova, niente menu.
  final bool restricted;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  EditorController? _ctl;
  MediaCache? _media;
  bool _busy = false;

  // Note vocali
  final AudioRecorder _recorder = AudioRecorder();
  int? _recStart;
  String? _recFile;
  int? _recPage;
  Timer? _recTimer;
  final AudioPlayer _player = AudioPlayer();
  PageItem? _playing;
  Duration _pos = Duration.zero;
  bool _isPlaying = false;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<void>? _doneSub;
  StreamSubscription<String>? _remoteSub;
  String? _error;

  final TransformationController _tc = TransformationController();
  Set<int> _visible = {0, 1};
  double _zoom = 1;
  int _current = 0;

  // Geometria calcolata nel layout.
  List<double> _tops = [];
  List<double> _heights = [];
  double _vh = 0;

  // Presentazione, righello, timer di studio
  bool _present = false;
  final GlobalKey _viewerKey = GlobalKey();
  Timer? _studyTimer;
  DateTime? _studyEnd;
  bool _studyBreak = false;
  int _studyWork = 25, _studyRest = 5;

  static const double _gap = 20;
  static const double _topPad = 16;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
    _load();
  }

  Future<void> _load() async {
    try {
      final nb = await Storage.instance.load(widget.notebookId);
      final ctl = EditorController(nb);
      await ctl.loadSettings();
      final media = MediaCache((await Storage.instance.dirOf(nb.id)).path);
      ctl.addListener(_onCtl);
      if (!mounted) return;
      setState(() {
        _ctl = ctl;
        _media = media;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _onTransform();
        final ip = widget.initialPage;
        if (ip > 0 && ip < _tops.length) {
          _tc.value = Matrix4.identity()..translate(0.0, -_tops[ip] + 8);
        }
      });
      _remoteSub = SyncService.instance.remoteChanges.stream.listen((id) async {
        if (id != nb.id || !mounted) return;
        try {
          final fresh = await Storage.instance.load(nb.id);
          _ctl?.replaceFromRemote(fresh);
        } catch (_) {}
      });
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  void _onCtl() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tc.removeListener(_onTransform);
    _tc.dispose();
    _recTimer?.cancel();
    _studyTimer?.cancel();
    if (_present) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (_recStart != null) _recorder.stop();
    _recorder.dispose();
    _posSub?.cancel();
    _doneSub?.cancel();
    _remoteSub?.cancel();
    _player.dispose();
    final ctl = _ctl;
    if (ctl != null) {
      ctl.removeListener(_onCtl);
      final media = _media;
      ctl.saveNow().whenComplete(() {
        if (media != null) {
          SearchIndex.update(ctl.notebook, media).whenComplete(media.dispose);
        }
        ctl.dispose();
      });
    } else {
      _media?.dispose();
    }
    super.dispose();
  }

  void _onTransform() {
    if (_tops.isEmpty || _vh == 0) return;
    final scale = _tc.value.getMaxScaleOnAxis();
    final top = _tc.toScene(Offset.zero).dy;
    final bottom = _tc.toScene(Offset(0, _vh)).dy;
    final margin = (bottom - top) * 0.6;
    final vis = <int>{};
    var current = _current;
    final center = (top + bottom) / 2;
    for (var i = 0; i < _tops.length; i++) {
      final a = _tops[i], b = _tops[i] + _heights[i];
      if (b >= top - margin && a <= bottom + margin) vis.add(i);
      if (center >= a - _gap && center <= b) current = i;
    }
    final zq = (scale * 4).round() / 4;
    if (!_setEq(vis, _visible) || zq != _zoom || current != _current) {
      setState(() {
        _visible = vis;
        _zoom = zq;
        _current = current;
      });
    }
  }

  static bool _setEq(Set<int> a, Set<int> b) =>
      a.length == b.length && a.containsAll(b);

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final ctl = _ctl;
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('Impossibile aprire il quaderno:\n$_error')),
      );
    }
    if (ctl == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final nb = ctl.notebook;
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? AppColors.deskDark
          : AppColors.deskLight,
      appBar: _present ? null : widget.restricted ? _restrictedBar(ctl) : AppBar(
        backgroundColor: Theme.of(context).brightness == Brightness.dark
            ? AppColors.deskDark
            : AppColors.deskLight,
        titleSpacing: 0,
        title: InkWell(
          onTap: _rename,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(nb.title,
                overflow: TextOverflow.ellipsis,
                style: display(21, color: Theme.of(context).colorScheme.onSurface)),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Annulla',
            icon: const Icon(Icons.undo),
            onPressed: ctl.canUndo ? ctl.undo : null,
          ),
          IconButton(
            tooltip: 'Ripeti',
            icon: const Icon(Icons.redo),
            onPressed: ctl.canRedo ? ctl.redo : null,
          ),
          IconButton(
            tooltip: 'AI: domande, riassunti, flashcard',
            icon: const Icon(Icons.auto_awesome_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => AiScreen(
                    ctl: ctl, media: _media!, currentPage: _current))),
          ),
          IconButton(
            tooltip: _recStart == null ? 'Registra nota vocale' : 'Ferma registrazione',
            icon: Icon(_recStart == null ? Icons.mic_none : Icons.stop_circle,
                color: _recStart == null ? null : Colors.red),
            onPressed: _recStart == null ? _startRecording : _stopRecording,
          ),
          IconButton(
            tooltip: 'Inserisci foto, video…',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: _insertMenu,
          ),
          IconButton(
            tooltip: 'Aggiungi pagina',
            icon: const Icon(Icons.note_add_outlined),
            onPressed: () => _addPage(withTemplate: false),
          ),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'pages', child: Text('Pagine…')),
              const PopupMenuItem(
                  value: 'export', child: Text('Esporta / condividi PDF')),
              const PopupMenuItem(
                  value: 'claude', child: Text('Invia a Claude')),
              if (nb.pages.any((p) => p.isPdf))
                const PopupMenuItem(value: 'forms', child: Text('Compila modulo PDF')),
              const PopupMenuItem(
                  value: 'project', child: Text('Apri il progetto in Claude')),
              const PopupMenuDivider(),
              const PopupMenuItem(
                  value: 'addT', child: Text('Aggiungi pagina con modello…')),
              if (!nb.pages[_current.clamp(0, nb.pages.length - 1)].isPdf)
                const PopupMenuItem(
                    value: 'template', child: Text('Modello di questa pagina…')),
              const PopupMenuItem(
                  value: 'delete', child: Text('Elimina questa pagina')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'tidy', child: Text('Riordina la pagina con l\'AI')),
              const PopupMenuItem(value: 'present', child: Text('Presentazione')),
              CheckedPopupMenuItem(
                value: 'ruler',
                checked: ctl.ruler.value != null,
                child: const Text('Righello'),
              ),
              PopupMenuItem(
                  value: 'timer',
                  child: Text(_studyEnd == null ? 'Timer di studio…' : 'Ferma il timer di studio')),
              PopupMenuItem(
                  value: 'lock', child: Text(nb.isLocked ? 'Protezione con PIN…' : 'Proteggi con PIN…')),
              const PopupMenuDivider(),
              CheckedPopupMenuItem(
                value: 'textflow',
                checked: ctl.textFlowMode,
                child: const Text('Testo dall\'inizio del foglio'),
              ),
              const PopupMenuItem(value: 'paper', child: Text('Sensazione di carta…')),
              CheckedPopupMenuItem(
                value: 'gestures',
                checked: ctl.penGestures,
                child: const Text('Gesti della penna'),
              ),
              CheckedPopupMenuItem(
                value: 'shapes',
                checked: ctl.shapeRecognition,
                child: const Text('Forme automatiche'),
              ),
              CheckedPopupMenuItem(
                value: 'finger',
                checked: ctl.fingerDraw,
                child: const Text('Scrivi anche con il dito'),
              ),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              if (!_present) _Toolbar(ctl: ctl, onEraserSheet: _eraserSheet, restricted: widget.restricted),
              if (!_present) _ContextBar(ctl: ctl),
              if (_recStart != null) _recBanner(),
              Expanded(child: _viewer(ctl)),
              if (_playing != null) _playerBar(),
            ],
          ),
          if (_busy)
            const ColoredBox(
              color: Colors.black26,
              child: Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
    );
  }

  List<PageModel> _pagesOf(EditorController ctl) {
    final all = ctl.notebook.pages;
    if (!widget.restricted || all.isEmpty) return all;
    return [all[widget.initialPage.clamp(0, all.length - 1)]];
  }

  Widget _viewer(EditorController ctl) {
    final pages = _pagesOf(ctl);
    final isBoard = pages.any((p) => p.kind == 'board');
    return LayoutBuilder(builder: (context, cons) {
      final vw = cons.maxWidth;
      _vh = cons.maxHeight;
      final baseW = math.min(vw - 24, 1000.0);
      final left = (vw - baseW) / 2;
      final tops = <double>[];
      final heights = <double>[];
      final widths = <double>[];
      var y = _topPad;
      var maxW = vw;
      for (final p in pages) {
        // la lavagna mantiene la scala anche quando si allarga
        final dw = p.kind == 'board' ? baseW * p.w / 1600 : baseW;
        final h = dw * p.h / p.w;
        tops.add(y);
        heights.add(h);
        widths.add(dw);
        maxW = math.max(maxW, dw + 24);
        y += h + _gap;
      }
      final total = y + 80;
      _tops = tops;
      _heights = heights;
      return Stack(
        children: [
          InteractiveViewer(
            key: _viewerKey,
            transformationController: _tc,
            constrained: false,
            minScale: isBoard ? 0.2 : 1,
            maxScale: isBoard ? 10 : 6,
            child: SizedBox(
              width: maxW,
              height: total,
              child: Stack(
                children: [
                  for (var i = 0; i < pages.length; i++)
                    Positioned(
                      key: ValueKey(pages[i].id),
                      left: widths[i] > baseW ? 12 : left,
                      top: tops[i],
                      child: PageCanvas(
                        page: pages[i],
                        controller: ctl,
                        displayWidth: widths[i],
                        visible: _visible.contains(i),
                        zoom: _zoom,
                        media: _media!,
                        onOpenItem: _openItem,
                      ),
                    ),
                ],
              ),
            ),
          ),
          _RulerOverlay(ctl: ctl),
          if (_studyEnd != null)
            Positioned(top: 8, left: 12, child: _studyPill()),
          if (_present)
            Positioned(right: 12, bottom: 56, child: _presentBar(ctl)),
          if (!_present)
          Positioned(
            bottom: 12,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color(0xCC1B2A4A),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0x55D4B47E)),
                ),
                child: Text(
                  widget.restricted
                      ? 'Nota rapida'
                      : isBoard
                          ? 'Lavagna · si allarga mentre scrivi'
                          : 'Pagina ${_current + 1} di ${pages.length}',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ),
          ),
        ],
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Azioni

  Future<void> _rename() async {
    final ctl = _ctl!;
    final c = TextEditingController(text: ctl.notebook.title);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rinomina'),
        content: TextField(
          controller: c,
          autofocus: true,
          onSubmitted: (s) => Navigator.pop(ctx, s),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text),
              child: const Text('Salva')),
        ],
      ),
    );
    if (v != null && v.trim().isNotEmpty) ctl.rename(v.trim());
  }

  Future<void> _addPage({required bool withTemplate}) async {
    final ctl = _ctl!;
    final cur = ctl.notebook.pages[_current.clamp(0, ctl.notebook.pages.length - 1)];
    if (withTemplate) {
      final r = await showTemplateSheet(
        context,
        cur.isPdf ? PageTemplate.lines : cur.template,
        cur.isPdf ? 0xFFFFFFFF : cur.paper,
        title: 'Nuova pagina',
        action: 'Aggiungi',
      );
      if (r == null) return;
      ctl.insertBlankPage(_current, template: r.$1, paper: r.$2, date: r.$3);
    } else {
      ctl.insertBlankPage(_current);
    }
    _snack('Pagina aggiunta dopo la pagina ${_current + 1}');
  }

  Future<void> _menu(String v) async {
    final ctl = _ctl!;
    final idx = _current.clamp(0, ctl.notebook.pages.length - 1);
    switch (v) {
      case 'addT':
        await _addPage(withTemplate: true);
        break;
      case 'template':
        final p = ctl.notebook.pages[idx];
        final r = await showTemplateSheet(context, p.template, p.paper, initialDate: p.date);
        if (r != null) ctl.setTemplate(idx, r.$1, r.$2, r.$3);
        break;
      case 'delete':
        if (ctl.notebook.pages.length <= 1) {
          _snack('Il quaderno deve avere almeno una pagina');
          return;
        }
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Eliminare la pagina ${idx + 1}?'),
            content: const Text(
                'La pagina e le sue annotazioni verranno eliminate. Il PDF originale resta intatto.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Annulla')),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Elimina')),
            ],
          ),
        );
        if (ok == true) ctl.deletePage(idx);
        break;
      case 'pages':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PagesScreen(ctl: ctl, media: _media!)));
        setState(() {});
        break;
      case 'export':
        await _export(forClaude: false);
        break;
      case 'claude':
        await _export(forClaude: true);
        break;
      case 'forms':
        final src = ctl.notebook.pages
            .firstWhere((p) => p.isPdf, orElse: () => ctl.notebook.pages.first)
            .src;
        final dir = (await Storage.instance.dirOf(ctl.notebook.id)).path;
        if (!mounted) return;
        final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
            builder: (_) => FormsScreen(pdfPath: '$dir/$src')));
        if (changed == true) {
          _media?.reloadPdf(src);
          setState(() {});
          _snack('Modulo salvato nel PDF');
        }
        break;
      case 'project':
        await launchUrl(Uri.parse(claudeProjectUrl),
            mode: LaunchMode.externalApplication);
        break;
      case 'tidy':
        await _tidyPage();
        break;
      case 'paper':
        await _paperSheet();
        break;
      case 'present':
        _setPresent(true);
        break;
      case 'ruler':
        _toggleRuler();
        break;
      case 'timer':
        if (_studyEnd != null) {
          _stopStudy();
        } else {
          await _studySheet();
        }
        break;
      case 'lock':
        if (await NotebookLock.configure(context, ctl.notebook)) {
          ctl.pagesChanged();
          _snack(ctl.notebook.isLocked ? 'Quaderno protetto con PIN' : 'Protezione rimossa');
        }
        break;
      case 'textflow':
        ctl.textFlowMode = !ctl.textFlowMode;
        ctl.settingsChanged();
        if (ctl.textFlowMode) ctl.setTool(Tool.text);
        _snack(ctl.textFlowMode
            ? 'Testo: tocca il foglio e scrivi dall\'inizio, come in Word'
            : 'Testo: scrivi dove tocchi');
        break;
      case 'gestures':
        ctl.penGestures = !ctl.penGestures;
        ctl.settingsChanged();
        _snack(ctl.penGestures
            ? 'Gesti attivi: scarabocchia per cancellare, cerchia e tieni ferma la penna per selezionare'
            : 'Gesti della penna disattivati');
        break;
      case 'shapes':
        ctl.shapeRecognition = !ctl.shapeRecognition;
        ctl.settingsChanged();
        _snack(ctl.shapeRecognition
            ? 'Forme automatiche attive: tieni ferma la penna a fine tratto'
            : 'Forme automatiche disattivate');
        break;
      case 'finger':
        ctl.fingerDraw = !ctl.fingerDraw;
        ctl.settingsChanged();
        _snack(ctl.fingerDraw
            ? 'Ora scrivi anche con il dito (usa la mano per scorrere)'
            : 'Solo penna: con il dito scorri e ingrandisci');
        break;
    }
  }

  Future<void> _export({required bool forClaude}) async {
    final ctl = _ctl!;
    var flatten = false;
    final pw = TextEditingController();
    if (!forClaude) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => AlertDialog(
            title: const Text('Esporta PDF'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Appiattisci le pagine'),
                  subtitle: const Text(
                      'Pagine come immagini: le parti oscurate spariscono davvero, ma il testo non è più selezionabile'),
                  value: flatten,
                  onChanged: (v) => setS(() => flatten = v),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: pw,
                  obscureText: true,
                  decoration: const InputDecoration(
                      labelText: 'Password (facoltativa)',
                      helperText: 'Servirà per aprire il PDF'),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Esporta')),
            ],
          ),
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      await ctl.saveNow();
      final path = await PdfExporter.export(ctl.notebook,
          media: _media, flatten: flatten, password: pw.text.isEmpty ? null : pw.text);
      if (!mounted) return;
      setState(() => _busy = false);
      await Share.shareXFiles(
        [XFile(path, mimeType: 'application/pdf')],
        subject: ctl.notebook.title,
        text: forClaude
            ? 'Quaderno "${ctl.notebook.title}" da App Studio'
            : null,
      );
      if (forClaude) {
        _snack('Scegli Claude nel menu di condivisione');
      }
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _snack('Esportazione non riuscita: $e');
    }
  }

  void _insertMenu() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Foto dalla galleria'),
              onTap: () {
                Navigator.pop(ctx);
                _insertImage(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Scatta una foto'),
              onTap: () {
                Navigator.pop(ctx);
                _insertImage(ImageSource.camera);
              },
            ),
            if (Platform.isAndroid)
              ListTile(
                leading: const Icon(Icons.document_scanner_outlined),
                title: const Text('Scansiona documento'),
                subtitle: const Text('Aggiunge le pagine scansionate dopo questa'),
                onTap: () {
                  Navigator.pop(ctx);
                  _scanIntoNotebook();
                },
              ),
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: const Text('Video'),
              onTap: () {
                Navigator.pop(ctx);
                _insertVideo();
              },
            ),
            ListTile(
              leading: const Icon(Icons.draw_outlined),
              title: const Text('Firma'),
              subtitle: const Text('Inserisci la tua firma salvata o creane una'),
              onTap: () {
                Navigator.pop(ctx);
                _insertSignature();
              },
            ),
            ListTile(
              leading: const Icon(Icons.text_fields),
              title: const Text('Casella di testo'),
              subtitle: const Text('Poi tocca la pagina dove vuoi scrivere'),
              onTap: () {
                Navigator.pop(ctx);
                _ctl!.setTool(Tool.text);
              },
            ),
          ],
        ),
      ),
    );
  }

  PageModel get _currentPage {
    final nb = _ctl!.notebook;
    return nb.pages[_current.clamp(0, nb.pages.length - 1)];
  }

  Future<void> _insertImage(ImageSource src) async {
    final ctl = _ctl!;
    final x = await ImagePicker().pickImage(source: src, maxWidth: 2400, imageQuality: 88);
    if (x == null) return;
    final name = await Storage.instance.addMedia(ctl.notebook.id, x.path, 'img');
    final bytes = await File(x.path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final iw = frame.image.width.toDouble(), ih = frame.image.height.toDouble();
    frame.image.dispose();
    final page = _currentPage;
    final w = page.w * 0.6;
    final h = w * ih / iw;
    ctl.addItem(
      page,
      PageItem(
        id: newId(),
        kind: 'image',
        x: (page.w - w) / 2,
        y: math.max(20, (page.h - h) / 3),
        w: w,
        h: h,
        file: name,
      ),
    );
    ctl.setTool(Tool.lasso);
    _snack('Foto inserita: con il lazo puoi spostarla e ridimensionarla');
  }

  Future<void> _insertSignature() async {
    final ctl = _ctl!;
    final saved = await SignaturePad.savedFile();
    String? path;
    if (await saved.exists()) {
      if (!mounted) return;
      final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Image.file(saved, height: 90, key: UniqueKey()),
              ),
              ListTile(
                  leading: const Icon(Icons.check),
                  title: const Text('Usa questa firma'),
                  onTap: () => Navigator.pop(ctx, 'use')),
              ListTile(
                  leading: const Icon(Icons.edit),
                  title: const Text('Crea una nuova firma'),
                  onTap: () => Navigator.pop(ctx, 'new')),
            ],
          ),
        ),
      );
      if (choice == null) return;
      if (choice == 'use') path = saved.path;
    }
    if (path == null) {
      if (!mounted) return;
      path = await showDialog<String>(context: context, builder: (_) => const SignaturePad());
      if (path == null) return;
    }
    final name = await Storage.instance.addMedia(ctl.notebook.id, path, 'firma');
    final page = _currentPage;
    final w = page.w * 0.3;
    ctl.addItem(
      page,
      PageItem(
          id: newId(), kind: 'image', x: page.w - w - 40, y: page.h - w * 0.42 - 60,
          w: w, h: w * 200 / 480, file: name),
    );
    ctl.setTool(Tool.lasso);
    _snack('Firma inserita: spostala con il lazo dove serve');
  }

  Future<void> _insertVideo() async {
    final ctl = _ctl!;
    final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
    if (x == null) return;
    setState(() => _busy = true);
    try {
      final name = await Storage.instance.addMedia(ctl.notebook.id, x.path, 'vid');
      final page = _currentPage;
      final w = page.w * 0.6;
      final h = w * 9 / 16;
      ctl.addItem(
        page,
        PageItem(
          id: newId(),
          kind: 'video',
          x: (page.w - w) / 2,
          y: math.max(20, (page.h - h) / 3),
          w: w,
          h: h,
          file: name,
        ),
      );
      _snack('Video inserito: toccalo con il dito per guardarlo');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // Note vocali sincronizzate con la scrittura

  Future<void> _startRecording() async {
    if (!await _recorder.hasPermission()) {
      _snack('Serve il permesso del microfono');
      return;
    }
    final dir = (await Storage.instance.dirOf(_ctl!.notebook.id)).path;
    final name = 'aud_${newId()}.m4a';
    await _recorder.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 96000),
      path: '$dir/$name',
    );
    PaperFeel.muted = true;
    setState(() {
      _recStart = DateTime.now().millisecondsSinceEpoch;
      _recFile = name;
      _recPage = _current;
    });
    _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _stopRecording() async {
    final start = _recStart, file = _recFile;
    _recTimer?.cancel();
    await _recorder.stop();
    PaperFeel.muted = false;
    if (start == null || file == null) return;
    final dur = DateTime.now().millisecondsSinceEpoch - start;
    final ctl = _ctl!;
    final page = ctl.notebook.pages[(_recPage ?? _current).clamp(0, ctl.notebook.pages.length - 1)];
    final n = page.items.where((i) => i.kind == 'audio').length;
    ctl.addItem(
      page,
      PageItem(
        id: newId(),
        kind: 'audio',
        x: 20,
        y: 20 + n * 34.0,
        w: 170,
        h: 28,
        file: file,
        duration: dur,
        st: start,
      ),
    );
    setState(() {
      _recStart = null;
      _recFile = null;
    });
    _snack('Nota vocale salvata: toccala per riascoltarla insieme alla scrittura');
  }

  Widget _recBanner() {
    final secs = ((DateTime.now().millisecondsSinceEpoch - (_recStart ?? 0)) / 1000).floor();
    return Material(
      color: const Color(0xFFFFEBEE),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            const Icon(Icons.fiber_manual_record, color: Colors.red, size: 16),
            const SizedBox(width: 8),
            Text('Registrazione ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}',
                style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('Scrivi pure: i tratti restano collegati all\'audio',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.black54)),
            ),
            TextButton(onPressed: _stopRecording, child: const Text('Stop')),
          ],
        ),
      ),
    );
  }

  Future<void> _playAudio(PageItem it) async {
    final dir = (await Storage.instance.dirOf(_ctl!.notebook.id)).path;
    await _player.stop();
    _posSub?.cancel();
    _doneSub?.cancel();
    setState(() {
      _playing = it;
      _pos = Duration.zero;
      _isPlaying = true;
    });
    _posSub = _player.onPositionChanged.listen((d) {
      if (!mounted) return;
      setState(() => _pos = d);
      _ctl!.playback.value = PlaybackState(it.st, it.st + it.duration, it.st + d.inMilliseconds);
    });
    _doneSub = _player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() => _isPlaying = false);
      _ctl!.playback.value = null;
    });
    await _player.play(DeviceFileSource('$dir/${it.file}'));
  }

  void _closePlayer() {
    _player.stop();
    _ctl!.playback.value = null;
    setState(() {
      _playing = null;
      _isPlaying = false;
    });
  }

  Widget _playerBar() {
    final it = _playing!;
    final total = Duration(milliseconds: math.max(1, it.duration));
    String f(Duration d) =>
        '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
    return Material(
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              IconButton(
                icon: Icon(_isPlaying ? Icons.pause : Icons.play_arrow),
                onPressed: () async {
                  if (_isPlaying) {
                    await _player.pause();
                    setState(() => _isPlaying = false);
                  } else {
                    if (_pos >= total) {
                      await _playAudio(it);
                    } else {
                      await _player.resume();
                      setState(() => _isPlaying = true);
                    }
                  }
                },
              ),
              Text(f(_pos)),
              Expanded(
                child: Slider(
                  value: _pos.inMilliseconds.clamp(0, total.inMilliseconds).toDouble(),
                  max: total.inMilliseconds.toDouble(),
                  onChanged: (v) => _player.seek(Duration(milliseconds: v.round())),
                ),
              ),
              Text(f(total)),
              IconButton(
                  tooltip: 'Trascrivi',
                  icon: const Icon(Icons.subtitles_outlined),
                  onPressed: () => _transcribe(it)),
              IconButton(icon: const Icon(Icons.close), onPressed: _closePlayer),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openItem(PageModel page, PageItem it) async {
    if (it.kind == 'audio') {
      await _playAudio(it);
      return;
    }
    final dir = (await Storage.instance.dirOf(_ctl!.notebook.id)).path;
    if (!mounted) return;
    if (it.kind == 'video') {
      await showDialog(
        context: context,
        builder: (_) => _VideoDialog(path: '$dir/${it.file}'),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Novità: trascrizione, riordino AI, scansione, presentazione, righello, timer

  PageModel? _pageOfItem(PageItem it) {
    for (final p in _ctl!.notebook.pages) {
      if (p.items.any((i) => i.id == it.id)) return p;
    }
    return null;
  }

  Future<void> _transcribe(PageItem it) async {
    final ctl = _ctl!;
    var text = it.text;
    if (text.trim().isEmpty) {
      final dir = (await Storage.instance.dirOf(ctl.notebook.id)).path;
      final f = File('$dir/${it.file}');
      if (!await f.exists()) {
        _snack('File audio non trovato su questo dispositivo');
        return;
      }
      final bytes = await f.readAsBytes();
      if (bytes.length > 19 * 1024 * 1024) {
        _snack('Registrazione troppo lunga per la trascrizione gratuita (max ~25 minuti)');
        return;
      }
      if (!mounted) return;
      final out = await withProgress(
          context,
          'Trascrivo la registrazione…',
          () => AiQuick.ask(
                'Trascrivi registrazioni audio di lezioni e riunioni in modo fedele.',
                'Trascrivi questa registrazione nella lingua parlata. Metti un riferimento di tempo [mm:ss] '
                    'all\'inizio di ogni paragrafo. Rispondi solo con la trascrizione.',
                audio: bytes,
                audioMime: 'audio/mp4',
              ));
      if (out == null || !mounted) return;
      text = out;
      final page = _pageOfItem(it);
      if (page != null) {
        final upd = page.items.firstWhere((i) => i.id == it.id).copyWith()..text = text;
        ctl.updateItem(page, upd);
      }
    }
    if (!mounted) return;
    final res = await showTextResult(context,
        title: 'Trascrizione',
        text: text,
        note: 'Salvata con la nota vocale: la trovi anche nella ricerca e nell\'AI.',
        actions: {'page': 'Inserisci in una pagina'});
    if (res == null) return;
    _insertTextPages(res.$2, heading: 'TRASCRIZIONE');
  }

  /// Aggiunge una o più pagine con il testo, dopo quella corrente.
  void _insertTextPages(String text, {String heading = ''}) {
    final ctl = _ctl!;
    const margin = 56.0, fs = 12.0;
    final w = Storage.a4w - 2 * margin, maxH = Storage.a4h - 64 - margin;
    final paras = [if (heading.isNotEmpty) heading, ...text.split('\n')];
    final chunks = <String>[];
    var cur = <String>[];
    double measure(List<String> l) => (TextPainter(
          text: TextSpan(text: l.join('\n'), style: const TextStyle(fontSize: fs)),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: w))
            .height;
    for (final p in paras) {
      if (cur.isNotEmpty && measure([...cur, p]) > maxH) {
        chunks.add(cur.join('\n'));
        cur = [];
      }
      cur.add(p);
    }
    if (cur.isNotEmpty) chunks.add(cur.join('\n'));
    var at = _current.clamp(0, ctl.notebook.pages.length - 1);
    for (final c in chunks) {
      ctl.insertBlankPage(at, template: PageTemplate.plain, paper: 0xFFFFFFFF);
      at++;
      final page = ctl.notebook.pages[at];
      ctl.addItem(
          page,
          PageItem(
              id: 'body_${newId()}', kind: 'text', x: margin, y: 64, w: w,
              h: measure([c]) + 4, text: c, fontSize: fs, color: 0xFF111111));
    }
    _snack(chunks.length == 1 ? 'Pagina aggiunta' : '${chunks.length} pagine aggiunte');
  }

  Future<void> _tidyPage() async {
    final page = _currentPage;
    final media = _media!;
    final out = await withProgress(context, 'Riordino gli appunti…', () async {
      final png = await NotebookMaterial.renderPagePng(page, media, 1400);
      if (png == null) return '';
      return AiQuick.ask(
        'Riorganizzi appunti presi a mano in appunti ordinati, senza inventare nulla.',
        'Trascrivi la pagina e riorganizzala in appunti chiari nella stessa lingua: titolo con "# ", '
            'sezioni con "## ", elenchi puntati con "- ", termini chiave tra **asterischi**. '
            'Correggi solo errori evidenti. Rispondi solo con gli appunti.',
        png: png,
      );
    });
    if (out == null || out.isEmpty || !mounted) return;
    final res = await showTextResult(context,
        title: 'Appunti riordinati',
        text: out,
        note: '# titolo, ## sezione, - elenco, **grassetto**',
        actions: {'page': 'Nuova pagina', 'word': 'Documento Word'});
    if (res == null || !mounted) return;
    if (res.$1 == 'page') {
      _insertTextPages(SmartInk.markdownToPlain(res.$2));
    } else {
      final nb = _ctl!.notebook;
      final doc = await Storage.instance.createDoc(
          '${nb.title} – appunti', SmartInk.markdownToQuill(res.$2), folder: nb.folder);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DocScreen(notebookId: doc.id)));
    }
  }

  Future<void> _scanIntoNotebook() async {
    final path = await scanDocumentPdf();
    if (path == null) return;
    final ctl = _ctl!;
    setState(() => _busy = true);
    try {
      final pages = await Storage.instance.addPdf(ctl.notebook.id, path);
      ctl.insertPages(_current, pages);
      _snack('${pages.length} pagine scansionate aggiunte');
    } catch (e) {
      _snack('Scansione non riuscita: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setPresent(bool on) {
    final ctl = _ctl!;
    setState(() => _present = on);
    SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    if (on) {
      ctl.setTool(Tool.laser);
      _snack('Presentazione: puntatore laser attivo. Collega uno schermo o usa DeX per proiettare.');
    } else if (ctl.tool == Tool.laser) {
      ctl.setTool(Tool.pen);
    }
  }

  Future<void> _paperSheet() async {
    final ctl = _ctl!;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          Future<void> apply() async {
            ctl.settingsChanged();
            await ctl.applyPaperFeel();
            setS(() {});
            if (mounted) setState(() {});
          }

          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const ListTile(
                  title: Text('Sensazione di carta'),
                  subtitle: Text('Per scrivere come su un foglio vero'),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.grain_rounded),
                  title: const Text('Grana della carta'),
                  subtitle: const Text('Superficie leggermente ruvida sulle pagine'),
                  value: ctl.paperTexture,
                  onChanged: (v) {
                    ctl.paperTexture = v;
                    apply();
                  },
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.vibration_rounded),
                  title: const Text('Vibrazione mentre scrivi'),
                  subtitle: const Text('Piccoli tocchi che imitano l\'attrito della punta'),
                  value: ctl.paperHaptics,
                  onChanged: (v) {
                    ctl.paperHaptics = v;
                    apply();
                  },
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.graphic_eq_rounded),
                  title: const Text('Fruscio della penna'),
                  subtitle: const Text('Suono di matita su carta, più forte se scrivi veloce'),
                  value: ctl.paperSound,
                  onChanged: (v) {
                    ctl.paperSound = v;
                    apply();
                  },
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: Text(
                    'Per l\'attrito vero sotto la punta serve una pellicola effetto carta sullo schermo.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _goToPage(int i) {
    if (i < 0 || i >= _tops.length) return;
    final s = _tc.value.getMaxScaleOnAxis();
    _tc.value = Matrix4.identity()
      ..scale(s)
      ..translate(0.0, -_tops[i] + 8);
  }

  Widget _presentBar(EditorController ctl) {
    Widget b(IconData i, String tip, VoidCallback f, {bool on = false}) => IconButton(
          tooltip: tip,
          onPressed: f,
          icon: Icon(i, color: on ? AppColors.brassLight : Colors.white),
        );
    return Material(
      color: const Color(0xE61B2A4A),
      borderRadius: BorderRadius.circular(28),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            b(Icons.adjust_rounded, 'Laser', () => ctl.setTool(Tool.laser), on: ctl.tool == Tool.laser),
            b(Icons.edit_rounded, 'Penna', () => ctl.setTool(Tool.pen), on: ctl.tool == Tool.pen),
            b(Icons.border_color_rounded, 'Evidenziatore', () => ctl.setTool(Tool.highlighter),
                on: ctl.tool == Tool.highlighter),
            b(Icons.keyboard_arrow_up_rounded, 'Pagina precedente', () => _goToPage(_current - 1)),
            b(Icons.keyboard_arrow_down_rounded, 'Pagina successiva', () => _goToPage(_current + 1)),
            b(Icons.close_fullscreen_rounded, 'Esci', () => _setPresent(false)),
          ],
        ),
      ),
    );
  }

  void _toggleRuler() {
    final ctl = _ctl!;
    if (ctl.ruler.value != null) {
      ctl.ruler.value = null;
    } else {
      final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
      final c = box == null
          ? const Offset(300, 400)
          : box.localToGlobal(box.size.center(Offset.zero));
      ctl.ruler.value = RulerPos(c, 0);
      _snack('Righello: spostalo con un dito, ruotalo con due. La penna segue il bordo.');
    }
    setState(() {});
  }

  Future<void> _studySheet() async {
    final r = await showModalBottomSheet<(int, int)>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('Timer di studio'), subtitle: Text('Studio e pausa si alternano da soli')),
            for (final o in const [(25, 5), (50, 10), (15, 3), (90, 15)])
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text('${o.$1} minuti di studio · ${o.$2} di pausa'),
                onTap: () => Navigator.pop(ctx, o),
              ),
          ],
        ),
      ),
    );
    if (r == null) return;
    _studyWork = r.$1;
    _studyRest = r.$2;
    _startPhase(false);
  }

  void _startPhase(bool rest) {
    _studyTimer?.cancel();
    setState(() {
      _studyBreak = rest;
      _studyEnd = DateTime.now().add(Duration(minutes: rest ? _studyRest : _studyWork));
    });
    _studyTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final end = _studyEnd;
      if (end != null && DateTime.now().isAfter(end)) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.alert);
        _snack(_studyBreak ? 'Fine pausa: si riprende!' : 'Ottimo lavoro: è ora di una pausa');
        _startPhase(!_studyBreak);
      } else {
        setState(() {});
      }
    });
  }

  void _stopStudy() {
    _studyTimer?.cancel();
    setState(() => _studyEnd = null);
  }

  Widget _studyPill() {
    final left = _studyEnd!.difference(DateTime.now());
    final m = left.inMinutes, sec = left.inSeconds % 60;
    return GestureDetector(
      onTap: _stopStudy,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: _studyBreak ? const Color(0xE61F6F5C) : const Color(0xE61B2A4A),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(_studyBreak ? Icons.free_breakfast_outlined : Icons.menu_book_outlined,
              size: 16, color: Colors.white),
          const SizedBox(width: 6),
          Text('${_studyBreak ? 'Pausa' : 'Studio'} $m:${sec.toString().padLeft(2, '0')}',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  PreferredSizeWidget _restrictedBar(EditorController ctl) => AppBar(
        automaticallyImplyLeading: false,
        title: const Text('Nota rapida'),
        actions: [
          IconButton(
            tooltip: 'Annulla',
            icon: const Icon(Icons.undo),
            onPressed: ctl.canUndo ? ctl.undo : null,
          ),
          FilledButton(
            onPressed: () async {
              await ctl.saveNow();
              SystemNavigator.pop();
            },
            child: const Text('Fine'),
          ),
          const SizedBox(width: 12),
        ],
      );

  void _eraserSheet() {
    final ctl = _ctl!;
    showEraserSheet(context, ctl, () {
      final idx = _current.clamp(0, ctl.notebook.pages.length - 1);
      ctl.clearPage(ctl.notebook.pages[idx]);
    });
  }

  void _snack(String s) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(s), duration: const Duration(milliseconds: 1600)));
  }
}

// -----------------------------------------------------------------------------
// Barra degli strumenti

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.ctl, required this.onEraserSheet, this.restricted = false});
  final EditorController ctl;
  final VoidCallback onEraserSheet;
  final bool restricted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    Widget toolBtn(Tool t, IconData icon, String tip, {VoidCallback? again}) {
      final sel = ctl.tool == t;
      return Tooltip(
        message: tip,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Material(
            color: sel ? cs.primary : Colors.transparent,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () {
                if (sel && again != null) {
                  again();
                } else {
                  ctl.setTool(t);
                }
              },
              child: SizedBox(
                width: 42,
                height: 42,
                child: Icon(icon, size: 21, color: sel ? cs.onPrimary : cs.onSurfaceVariant),
              ),
            ),
          ),
        ),
      );
    }

    final slots = ctl.tool == Tool.highlighter
        ? ctl.highlighterSlots
        : ctl.tool == Tool.pen
            ? ctl.penSlots
            : <PenPreset>[];
    final selIndex = ctl.tool == Tool.highlighter ? ctl.highlighterIndex : ctl.penIndex;

    String hint() {
      switch (ctl.tool) {
        case Tool.eraser:
          return ctl.eraserMode == EraserMode.stroke ? 'Gomma: tratto intero' : 'Gomma: parziale';
        case Tool.lasso:
          return 'Cerchia per selezionare';
        case Tool.text:
          return ctl.textFlowMode ? 'Tocca il foglio: scrivi dall\'inizio' : 'Tocca dove vuoi scrivere';
        case Tool.pdfText:
          return 'Tocca una riga del PDF per cambiarla';
        case Tool.redact:
          return 'Trascina un rettangolo da oscurare';
        case Tool.hand:
          return 'Trascina e pizzica';
        case Tool.laser:
          return 'Puntatore laser';
        case Tool.tape:
          return 'Nastro adesivo';
        default:
          return '';
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
      child: Center(
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(30),
            boxShadow: const [
              BoxShadow(color: Color(0x26000000), blurRadius: 24, offset: Offset(0, 8)),
              BoxShadow(color: Color(0x14000000), blurRadius: 3, offset: Offset(0, 1)),
            ],
          ),
          child: ClipRRect(
          borderRadius: BorderRadius.circular(30),
          child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLowest.withOpacity(0.82),
            borderRadius: BorderRadius.circular(30),
            border: Border.all(color: cs.outlineVariant.withOpacity(0.7), width: 0.8),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                toolBtn(Tool.pen, Icons.edit_rounded, 'Penna',
                    again: () => showPenSheet(context, ctl, ctl.penSlots[ctl.penIndex])),
                toolBtn(Tool.highlighter, Icons.border_color_rounded, 'Evidenziatore',
                    again: () => showPenSheet(context, ctl, ctl.highlighterSlots[ctl.highlighterIndex])),
                toolBtn(Tool.eraser, Icons.cleaning_services_rounded, 'Gomma', again: onEraserSheet),
                toolBtn(Tool.lasso, Icons.highlight_alt_rounded, 'Lazo'),
                toolBtn(Tool.text, Icons.text_fields_rounded, 'Testo'),
                if (!restricted && ctl.notebook.pages.any((p) => p.isPdf))
                  toolBtn(Tool.pdfText, Icons.find_replace_rounded, 'Modifica testo del PDF'),
                if (!restricted) toolBtn(Tool.redact, Icons.rectangle_rounded, 'Oscura'),
                if (!restricted) toolBtn(Tool.tape, Icons.texture_rounded, 'Nastro adesivo (tocca per scoprire)'),
                if (!restricted) toolBtn(Tool.laser, Icons.adjust_rounded, 'Puntatore laser'),
                toolBtn(Tool.hand, Icons.pan_tool_alt_rounded, 'Sposta'),
                Container(
                  width: 1,
                  height: 28,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  color: cs.outlineVariant,
                ),
                for (var i = 0; i < slots.length; i++)
                  _PenSlot(
                    preset: slots[i],
                    selected: i == selIndex,
                    onTap: () {
                      if (i == selIndex) {
                        showPenSheet(context, ctl, slots[i]);
                      } else {
                        if (ctl.tool == Tool.highlighter) {
                          ctl.highlighterIndex = i;
                        } else {
                          ctl.penIndex = i;
                        }
                        ctl.settingsChanged();
                      }
                    },
                    onLongPress: () => showPenSheet(context, ctl, slots[i]),
                  ),
                if (slots.isNotEmpty && slots.length < 10)
                  IconButton(
                    tooltip: 'Aggiungi penna',
                    icon: Icon(Icons.add_circle_outline_rounded, color: cs.onSurfaceVariant),
                    onPressed: () {
                      final copy = slots[selIndex].copy();
                      slots.add(copy);
                      if (ctl.tool == Tool.highlighter) {
                        ctl.highlighterIndex = slots.length - 1;
                      } else {
                        ctl.penIndex = slots.length - 1;
                      }
                      ctl.settingsChanged();
                      showPenSheet(context, ctl, copy);
                    },
                  ),
                if (slots.length > 1)
                  IconButton(
                    tooltip: 'Rimuovi la penna selezionata',
                    icon: Icon(Icons.remove_circle_outline_rounded, color: cs.onSurfaceVariant),
                    onPressed: () {
                      slots.removeAt(selIndex);
                      if (ctl.tool == Tool.highlighter) {
                        ctl.highlighterIndex = math.max(0, selIndex - 1);
                      } else {
                        ctl.penIndex = math.max(0, selIndex - 1);
                      }
                      ctl.settingsChanged();
                    },
                  ),
                if (ctl.tool == Tool.highlighter)
                  IconButton(
                    tooltip: 'Aggancia al testo del PDF',
                    isSelected: ctl.highlighterSnap,
                    icon: Icon(Icons.format_strikethrough_rounded,
                        color: ctl.highlighterSnap ? cs.primary : cs.onSurfaceVariant),
                    onPressed: () {
                      ctl.highlighterSnap = !ctl.highlighterSnap;
                      ctl.settingsChanged();
                    },
                  ),
                if (slots.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: ctl.tool == Tool.eraser
                        ? ActionChip(
                            avatar: const Icon(Icons.tune_rounded, size: 18),
                            label: Text(hint()),
                            onPressed: onEraserSheet,
                          )
                        : Text(hint(),
                            style: theme.textTheme.labelLarge?.copyWith(color: cs.onSurfaceVariant)),
                  ),
              ],
            ),
          ),
          ),
          ),
          ),
        ),
      ),
    );
  }
}

/// Penna disegnata nella barra: il colore è sulla punta, quella scelta si alza.
class _PenSlot extends StatelessWidget {
  const _PenSlot({
    required this.preset,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final PenPreset preset;
  final bool selected;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: preset.type.label,
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutBack,
          width: 26,
          height: 46,
          margin: const EdgeInsets.symmetric(horizontal: 3),
          transform: Matrix4.translationValues(0, selected ? -3 : 5, 0),
          child: CustomPaint(
            painter: _PenPainter(preset.type, Color(preset.color), selected,
                Theme.of(context).brightness == Brightness.dark),
          ),
        ),
      ),
    );
  }
}

class _PenPainter extends CustomPainter {
  _PenPainter(this.type, this.color, this.selected, this.dark);
  final PenType type;
  final Color color;
  final bool selected;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final cx = w / 2;
    final hl = type == PenType.highlighter || type == PenType.marker;
    final bodyW = hl ? w * 0.78 : w * 0.56;
    final body = dark ? const Color(0xFF3A4048) : const Color(0xFFF2EFEA);
    final edge = dark ? const Color(0xFF59616B) : const Color(0xFFCFC8BD);
    final tipTop = h * 0.30;
    // Corpo
    final bodyR = RRect.fromRectAndCorners(
      Rect.fromLTWH(cx - bodyW / 2, tipTop, bodyW, h - tipTop + 6),
      topLeft: const Radius.circular(3),
      topRight: const Radius.circular(3),
    );
    canvas.drawRRect(bodyR, Paint()..color = body);
    canvas.drawRRect(
        bodyR,
        Paint()
          ..color = edge
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
    // Fascia colorata
    canvas.drawRect(Rect.fromLTWH(cx - bodyW / 2, tipTop + 8, bodyW, 5),
        Paint()..color = color.withOpacity(type == PenType.highlighter ? 0.75 : 1));
    // Punta
    final tip = Path();
    switch (type) {
      case PenType.highlighter:
      case PenType.marker:
        tip
          ..moveTo(cx - bodyW / 2, tipTop)
          ..lineTo(cx - bodyW * 0.3, h * 0.08)
          ..lineTo(cx + bodyW * 0.35, 0)
          ..lineTo(cx + bodyW / 2, tipTop)
          ..close();
        break;
      case PenType.brush:
        tip
          ..moveTo(cx - bodyW / 2, tipTop)
          ..quadraticBezierTo(cx - bodyW * 0.4, h * 0.08, cx, 0)
          ..quadraticBezierTo(cx + bodyW * 0.4, h * 0.08, cx + bodyW / 2, tipTop)
          ..close();
        break;
      case PenType.calligraphy:
        tip
          ..moveTo(cx - bodyW / 2, tipTop)
          ..lineTo(cx - bodyW * 0.35, 2)
          ..lineTo(cx + bodyW * 0.35, 0)
          ..lineTo(cx + bodyW / 2, tipTop)
          ..close();
        break;
      default:
        tip
          ..moveTo(cx - bodyW / 2, tipTop)
          ..lineTo(cx, 0)
          ..lineTo(cx + bodyW / 2, tipTop)
          ..close();
    }
    final tipColor = type == PenType.pencil
        ? const Color(0xFFE8C9A0)
        : type == PenType.fountain
            ? const Color(0xFFC9B26B)
            : color;
    canvas.drawPath(tip, Paint()..color = tipColor);
    if (type == PenType.pencil || type == PenType.fountain) {
      final point = Path()
        ..moveTo(cx - bodyW * 0.16, tipTop * 0.36)
        ..lineTo(cx, 0)
        ..lineTo(cx + bodyW * 0.16, tipTop * 0.36)
        ..close();
      canvas.drawPath(point, Paint()..color = color);
    }
    canvas.drawPath(
        tip,
        Paint()
          ..color = Colors.black.withOpacity(0.15)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8);
  }

  @override
  bool shouldRepaint(covariant _PenPainter old) =>
      old.type != type || old.color != color || old.selected != selected || old.dark != dark;
}

class _VideoDialog extends StatefulWidget {
  const _VideoDialog({required this.path});
  final String path;

  @override
  State<_VideoDialog> createState() => _VideoDialogState();
}

class _VideoDialogState extends State<_VideoDialog> {
  late final VideoPlayerController _vc =
      VideoPlayerController.file(File(widget.path));
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _vc.initialize().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
      _vc.play();
    });
    _vc.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _vc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.black,
      insetPadding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_ready)
            AspectRatio(
              aspectRatio: _vc.value.aspectRatio,
              child: VideoPlayer(_vc),
            )
          else
            const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator())),
          if (_ready) VideoProgressIndicator(_vc, allowScrubbing: true),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                color: Colors.white,
                icon: Icon(_vc.value.isPlaying ? Icons.pause : Icons.play_arrow),
                onPressed: () =>
                    _vc.value.isPlaying ? _vc.pause() : _vc.play(),
              ),
              IconButton(
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}


/// Opzioni dello strumento attivo, sempre visibili sotto la barra (anche sul telefono).
class _ContextBar extends StatelessWidget {
  const _ContextBar({required this.ctl});
  final EditorController ctl;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget? child;
    if (ctl.tool == Tool.text) {
      child = Row(mainAxisSize: MainAxisSize.min, children: [
        FilterChip(
          avatar: const Icon(Icons.vertical_align_top_rounded, size: 18),
          label: const Text('Scrivi dall\'inizio del foglio'),
          selected: ctl.textFlowMode,
          onSelected: (v) {
            ctl.textFlowMode = v;
            ctl.settingsChanged();
          },
        ),
      ]);
    } else if (ctl.tool == Tool.tape) {
      child = Row(mainAxisSize: MainAxisSize.min, children: [
        for (final c in tapeColors)
          GestureDetector(
            onTap: () {
              ctl.tapeColor = c;
              ctl.settingsChanged();
            },
            child: Container(
              width: 28,
              height: 28,
              margin: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                color: Color(c),
                shape: BoxShape.circle,
                border: Border.all(color: ctl.tapeColor == c ? cs.primary : Colors.transparent, width: 2.5),
              ),
            ),
          ),
        const SizedBox(width: 8),
        for (final p in tapePatterns)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: ChoiceChip(
              label: Text(tapePatternNames[p]!),
              selected: ctl.tapePattern == p,
              onSelected: (_) {
                ctl.tapePattern = p;
                ctl.settingsChanged();
              },
            ),
          ),
      ]);
    } else if (ctl.tool == Tool.laser) {
      child = Text('Il segno del laser svanisce da solo', style: TextStyle(color: cs.onSurfaceVariant));
    }
    if (child == null) return const SizedBox.shrink();
    return SizedBox(
      height: 44,
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: child,
        ),
      ),
    );
  }
}

/// Righello trasparente: un dito lo sposta, due lo ruotano; la penna lo ignora.
class _RulerOverlay extends StatefulWidget {
  const _RulerOverlay({required this.ctl});
  final EditorController ctl;

  @override
  State<_RulerOverlay> createState() => _RulerOverlayState();
}

class _RulerOverlayState extends State<_RulerOverlay> {
  double _lastRot = 0;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RulerPos?>(
      valueListenable: widget.ctl.ruler,
      builder: (context, r, _) {
        if (r == null) return const SizedBox.shrink();
        final box = context.findRenderObject() as RenderBox?;
        if (box == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) setState(() {});
          });
        }
        final parent = box?.parent is RenderBox ? box!.parent as RenderBox : null;
        final local = parent != null && parent.attached ? parent.globalToLocal(r.center) : r.center;
        return Positioned(
          left: local.dx - RulerPos.length / 2,
          top: local.dy - RulerPos.thickness / 2,
          width: RulerPos.length,
          height: RulerPos.thickness,
          child: Transform.rotate(
            angle: r.angle,
            child: RawGestureDetector(
              behavior: HitTestBehavior.translucent,
              gestures: {
                EagerScaleRecognizer: GestureRecognizerFactoryWithHandlers<EagerScaleRecognizer>(
                  () => EagerScaleRecognizer(supportedDevices: {PointerDeviceKind.touch}),
                  (g) {
                    g
                      ..onStart = ((_) => _lastRot = 0)
                      ..onUpdate = (d) {
                        final cur = widget.ctl.ruler.value;
                        if (cur == null) return;
                        var a = cur.angle + (d.pointerCount > 1 ? d.rotation - _lastRot : 0);
                        _lastRot = d.rotation;
                        // si aggancia a 0°, 45°, 90°…
                        const step = 0.7853981633974483;
                        final snapped = (a / step).roundToDouble() * step;
                        if ((a - snapped).abs() < 0.03) a = snapped;
                        widget.ctl.ruler.value = RulerPos(cur.center + d.focalPointDelta, a);
                      };
                  },
                ),
              },
              child: CustomPaint(
                painter: RulerPainter(r.degrees, Theme.of(context).brightness == Brightness.dark),
              ),
            ),
          ),
        );
      },
    );
  }
}
