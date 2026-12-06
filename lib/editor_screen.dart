import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'editor_controller.dart';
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
import 'sync.dart';
import 'tool_sheets.dart';

/// Progetto Claude dedicato all'app, per le modifiche più impegnative.
const String claudeProjectUrl =
    'https://claude.ai/project/01a24c12-1175-7187-8d6f-846f5026922f';

class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.notebookId, this.initialPage = 0});
  final String notebookId;
  final int initialPage;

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
      appBar: AppBar(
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
              _Toolbar(ctl: ctl, onEraserSheet: _eraserSheet),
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

  Widget _viewer(EditorController ctl) {
    final nb = ctl.notebook;
    return LayoutBuilder(builder: (context, cons) {
      final vw = cons.maxWidth;
      _vh = cons.maxHeight;
      final baseW = math.min(vw - 24, 1000.0);
      final left = (vw - baseW) / 2;
      final tops = <double>[];
      final heights = <double>[];
      var y = _topPad;
      for (final p in nb.pages) {
        final h = baseW * p.h / p.w;
        tops.add(y);
        heights.add(h);
        y += h + _gap;
      }
      final total = y + 80;
      _tops = tops;
      _heights = heights;
      return Stack(
        children: [
          InteractiveViewer(
            transformationController: _tc,
            constrained: false,
            minScale: 1,
            maxScale: 6,
            child: SizedBox(
              width: vw,
              height: total,
              child: Stack(
                children: [
                  for (var i = 0; i < nb.pages.length; i++)
                    Positioned(
                      key: ValueKey(nb.pages[i].id),
                      left: left,
                      top: tops[i],
                      child: PageCanvas(
                        page: nb.pages[i],
                        controller: ctl,
                        displayWidth: baseW,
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
                  'Pagina ${_current + 1} di ${nb.pages.length}',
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
  const _Toolbar({required this.ctl, required this.onEraserSheet});
  final EditorController ctl;
  final VoidCallback onEraserSheet;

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
                if (ctl.notebook.pages.any((p) => p.isPdf))
                  toolBtn(Tool.pdfText, Icons.find_replace_rounded, 'Modifica testo del PDF'),
                toolBtn(Tool.redact, Icons.rectangle_rounded, 'Oscura'),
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
                if (ctl.tool == Tool.text)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: FilterChip(
                      label: const Text('Dall\'inizio del foglio'),
                      selected: ctl.textFlowMode,
                      onSelected: (v) {
                        ctl.textFlowMode = v;
                        ctl.settingsChanged();
                      },
                    ),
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
