import 'io.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show kIsWeb, compute;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'paths.dart';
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
import 'prefs.dart';
import 'storage.dart';
import 'search_index.dart';
import 'smart_ink.dart';
import 'doc_screen.dart';
import 'extras.dart';
import 'office_common.dart' show printPdf;
import 'office_extras.dart' show PresenceBar;
import 'folio_plus.dart' show FolioLink, FolioOpen, ParallelTranslateScreen;
import 'more_features.dart' show Doubts, QuickCalc, ReadOnlyLink, PenSettings;
import 'more_features2.dart' show ConceptMap, NotebookToWord, OcrLayer;
import 'research.dart' show GuidelineReader;
import 'study_hospital.dart';
import 'layers.dart';
import 'sync.dart';
import 'tool_sheets.dart';
import 'io_helpers.dart';
import 'picker.dart';
import 'auto_toc.dart';
import 'md_pdf.dart';
import 'lecture.dart';
import 'german_tools.dart';
import 'reading_modes.dart';
import 'v32_tools.dart';
import 'v33_tools.dart';
import 'v34_tools.dart';
import 'report.dart';
import 'scan_ocr.dart';
import 'call_side.dart';
import 'package:image/image.dart' as img;

/// Progetto Claude dedicato all'app, per le modifiche più impegnative.
const String claudeProjectUrl =
    'https://claude.ai/project/01a24c12-1175-7187-8d6f-846f5026922f';

class EditorScreen extends StatefulWidget {
  const EditorScreen(
      {super.key, required this.notebookId, this.initialPage = 0, this.restricted = false, this.inSplit = false, this.autoRecord = false});
  final String notebookId;
  final int initialPage;

  /// Lezione: inizia subito a registrare l'audio.
  final bool autoRecord;

  /// Metà di uno schermo diviso.
  final bool inSplit;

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
  // 137. Richiamo attivo: (pagina originale, pagina scritta a memoria)
  (String, String)? _recall;
  // 142. Pagine cambiate su due dispositivi
  List<Map<String, dynamic>> _conflicts = const [];
  // 133/134. Momenti segnati durante la registrazione
  final List<Map<String, dynamic>> _recMarks = [];
  // pausa della registrazione
  int? _recPausedAt;
  int _recPausedMs = 0;
  // videochiamata affiancata (Windows)
  CallWindow? _call;
  bool _callTop = false;
  SlideWatcher? _slides;
  int _slideCount = 0;
  int _recSeenPage = -1;
  int _recSeenSince = 0;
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
  double _vw = 0;
  double _contentH = 0;
  double _contentW = 0;
  double _minS = 1, _maxS = 6;

  // Presentazione, righello, timer di studio
  bool _present = false;
  final GlobalKey _viewerKey = GlobalKey();
  Timer? _studyTimer;
  DateTime? _studyEnd;
  bool _studyBreak = false;
  int _studyWork = 25, _studyRest = 5;

  // Finestra ingrandita, pagina singola, miniature
  bool _zoomWin = false;
  String? _zPageId;
  Offset _zBox = const Offset(40, 60);
  double _zMag = 3;
  String? _zLastStroke;
  bool _pageMode = false;
  int _pmIndex = 0;
  bool _thumbs = false;
  double _baseW = 0, _left = 0;
  Offset? _swipeStart;
  int _hoverButtons = 0;
  Timer? _historyTimer;
  final FocusNode _keys = FocusNode();

  static const double _gap = 20;
  static const double _topPad = 16;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
    _load();
    _historyTimer = Timer.periodic(const Duration(minutes: 5), (_) {
      final c = _ctl;
      if (c != null) HistoryStore.snapshot(c.notebook);
    });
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
        _thumbs = !widget.restricted && !widget.inSplit && MediaQuery.of(context).size.width >= 1000;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _onTransform();
        final ip = widget.initialPage;
        if (ip > 0 && ip < _tops.length) {
          _tc.value = Matrix4.identity()..translate(0.0, -_tops[ip] + 8);
        }
      });
      if (Platform.isAndroid && !widget.restricted) _fillCalendar(quiet: true);
      StudyStats.start(nb.id);
      if (!widget.restricted && !widget.inSplit) await OpenTabs.open(nb.id, nb.title);
      unawaited(_loadConflicts());
      Conflicts.count.addListener(_loadConflicts);
      Layers.version.addListener(_onLayers);
      if (widget.autoRecord) WidgetsBinding.instance.addPostFrameCallback((_) => _startRecording());
      _remoteSub = SyncService.instance.remoteChanges.stream.listen((id) async {
        if (id != nb.id || !mounted) return;
        try {
          final fresh = await Storage.instance.load(nb.id);
          _ctl?.replaceFromRemote(fresh);
          _media?.retryMissingPdfs();
          // PDF cambiati sull'altro dispositivo (testo delle scansioni, moduli): li riapro
          for (final k in SyncService.updatedFiles.where((k) => k.startsWith('${nb.id}/')).toList()) {
            SyncService.updatedFiles.remove(k);
            final name = k.substring(nb.id.length + 1);
            if (name.toLowerCase().endsWith('.pdf')) _media?.reloadPdf(name);
          }
          if (mounted) setState(() {});
        } catch (_) {}
      });
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  Timer? _budgetTimer;
  final Map<String, int> _budgetSeen = {};

  /// Pagine "Spese e budget": ricalcola il totale poco dopo che hai scritto.
  void _scheduleBudget() {
    final ctl = _ctl;
    if (ctl == null) return;
    final pages = ctl.notebook.pages.where(BudgetTotals.applies).toList();
    if (pages.isEmpty) return;
    _budgetTimer?.cancel();
    _budgetTimer = Timer(const Duration(milliseconds: 1500), () async {
      for (final p in pages) {
        final v = Object.hashAll([...p.strokes.map((s) => s.id), ...p.items.where((i) => !i.id.startsWith('total_')).map((i) => '${i.id}${i.text}')]);
        if (_budgetSeen[p.id] == v) continue;
        _budgetSeen[p.id] = v;
        if (!mounted) return;
        await BudgetTotals.update(ctl, p, _media!);
      }
    });
  }

  void _onCtl() {
    _scheduleBudget();
    if (_zoomWin) _zoomAdvance();
    if (mounted) setState(() {});
  }

  void _onLayers() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    final c0 = _ctl;
    if (c0 != null) OpenTabs.setPage(c0.notebook.id, _current);
    Conflicts.count.removeListener(_loadConflicts);
    Layers.version.removeListener(_onLayers);
    StudyStats.stop();
    if (_focus) AppPrefs.applySystemUi();
    _slides?.stop();
    if (_callTop) CallSide.topmost(false);
    _tc.removeListener(_onTransform);
    _tc.dispose();
    _recTimer?.cancel();
    _studyTimer?.cancel();
    _historyTimer?.cancel();
    _budgetTimer?.cancel();
    _keys.dispose();
    ReadAloud.stop();
    if (_present) AppPrefs.applySystemUi();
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
      HistoryStore.snapshot(ctl.notebook);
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
    if (_pageMode) current = _pmIndex;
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
      floatingActionButtonLocation: FloatingActionButtonLocation.endTop,
      floatingActionButton: !_focus
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Pomodoro(onClose: () => _setFocus(false)),
              ]),
            ),
      appBar: _present || _focus ? null : widget.restricted ? _restrictedBar(ctl) : AppBar(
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
          if (nb.isShared) PresenceBar(nb: nb, where: () => 'Pagina ${_current + 1}'),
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
            tooltip: _recStart == null ? 'Registra nota vocale (Ctrl+Maiusc+R)' : 'Ferma registrazione (Ctrl+Maiusc+R)',
            icon: Icon(_recStart == null ? Icons.mic_none : Icons.stop_circle,
                color: _recStart == null ? null : Colors.red),
            onPressed: _recStart == null ? _startRecording : _stopRecording,
          ),
          if (_recStart != null)
            IconButton(
              tooltip: _recPausedAt == null ? 'Metti in pausa la registrazione (Ctrl+Maiusc+P)' : 'Riprendi la registrazione (Ctrl+Maiusc+P)',
              icon: Icon(_recPausedAt == null ? Icons.pause_circle_outline : Icons.play_circle_outline, color: Colors.orange.shade800),
              onPressed: _recTogglePause,
            ),
          if (CallSide.available && _call == null && !widget.restricted)
            IconButton(
              tooltip: 'Affianca alla videochiamata (Meet, Zoom, Teams…)',
              icon: const Icon(Icons.video_call_outlined),
              onPressed: _joinCall,
            ),
          if (_recStart != null)
            IconButton(
              tooltip: 'Segna questo momento come importante',
              icon: const Icon(Icons.bookmark_add_outlined, color: Colors.red),
              onPressed: _voiceBookmark,
            ),
          IconButton(
            tooltip: 'Livelli',
            icon: Icon(Icons.layers_outlined, color: Layers.active ? const Color(0xFFC43E1C) : null),
            onPressed: () => Layers.show(context, nb, loadNames: nb.isShared ? () async => (await SyncService.instance.members(nb.share)).$2 : null),
          ),
          if (nb.isShared)
            IconButton(
              tooltip: 'Chat del quaderno',
              icon: const Icon(Icons.chat_bubble_outline),
              onPressed: () => ShareChat.show(context, nb, 'Pagina ${_current + 1}'),
            ),
          IconButton(
            tooltip: 'Inserisci foto, video…',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: _insertMenu,
          ),
          IconButton(
            tooltip: _isGerman(nb) ? 'Aggiungi pagina di tedesco' : 'Aggiungi pagina',
            icon: const Icon(Icons.note_add_outlined),
            onPressed: () => _isGerman(nb) ? _addGermanPage() : _addPage(withTemplate: false),
          ),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'pages', child: Text('Pagine…')),
              const PopupMenuItem(
                  value: 'export', child: Text('Esporta / condividi PDF')),
              const PopupMenuItem(value: 'print', child: Text('Stampa')),
              const PopupMenuItem(
                  value: 'claude', child: Text('Invia a Claude')),
              if (nb.pages.any((p) => p.isPdf))
                const PopupMenuItem(value: 'forms', child: Text('Compila modulo PDF')),
              const PopupMenuItem(
                  value: 'project', child: Text('Apri il progetto in Claude')),
              const PopupMenuDivider(),
              if (_isGerman(nb))
                const PopupMenuItem(value: 'addDe', child: Text('Aggiungi pagina di tedesco…')),
              if (_isGerman(nb) || RegExp('deutsch|tedesco', caseSensitive: false).hasMatch(nb.title))
                const PopupMenuItem(value: 'deTools', child: Text('Strumenti di tedesco…')),
              const PopupMenuItem(
                  value: 'addT', child: Text('Aggiungi pagina con modello…')),
              if (!nb.pages[_current.clamp(0, nb.pages.length - 1)].isPdf)
                const PopupMenuItem(
                    value: 'template', child: Text('Modello di questa pagina…')),
              if (nb.pages[_current.clamp(0, nb.pages.length - 1)].isPdf)
                const PopupMenuItem(value: 'readable', child: Text('Rendi leggibile questa pagina…')),
              const PopupMenuItem(
                  value: 'delete', child: Text('Elimina questa pagina')),
              const PopupMenuDivider(),
              if (!widget.restricted)
                PopupMenuItem(
                    value: 'share',
                    child: Text(nb.isShared ? 'Condivisione in tempo reale…' : 'Condividi in tempo reale…')),
              const PopupMenuItem(value: 'index', child: Text('Indice e segnalibri…')),
              PopupMenuItem(
                  value: 'bookmark',
                  child: Text(nb.pages[_current.clamp(0, nb.pages.length - 1)].bookmark.isEmpty
                      ? 'Segna questa pagina'
                      : 'Togli il segnalibro')),
              CheckedPopupMenuItem(value: 'zoomwin', checked: _zoomWin, child: const Text('Finestra ingrandita')),
              CheckedPopupMenuItem(value: 'pagemode', checked: _pageMode, child: const Text('Una pagina alla volta')),
              CheckedPopupMenuItem(value: 'thumbs', checked: _thumbs, child: const Text('Miniature')),
              if (!widget.inSplit)
                const PopupMenuItem(value: 'split', child: Text('Affianca un altro quaderno…')),
              const PopupMenuDivider(),
              const PopupMenuItem(value: 'aiMenu', child: Text('AI…')),
              const PopupMenuItem(value: 'more', child: Text('Altri strumenti…')),
              PopupMenuItem(
                  value: 'read', child: Text(ReadAloud.speaking ? 'Ferma la lettura' : 'Leggi ad alta voce')),
              const PopupMenuItem(value: 'history', child: Text('Cronologia della pagina…')),
              const PopupMenuItem(value: 'calendar', child: Text('Appuntamenti dal calendario')),
              const PopupMenuItem(value: 'pngexport', child: Text('Invia la pagina come immagine')),
              const PopupMenuItem(value: 'txtexport', child: Text('Invia la pagina come testo')),
              CheckedPopupMenuItem(value: 'dark', checked: ctl.darkPages, child: const Text('Pagine scure (notte)')),
              const PopupMenuItem(value: 'present', child: Text('Presentazione')),
              CheckedPopupMenuItem(
                value: 'ruler',
                checked: ctl.ruler.value != null,
                child: const Text('Righello'),
              ),
              CheckedPopupMenuItem(
                value: 'protractor',
                checked: _protractor.value != null,
                child: const Text('Goniometro'),
              ),
              const PopupMenuItem(value: 'readmode', child: Text('Colori di lettura…')),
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
              const PopupMenuItem(value: 'penbtn', child: Text('Tasto della S Pen…')),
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
                value: 'lockZoom',
                checked: ctl.lockZoom,
                child: const Text('Blocca la grandezza del foglio'),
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
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
            if (ctl.canUndo) ctl.undo();
          },
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
            if (ctl.canRedo) ctl.redo();
          },
          const SingleActivator(LogicalKeyboardKey.pageDown): () => _goToPage(_current + 1),
          const SingleActivator(LogicalKeyboardKey.pageUp): () => _goToPage(_current - 1),
          const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true): () => _goToPage(_current + 1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () => _goToPage(_current - 1),
          const SingleActivator(LogicalKeyboardKey.escape): () {
            if (_present) _setPresent(false);
          },
          // PC: zoom, pagine, registrazione, lezione online
          const SingleActivator(LogicalKeyboardKey.equal, control: true): () => _zoomBy(1.2),
          const SingleActivator(LogicalKeyboardKey.add, control: true): () => _zoomBy(1.2),
          const SingleActivator(LogicalKeyboardKey.numpadAdd, control: true): () => _zoomBy(1.2),
          const SingleActivator(LogicalKeyboardKey.minus, control: true): () => _zoomBy(1 / 1.2),
          const SingleActivator(LogicalKeyboardKey.numpadSubtract, control: true): () => _zoomBy(1 / 1.2),
          const SingleActivator(LogicalKeyboardKey.digit0, control: true): _zoomReset,
          const SingleActivator(LogicalKeyboardKey.numpad0, control: true): _zoomReset,
          const SingleActivator(LogicalKeyboardKey.home, control: true): () => _goToPage(0),
          const SingleActivator(LogicalKeyboardKey.end, control: true): () => _goToPage(ctl.notebook.pages.length - 1),
          const SingleActivator(LogicalKeyboardKey.keyG, control: true): _askGoToPage,
          const SingleActivator(LogicalKeyboardKey.keyN, control: true): () => _addPage(withTemplate: false),
          const SingleActivator(LogicalKeyboardKey.keyN, control: true, shift: true): () => _addPage(withTemplate: true),
          const SingleActivator(LogicalKeyboardKey.keyR, control: true, shift: true): () => _recStart == null ? _startRecording() : _stopRecording(),
          const SingleActivator(LogicalKeyboardKey.keyP, control: true, shift: true): _recTogglePause,
          const SingleActivator(LogicalKeyboardKey.keyB, control: true, shift: true): () {
            if (_recStart != null) _voiceBookmark();
          },
          const SingleActivator(LogicalKeyboardKey.keyS, control: true, shift: true): () {
            if (_call != null) {
              _grabSlide();
            } else if (CallSide.available) {
              _joinCall();
            }
          },
          const SingleActivator(LogicalKeyboardKey.keyM, control: true, shift: true): () {
            if (CallSide.available) _call == null ? _joinCall() : _leaveCall();
          },
          const SingleActivator(LogicalKeyboardKey.f11): () {
            if (CallSide.available) CallSide.fullscreen();
          },
          const SingleActivator(LogicalKeyboardKey.f1): _shortcutsHelp,
          const SingleActivator(LogicalKeyboardKey.slash, control: true): _shortcutsHelp,
        },
        child: Focus(
          focusNode: _keys,
          autofocus: !widget.inSplit,
          onKeyEvent: (node, e) => _toolKey(ctl, e),
          child: Stack(
        children: [
          Column(
            children: [
              if (!_present && !widget.restricted && !widget.inSplit) _tabsBar(ctl),
              if (!_present)
                _Toolbar(
                    ctl: ctl,
                    onEraserSheet: _eraserSheet,
                    restricted: widget.restricted,
                    onZoomWin: widget.restricted ? null : _toggleZoomWindow,
                    zoomWinOn: _zoomWin),
              if (!_present) _ContextBar(ctl: ctl),
              if (_call != null && !_present) _callBar(),
              if (_recStart != null) _recBanner(),
              if (_recall != null && !_present) _recallBanner(),
              if (_conflicts.isNotEmpty && !_present && !widget.restricted) _conflictBanner(),
              Expanded(
                child: Row(children: [
                  if (_wide && _thumbs && !_present) _thumbSidebar(ctl),
                  Expanded(
                child: Listener(
                  onPointerDown: (e) {
                    if (e.kind == PointerDeviceKind.touch) _swipeStart = e.position;
                    _gestureDown(e);
                  },
                  onPointerMove: _gestureMove,
                  onPointerCancel: (e) => _gestureUp(e, cancel: true),
                  onPointerUp: (e) {
                    _gestureUp(e);
                    final st = _swipeStart;
                    _swipeStart = null;
                    if (!_pageMode || st == null || e.kind != PointerDeviceKind.touch) return;
                    final d = e.position - st;
                    if (_tc.value.getMaxScaleOnAxis() > 1.05) return;
                    if (d.dx.abs() > 90 && d.dy.abs() < 70) _goToPage(_pmIndex + (d.dx < 0 ? 1 : -1));
                  },
                  onPointerHover: _onHover,
                  child: _viewer(ctl),
                ),
              ),
                ]),
              ),
              if (_zoomWin && !_present) _zoomPanel(ctl),
              if (_thumbs && !_present && !_wide) _thumbStrip(ctl),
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
        ),
      ),
    );
  }

  List<PageModel> _pagesOf(EditorController ctl) {
    final all = ctl.notebook.pages;
    if (all.isEmpty) return all;
    if (widget.restricted) return [all[widget.initialPage.clamp(0, all.length - 1)]];
    if (_pageMode) return [all[_pmIndex.clamp(0, all.length - 1)]];
    return all;
  }

  Future<void> _dropPayload(EditorController ctl, DragTargetDetails<InkPayload> d, List<PageModel> pages, List<double> tops, List<double> heights,
      List<double> widths, double baseW, double left) async {
    final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final scene = _tc.toScene(box.globalToLocal(d.offset));
    var i = 0;
    for (var k = 0; k < tops.length; k++) {
      if (scene.dy >= tops[k] - _gap / 2) i = k;
    }
    final page = pages[i];
    final pl = widths[i] > baseW ? 12.0 : left;
    final k = page.w / widths[i];
    final b = d.data.bounds;
    var x = (scene.dx - pl) * k - b.width / 2, y = (scene.dy - tops[i]) * k - b.height / 2;
    x = x.clamp(0, math.max(0, page.w - b.width)).toDouble();
    y = y.clamp(0, math.max(0, page.h - b.height)).toDouble();
    final dx = x - b.left, dy = y - b.top;
    final srcDir = (await Storage.instance.dirOf(d.data.srcNb)).path;
    final before = ctl.snap(page);
    final newStrokes = <Stroke>[];
    for (final s in d.data.strokes) {
      final pts = List<double>.from(s.pts);
      for (var j = 0; j < s.length; j++) {
        pts[j * Stroke.stride] += dx;
        pts[j * Stroke.stride + 1] += dy;
      }
      var ns = Stroke(id: newId(), type: s.type, color: s.color, width: s.width, opacity: s.opacity, pts: pts, st: s.st, by: s.by);
      if (ctl.notebook.isShared && ns.by.isEmpty && Layers.me.isNotEmpty) ns = ns.withAuthor(Layers.me);
      newStrokes.add(ns);
    }
    final newItems = <PageItem>[];
    for (final it in d.data.items) {
      final c = it.copyWith(id: newId())
        ..x = it.x + dx
        ..y = it.y + dy;
      if (c.file.isNotEmpty && File('$srcDir/${c.file}').existsSync()) {
        final prefix = c.file.contains('_') ? c.file.split('_').first : 'img';
        c.file = await Storage.instance.addMedia(ctl.notebook.id, '$srcDir/${c.file}', prefix);
      }
      newItems.add(c);
    }
    page.strokes = [...page.strokes, ...newStrokes];
    page.items = [...page.items, ...newItems];
    ctl.commit(page, before);
    _snack('Copiati ${newStrokes.length + newItems.length} elementi nella pagina ${ctl.notebook.pages.indexOf(page) + 1}');
  }

  // ---------------------------------------------------------------------------
  // Trascina in su in fondo all'ultima pagina e tieni 1 secondo: nuova pagina.

  int? _pullPointer;
  double _pullStartY = 0;
  double _pullTotal = 0;
  bool _pullArmed = false;
  Timer? _pullTimer;

  bool _atBottom(double total) {
    final m = _tc.value;
    final scale = m.getMaxScaleOnAxis();
    final ty = m.getTranslation().y;
    final minTy = -(total * scale - _vh);
    return total * scale <= _vh + 1 || ty <= minTy + 24;
  }

  final Set<int> _pullTouches = {};

  void _pullDown(PointerDownEvent e, double total) {
    if (_pageMode || _present || widget.restricted || e.kind != PointerDeviceKind.touch) return;
    _pullTouches.add(e.pointer);
    // col dito che scrive si scorre con due dita; altrimenti con un dito
    final need = (_ctl?.fingerDraw ?? false) ? 2 : 1;
    if (_pullTouches.length == need) {
      _pullPointer = e.pointer;
      _pullStartY = e.position.dy;
      _pullTotal = total;
    } else {
      _pullPointer = null; // più dita = zoom
      _pullDisarm();
    }
  }

  void _pullMove(PointerMoveEvent e, double total) {
    if (e.pointer != _pullPointer) return;
    final ctl = _ctl;
    if (ctl == null || !_atBottom(total)) {
      _pullStartY = e.position.dy;
      _pullDisarm();
      return;
    }
    final up = _pullStartY - e.position.dy; // dito verso l'alto = scorro in basso
    if (up > 70 && !_pullArmed) {
      setState(() => _pullArmed = true);
      HapticFeedback.selectionClick();
      _pullTimer = Timer(const Duration(seconds: 1), _pullFire);
    } else if (up < 40 && _pullArmed) {
      _pullDisarm();
    }
  }

  void _pullEnd(int pointer) {
    _pullTouches.remove(pointer);
    _pullPointer = null;
    _pullDisarm();
  }

  void _pullDisarm() {
    _pullTimer?.cancel();
    _pullTimer = null;
    if (_pullArmed && mounted) setState(() => _pullArmed = false);
  }

  void _pullFire() {
    final ctl = _ctl;
    _pullTimer = null;
    if (ctl == null || !mounted) return;
    final last = ctl.notebook.pages.length - 1;
    ctl.insertBlankPage(last);
    HapticFeedback.mediumImpact();
    setState(() => _pullArmed = false);
    _pullPointer = null;
    final oldTotal = _pullTotal;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tops.length > last + 1) _goToPage(last + 1);
    });
    _snack(oldTotal > 0 ? 'Pagina ${last + 2} aggiunta' : 'Pagina aggiunta');
  }

  Widget _pullIndicator() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(color: const Color(0xEE1B2A4A), borderRadius: BorderRadius.circular(22)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            width: 18,
            height: 18,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(seconds: 1),
              builder: (_, v, __) => CircularProgressIndicator(value: v, strokeWidth: 2.5, color: const Color(0xFFD4B47E)),
            ),
          ),
          const SizedBox(width: 10),
          const Text('Tieni premuto: nuova pagina', style: TextStyle(color: Colors.white, fontSize: 13)),
        ]),
      );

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
      _contentH = total;
      _contentW = maxW;
      _vw = cons.maxWidth;
      _minS = isBoard ? 0.2 : 1;
      _maxS = isBoard ? 10 : 6;
      _baseW = baseW;
      _left = left;
      _tops = tops;
      _heights = heights;
      return Stack(
        children: [
          _darkWrap(ctl, Listener(
            onPointerDown: (e) => _pullDown(e, total),
            onPointerMove: (e) => _pullMove(e, total),
            onPointerUp: (e) => _pullEnd(e.pointer),
            onPointerCancel: (e) => _pullEnd(e.pointer),
            child: InteractiveViewer(
            key: _viewerKey,
            transformationController: _tc,
            constrained: false,
            minScale: isBoard ? 0.2 : 1,
            maxScale: isBoard ? 10 : 6,
            scaleEnabled: !ctl.lockZoom,
            // dentro il visore: la rotellina arriva qui prima e scorre invece di ingrandire
            child: Listener(
              onPointerSignal: _wheel,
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
                      child: GestureDetector(
                        // solo il dito: la penna continua a scrivere normalmente
                        supportedDevices: const {PointerDeviceKind.touch},
                        onLongPress: pages[i].isPdf ? () => _pageLongPress(pages[i]) : null,
                        child: PageCanvas(
                          page: pages[i],
                          controller: ctl,
                          displayWidth: widths[i],
                          visible: _visible.contains(i),
                          zoom: _zoom,
                          media: _media!,
                          onOpenItem: _openItem,
                          splitDrag: widget.inSplit,
                          onLongPress: pages[i].isPdf ? () => _pageLongPress(pages[i]) : null,
                        ),
                      ),
                    ),
                  if (_recall != null)
                    for (var i = 0; i < pages.length; i++)
                      if (pages[i].id == _recall!.$1)
                        Positioned(
                          left: widths[i] > baseW ? 12 : left,
                          top: tops[i],
                          width: widths[i],
                          height: heights[i],
                          child: Container(
                            color: const Color(0xFFDDE3EC),
                            alignment: Alignment.center,
                            child: const Column(mainAxisSize: MainAxisSize.min, children: [
                              Icon(Icons.visibility_off_outlined, size: 40, color: Color(0xFF6B7280)),
                              SizedBox(height: 8),
                              Text('Pagina coperta\nriscrivila a memoria nella pagina dopo',
                                  textAlign: TextAlign.center, style: TextStyle(color: Color(0xFF4B5563), fontSize: 16)),
                            ]),
                          ),
                        ),
                  // 133/134. Su ogni pagina (slide) i momenti della lezione che ne parlano: tocchi e riascolti da lì
                  ...() {
                    final marks = _marksByPage(ctl);
                    return [
                      for (var i = 0; i < pages.length; i++)
                        if (marks[pages[i].id] != null)
                          Positioned(
                            left: (widths[i] > baseW ? 12 : left) + widths[i] - 8,
                            top: tops[i] + 6,
                            child: FractionalTranslation(
                              translation: const Offset(-1, 0),
                              child: Wrap(
                                spacing: 4,
                                runSpacing: 4,
                                children: [
                                  for (final m in marks[pages[i].id]!.take(6))
                                    ActionChip(
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      backgroundColor: m.$3 ? const Color(0xFFFFF3CD) : const Color(0xFFE8EEF9),
                                      avatar: Icon(m.$3 ? Icons.help_outline_rounded : Icons.play_arrow_rounded, size: 16, color: Colors.black87),
                                      label: Text(_fmtMs(m.$2), style: const TextStyle(fontSize: 12, color: Colors.black87)),
                                      tooltip: m.$3 ? 'Qui non avevi capito: riascolta' : 'La lezione parla di questa pagina da qui',
                                      onPressed: () => _playAt(m.$1, m.$2),
                                    ),
                                ],
                              ),
                            ),
                          ),
                    ];
                  }(),
                ],
              ),
            ),
            ),
          ),
          )),
          if (ctl.lockZoom && !_present)
            Positioned(
              right: 12,
              bottom: 8,
              child: Tooltip(
                message: 'Grandezza bloccata: tocca per sbloccare',
                child: IconButton.filledTonal(
                  icon: const Icon(Icons.lock_rounded, size: 18),
                  onPressed: () => _menu('lockZoom'),
                ),
              ),
            ),
          if (_pullArmed)
            Positioned(
              left: 0,
              right: 0,
              bottom: 64,
              child: IgnorePointer(child: Center(child: _pullIndicator())),
            ),
          if (widget.inSplit)
            Positioned.fill(
              child: DragTarget<InkPayload>(
                onWillAcceptWithDetails: (d) => d.data.srcNb != ctl.notebook.id,
                onAcceptWithDetails: (d) => _dropPayload(ctl, d, pages, tops, heights, widths, baseW, left),
                builder: (_, cand, __) => IgnorePointer(
                  child: cand.isEmpty
                      ? const SizedBox.expand()
                      : Container(
                          decoration: BoxDecoration(border: Border.all(color: const Color(0xFF2B5FD9), width: 4), color: const Color(0x142B5FD9)),
                          alignment: Alignment.topCenter,
                          padding: const EdgeInsets.only(top: 12),
                          child: const Chip(label: Text('Rilascia qui per copiare')),
                        ),
                ),
              ),
            ),
          if (_zoomWin) _zoomBoxOverlay(ctl, pages, tops, widths, baseW, left),
          _RulerOverlay(ctl: ctl),
          ProtractorOverlay(pos: _protractor),
          if (_studyEnd != null)
            Positioned(top: 8, left: 12, child: _studyPill()),
          if (_present)
            Positioned(right: 12, bottom: 56, child: _presentBar(ctl)),
          if (_pageMode && !_present)
            Positioned(
              left: 4,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filledTonal(
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: () => _goToPage(_pmIndex - 1),
                ),
              ),
            ),
          if (_pageMode && !_present)
            Positioned(
              right: 4,
              top: 0,
              bottom: 0,
              child: Center(
                child: IconButton.filledTonal(
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: () => _goToPage(_pmIndex + 1),
                ),
              ),
            ),
          if (!_present)
          Positioned(
            bottom: 12,
            left: 0,
            right: 0,
            child: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.restricted || isBoard ? null : _askGoToPage,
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
                          : 'Pagina ${_current + 1} di ${ctl.notebook.pages.length}'
                              '${ctl.notebook.pages[_current.clamp(0, ctl.notebook.pages.length - 1)].bookmark.isNotEmpty ? ' · 🔖 ${ctl.notebook.pages[_current.clamp(0, ctl.notebook.pages.length - 1)].bookmark}' : ''}',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
              ),
            ),
          ),
          if (!widget.restricted && !isBoard && ctl.notebook.pages.length > 3)
            Positioned(
              key: const ValueKey('scrubber'),
              right: 0,
              top: 8,
              bottom: 56,
              child: _Scrubber(
                count: ctl.notebook.pages.length,
                current: _current,
                thumb: (i) => PageThumb(page: ctl.notebook.pages[i], ctl: ctl, media: _media!, width: 110),
                onGo: _goToPage,
              ),
            ),
        ],
      );
    });
  }

  /// Tocco su "Pagina X di Y": scrivi il numero e ci vai.
  Future<void> _askGoToPage() async {
    final n = _ctl!.notebook.pages.length;
    final c = TextEditingController();
    void go(BuildContext ctx) {
      final v = int.tryParse(c.text.trim());
      if (v == null) return;
      Navigator.pop(ctx, v);
    }
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Vai alla pagina'),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(hintText: '1 – $n', helperText: 'Sei a pagina ${_current + 1} di $n'),
          onSubmitted: (_) => go(ctx),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => go(ctx), child: const Text('Vai')),
        ],
      ),
    );
    if (v == null || !mounted) return;
    _goToPage((v - 1).clamp(0, n - 1));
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
      case 'addDe':
        await _addGermanPage();
        break;
      case 'deTools':
        await _germanTools();
        break;
      case 'template':
        final p = ctl.notebook.pages[idx];
        final r = await showTemplateSheet(context, p.template, p.paper, initialDate: p.date);
        if (r != null) ctl.setTemplate(idx, r.$1, r.$2, r.$3);
        break;
      case 'readable':
        await _pageLongPress(_currentPage, fromMenu: true);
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
      case 'print':
        setState(() => _busy = true);
        try {
          await ctl.saveNow();
          final path = await PdfExporter.export(ctl.notebook, media: _media, flatten: false);
          if (mounted) await printPdf(context, path, ctl.notebook.title);
        } finally {
          if (mounted) setState(() => _busy = false);
        }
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
        await _tidyChoose();
        break;
      case 'paper':
        await _paperSheet();
        break;
      case 'penbtn':
        await _penButtonSheet();
        break;
      case 'index':
        await _indexSheet();
        break;
      case 'share':
        await _shareSheet();
        break;
      case 'bookmark':
        await _toggleBookmark(idx);
        break;
      case 'zoomwin':
        _toggleZoomWindow();
        break;
      case 'pagemode':
        setState(() {
          _pageMode = !_pageMode;
          _pmIndex = idx;
          _current = idx;
        });
        _tc.value = Matrix4.identity();
        if (!_pageMode) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _goToPage(idx));
        } else {
          _snack('Una pagina alla volta: scorri col dito a destra o a sinistra');
        }
        break;
      case 'thumbs':
        setState(() => _thumbs = !_thumbs);
        break;
      case 'split':
        await _openSplit();
        break;
      case 'parallel':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ParallelTranslateScreen(nb: ctl.notebook, media: _media!, start: _current)));
        break;
      case 'pico':
        await _articleCard();
        break;
      case 'aiMenu':
        await _aiMenu();
        break;
      case 'more':
        await _moreTools();
        break;
      case 'translate':
        await _translatePage();
        break;
      case 'read':
        await _readAloud();
        break;
      case 'history':
        await _historySheet();
        break;
      case 'calendar':
        await _fillCalendar();
        break;
      case 'pngexport':
        await _exportPng();
        break;
      case 'txtexport':
        await _exportText();
        break;
      case 'dark':
        ctl.darkPages = !ctl.darkPages;
        ctl.settingsChanged();
        setState(() {});
        break;
      case 'present':
        _setPresent(true);
        break;
      case 'ruler':
        _toggleRuler();
        break;
      case 'protractor':
        _toggleProtractor();
        break;
      case 'readmode':
        if (ctl.darkPages) {
          ctl.darkPages = false;
          ctl.settingsChanged();
        }
        await ReadingMode.sheet(context);
        if (mounted) setState(() {});
        break;
      case 'timer':
        if (_studyEnd != null) {
          _stopStudy();
        } else {
          await _studySheet();
        }
        break;
      case 'lock':
        if (ctl.notebook.isShared) {
          _snack('Un quaderno condiviso non può avere il PIN');
          break;
        }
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
      case 'lockZoom':
        ctl.lockZoom = !ctl.lockZoom;
        ctl.settingsChanged();
        setState(() {});
        _snack(ctl.lockZoom
            ? 'Grandezza bloccata: scorri senza ingrandire o rimpicciolire. Tocca il lucchetto per sbloccare.'
            : 'Grandezza sbloccata: puoi di nuovo ingrandire con due dita');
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
        [xFile(path, mimeType: 'application/pdf')],
        subject: ctl.notebook.title,
        text: forClaude
            ? 'Quaderno "${ctl.notebook.title}" da Folio'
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
      builder: (ctx) => ScrollSheet(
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
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('PDF come pagine'),
              subtitle: const Text('Tutto il file o solo alcune pagine, dopo questa'),
              onTap: () {
                Navigator.pop(ctx);
                _insertPdfPages();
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
              leading: const Icon(Icons.audio_file_outlined),
              title: const Text('Registrazione di una lezione'),
              subtitle: const Text('Audio o video (Zoom, Meet, Teams…): la trascrivo e riassumo'),
              onTap: () {
                Navigator.pop(ctx);
                _importRecording();
              },
            ),
            ListTile(
              leading: const Icon(Icons.content_paste_rounded),
              title: const Text('Incolla ritaglio'),
              subtitle: const Text('L\'ultimo ritaglio fatto col lazo (anche da un PDF)'),
              onTap: () {
                Navigator.pop(ctx);
                _pasteClip();
              },
            ),
            ListTile(
              leading: const Icon(Icons.dashboard_customize_outlined),
              title: const Text('Pagina da modello personale'),
              subtitle: const Text('Un tuo PDF o una foto usati come foglio'),
              onTap: () {
                Navigator.pop(ctx);
                _customTemplateSheet();
              },
            ),
            ListTile(
              leading: const Icon(Icons.collections_bookmark_outlined),
              title: const Text('Adesivi'),
              subtitle: const Text('I disegni che hai salvato col lazo'),
              onTap: () {
                Navigator.pop(ctx);
                _stickerSheet();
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
    if (x == null || !mounted) return;
    final how = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.image_outlined),
            title: const Text('Inserisci la foto così com\'è'),
            onTap: () => Navigator.pop(ctx, 'photo'),
          ),
          ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: const Text('Trasformala in un PDF scritto dall\'AI'),
            subtitle: const Text('Trascrive testo, scrittura a mano e tabelle in pagine ordinate'),
            onTap: () => Navigator.pop(ctx, 'ai'),
          ),
        ]),
      ),
    );
    if (how == null || !mounted) return;
    if (how == 'ai') {
      await _photoToPdf(x.path);
      return;
    }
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

  /// Foto → testo ordinato dall'AI → pagine PDF inserite dopo la pagina aperta.
  Future<void> _photoToPdf(String path, {Uint8List? pagePng, int? after}) async {
    final ctl = _ctl!;
    final md = await withProgress(context, pagePng != null ? 'Leggo la pagina…' : 'Leggo la foto…', () async {
      var png = pagePng;
      if (png == null) {
        final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
        final frame = await codec.getNextFrame();
        png = (await frame.image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
        frame.image.dispose();
      }
      return AiQuick.ask(
        'Trascrivi documenti fotografati in testo pulito, fedele all\'originale, senza inventare nulla.',
        'Trascrivi tutto il contenuto di questa foto (testo stampato e scrittura a mano) nella sua lingua originale, '
            'come documento ordinato in markdown: titolo con "# ", sezioni con "## ", sottosezioni con "### ", '
            'elenchi con "- " o "1. ", termini importanti tra **asterischi**, tabelle in formato | col | col |. '
            'Mantieni l\'ordine e i numeri esatti (dosi, valori, unità). Se una parte è illeggibile scrivi [illeggibile]. '
            'Rispondi solo con il documento.',
        png: png,
      );
    });
    if (md == null || md.trim().isEmpty || !mounted) {
      if (mounted) _snack('Non sono riuscito a leggere la foto');
      return;
    }
    final res = await showTextResult(context,
        title: 'Testo dalla foto',
        text: md,
        note: 'Correggi pure il testo: # titolo, ## sezione, - elenco, **grassetto**, | tabella |',
        actions: {'pdf': 'Crea le pagine PDF'});
    if (res == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final pdf = await MarkdownPdf.build(res.$2, 'foto_${DateTime.now().millisecondsSinceEpoch}');
      final pages = await Storage.instance.addPdf(ctl.notebook.id, pdf);
      final at = after ?? _current;
      ctl.insertPages(at, pages);
      _snack(pages.length == 1 ? 'Pagina PDF aggiunta' : '${pages.length} pagine PDF aggiunte');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tops.length > at + 1) _goToPage(at + 1);
      });
    } catch (e) {
      _snack('PDF non creato: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _insertSignature() async {
    final ctl = _ctl!;
    final saved = await SignaturePad.savedFile();
    String? path;
    if (await saved.exists()) {
      if (!mounted) return;
      final choice = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => ScrollSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: imageFile(saved, height: 90, key: UniqueKey()),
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

  bool _recSystem = false;

  Future<void> _startRecording() async {
    final dir0 = (await Storage.instance.dirOf(_ctl!.notebook.id)).path;
    if (SystemAudio.available) {
      // PC: anche l'audio delle lezioni online (qualsiasi app di videochiamata)
      if (!mounted) return;
      final src = await showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(title: Text('Cosa registro?')),
            ListTile(
              leading: const Icon(Icons.cast_for_education_outlined),
              title: const Text('Lezione online: audio del computer + microfono'),
              subtitle: const Text('Zoom, Google Meet, Teams, Webex, Skype… anche nel browser'),
              onTap: () => Navigator.pop(ctx, 'both'),
            ),
            ListTile(
              leading: const Icon(Icons.speaker_outlined),
              title: const Text('Solo audio del computer'),
              subtitle: const Text('Ascolti in silenzio: la tua voce non viene registrata'),
              onTap: () => Navigator.pop(ctx, 'sys'),
            ),
            ListTile(
              leading: const Icon(Icons.mic_none),
              title: const Text('Solo microfono'),
              subtitle: const Text('Lezione in aula o nota vocale'),
              onTap: () => Navigator.pop(ctx, 'mic'),
            ),
          ]),
        ),
      );
      if (src == null || !mounted) return;
      if (src != 'mic') {
        final name = 'aud_${newId()}.wav';
        try {
          await SystemAudio.start('$dir0/$name', withMic: src == 'both');
        } catch (e) {
          _snack('Registrazione non avviata: $e');
          return;
        }
        PaperFeel.muted = true;
        setState(() {
          _recSystem = true;
          _recStart = DateTime.now().millisecondsSinceEpoch;
          _recFile = name;
          _recPage = _current;
        });
        _recMarksStart();
        _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
          _recTrackPage();
          if (mounted) setState(() {});
        });
        return;
      }
    }
    if (!await _recorder.hasPermission()) {
      _snack('Serve il permesso del microfono');
      return;
    }
    final dir = dir0;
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
    _recMarksStart();
    _recTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _recTrackPage();
      if (mounted) setState(() {});
    });
  }

  Future<void> _loadConflicts() async {
    final c = _ctl;
    if (c == null) return;
    final ids = {for (final p in c.notebook.pages) p.id};
    final l = (await Conflicts.of(c.notebook.id)).where((e) => ids.contains(e['page'])).toList();
    if (mounted) setState(() => _conflicts = l);
  }

  Widget _conflictBanner() {
    final ctl = _ctl!;
    final first = _conflicts.first;
    final n = ctl.notebook.pages.indexWhere((p) => p.id == first['page']) + 1;
    return Material(
      color: const Color(0xFFFFF3CD),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(children: [
          const Icon(Icons.call_split_rounded, size: 18, color: Colors.black87),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
                _conflicts.length == 1
                    ? 'Pagina $n cambiata su due dispositivi: scegli quale tenere'
                    : '${_conflicts.length} pagine cambiate su due dispositivi',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.black87)),
          ),
          FilledButton(onPressed: () => _resolveConflict(first), child: const Text('Scegli')),
        ]),
      ),
    );
  }

  Future<void> _resolveConflict(Map<String, dynamic> c) async {
    final ctl = _ctl!;
    final idx = ctl.notebook.pages.indexWhere((p) => p.id == c['page']);
    if (idx < 0) {
      await Conflicts.remove(ctl.notebook.id, '${c['page']}');
      return;
    }
    final page = ctl.notebook.pages[idx];
    final content = Map<String, dynamic>.from(jsonDecode('${c['c']}') as Map);
    final other = PageModel.fromJson(page.toJson())
      ..strokes = [for (final e in (content['s'] as List? ?? const [])) Stroke.fromJson(Map<String, dynamic>.from(e as Map))]
      ..items = [for (final e in (content['it'] as List? ?? const [])) PageItem.fromJson(Map<String, dynamic>.from(e as Map))];
    _goToPage(idx);
    final imgs = await withProgress(context, 'Preparo le due versioni…', () async {
      return (await NotebookMaterial.renderPagePng(page, _media!, 900), await NotebookMaterial.renderPagePng(other, _media!, 900));
    });
    if (imgs == null || !mounted) return;
    final when = DateTime.fromMillisecondsSinceEpoch((c['at'] as num).toInt());
    final pick = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (ctx) {
      final wide = MediaQuery.of(ctx).size.width > 700;
      Widget col(String t, Uint8List? png) => Column(children: [
            Text(t, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            if (png != null) DecoratedBox(decoration: BoxDecoration(border: Border.all(color: Colors.black12)), child: Image.memory(png)),
          ]);
      final a = col('Adesso (arrivata dall\'altro dispositivo)', imgs.$1);
      final b = col('Quella che avevi qui prima (${when.day}/${when.month} ${when.hour}:${when.minute.toString().padLeft(2, '0')})', imgs.$2);
      return Scaffold(
        appBar: AppBar(title: Text('Pagina ${idx + 1}: quale tieni?')),
        body: ListView(padding: const EdgeInsets.all(12), children: [
          const Text('Questa pagina è stata modificata su due dispositivi senza che si vedessero: niente è andato perso, scegli tu.'),
          const SizedBox(height: 10),
          if (wide)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), const SizedBox(width: 10), Expanded(child: b)])
          else ...[a, const SizedBox(height: 14), b],
        ]),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              OutlinedButton(onPressed: () => Navigator.pop(ctx, 'now'), child: const Text('Tieni quella di adesso')),
              OutlinedButton(onPressed: () => Navigator.pop(ctx, 'old'), child: const Text('Rimetti quella di prima')),
              FilledButton(onPressed: () => Navigator.pop(ctx, 'both'), child: const Text('Tienile tutte e due')),
            ]),
          ),
        ),
      );
    }));
    if (pick == null || !mounted) return;
    if (pick == 'old') {
      final before = ctl.snap(page);
      page.strokes = other.strokes;
      page.items = other.items;
      ctl.commit(page, before);
    } else if (pick == 'both') {
      ctl.insertBlankPage(idx, template: page.isPdf ? PageTemplate.plain : page.template);
      final np = ctl.notebook.pages[idx + 1];
      if (page.isPdf) {
        // stessa pagina del PDF sotto la versione di prima
        final copy = PageModel.fromJson({...page.toJson(), 'id': newId()})
          ..strokes = [for (final st in other.strokes) st.copyWithPoints(st.pts, newId())]
          ..items = [for (final it in other.items) it.copyWith(id: newId())];
        ctl.notebook.pages[idx + 1] = copy;
        ctl.pagesChanged();
      } else {
        for (final st in other.strokes) {
          np.strokes.add(st.copyWithPoints(st.pts, newId()));
        }
        for (final it in other.items) {
          ctl.addItem(np, it.copyWith(id: newId()));
        }
        ctl.pagesChanged();
      }
    }
    await Conflicts.remove(ctl.notebook.id, '${c['page']}');
    await ctl.saveNow();
    _snack(pick == 'now' ? 'Tenuta la versione di adesso' : pick == 'old' ? 'Rimessa la versione di prima (puoi annullare)' : 'Versione di prima aggiunta come pagina dopo');
  }

  Future<void> _startRecall() async {
    final ctl = _ctl!;
    final idx = _current.clamp(0, ctl.notebook.pages.length - 1);
    final orig = ctl.notebook.pages[idx];
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Riscrivi a memoria'),
        content: Text('Copro la pagina ${idx + 1} e aggiungo dopo una pagina bianca: scrivi tutto quello che ricordi. '
            'Poi tocca "Confronta" per vedere le due pagine affiancate (e, se vuoi, cosa hai dimenticato).'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Inizia')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    ctl.insertBlankPage(idx, template: orig.isPdf ? PageTemplate.lines : orig.template);
    final np = ctl.notebook.pages[idx + 1];
    ctl.addItem(np, PageItem(id: newId(), kind: 'text', x: 30, y: 14, w: 400, h: 18, text: 'A memoria · pagina ${idx + 1}', fontSize: 11, color: 0xFF8A8F98));
    setState(() => _recall = (orig.id, np.id));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _goToPage(idx + 1);
    });
  }

  Future<void> _endRecall({required bool compare}) async {
    final r = _recall;
    final ctl = _ctl!;
    if (r == null) return;
    final pages = ctl.notebook.pages;
    final o = pages.where((p) => p.id == r.$1).firstOrNull, m = pages.where((p) => p.id == r.$2).firstOrNull;
    if (compare && o != null && m != null) {
      await ctl.saveNow();
      if (!mounted) return;
      await RecallCompare.show(context, o, m, _media!);
      if (!mounted) return;
      final keep = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Tengo la pagina scritta a memoria?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Eliminala')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Tienila')),
          ],
        ),
      );
      if (keep == false) {
        final i = pages.indexOf(m);
        if (i >= 0) ctl.deletePage(i);
      }
    }
    setState(() => _recall = null);
  }

  Widget _recallBanner() {
    final ctl = _ctl!;
    final r = _recall!;
    final n = ctl.notebook.pages.indexWhere((p) => p.id == r.$1) + 1;
    return Material(
      color: const Color(0xFFE8EEF9),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(children: [
          const Icon(Icons.psychology_alt_outlined, size: 18, color: Colors.black87),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Pagina $n coperta: riscrivila a memoria qui sotto',
                overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.black87)),
          ),
          TextButton(onPressed: () => _endRecall(compare: false), child: const Text('Annulla')),
          FilledButton(onPressed: () => _endRecall(compare: true), child: const Text('Confronta')),
        ]),
      ),
    );
  }

  /// Per ogni pagina: (registrazione, momento, è un "non ho capito").
  Map<String, List<(PageItem, int, bool)>> _marksByPage(EditorController ctl) {
    final out = <String, List<(PageItem, int, bool)>>{};
    for (final p in ctl.notebook.pages) {
      for (final it in p.items) {
        if (it.kind != 'audio' || it.marks.isEmpty) continue;
        final pageMarks = it.marks.where((m) => m['k'] == 'page').length;
        for (final m in it.marks) {
          if (m['k'] != 'q' && m['k'] != 'page') continue;
          final isQ = m['k'] == 'q';
          // una sola slide per tutta la lezione: niente segni inutili
          if (!isQ && pageMarks < 2) continue;
          (out['${m['p']}'] ??= []).add((it, (m['t'] as num).toInt(), isQ));
        }
      }
    }
    return out;
  }

  Future<void> _playAt(PageItem it, int ms) async {
    await _playAudio(it);
    try {
      await _player.seek(Duration(milliseconds: ms));
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // Folio accanto alla videochiamata (Windows)

  Future<void> _joinCall() async {
    final w = await CallSide.pick(context);
    if (w == null || !mounted) return;
    final ok = await CallSide.tile(w.id);
    setState(() {
      _call = w;
      _slides?.stop();
      _slides = null;
    });
    if (!ok) _snack('Non riesco a spostare la finestra: affiancale tu, il resto funziona lo stesso');
    if (_recStart == null && mounted) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Registro anche la lezione?'),
          content: const Text('Registro l\'audio della videochiamata: quello che scrivi resta collegato al momento in cui lo hai scritto. '
              'Puoi mettere in pausa quando vuoi.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('No')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Registra')),
          ],
        ),
      );
      if (go == true && mounted) await _startRecording();
    }
  }

  void _leaveCall() {
    _slides?.stop();
    if (_callTop) CallSide.topmost(false);
    setState(() {
      _call = null;
      _slides = null;
      _callTop = false;
    });
  }

  Future<void> _callOnTop(bool on) async {
    await CallSide.topmost(on);
    setState(() => _callTop = on);
  }

  /// Cattura la slide dalla finestra della chiamata in una pagina nuova.
  Future<void> _grabSlide({img.Image? im, bool auto = false}) async {
    final c = _call;
    final ctl = _ctl;
    if (c == null || ctl == null) return;
    try {
      im ??= await CallSide.grab(c.id);
    } catch (_) {
      im = null;
    }
    if (im == null) {
      if (!auto) _snack('Non vedo la finestra della lezione: è ridotta a icona o chiusa?');
      return;
    }
    _slides?.seen(CallSide.fingerprint(im));
    final jpg = img.encodeJpg(im, quality: 85);
    final tmp = await getTemporaryDirectory();
    final f = File('${tmp.path}/slide_${DateTime.now().millisecondsSinceEpoch}.jpg');
    await f.writeAsBytes(jpg);
    final name = await Storage.instance.addMedia(ctl.notebook.id, f.path, 'img');
    final at = _current.clamp(0, ctl.notebook.pages.length - 1);
    ctl.insertBlankPage(at, template: PageTemplate.lines, paper: 0xFFFFFFFF);
    final page = ctl.notebook.pages[at + 1];
    final w = page.w * 0.92;
    final h = w * im.height / im.width;
    ctl.addItem(page, PageItem(id: newId(), kind: 'image', x: (page.w - w) / 2, y: 24, w: w, h: math.min(h, page.h * 0.6), file: name));
    _slideCount++;
    if (_recStart != null) _recMarks.add({'t': _recPos(), 'k': 'slide', 'p': page.id});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tops.length > at + 1) _goToPage(at + 1);
    });
    _snack(auto ? 'Slide nuova aggiunta (pagina ${at + 2})' : 'Slide aggiunta: scrivi pure sotto');
  }

  Future<void> _autoSlides(bool on) async {
    final c = _call;
    if (c == null) return;
    if (!on) {
      _slides?.stop();
      setState(() {});
      return;
    }
    _slides ??= SlideWatcher(c.id, (im) => _grabSlide(im: im, auto: true));
    List<int>? cur;
    try {
      final im = await CallSide.grab(c.id);
      if (im != null) cur = CallSide.fingerprint(im);
    } catch (_) {}
    _slides!.start(current: cur);
    setState(() {});
    _snack('Quando cambia la slide la aggiungo io in una pagina nuova');
  }

  Widget _callBar() {
    final c = _call!;
    final auto = _slides?.running == true;
    return Material(
      color: const Color(0xFFE8F5E9),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(children: [
          Icon(Icons.video_call_rounded, color: Colors.green.shade800, size: 18),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(c.app ?? c.title, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: () => _grabSlide(),
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(_slideCount == 0 ? 'Cattura slide (Ctrl+Maiusc+S)' : 'Cattura slide ($_slideCount)'),
          ),
          FilterChip(
            label: const Text('Slide automatiche'),
            selected: auto,
            onSelected: _autoSlides,
          ),
          const SizedBox(width: 6),
          FilterChip(
            label: const Text('Folio sempre davanti'),
            selected: _callTop,
            onSelected: _callOnTop,
          ),
          IconButton(
            tooltip: 'Riaffianca le finestre',
            icon: const Icon(Icons.vertical_split_rounded),
            onPressed: () => CallSide.tile(c.id),
          ),
          if (_recStart == null)
            TextButton.icon(onPressed: _startRecording, icon: const Icon(Icons.fiber_manual_record, color: Colors.red, size: 16), label: const Text('Registra'))
          else
            TextButton.icon(
              onPressed: _recTogglePause,
              icon: Icon(_recPausedAt == null ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 18),
              label: Text(_recPausedAt == null ? 'Pausa (Ctrl+Maiusc+P)' : 'Riprendi (Ctrl+Maiusc+P)'),
            ),
          IconButton(tooltip: 'Chiudi il collegamento', icon: const Icon(Icons.close_rounded), onPressed: _leaveCall),
        ]),
      ),
    );
  }

  /// Punto della registrazione (ms di audio), senza le pause.
  int _recPos() {
    final st = _recStart;
    if (st == null) return 0;
    final now = _recPausedAt ?? DateTime.now().millisecondsSinceEpoch;
    return math.max(0, now - st - _recPausedMs);
  }

  Future<void> _recTogglePause() async {
    if (_recStart == null) return;
    try {
      if (_recPausedAt == null) {
        if (_recSystem) {
          await SystemAudio.pause();
        } else {
          await _recorder.pause();
        }
        setState(() => _recPausedAt = DateTime.now().millisecondsSinceEpoch);
      } else {
        if (_recSystem) {
          await SystemAudio.resume();
        } else {
          await _recorder.resume();
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        final d = now - _recPausedAt!;
        final at = _recPos();
        _recPausedMs += d;
        _recMarks.add({'t': at, 'k': 'pause', 'd': d});
        setState(() => _recPausedAt = null);
      }
    } catch (e) {
      _snack('Pausa non riuscita: $e');
    }
  }

  void _recMarksStart() {
    _recMarks.clear();
    _recPausedAt = null;
    _recPausedMs = 0;
    final pages = _ctl!.notebook.pages;
    _recSeenPage = _current;
    _recSeenSince = DateTime.now().millisecondsSinceEpoch;
    if (pages.isNotEmpty) _recMarks.add({'t': 0, 'k': 'page', 'p': pages[_current.clamp(0, pages.length - 1)].id});
  }

  /// 133. Se resti su una pagina (slide) almeno 2 secondi, da quel momento la lezione parla di lei.
  void _recTrackPage() {
    final start = _recStart;
    final ctl = _ctl;
    if (start == null || ctl == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_current != _recSeenPage) {
      _recSeenPage = _current;
      _recSeenSince = now;
      return;
    }
    if (now - _recSeenSince < 2000 || _recPausedAt != null) return;
    final pages = ctl.notebook.pages;
    final pid = pages[_current.clamp(0, pages.length - 1)].id;
    final lastPage = _recMarks.lastWhere((m) => m['k'] == 'page', orElse: () => const {})['p'];
    if (lastPage != pid) _recMarks.add({'t': math.max(0, _recPos() - (now - _recSeenSince)), 'k': 'page', 'p': pid});
  }

  /// 134. "Non ho capito": segna il momento; nel riassunto c'è la spiegazione di quel punto.
  void _recDidntGet() {
    final start = _recStart;
    final ctl = _ctl;
    if (start == null || ctl == null) return;
    final t = _recPos();
    final pages = ctl.notebook.pages;
    _recMarks.add({'t': math.max(0, t - 15000), 'k': 'q', 'p': pages[_current.clamp(0, pages.length - 1)].id});
    HapticFeedback.mediumImpact();
    _snack('Segnato a ${_fmtMs(t)}: nel riassunto troverai la spiegazione di questo punto');
  }

  static String _fmtMs(int ms) {
    final s = ms ~/ 1000;
    final h = s ~/ 3600;
    final mm = ((s % 3600) ~/ 60).toString().padLeft(h > 0 ? 2 : 1, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  Future<void> _stopRecording() async {
    final start = _recStart, file = _recFile;
    _recTimer?.cancel();
    // fermata mentre era in pausa: la pausa finale non entra nella registrazione
    final dur0 = _recPos();
    if (_recSystem) {
      _recSystem = false;
      try {
        final warn = await withProgress(context, 'Salvo la registrazione…', () => SystemAudio.stop());
        if (warn != null) _snack(warn);
      } catch (e) {
        _snack('Registrazione non riuscita: $e');
      }
    } else {
      await _recorder.stop();
    }
    PaperFeel.muted = false;
    if (start == null || file == null) return;
    final dur = dur0;
    _recPausedAt = null;
    _recPausedMs = 0;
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
        marks: [for (final m in _recMarks) if ((m['t'] as int) < dur) Map<String, dynamic>.from(m)],
      ),
    );
    _recMarks.clear();
    setState(() {
      _recStart = null;
      _recFile = null;
    });
    _snack('Nota vocale salvata: toccala per riascoltarla insieme alla scrittura');
  }

  Widget _recBanner() {
    final secs = _recPos() ~/ 1000;
    final paused = _recPausedAt != null;
    return Material(
      color: paused ? const Color(0xFFFFF3CD) : const Color(0xFFFFEBEE),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(paused ? Icons.pause_circle_filled : Icons.fiber_manual_record, color: paused ? Colors.orange : Colors.red, size: 16),
            const SizedBox(width: 8),
            Text('${paused ? 'In pausa' : 'Registrazione'} ${_fmtMs(secs * 1000)}',
                style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                  paused
                      ? 'Quello che succede adesso non viene registrato'
                      : _recSystem
                      ? 'Audio del computer: scrivi pure, i tratti restano collegati'
                      : (Platform.isAndroid
                          ? 'Solo microfono (Android non permette di registrare Zoom/Meet): scrivi pure'
                          : 'Scrivi pure: i tratti restano collegati all\'audio'),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.black54)),
            ),
            TextButton.icon(
              onPressed: paused ? null : _recDidntGet,
              icon: const Icon(Icons.help_outline_rounded, size: 18),
              label: Text(_recMarks.where((m) => m['k'] == 'q').isEmpty
                  ? 'Non ho capito'
                  : 'Non ho capito (${_recMarks.where((m) => m['k'] == 'q').length})'),
            ),
            IconButton(
              tooltip: paused ? 'Riprendi la registrazione' : 'Metti in pausa',
              icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded, color: Colors.black87),
              onPressed: _recTogglePause,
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
    _silences = const [];
    if (it.file.toLowerCase().endsWith('.wav')) {
      // per saltare le pause lunghe (solo WAV, cioè le registrazioni dal PC)
      unawaited(File('$dir/${it.file}').readAsBytes().then((b) => _silences = findSilences(b)));
    }
    _posSub = _player.onPositionChanged.listen((d) {
      if (!mounted) return;
      if (_skipSilence) {
        for (final r in _silences) {
          if (d.inMilliseconds >= r.$1 && d.inMilliseconds < r.$2 - 300) {
            _player.seek(Duration(milliseconds: r.$2 - 200));
            break;
          }
        }
      }
      setState(() => _pos = d);
      // con le pause: il tempo "vero" in cui hai scritto è più avanti dell'audio
      final ms = d.inMilliseconds;
      var before = 0, total = 0;
      for (final m in it.marks) {
        if (m['k'] != 'pause') continue;
        final pd = (m['d'] as num).toInt();
        total += pd;
        if ((m['t'] as num) <= ms) before += pd;
      }
      _ctl!.playback.value = PlaybackState(it.st, it.st + it.duration + total, it.st + ms + before);
    });
    _doneSub = _player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() => _isPlaying = false);
      _ctl!.playback.value = null;
    });
    await _player.play(DeviceFileSource('$dir/${it.file}'));
    try {
      await _player.setPlaybackRate(_rate);
    } catch (_) {}
  }

  double _rate = 1.0;
  bool _skipSilence = false;
  List<(int, int)> _silences = const [];

  Future<void> _cycleRate() async {
    const rates = [1.0, 1.25, 1.5, 1.75, 2.0];
    _rate = rates[(rates.indexOf(_rate) + 1) % rates.length];
    try {
      await _player.setPlaybackRate(_rate);
    } catch (_) {}
    setState(() {});
  }

  /// Cerca una parola nella trascrizione e salta a quel punto dell'audio.
  Future<void> _searchInRecording(PageItem it) async {
    final page = _pageOfItem(it);
    final cur = page?.items.firstWhere((i) => i.id == it.id, orElse: () => it) ?? it;
    if (cur.text.trim().isEmpty) {
      _snack('Prima trascrivi la registrazione: poi puoi cercarci dentro');
      return;
    }
    final q = TextEditingController();
    final hits = ValueNotifier<List<(int, String)>>([]);
    final line = RegExp(r'^\[(\d+):(\d{2})(?::(\d{2}))?\]\s*(.*)$');
    final rows = <(int, String)>[];
    var last = 0;
    for (final l in cur.text.split('\n')) {
      final m = line.firstMatch(l.trim());
      if (m != null) {
        final a = int.parse(m.group(1)!), b = int.parse(m.group(2)!);
        last = m.group(3) != null ? (a * 3600 + b * 60 + int.parse(m.group(3)!)) : a * 60 + b;
        rows.add((last, m.group(4)!));
      } else if (l.trim().isNotEmpty) {
        rows.add((last, l.trim()));
      }
    }
    void run(String v) {
      final t = v.trim().toLowerCase();
      hits.value = t.isEmpty ? [] : rows.where((r) => r.$2.toLowerCase().contains(t)).take(60).toList();
    }

    final sec = await showDialog<int>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Cerca nella registrazione'),
        content: SizedBox(
          width: 420,
          height: 380,
          child: Column(children: [
            TextField(controller: q, autofocus: true, decoration: const InputDecoration(hintText: 'Parola o frase…'), onChanged: run),
            const SizedBox(height: 8),
            Expanded(
              child: ValueListenableBuilder<List<(int, String)>>(
                valueListenable: hits,
                builder: (_, v, __) => v.isEmpty
                    ? const Center(child: Text('Scrivi per cercare: tocchi un risultato e l\'audio salta lì'))
                    : ListView(children: [
                        for (final h in v)
                          ListTile(
                            dense: true,
                            leading: Text('${h.$1 ~/ 60}:${(h.$1 % 60).toString().padLeft(2, '0')}'),
                            title: Text(h.$2, maxLines: 3, overflow: TextOverflow.ellipsis),
                            onTap: () => Navigator.pop(c, h.$1),
                          ),
                      ]),
              ),
            ),
          ]),
        ),
      ),
    );
    if (sec == null) return;
    if (_playing?.id != it.id || !_isPlaying) await _playAudio(it);
    await _player.seek(Duration(seconds: sec));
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
              TextButton(
                  onPressed: _cycleRate,
                  child: Text('${_rate == _rate.roundToDouble() ? _rate.toStringAsFixed(0) : _rate.toString()}×')),
              PopupMenuButton<String>(
                tooltip: 'Altro',
                onSelected: (v) {
                  if (v == 'search') _searchInRecording(it);
                  if (v == 'tr') _transcribe(it);
                  if (v == 'sum') _summarizeAudio(it);
                  if (v == 'skip') setState(() => _skipSilence = !_skipSilence);
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'search', child: ListTile(leading: Icon(Icons.manage_search_rounded), title: Text('Cerca nella registrazione'))),
                  const PopupMenuItem(value: 'tr', child: ListTile(leading: Icon(Icons.subtitles_outlined), title: Text('Trascrivi'))),
                  const PopupMenuItem(value: 'sum', child: ListTile(leading: Icon(Icons.summarize_outlined), title: Text('Riassunto e flashcard'))),
                  if (it.file.toLowerCase().endsWith('.wav'))
                    CheckedPopupMenuItem(value: 'skip', checked: _skipSilence, child: const Text('Salta le pause lunghe')),
                ],
              ),
              IconButton(icon: const Icon(Icons.close), onPressed: _closePlayer),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openItem(PageModel page, PageItem it) async {
    if (it.kind == 'mnote') {
      await MarginNotes.open(context, _ctl!, page, focus: it.id, goTo: _goToPage);
      return;
    }
    if (it.kind == 'link' && it.text == 'app:anestesia') {
      await AnestesiaLink.open(context);
      return;
    }
    if (it.kind == 'link' && FolioLink.isLink(it.text)) {
      await FolioLink.open(context, it.text);
      return;
    }
    if (it.kind == 'link') {
      final i = _ctl!.notebook.pages.indexWhere((p) => p.id == it.text);
      if (i < 0) {
        _snack('La pagina collegata non esiste più');
      } else {
        _goToPage(i);
      }
      return;
    }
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

  /// Trascrizione di una registrazione: Gemini (senza limite di durata, a
  /// pezzi) oppure, sul PC, Whisper offline per le lezioni con casi clinici.
  Future<void> _transcribe(PageItem it, {bool quiet = false}) async {
    final ctl = _ctl!;
    var text = it.text;
    if (text.trim().isEmpty) {
      final dir = (await Storage.instance.dirOf(ctl.notebook.id)).path;
      final f = File('$dir/${it.file}');
      if (!await f.exists()) {
        _snack('File audio non trovato su questo dispositivo');
        return;
      }
      var engine = 'gemini';
      var model = 'small';
      if (WhisperLocal.available && mounted) {
        final smallReady = await WhisperLocal.ready('small'), baseReady = await WhisperLocal.ready('base');
        if (!mounted) return;
        final pick = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(title: Text('Come trascrivo?')),
              ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('Gemini (online)'),
                subtitle: const Text('Veloce e preciso, riconosce chi parla. L\'audio passa da Google: niente dati di pazienti.'),
                onTap: () => Navigator.pop(ctx, 'gemini'),
              ),
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: Text('Whisper sul PC (offline, privato)${smallReady ? '' : ' · la prima volta scarica ~470 MB'}'),
                subtitle: const Text('Niente esce dal computer: adatto alle lezioni con casi clinici. Più lento.'),
                onTap: () => Navigator.pop(ctx, 'whisper:small'),
              ),
              ListTile(
                leading: const Icon(Icons.bolt_outlined),
                title: Text('Whisper veloce (offline)${baseReady ? '' : ' · la prima volta scarica ~140 MB'}'),
                subtitle: const Text('Meno preciso, ma molto più rapido sul portatile'),
                onTap: () => Navigator.pop(ctx, 'whisper:base'),
              ),
            ]),
          ),
        );
        if (pick == null) return;
        engine = pick.split(':').first;
        if (pick.contains(':')) model = pick.split(':').last;
      }
      if (!mounted) return;
      final label = ValueNotifier<String>('Preparo…');
      final cancel = CancelToken();
      final nav = Navigator.of(context, rootNavigator: true);
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          content: Row(children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(child: ValueListenableBuilder<String>(valueListenable: label, builder: (_, v, __) => Text(v))),
          ]),
          actions: [TextButton(onPressed: () => cancel.cancelled = true, child: const Text('Annulla'))],
        ),
      );
      String? out;
      try {
        if (engine == 'whisper') {
          out = await WhisperLocal.transcribe(f.path, model: model, onProgress: (v) => label.value = v, cancel: cancel);
        } else {
          final bytes = await f.readAsBytes();
          final dur = it.duration > 0 ? it.duration : wavDurationMs(bytes);
          out = await LongTranscriber.transcribe(bytes, audioMimeOf(f.path),
              durationMs: dur, onProgress: (v) => label.value = v, cancel: cancel, name: it.file);
        }
      } on NeedsGeminiKey {
        if (mounted) _snack('Serve la chiave Gemini: Impostazioni → AI');
      } catch (e) {
        if (mounted) _snack(cancel.cancelled ? 'Trascrizione annullata' : 'Trascrizione non riuscita: $e');
      } finally {
        nav.pop();
      }
      if (out == null || out.trim().isEmpty || !mounted) return;
      text = out;
      final page = _pageOfItem(it);
      if (page != null) {
        final upd = page.items.firstWhere((i) => i.id == it.id).copyWith()..text = text;
        ctl.updateItem(page, upd);
      }
    }
    if (!mounted || quiet) return;
    final res = await showTextResult(context,
        title: 'Trascrizione',
        text: text,
        note: 'Salvata con la registrazione: la trovi nella ricerca, nell\'AI e cercando dentro il lettore audio.',
        actions: {'notes': 'Riassunto + flashcard', 'page': 'Inserisci in una pagina'});
    if (res == null) return;
    if (res.$1 == 'notes') {
      await _lectureNotes(res.$2, marks: it.marks);
    } else {
      _insertTextPages(res.$2, heading: 'TRASCRIZIONE');
    }
  }

  /// Dalla trascrizione: appunti strutturati in pagine + flashcard di ripasso.
  Future<void> _lectureNotes(String transcript, {List<Map<String, dynamic>> marks = const []}) async {
    final ctl = _ctl!;
    final qs = [for (final m in marks) if (m['k'] == 'q') (m['t'] as num).toInt()];
    final r = await withProgress(context, 'Preparo riassunto e flashcard…', () async {
      var sum = await LongTranscriber.summarize(transcript);
      if (qs.isNotEmpty) {
        // 134. spiegazione dei punti segnati con "Non ho capito"
        final parts = <String>[];
        for (final t in qs) {
          final ex = transcriptAround(transcript, t, before: 30000, after: 90000);
          if (ex.trim().isEmpty) continue;
          parts.add('### Al minuto ${_fmtMs(t + 15000)}\n${await AiQuick.ask('Sei un tutor di medicina paziente e chiaro. Rispondi in italiano.', 'Durante la lezione non ho capito questo passaggio. Spiegamelo in modo semplice (massimo 150 parole), con un esempio clinico se utile, e dimmi la cosa da ricordare. Non inventare dati che non sono nel testo; se servono, scrivi "da verificare".\n\n$ex')}');
        }
        if (parts.isNotEmpty) sum = '$sum\n\n## Punti che non avevi capito\n\n${parts.join('\n\n')}';
      }
      final cards = await LongTranscriber.flashcards(transcript);
      return (sum, cards);
    });
    if (r == null || !mounted) return;
    final res = await showTextResult(context,
        title: 'Appunti della lezione',
        text: r.$1,
        note: '${r.$2.length} flashcard pronte. Correggi pure il testo prima di salvarlo.',
        actions: {'page': 'Pagine nel quaderno', 'word': 'Documento Word'});
    if (res == null || !mounted) return;
    if (res.$1 == 'page') {
      _insertTextPages(SmartInk.markdownToPlain(res.$2), heading: 'APPUNTI DELLA LEZIONE');
    } else {
      final nb = ctl.notebook;
      final doc = await Storage.instance.createDoc('${nb.title} – lezione', SmartInk.markdownToQuill(res.$2), folder: nb.folder);
      if (mounted) unawaited(Navigator.of(context).push(MaterialPageRoute(builder: (_) => DocScreen(notebookId: doc.id))));
    }
    if (r.$2.isNotEmpty) {
      final n = await addFlashcards(ctl.notebook.id, r.$2, page: _current + 1);
      _snack('$n flashcard aggiunte al ripasso del quaderno');
    }
  }

  /// Importa una registrazione (audio o video di Zoom, Meet, Teams…).
  Future<void> _importRecording() async {
    final ctl = _ctl!;
    final r = await FolioPicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['m4a', 'mp3', 'wav', 'aac', 'ogg', 'oga', 'flac', 'mp4', 'webm', 'mov', 'mkv']);
    final f = (r == null || r.files.isEmpty) ? null : r.files.first;
    if (f == null || f.path == null || !mounted) return;
    final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : 'm4a';
    final dir = (await Storage.instance.dirOf(ctl.notebook.id)).path;
    final name = 'aud_${newId()}.$ext';
    await File(f.path!).copy('$dir/$name');
    var dur = 0;
    try {
      final p = AudioPlayer();
      await p.setSourceDeviceFile('$dir/$name');
      dur = (await p.getDuration())?.inMilliseconds ?? 0;
      await p.dispose();
    } catch (_) {}
    if (dur == 0 && ext == 'wav') dur = wavDurationMs(await File('$dir/$name').readAsBytes()) ?? 0;
    final page = _currentPage;
    final n = page.items.where((i) => i.kind == 'audio').length;
    final item = PageItem(id: newId(), kind: 'audio', x: 20, y: 20 + n * 34.0, w: 170, h: 28, file: name, duration: dur, st: 0);
    ctl.addItem(page, item);
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Registrazione aggiunta'),
        content: Text('"${f.name}" è nella pagina. Vuoi trascriverla e preparare riassunto e flashcard adesso?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Dopo')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Trascrivi')),
        ],
      ),
    );
    if (go == true && mounted) await _transcribe(item);
  }

  /// Aggiunge una o più pagine con il testo, dopo quella corrente.
  void _insertTextPages(String text, {String heading = '', bool atEnd = false, int? after, bool quiet = false}) {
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
    var at = after ?? (atEnd ? ctl.notebook.pages.length - 1 : _current.clamp(0, ctl.notebook.pages.length - 1));
    final first = at + 1;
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
    if (!quiet) _snack(chunks.length == 1 ? 'Pagina aggiunta' : '${chunks.length} pagine aggiunte');
    if (atEnd) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _tops.length > first) _goToPage(first);
      });
    }
  }

  static bool _isGerman(Notebook nb) => nb.pages.any((p) => p.template.name.startsWith('de'));

  /// Quaderno di tedesco: aggiunge una pagina scegliendo il tipo (parole, verbi, esempi…).
  Future<void> _addGermanPage() async {
    final ctl = _ctl!;
    const types = [
      (PageTemplate.deVocab, Icons.translate_rounded, 'Parole (Vokabeln)', 'der · die · das, plurale, traduzione e una riga per l\'esempio'),
      (PageTemplate.deVerb, Icons.directions_run_rounded, 'Verbo', 'coniugazione, Perfekt, Imperativ ed esempi'),
      (PageTemplate.deExamples, Icons.format_quote_rounded, 'Esempi (Beispielsätze)', 'frasi in tedesco con la traduzione sotto'),
      (PageTemplate.deCases, Icons.table_chart_outlined, 'Casi e declinazioni', 'Nominativ, Akkusativ, Dativ, Genitiv e preposizioni'),
      (PageTemplate.deLesson, Icons.school_outlined, 'Lezione', 'parole nuove, grammatica, frasi, domande e compiti'),
      (PageTemplate.deWriting, Icons.edit_note_rounded, 'Schreiben', 'testo con margine per le correzioni e i tuoi errori'),
      (PageTemplate.deDialog, Icons.forum_outlined, 'Dialogo', 'battute A/B ed espressioni utili'),
    ];
    final pick = await showModalBottomSheet<PageTemplate>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(title: Text('Aggiungi pagina di tedesco'), subtitle: Text('Viene inserita dopo la pagina aperta')),
            for (final t in types)
              ListTile(
                leading: Icon(t.$2),
                title: Text(t.$3),
                subtitle: Text(t.$4),
                onTap: () => Navigator.pop(ctx, t.$1),
              ),
            ListTile(
              leading: const Icon(Icons.more_horiz_rounded),
              title: const Text('Altri modelli…'),
              onTap: () => Navigator.pop(ctx, PageTemplate.plain),
            ),
          ]),
        ),
      ),
    );
    if (pick == null || !mounted) return;
    if (pick == PageTemplate.plain) {
      await _addPage(withTemplate: true);
      return;
    }
    final at = _current.clamp(0, ctl.notebook.pages.length - 1);
    ctl.insertBlankPage(at, template: pick);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tops.length > at + 1) _goToPage(at + 1);
    });
    _snack('Pagina "${pick.label}" aggiunta');
  }

  Future<void> _germanTools() async {
    final ctl = _ctl!;
    final page = _currentPage;
    final st = await Storage.instance.loadSettings();
    final wotd = st['wotd'] == true;
    if (!mounted) return;
    final v = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(title: Text('Strumenti di tedesco', style: TextStyle(fontWeight: FontWeight.w700))),
            ListTile(
                leading: const Icon(Icons.style_outlined),
                title: const Text('Flashcard dalle parole di questa pagina'),
                subtitle: const Text('Controllo anche articolo e plurale; vanno nel Vocabolario e in Servus Deutsch'),
                onTap: () => Navigator.pop(ctx, 'cardsPage')),
            ListTile(
                leading: const Icon(Icons.library_books_outlined),
                title: const Text('Flashcard da tutte le pagine Vokabeln'),
                onTap: () => Navigator.pop(ctx, 'cardsAll')),
            ListTile(
                leading: const Icon(Icons.directions_run_rounded),
                title: const Text('Compila la scheda verbo con l\'AI'),
                subtitle: const Text('Scrivi l\'infinito: coniugazioni, Perfekt, Imperativ ed esempi'),
                onTap: () => Navigator.pop(ctx, 'verb')),
            ListTile(
                leading: const Icon(Icons.spellcheck_rounded),
                title: const Text('Correggi lo Schreiben'),
                subtitle: const Text('Gli errori finiscono nella tabella "Meine Fehler"'),
                onTap: () => Navigator.pop(ctx, 'write')),
            ListTile(
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('Pronuncia: tocca una parola'),
                subtitle: const Text('Voce austriaca se disponibile'),
                onTap: () => Navigator.pop(ctx, 'speak')),
            ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: const Text('Ascolta un dialogo'),
                subtitle: const Text('Quello della pagina o dialoghi d\'ospedale pronti'),
                onTap: () => Navigator.pop(ctx, 'dialog')),
            ListTile(
                leading: const Icon(Icons.menu_book_outlined),
                title: const Text('Collega a una lezione coLanguage'),
                onTap: () => Navigator.pop(ctx, 'unit')),
            ListTile(
                leading: const Icon(Icons.photo_camera_outlined),
                title: const Text('Foto di un cartello, modulo o lettera → parole nuove'),
                subtitle: const Text('Aggiunge una pagina Vokabeln con le parole utili'),
                onTap: () => Navigator.pop(ctx, 'photoVocab')),
            ListTile(
                leading: const Icon(Icons.headphones_outlined),
                title: const Text('Ripeti in cuffia parole e frasi'),
                subtitle: const Text('Tedesco → italiano → esempio, a ciclo'),
                onTap: () => Navigator.pop(ctx, 'listen')),
            ListTile(
                leading: const Icon(Icons.bar_chart_rounded),
                title: const Text('Livello di un testo (A1/A2/B1…)'),
                subtitle: const Text('E le parole che non hai ancora nel vocabolario'),
                onTap: () => Navigator.pop(ctx, 'level')),
            ListTile(
                leading: const Icon(Icons.record_voice_over_outlined),
                title: const Text('Parola sentita in reparto (a voce)'),
                subtitle: const Text('La detti in tedesco: traduzione, esempio, Vocabolario e Servus'),
                onTap: () => Navigator.pop(ctx, 'ward')),
            if (Platform.isAndroid)
              SwitchListTile(
                  secondary: const Icon(Icons.wb_sunny_outlined),
                  title: const Text('Parola del giorno alle 8:30'),
                  value: wotd,
                  onChanged: (_) => Navigator.pop(ctx, 'wotd')),
          ]),
        ),
      ),
    );
    if (v == null || !mounted) return;
    final media = _media!;
    switch (v) {
      case 'cardsPage':
        await GermanTools.vocabToCards(context, ctl, media, [page]);
        break;
      case 'cardsAll':
        await GermanTools.vocabToCards(context, ctl, media, ctl.notebook.pages);
        break;
      case 'verb':
        await GermanTools.fillVerb(context, ctl, media, page);
        break;
      case 'write':
        await GermanTools.correctWriting(context, ctl, media, page);
        break;
      case 'speak':
        ctl.setTool(Tool.speak);
        _snack('Tocca una parola tedesca (stampata o scritta a mano) per sentirla');
        break;
      case 'dialog':
        await GermanTools.listenDialog(context, ctl, media, page);
        break;
      case 'unit':
        await GermanTools.linkUnit(context, ctl, _current.clamp(0, ctl.notebook.pages.length - 1));
        break;
      case 'photoVocab':
        await PhotoVocab.run(context, ctl, _current.clamp(0, ctl.notebook.pages.length - 1));
        break;
      case 'listen':
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VocabListen()));
        break;
      case 'ward':
        await WardWords.run(context, notebookId: ctl.notebook.id);
        break;
      case 'level':
        await TextLevel.run(context);
        break;
      case 'wotd':
        await Storage.instance.saveSettings({'wotd': !wotd});
        if (!wotd) {
          await GermanTools.scheduleWordOfDay();
          _snack('Ogni mattina alle 8:30 una parola dal tuo vocabolario');
        } else {
          for (var d = 0; d < 7; d++) {
            await StudyReminder.cancel(7700 + d);
          }
          _snack('Parola del giorno disattivata');
        }
        break;
    }
  }

  /// Tutte le funzioni AI in un posto solo (il menu ⋮ resta corto).
  Future<void> _aiMenu() async {
    final ctl = _ctl!;
    final v = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.72,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(
              title: Text('AI', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('Gemini gratuito: non usarlo con dati di pazienti (controlla con "Controllo privacy")')),
          for (final e in <(String, IconData, String, String?)>[
            ('chat', Icons.chat_outlined, 'Domande, riassunto, flashcard e quiz', 'Su questa pagina o tutto il quaderno'),
            ('quiz', Icons.quiz_outlined, 'Quiz a risposta multipla', null),
            ('voice', Icons.record_voice_over_outlined, 'Interrogazione a voce', 'Ti fa domande, rispondi a voce e ti dà un voto'),
            ('tidy', Icons.auto_fix_high_outlined, 'Riordina con l\'AI…', 'Pagina o quaderno → appunti ordinati'),
            ('explain', Icons.lightbulb_outline, 'Spiegami questa pagina', 'In italiano semplice'),
            ('concept', Icons.hub_outlined, 'Mappa concettuale', null),
            ('translate', Icons.translate_rounded, 'Traduci la pagina…', null),
            ('parallel', Icons.view_column_outlined, 'Traduzione affiancata del documento', null),
            ('pico', Icons.science_outlined, 'Scheda dell\'articolo (PICO)', null),
            ('privacy', Icons.privacy_tip_outlined, 'Controllo privacy del quaderno', 'Cerca nomi, date di nascita, codici prima di usare l\'AI'),
            ('margin', Icons.help_outline_rounded, 'Domande a margine → lista per il tutor', 'Raccoglie le righe con il "?"'),
            ('guided', Icons.speed_rounded, 'Lettura guidata riga per riga', 'Velocità regolabile'),
            ('pubmed', Icons.biotech_outlined, 'Articoli correlati su PubMed', null),
            ('slides', Icons.slideshow_outlined, 'Quaderno → diapositive (journal club)', null),
            ('chapters', Icons.summarize_outlined, 'Riassunto all\'inizio di ogni capitolo', 'Usa l\'indice del PDF o i titoli'),
            ('case', Icons.local_hospital_outlined, 'Caso clinico dai miei appunti', 'Scenario a tappe: scegli cosa fai'),
          ])
            ListTile(
                leading: Icon(e.$2),
                title: Text(e.$3),
                subtitle: e.$4 == null ? null : Text(e.$4!),
                onTap: () => Navigator.pop(ctx, e.$1)),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    switch (v) {
      case 'chat':
      case 'quiz':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => AiScreen(ctl: ctl, media: _media!, currentPage: _current, initialTab: v == 'quiz' ? 3 : 0)));
        break;
      case 'voice':
        await ctl.saveNow();
        await SearchIndex.update(ctl.notebook, _media!);
        if (!mounted) return;
        await VoiceQuiz.open(context, ctl.notebook.id, ctl.notebook.title);
        break;
      case 'tidy':
        await _tidyChoose();
        break;
      case 'explain':
        final t = await withProgress(context, 'Leggo la pagina…', () => _pageText(_currentPage));
        if (t == null || t.trim().isEmpty || !mounted) {
          _snack('Non trovo testo su questa pagina');
          return;
        }
        await ExplainSimple.show(context, t.length > 6000 ? t.substring(0, 6000) : t);
        break;
      case 'concept':
        await _moreToolsAction('concept');
        break;
      case 'translate':
        await _translatePage();
        break;
      case 'parallel':
        await _menu('parallel');
        break;
      case 'pico':
        await _articleCard();
        break;
      case 'margin':
        await MarginQuestions.run(context, ctl, _media!);
        break;
      case 'guided':
        await GuidedReading.open(context, ctl, _media!, _current.clamp(0, ctl.notebook.pages.length - 1));
        break;
      case 'pubmed':
        await ctl.saveNow();
        await SearchIndex.update(ctl.notebook, _media!);
        if (!mounted) return;
        await PubMedRelated.run(context, ctl.notebook.id, ctl.notebook.title);
        break;
      case 'slides':
        await ctl.saveNow();
        if (!mounted) return;
        final id = await NotebookToSlides.run(context, ctl, _media!);
        if (id != null && mounted) _snack('Diapositive create nella libreria');
        break;
      case 'case':
        await ctl.saveNow();
        if (!mounted) return;
        await ClinicalCase.start(context, ctl.notebook, _media!);
        break;
      case 'chapters':
        await _chapterSummaries();
        break;
      case 'privacy':
        await ctl.saveNow();
        await SearchIndex.update(ctl.notebook, _media!);
        if (!mounted) return;
        await PrivacyCheck.run(context, ctl.notebook.id, ctl.notebook.title);
        break;
    }
  }

  /// Riordina con l'AI: solo la pagina aperta o tutto il quaderno.
  Future<void> _tidyChoose() async {
    final n = _ctl!.notebook.pages.length;
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(
            title: Text('Riordina con l\'AI'),
            subtitle: Text('Trasforma gli appunti in testo ordinato: titoli, sezioni, elenchi e parole chiave.'),
          ),
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: const Text('Solo questa pagina'),
            subtitle: Text('Pagina ${_current + 1}'),
            onTap: () => Navigator.pop(ctx, 'page'),
          ),
          ListTile(
            leading: const Icon(Icons.menu_book_outlined),
            title: const Text('Tutto il quaderno'),
            subtitle: Text('$n pagine, unite in appunti unici ordinati per argomento'),
            onTap: () => Navigator.pop(ctx, 'all'),
          ),
          const SizedBox(height: 8),
        ]),
      ),
    );
    if (choice == 'page') await _tidyPage();
    if (choice == 'all') await _tidyNotebook();
  }

  Future<void> _tidyNotebook() async {
    final ctl = _ctl!;
    await ctl.saveNow();
    const maxPages = 80;
    // pagine scritte; quelle di un PDF senza annotazioni solo se il quaderno è corto (non un libro intero)
    final all = ctl.notebook.pages;
    final pages = all
        .where((p) => p.strokes.isNotEmpty || p.items.isNotEmpty || (p.kind == 'pdf' && all.length <= maxPages))
        .toList();
    if (pages.isEmpty) {
      _snack('Il quaderno è vuoto: non c\'è niente da riordinare');
      return;
    }
    final todo = pages.take(maxPages).toList();
    final label = ValueNotifier<String>('Leggo le pagine…');
    var cancel = false;
    final nav = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        content: Row(children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 16),
          Expanded(child: ValueListenableBuilder<String>(valueListenable: label, builder: (_, v, __) => Text(v))),
        ]),
        actions: [TextButton(onPressed: () => cancel = true, child: const Text('Annulla'))],
      ),
    );
    String? out;
    try {
      final parts = <String>[];
      for (var i = 0; i < todo.length && !cancel; i++) {
        label.value = 'Leggo la pagina ${i + 1} di ${todo.length}…';
        final idx = ctl.notebook.pages.indexOf(todo[i]) + 1;
        String t = '';
        try {
          t = (await _pageText(todo[i])).trim();
        } catch (e) {
          debugPrint('Pagina $idx non letta: $e');
        }
        if (t.isNotEmpty) parts.add('[Pagina $idx]\n$t');
      }
      if (!cancel && parts.isNotEmpty) {
        label.value = 'Riordino tutto il quaderno…';
        out = await AiQuick.ask(
          'Riorganizzi appunti presi a mano in appunti ordinati, senza inventare nulla.',
          'Ecco il testo di tutte le pagine del quaderno "${ctl.notebook.title}", in ordine. '
              'Riorganizzalo in un unico insieme di appunti chiari nella stessa lingua: raggruppa per argomento '
              'anche ciò che è sparso su pagine diverse, togli le ripetizioni, titolo generale con "# ", '
              'sezioni con "## ", sottosezioni con "### ", elenchi puntati con "- ", termini chiave tra **asterischi**. '
              'Correggi solo errori evidenti, non aggiungere informazioni. Rispondi solo con gli appunti.\n\n'
              '${parts.join('\n\n')}',
        );
      }
    } catch (e) {
      debugPrint('Riordino del quaderno non riuscito: $e');
      if (mounted) _snack('Riordino non riuscito: controlla la connessione e la chiave Gemini');
    } finally {
      nav.pop();
    }
    if (cancel) {
      _snack('Riordino annullato');
      return;
    }
    if (out == null || out.trim().isEmpty || !mounted) return;
    if (pages.length > maxPages) _snack('Ho riordinato le prime $maxPages pagine scritte su ${pages.length}');
    final res = await showTextResult(context,
        title: 'Quaderno riordinato',
        text: out,
        note: '# titolo, ## sezione, - elenco, **grassetto**',
        actions: {'page': 'Pagine in fondo al quaderno', 'word': 'Documento Word'});
    if (res == null || !mounted) return;
    if (res.$1 == 'page') {
      _insertTextPages(SmartInk.markdownToPlain(res.$2), atEnd: true);
    } else {
      final nb = _ctl!.notebook;
      final doc = await Storage.instance.createDoc(
          '${nb.title} – appunti riordinati', SmartInk.markdownToQuill(res.$2), folder: nb.folder);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DocScreen(notebookId: doc.id)));
    }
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

  /// Inserisce un PDF (tutto o alcune pagine) dopo la pagina aperta.
  Future<void> _insertPdfPages() async {
    final ctl = _ctl!;
    final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final path = res?.files.single.path;
    if (path == null || !mounted) return;
    setState(() => _busy = true);
    List<PageModel> pages;
    try {
      pages = await Storage.instance.addPdf(ctl.notebook.id, path);
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _snack('Non riesco ad aprire il PDF: $e');
      return;
    }
    if (mounted) setState(() => _busy = false);
    if (pages.isEmpty || !mounted) return;
    var from = 1, to = pages.length;
    if (pages.length > 1) {
      final range = await _askPageRange(pages.length);
      if (range == null || !mounted) return; // il file copiato resta inutilizzato: lo pulisce "Pulizia dello spazio"
      (from, to) = range;
    }
    final chosen = pages.sublist(from - 1, to);
    final at = _current.clamp(0, ctl.notebook.pages.length - 1);
    ctl.insertPages(at, chosen);
    ctl.notebook.toc = null;
    AutoToc.reset(ctl.notebook.id);
    await SearchIndex.forget(ctl.notebook.id);
    var scanned = false;
    try {
      final bytes = await File('${_media!.dirPath}/${chosen.first.src}').readAsBytes();
      scanned = kIsWeb ? ScanOcr.isScanned(bytes) : await compute(ScanOcr.isScanned, bytes);
    } catch (_) {}
    _snack('${chosen.length == 1 ? 'Pagina aggiunta' : '${chosen.length} pagine aggiunte'}'
        '${scanned ? ': sono scansioni, tieni premuto con il dito su una pagina per renderla leggibile' : ''}');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _tops.length > at + 1) _goToPage(at + 1);
    });
  }

  Future<(int, int)?> _askPageRange(int n) async {
    final a = TextEditingController(text: '1'), b = TextEditingController(text: '$n');
    var all = true;
    return showDialog<(int, int)>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          title: Text('Il PDF ha $n pagine'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            RadioListTile<bool>(
                contentPadding: EdgeInsets.zero,
                value: true,
                groupValue: all,
                title: const Text('Tutte le pagine'),
                onChanged: (v) => setS(() => all = true)),
            RadioListTile<bool>(
                contentPadding: EdgeInsets.zero,
                value: false,
                groupValue: all,
                title: const Text('Solo alcune'),
                onChanged: (v) => setS(() => all = false)),
            if (!all)
              Row(children: [
                const Text('dalla '),
                SizedBox(width: 56, child: TextField(controller: a, keyboardType: TextInputType.number, textAlign: TextAlign.center)),
                const Text(' alla '),
                SizedBox(width: 56, child: TextField(controller: b, keyboardType: TextInputType.number, textAlign: TextAlign.center)),
              ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
            FilledButton(
              onPressed: () {
                if (all) return Navigator.pop(c, (1, n));
                var x = int.tryParse(a.text.trim()) ?? 1, y = int.tryParse(b.text.trim()) ?? n;
                x = x.clamp(1, n);
                y = y.clamp(1, n);
                if (x > y) (x, y) = (y, x);
                Navigator.pop(c, (x, y));
              },
              child: const Text('Aggiungi'),
            ),
          ],
        ),
      ),
    );
  }

  /// Rilegge le pagine scansionate con il testo non allineato (versioni prima della 3.3.2).
  Future<void> _rereadScans(List<PageModel> pages) async {
    final ctl = _ctl!;
    final nb = ctl.notebook;
    await ctl.saveNow();
    if (!mounted) return;
    final progress = ValueNotifier<String>('Pagina 1 di ${pages.length}');
    var cancel = false;
    final nav = Navigator.of(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        content: Row(children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 16),
          Expanded(child: ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, __) => Text(v))),
        ]),
        actions: [TextButton(onPressed: () => cancel = true, child: const Text('Interrompi'))],
      ),
    );
    Map<String, PageModel> res = {};
    Object? err;
    try {
      res = await ScanOcr.rebuild(nb, pages,
          progress: (d, t) => progress.value = 'Rileggo la pagina ${math.min(d + 1, t)} di $t…', cancelled: () => cancel);
    } catch (e) {
      err = e;
    } finally {
      nav.pop();
    }
    if (!mounted) return;
    if (res.isEmpty) {
      _snack(err != null ? 'Rilettura non riuscita: $err' : 'Nessuna pagina riletta');
      return;
    }
    for (var i = 0; i < nb.pages.length; i++) {
      final np = res[nb.pages[i].id];
      if (np != null) nb.pages[i] = np;
    }
    ctl.pagesChanged();
    await ctl.saveNow();
    await SearchIndex.forget(nb.id);
    AutoToc.reset(nb.id);
    setState(() {});
    _snack('${res.length} ${res.length == 1 ? 'pagina riletta' : 'pagine rilette'}: ora il testo è allineato alle parole');
  }

  bool _readableBusy = false;

  /// Dito premuto a lungo su una pagina: se è una scansione propongo di renderla leggibile.
  Future<void> _pageLongPress(PageModel p, {bool fromMenu = false}) async {
    if (!p.isPdf || _readableBusy) return;
    final ctl = _ctl!;
    final nb = ctl.notebook;
    Uint8List bytes;
    try {
      bytes = await File('${_media!.dirPath}/${p.src}').readAsBytes();
    } catch (_) {
      return;
    }
    final store = await ScanOcr.load(nb.id);
    final ocrDone = store.containsKey(ScanOcr.key(p));
    final legacy = ScanOcr.legacy(nb, store);
    final hasText = ocrDone ||
        (kIsWeb ? ScanOcr.pageHasText((bytes, p.pdfIndex)) : await compute(ScanOcr.pageHasText, (bytes, p.pdfIndex)));
    if (hasText && !ocrDone) {
      // PDF con testo: non è una scansione
      if (fromMenu) _snack('Questa pagina ha già il testo: non è una scansione');
      return;
    }
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    final others = [
      for (final q in nb.pages)
        if (q.isPdf && q.src == p.src && q.id != p.id && !store.containsKey(ScanOcr.key(q))) q
    ];
    final idx = nb.pages.indexOf(p);
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text('Pagina ${idx + 1} · scansione', style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(ocrDone
                ? 'È già leggibile: puoi selezionare, copiare e cercare il testo.'
                : 'Vuoi renderla leggibile? Potrai selezionare, copiare e cercare il testo.'),
          ),
          if (!ocrDone && ScanOcr.available)
            ListTile(
              leading: const Icon(Icons.text_fields_rounded),
              title: const Text('Rendi leggibile questa pagina'),
              subtitle: const Text('La pagina resta identica, sotto c\'è il testo. Funziona senza internet'),
              onTap: () => Navigator.pop(ctx, 'one'),
            ),
          if (!ocrDone && ScanOcr.available && others.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.library_books_outlined),
              title: Text('Rendi leggibili tutte le ${others.length + 1} pagine di questa scansione'),
              onTap: () => Navigator.pop(ctx, 'all'),
            ),
          if (legacy.any((q) => q.id == p.id) && ScanOcr.available)
            ListTile(
              leading: const Icon(Icons.format_align_left_rounded),
              title: Text(legacy.length == 1 ? 'Rileggi la pagina' : 'Rileggi le ${legacy.length} pagine lette con le versioni vecchie'),
              subtitle: const Text('Il testo era un po\' spostato: il dizionario e la selezione prendevano la parola accanto'),
              onTap: () => Navigator.pop(ctx, 'reread'),
            ),
          ListTile(
            leading: const Icon(Icons.auto_awesome_outlined),
            title: const Text('Riscrivila in un PDF pulito con l\'AI'),
            subtitle: const Text('Aggiunge dopo questa pagina una versione ordinata: titoli, elenchi, tabelle'),
            onTap: () => Navigator.pop(ctx, 'ai'),
          ),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    if (pick == 'reread') {
      await _rereadScans(legacy);
      return;
    }
    if (pick == 'ai') {
      final png = await NotebookMaterial.renderPagePng(p, _media!, 1600);
      if (png == null || !mounted) {
        _snack('Non riesco a leggere la pagina');
        return;
      }
      await _photoToPdf('', pagePng: png, after: idx);
      return;
    }
    final keys = {ScanOcr.key(p), if (pick == 'all') ...others.map(ScanOcr.key)};
    _readableBusy = true;
    var lines = 0;
    try {
      await withProgress(context, keys.length == 1 ? 'Leggo il testo della pagina…' : 'Leggo il testo di ${keys.length} pagine…', () async {
        final st = await ScanOcr.run(nb, p.src, only: keys);
        for (final k in keys) {
          lines += (st[k]?.length ?? 0);
        }
        await ScanOcr.embed(nb, p.src, st, only: keys);
        await SearchIndex.forget(nb.id);
        AutoToc.reset(nb.id);
        return true;
      });
    } catch (e) {
      _snack('Lettura non riuscita: $e');
      return;
    } finally {
      _readableBusy = false;
    }
    if (!mounted) return;
    _media!.reloadPdf(p.src);
    setState(() {});
    _snack(lines == 0
        ? 'Non ho trovato testo in questa scansione'
        : keys.length == 1
            ? 'Pagina leggibile: ora puoi selezionare e cercare il testo'
            : '${keys.length} pagine leggibili: ora puoi selezionare e cercare il testo');
  }

  Future<void> _scanIntoNotebook() async {
    final path = await scanDocumentPdf();
    if (path == null) return;
    final ctl = _ctl!;
    setState(() => _busy = true);
    try {
      final pages = await Storage.instance.addPdf(ctl.notebook.id, path);
      ctl.insertPages(_current, pages);
      _snack('${pages.length} pagine scansionate aggiunte: tieni premuto con il dito su una pagina per renderla leggibile');
    } catch (e) {
      _snack('Scansione non riuscita: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setPresent(bool on) {
    final ctl = _ctl!;
    setState(() => _present = on);
    on ? SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky) : AppPrefs.applySystemUi();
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

  // ---------------------------------------------------------------------------
  // Mouse e tastiera sul PC

  /// Rotellina: scorre le pagine (non ingrandisce); Ctrl+rotellina ingrandisce
  /// dove c'è il puntatore; Maiusc+rotellina scorre in orizzontale.
  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    if (e.kind == PointerDeviceKind.trackpad) return; // il touchpad lo gestisce già bene
    GestureBinding.instance.pointerSignalResolver.register(e, (ev) {
      final se = ev as PointerScrollEvent;
      final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
      final local = box?.globalToLocal(se.position) ?? se.localPosition;
      if (HardwareKeyboard.instance.isControlPressed) {
        _zoomBy(se.scrollDelta.dy < 0 ? 1.15 : 1 / 1.15, focal: local);
        return;
      }
      var dx = se.scrollDelta.dx, dy = se.scrollDelta.dy;
      if (HardwareKeyboard.instance.isShiftPressed && dx == 0) {
        dx = dy;
        dy = 0;
      }
      _panBy(-dx, -dy);
    });
  }

  void _panBy(double dx, double dy) {
    final m = _tc.value.clone();
    final s = m.getMaxScaleOnAxis();
    var tx = m.getTranslation().x + dx, ty = m.getTranslation().y + dy;
    final contentW = _contentW * s;
    final contentH = _contentH * s;
    tx = contentW <= _vw ? 0 : tx.clamp(_vw - contentW, 0.0).toDouble();
    ty = contentH <= _vh ? 0 : ty.clamp(_vh - contentH, 0.0).toDouble();
    m.setTranslationRaw(tx, ty, 0);
    _tc.value = m;
  }

  void _zoomBy(double f, {Offset? focal}) {
    if (_ctl?.lockZoom == true) return;
    final m = _tc.value;
    final s = m.getMaxScaleOnAxis();
    final ns = (s * f).clamp(_minS, _maxS).toDouble();
    if ((ns - s).abs() < 1e-4) return;
    final k = ns / s;
    final p = focal ?? Offset(_vw / 2, _vh / 3);
    final t = m.getTranslation();
    final n = Matrix4.identity()
      ..translate(p.dx - (p.dx - t.x) * k, p.dy - (p.dy - t.y) * k)
      ..scale(ns);
    _tc.value = n;
    _panBy(0, 0);
  }

  void _zoomReset() {
    final m = _tc.value;
    final s = m.getMaxScaleOnAxis();
    final top = -m.getTranslation().y / s;
    _tc.value = Matrix4.identity()..translate(0.0, -top);
    _panBy(0, 0);
  }

  void _shortcutsHelp() {
    const rows = [
      ('Rotellina', 'Scorri le pagine'),
      ('Ctrl + rotellina', 'Ingrandisci o riduci dove c\'è il mouse'),
      ('Maiusc + rotellina', 'Scorri in orizzontale'),
      ('Ctrl + / Ctrl − / Ctrl 0', 'Zoom avanti, indietro, 100%'),
      ('Pag↑ / Pag↓ · Alt ← / Alt →', 'Pagina precedente / successiva'),
      ('Ctrl Home / Ctrl Fine', 'Prima / ultima pagina'),
      ('Ctrl G', 'Vai alla pagina…'),
      ('Ctrl N / Ctrl Maiusc N', 'Pagina nuova / con modello'),
      ('Ctrl Z / Ctrl Y', 'Annulla / ripeti'),
      ('Spazio', 'Mano (sposta la pagina)'),
      ('M', 'Miniature delle pagine'),
      ('Ctrl Maiusc R', 'Avvia / ferma registrazione'),
      ('Ctrl Maiusc P', 'Pausa / riprendi registrazione'),
      ('Ctrl Maiusc B', 'Segna il momento importante'),
      ('Ctrl Maiusc M', 'Affianca alla videochiamata / scollega'),
      ('Ctrl Maiusc S', 'Cattura la slide della videochiamata'),
      ('F11', 'Schermo intero'),
      ('F1 · Ctrl /', 'Questo elenco'),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tasti rapidi sul PC'),
        content: SizedBox(
          width: 460,
          child: ListView(shrinkWrap: true, children: [
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  SizedBox(width: 190, child: Text(r.$1, style: const TextStyle(fontWeight: FontWeight.w600))),
                  Expanded(child: Text(r.$2)),
                ]),
              ),
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Le lettere degli strumenti (penna, gomma…) si cambiano in Impostazioni penna.', style: TextStyle(fontSize: 12)),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi'))],
      ),
    );
  }

  void _goToPage(int i) {
    if (_pageMode) {
      final n = _ctl!.notebook.pages.length;
      if (i < 0 || i >= n) return;
      setState(() {
        _pmIndex = i;
        _current = i;
      });
      _tc.value = Matrix4.identity();
      return;
    }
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
      builder: (ctx) => ScrollSheet(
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

  // ---------------------------------------------------------------------------
  // Finestra ingrandita (scrivi grande, compare piccolo sulla riga)

  PageModel? get _zPage {
    final id = _zPageId;
    if (id == null) return null;
    return _ctl!.notebook.pages.where((p) => p.id == id).firstOrNull;
  }

  void _toggleZoomWindow() {
    if (_zoomWin) {
      setState(() => _zoomWin = false);
      return;
    }
    final page = _currentPage;
    setState(() {
      _zoomWin = true;
      _zPageId = page.id;
      _zBox = Offset(page.w * 0.08, page.h * 0.08);
      _zLastStroke = page.strokes.isEmpty ? null : page.strokes.last.id;
    });
    _snack('Scrivi grande nella finestra in basso: il riquadro avanza da solo. Trascinalo col dito.');
  }

  Size _zBoxSize(PageModel p, double panelW, double panelH) {
    final bw = p.w / _zMag;
    return Size(bw, bw * panelH / panelW);
  }

  static const double _zPanelH = 200;

  void _zoomAdvance() {
    final p = _zPage;
    if (p == null || p.strokes.isEmpty) return;
    final last = p.strokes.last;
    if (last.id == _zLastStroke) return;
    _zLastStroke = last.id;
    final panelW = MediaQuery.of(context).size.width - 56;
    final box = _zBoxSize(p, panelW, _zPanelH);
    final b = last.bounds();
    final inBox = b[0] >= _zBox.dx - 2 && b[2] <= _zBox.dx + box.width + 2 && b[1] >= _zBox.dy - 2 &&
        b[3] <= _zBox.dy + box.height + 2;
    if (!inBox) return;
    if (b[2] > _zBox.dx + box.width * 0.75) {
      var nx = _zBox.dx + box.width * 0.55;
      var ny = _zBox.dy;
      if (nx + box.width * 0.3 > p.w) {
        nx = p.w * 0.08;
        ny = _zBox.dy + box.height * 0.8;
      }
      _zBox = Offset(nx, ny);
    }
  }

  void _zNewLine() {
    final p = _zPage;
    if (p == null) return;
    final box = _zBoxSize(p, MediaQuery.of(context).size.width - 56, _zPanelH);
    setState(() => _zBox = Offset(p.w * 0.08, math.min(p.h - box.height, _zBox.dy + box.height * 0.8)));
  }

  void _zMove(double dx) {
    final p = _zPage;
    if (p == null) return;
    final box = _zBoxSize(p, MediaQuery.of(context).size.width - 56, _zPanelH);
    setState(() => _zBox = Offset((_zBox.dx + dx * box.width).clamp(0.0, math.max(0.0, p.w - box.width)), _zBox.dy));
  }

  Widget _zoomPanel(EditorController ctl) {
    final p = _zPage;
    if (p == null) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, cons) {
      final panelW = cons.maxWidth - 56;
      final dw = panelW * _zMag;
      final k = dw / p.w;
      return Container(
        height: _zPanelH,
        decoration: BoxDecoration(
          color: cs.surfaceContainerLowest,
          border: Border(top: BorderSide(color: AppColors.brass.withOpacity(0.7), width: 1.5)),
        ),
        child: Row(
          children: [
            SizedBox(
              width: panelW,
              height: _zPanelH,
              child: ClipRect(
                child: Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    Positioned(
                      left: -_zBox.dx * k,
                      top: -_zBox.dy * k,
                      child: PageCanvas(
                        key: ValueKey('zoom_${p.id}'),
                        page: p,
                        controller: ctl,
                        displayWidth: dw,
                        visible: true,
                        zoom: 1,
                        media: _media!,
                        onOpenItem: _openItem,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(
              width: 56,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(tooltip: 'A capo', icon: const Icon(Icons.keyboard_return_rounded), onPressed: _zNewLine),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    InkWell(onTap: () => _zMove(-0.5), child: const Icon(Icons.chevron_left_rounded)),
                    InkWell(onTap: () => _zMove(0.5), child: const Icon(Icons.chevron_right_rounded)),
                  ]),
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    InkWell(
                        onTap: () => setState(() => _zMag = math.max(1.5, _zMag - 0.5)),
                        child: const Icon(Icons.zoom_out_rounded, size: 20)),
                    InkWell(
                        onTap: () => setState(() => _zMag = math.min(6, _zMag + 0.5)),
                        child: const Icon(Icons.zoom_in_rounded, size: 20)),
                  ]),
                  IconButton(
                      tooltip: 'Chiudi', icon: const Icon(Icons.close_rounded), onPressed: _toggleZoomWindow),
                ],
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _zoomBoxOverlay(EditorController ctl, List<PageModel> pages, List<double> tops, List<double> widths,
      double baseW, double left) {
    final p = _zPage;
    if (p == null) return const SizedBox.shrink();
    final i = pages.indexWhere((x) => x.id == p.id);
    if (i < 0) return const SizedBox.shrink();
    final k = widths[i] / p.w;
    final px = widths[i] > baseW ? 12.0 : left;
    final box = _zBoxSize(p, MediaQuery.of(context).size.width - 56, _zPanelH);
    final scene = Rect.fromLTWH(px + _zBox.dx * k, tops[i] + _zBox.dy * k, box.width * k, box.height * k);
    final r = MatrixUtils.transformRect(_tc.value, scene);
    final sc = _tc.value.getMaxScaleOnAxis();
    return Positioned.fromRect(
      rect: r,
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          EagerScaleRecognizer: GestureRecognizerFactoryWithHandlers<EagerScaleRecognizer>(
            () => EagerScaleRecognizer(supportedDevices: {PointerDeviceKind.touch}),
            (g) {
              g.onUpdate = (d) {
                setState(() {
                  _zBox = Offset(
                    (_zBox.dx + d.focalPointDelta.dx / (k * sc)).clamp(0.0, math.max(0.0, p.w - box.width)),
                    (_zBox.dy + d.focalPointDelta.dy / (k * sc)).clamp(0.0, math.max(0.0, p.h - box.height)),
                  );
                });
              };
            },
          ),
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.brass, width: 2),
            color: AppColors.brass.withOpacity(0.08),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Miniature, indice, segnalibri

  /// Schermo grande (DeX, tablet in orizzontale, Galaxy Book).
  bool get _wide => MediaQuery.of(context).size.width >= 1000;

  /// Tasti rapidi degli strumenti (quando non stai scrivendo testo).
  KeyEventResult _toolKey(EditorController ctl, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final f = FocusManager.instance.primaryFocus?.context;
    if (f != null && (f.widget is EditableText || f.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return KeyEventResult.ignored;
    }
    if (HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    const tools = {'pen': Tool.pen, 'highlighter': Tool.highlighter, 'eraser': Tool.eraser, 'lasso': Tool.lasso, 'text': Tool.text, 'dict': Tool.dict, 'laser': Tool.laser};
    final label = e.logicalKey.keyLabel.toUpperCase();
    Tool? t = e.logicalKey == LogicalKeyboardKey.space ? Tool.hand : null;
    PenSettings.keys.forEach((k, v) {
      if (v == label && tools[k] != null) t = tools[k];
    });
    if (t != null) {
      ctl.setTool(t!);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.keyM) {
      setState(() => _thumbs = !_thumbs);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _thumbSidebar(EditorController ctl) {
    final pages = ctl.notebook.pages;
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: 132,
      color: cs.surfaceContainerLow,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: 10),
        itemCount: pages.length,
        itemBuilder: (_, i) => InkWell(
          onTap: () => _goToPage(i),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(children: [
              Container(
                decoration: BoxDecoration(
                  border: Border.all(
                      color: i == _current ? AppColors.brass : cs.outlineVariant, width: i == _current ? 2.5 : 1),
                ),
                child: PageThumb(page: pages[i], ctl: ctl, media: _media!, width: 96),
              ),
              const SizedBox(height: 3),
              Text(pages[i].bookmark.isNotEmpty ? '🔖 ${pages[i].bookmark}' : '${i + 1}',
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _thumbStrip(EditorController ctl) {
    final pages = ctl.notebook.pages;
    final cs = Theme.of(context).colorScheme;
    return Container(
      height: 128,
      color: cs.surfaceContainerLow,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        itemCount: pages.length,
        itemBuilder: (_, i) => GestureDetector(
          onTap: () => _goToPage(i),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Column(
              children: [
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: i == _current ? AppColors.brass : cs.outlineVariant, width: i == _current ? 2.5 : 1),
                  ),
                  child: PageThumb(page: pages[i], ctl: ctl, media: _media!, width: pages[i].w > pages[i].h ? 110 : 64),
                ),
                const SizedBox(height: 3),
                Text(pages[i].bookmark.isNotEmpty ? '🔖 ${i + 1}' : '${i + 1}', style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toggleBookmark(int idx) async {
    final ctl = _ctl!;
    final p = ctl.notebook.pages[idx];
    if (p.bookmark.isNotEmpty) {
      p.bookmark = '';
      ctl.pagesChanged();
      _snack('Segnalibro tolto');
      return;
    }
    final c = TextEditingController(text: 'Pagina ${idx + 1}');
    var kind = '';
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Segna questa pagina'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(
              controller: c,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Titolo nell\'indice'),
              onSubmitted: (v) => Navigator.pop(ctx, '$kind$v'),
            ),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 6, children: [
              for (final k in BookmarkKinds.kinds)
                ChoiceChip(
                  label: Text(k.$2),
                  avatar: CircleAvatar(backgroundColor: k.$3, radius: 6),
                  selected: kind == k.$1,
                  onSelected: (_) => setS(() => kind = k.$1),
                ),
            ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, '$kind${c.text}'), child: const Text('Segna')),
          ],
        ),
      ),
    );
    if (t == null || t.trim().isEmpty) return;
    p.bookmark = t.trim();
    ctl.pagesChanged();
  }

  /// 63. Un riassunto all'inizio di ogni capitolo (indice del PDF o titoli trovati).
  Future<void> _chapterSummaries() async {
    final ctl = _ctl!;
    final pages = ctl.notebook.pages;
    var src = ctl.notebook.toc ?? const <Map<String, dynamic>>[];
    if (src.isEmpty && pages.any((p) => p.kind == 'pdf')) {
      try {
        ctl.notebook.toc = await Storage.instance.readPdfToc(ctl.notebook);
        src = ctl.notebook.toc ?? const [];
      } catch (_) {}
      if (src.isEmpty) src = await AutoToc.cached(ctl.notebook.id) ?? await AutoToc.build(ctl.notebook);
    }
    final pos = {for (var i = 0; i < pages.length; i++) pages[i].id: i};
    final top = <(String, int)>[];
    final minL = src.isEmpty ? 0 : src.map((e) => ((e['l'] as num?)?.toInt() ?? 0)).reduce(math.min);
    for (final e in src) {
      final i = pos[e['p']];
      if (i == null || ((e['l'] as num?)?.toInt() ?? 0) != minL) continue;
      if (top.isEmpty || top.last.$2 != i) top.add(('${e['t']}', i));
    }
    if (top.length < 2) {
      _snack('Non trovo almeno due capitoli: aggiungi segnalibri o usa un PDF con indice');
      return;
    }
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Riassunto per capitolo'),
        content: Text('Ho trovato ${top.length} capitoli. Prima di ognuno aggiungo una pagina con il riassunto (punti chiave, definizioni, numeri). '
            'Con Gemini gratuito ci vuole circa un minuto ogni 10 capitoli.\n\nNon usarlo con dati di pazienti.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Crea')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ctl.saveNow();
    await SearchIndex.update(ctl.notebook, _media!);
    final texts = await SearchIndex.texts(ctl.notebook.id);
    final ranges = <(String, int, int)>[
      for (var k = 0; k < top.length; k++) (top[k].$1, top[k].$2, k + 1 < top.length ? top[k + 1].$2 : pages.length),
    ];
    final summaries = <int, String>{};
    final progress = ValueNotifier<String>('Capitolo 1 di ${ranges.length}');
    var cancel = false;
    if (!mounted) return;
    final nav = Navigator.of(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        content: Row(children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 16),
          Expanded(child: ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, __) => Text(v))),
        ]),
        actions: [TextButton(onPressed: () => cancel = true, child: const Text('Interrompi'))],
      ),
    );
    var failed = 0;
    try {
      for (var k = 0; k < ranges.length && !cancel; k++) {
        progress.value = 'Capitolo ${k + 1} di ${ranges.length}: ${ranges[k].$1}';
        final b = StringBuffer();
        for (var i = ranges[k].$2; i < ranges[k].$3 && b.length < 14000; i++) {
          b.writeln(texts[pages[i].id] ?? '');
        }
        final t = b.toString().trim();
        if (t.length < 200) continue;
        String? out;
        for (var tries = 0; tries < 2 && out == null && !cancel; tries++) {
          try {
            out = await AiQuick.ask(
                'Riassumi capitoli di libri e appunti di medicina in italiano, in modo chiaro e fedele al testo.',
                'Capitolo: "${ranges[k].$1}". Scrivi un riassunto breve (massimo 250 parole) con: punti chiave (elenco), '
                'definizioni importanti, numeri/dosi se presenti. Usa # per il titolo e - per gli elenchi. Testo:\n\n$t');
          } catch (e) {
            if ('$e'.contains('429')) await Future.delayed(const Duration(seconds: 61));
          }
        }
        if (out == null) {
          failed++;
        } else {
          summaries[k] = out;
        }
      }
    } finally {
      nav.pop();
    }
    if (summaries.isEmpty || !mounted) {
      _snack(cancel ? 'Interrotto' : 'Non sono riuscito a creare i riassunti: controlla la connessione e la chiave Gemini');
      return;
    }
    // dall'ultimo al primo, così le posizioni dei capitoli precedenti non cambiano
    for (final k in summaries.keys.toList()..sort((a, b) => b.compareTo(a))) {
      _insertTextPages(SmartInk.markdownToPlain(summaries[k]!),
          heading: 'RIASSUNTO – ${ranges[k].$1.toUpperCase()}', after: ranges[k].$2 - 1, quiet: true);
    }
    _snack('${summaries.length} riassunti aggiunti all\'inizio dei capitoli${failed > 0 ? ' ($failed non riusciti)' : ''}');
  }

  Future<void> _indexSheet() async {
    final ctl = _ctl!;
    final pages = ctl.notebook.pages;
    if (ctl.notebook.toc == null && pages.any((p) => p.kind == 'pdf')) {
      try {
        ctl.notebook.toc = await Storage.instance.readPdfToc(ctl.notebook);
        await ctl.saveNow();
      } catch (_) {}
      if (!mounted) return;
    }
    // Nessun segnalibro nel PDF: uso quelli trovati automaticamente nei titoli
    var src = ctl.notebook.toc ?? const <Map<String, dynamic>>[];
    var auto = false;
    if (src.isEmpty && pages.any((p) => p.kind == 'pdf')) {
      var a = await AutoToc.cached(ctl.notebook.id);
      if (a == null && AutoToc.scanning.value.contains(ctl.notebook.id)) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('PDF scansionato: sto ancora leggendo il testo delle pagine. I segnalibri automatici arrivano appena finisco.')));
        a = const <Map<String, dynamic>>[];
      }
      if (a != null && a.isEmpty && ScanOcr.available && !AutoToc.scanning.value.contains(ctl.notebook.id) &&
          !await ScanOcr.done(ctl.notebook.id)) {
        // PDF importato prima dell'OCR automatico: se è una scansione lo leggo ora, in sottofondo
        unawaited(AutoToc.build(ctl.notebook));
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Se il PDF è scansionato ne leggo il testo in sottofondo: poi trovi segnalibri e ricerca.')));
      }
      if (a == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Cerco i titoli nel PDF per creare i segnalibri…')));
        a = await AutoToc.build(ctl.notebook);
        if (!mounted) return;
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
      }
      src = a;
      auto = true;
    }
    final pos = {for (var i = 0; i < pages.length; i++) pages[i].id: i};
    final toc = [
      for (final e in src)
        if (pos[e['p']] != null) (t: '${e['t']}', i: pos[e['p']]!, l: ((e['l'] as num?)?.toInt() ?? 0).clamp(0, 5)),
    ];
    final marked = [for (var i = 0; i < pages.length; i++) if (pages[i].bookmark.isNotEmpty) i];
    final dated = [for (var i = 0; i < pages.length; i++) if (pages[i].date != 0 && pages[i].bookmark.isEmpty) i];
    final go = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, sc) => ListView(
          controller: sc,
          children: [
            if (toc.isNotEmpty) ...[
              ListTile(
                  title: Text(auto ? 'Segnalibri automatici' : 'Segnalibri del file'),
                  subtitle: Text(auto ? '${toc.length} titoli trovati nel testo del PDF' : '${toc.length} voci dall\'indice del PDF')),
              for (final e in toc)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.only(left: 16.0 + e.l * 18, right: 16),
                  leading: Icon(e.l == 0 ? Icons.bookmark_rounded : Icons.subdirectory_arrow_right_rounded,
                      size: 20, color: e.l == 0 ? AppColors.brass : null),
                  title: Text(e.t, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: e.l == 0 ? FontWeight.w600 : FontWeight.normal)),
                  trailing: Text('pag. ${e.i + 1}'),
                  onTap: () => Navigator.pop(ctx, e.i),
                ),
              const Divider(),
            ],
            const ListTile(title: Text('I miei segnalibri'), subtitle: Text('Segna le pagine dal menu ⋮ → "Segna questa pagina"')),
            if (marked.isEmpty)
              const ListTile(leading: Icon(Icons.bookmark_border), title: Text('Nessun segnalibro per ora')),
            for (final i in marked)
              ListTile(
                leading: const Icon(Icons.bookmark_rounded, color: AppColors.brass),
                title: Text(pages[i].bookmark),
                trailing: Text('pag. ${i + 1}'),
                onTap: () => Navigator.pop(ctx, i),
              ),
            if (dated.isNotEmpty) const Divider(),
            for (final i in dated.take(400))
              ListTile(
                dense: true,
                leading: const Icon(Icons.event_note_outlined),
                title: Text(describeDate(pages[i].template.dateKind ?? 'day', pages[i].date)),
                trailing: Text('pag. ${i + 1}'),
                onTap: () => Navigator.pop(ctx, i),
              ),
          ],
        ),
      ),
    );
    if (go != null) _goToPage(go);
  }

  // ---------------------------------------------------------------------------
  // Schermo diviso, tasto S Pen, lettura, traduzione, cronologia, adesivi

  Future<void> _openSplit() async {
    final ctl = _ctl!;
    final metas = (await Storage.instance.list()).where((m) => m.id != ctl.notebook.id && !m.isOffice).toList();
    if (!mounted) return;
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, sc) => ListView(
          controller: sc,
          children: [
            const ListTile(title: Text('Affianca un quaderno'), subtitle: Text('Si apre accanto a questo')),
            for (final m in metas)
              ListTile(
                leading: Icon(m.locked ? Icons.lock_rounded : Icons.menu_book_rounded, color: Color(m.cover)),
                title: Text(m.title),
                subtitle: Text('${m.pageCount} pagine'),
                onTap: () => Navigator.pop(ctx, m.id),
              ),
          ],
        ),
      ),
    );
    if (id == null || !mounted) return;
    final other = await Storage.instance.load(id);
    if (!mounted) return;
    if (other.isLocked && !await NotebookLock.unlock(context, other)) return;
    await ctl.saveNow();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(
        builder: (_) => SplitScreen(left: ctl.notebook.id, right: id, leftPage: _current)));
  }

  void _onHover(PointerHoverEvent e) {
    if (e.kind != PointerDeviceKind.stylus) return;
    final b = e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton);
    if (b != 0 && _hoverButtons == 0) _penButtonClick();
    _hoverButtons = b;
  }

  void _penButtonClick() {
    final ctl = _ctl!;
    switch (ctl.penButtonHover) {
      case 'undo':
        if (ctl.canUndo) ctl.undo();
        break;
      case 'next':
        if (ctl.tool == Tool.pen) {
          ctl.penIndex = (ctl.penIndex + 1) % ctl.penSlots.length;
          ctl.settingsChanged();
        } else {
          ctl.setTool(Tool.pen);
        }
        break;
      case 'toggle':
        ctl.setTool(ctl.tool == Tool.pen ? Tool.highlighter : Tool.pen);
        break;
    }
  }

  Future<void> _penButtonSheet() async {
    final ctl = _ctl!;
    const opts = {
      'undo': 'Annulla l\'ultimo tratto',
      'next': 'Passa alla penna successiva',
      'toggle': 'Alterna penna ed evidenziatore',
      'none': 'Niente',
    };
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => ScrollSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text('Tasto della S Pen'),
                subtitle: Text('Tenendolo premuto mentre scrivi cancelli, come imposti nello strumento Gomma. Con un clic vicino allo schermo, senza toccarlo:'),
              ),
              for (final e in opts.entries)
                RadioListTile<String>(
                  value: e.key,
                  groupValue: ctl.penButtonHover,
                  title: Text(e.value),
                  onChanged: (v) {
                    ctl.penButtonHover = v!;
                    ctl.settingsChanged();
                    setS(() {});
                  },
                ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Text('Con la tastiera (Galaxy Book): Ctrl+Z annulla, Ctrl+Y ripeti, Pag↑/Pag↓ cambiano pagina.',
                    style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<String> _pageText(PageModel page) async {
    final ctl = _ctl!;
    await SearchIndex.update(ctl.notebook, _media!);
    final t = (await SearchIndex.texts(ctl.notebook.id))[page.id] ?? '';
    if (t.trim().isNotEmpty) return t;
    final png = await NotebookMaterial.renderPagePng(page, _media!, 1300);
    if (png == null) return '';
    return AiQuick.ask('Trascrivi fedelmente il testo della pagina, compresa la scrittura a mano.',
        'Trascrivi questa pagina. Solo il testo.',
        png: png);
  }

  Future<void> _readAloud() async {
    if (ReadAloud.speaking) {
      await ReadAloud.stop();
      setState(() {});
      return;
    }
    final page = _currentPage;
    final text = await withProgress(context, 'Preparo la lettura…', () async {
      await _ctl!.saveNow();
      return _pageText(page);
    });
    if (text == null || !mounted) return;
    if (text.trim().isEmpty) {
      _snack('In questa pagina non c\'è testo da leggere');
      return;
    }
    await ReadAloud.speak(text);
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: const Text('Lettura in corso'),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(label: 'Stop', onPressed: () => ReadAloud.stop()),
    ));
  }

  // ---------------------------------------------------------------------------
  // Folio 3.0: altri strumenti

  bool _focus = false;

  void _setFocus(bool on) {
    setState(() => _focus = on);
    on ? SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky) : AppPrefs.applySystemUi();
  }

  Future<String> _allText({int max = 40000}) async {
    final ctl = _ctl!;
    await SearchIndex.update(ctl.notebook, _media!);
    final t = (await SearchIndex.texts(ctl.notebook.id));
    final b = StringBuffer();
    for (final p in ctl.notebook.pages) {
      b.writeln(t[p.id] ?? '');
      if (b.length > max) break;
    }
    return b.toString();
  }

  void _voiceBookmark() {
    final ctl = _ctl!;
    final page = _currentPage;
    final s = _recPos() ~/ 1000;
    final n = page.items.where((i) => i.id.startsWith('mark_')).length;
    ctl.addItem(
        page,
        PageItem(
            id: 'mark_${newId()}', kind: 'text', x: page.w - 150, y: 20.0 + n * 26, w: 130, h: 22,
            text: '★ ${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')} importante', fontSize: 11, color: 0xFFC62828));
    _snack('Segnato al minuto ${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}');
  }

  Future<void> _moreToolsAction(String v) => _moreTools(v);

  Future<void> _moreTools([String? preset]) async {
    final ctl = _ctl!;
    final nb = ctl.notebook;
    final v = preset ?? await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(title: Text('Altri strumenti', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final e in <(String, IconData, String)>[
            ('concept', Icons.hub_outlined, 'Mappa concettuale dall\'AI'),
            ('occlusion', Icons.image_search_outlined, 'Flashcard da immagini'),
            ('listen', Icons.headphones_outlined, 'Ascolta il quaderno'),
            ('focus', Icons.self_improvement_outlined, 'Modalità concentrazione (Pomodoro)'),
            ('transcribeAll', Icons.subtitles_outlined, 'Trascrivi tutte le note vocali'),
            ('guideline', Icons.rule_outlined, 'Linea guida → tabella delle raccomandazioni'),
            ('congress', Icons.event_seat_outlined, 'Programma del congresso → Excel'),
            ('deadlines', Icons.alarm_add_outlined, 'Trova le scadenze e crea promemoria'),
            ('event', Icons.event_outlined, 'Collega a un evento di oggi'),
            ('toword', Icons.description_outlined, 'Converti in documento Word'),
            ('ocrpdf', Icons.document_scanner_outlined, 'Esporta PDF con testo cercabile'),
            ('publink', Icons.link_rounded, 'Link di sola lettura'),
            ('doubt', Icons.help_outline, 'Aggiungi un dubbio per il tutor'),
            ('calc', Icons.calculate_outlined, 'Calcolatrice'),
            ('stamp', Icons.approval_outlined, 'Timbro (da ripassare, chiedere al tutor…)'),
            ('mnotes', Icons.sticky_note_2_outlined, 'Note a margine'),
            ('drug', Icons.medication_liquid_outlined, 'Nuova scheda farmaco'),
            ('recall', Icons.psychology_alt_outlined, 'Riscrivi questa pagina a memoria'),
            if (AnestesiaLink.available) ('anest', Icons.medication_outlined, 'Apri l\'app Anestesia (calcolo dosi)'),
            ('report', Icons.bug_report_outlined, 'Segnala un problema'),
            if (CallSide.available) ('call', Icons.video_call_rounded, 'Affianca alla videochiamata (Meet, Zoom, Teams…)'),
            if (Platform.isWindows) ('snip', Icons.screenshot_monitor_outlined, 'Ritaglio dello schermo nella pagina'),
            if (nb.isShared) ('chat', Icons.chat_bubble_outline, 'Chat del quaderno'),
          ])
            ListTile(leading: Icon(e.$2), title: Text(e.$3), onTap: () => Navigator.pop(ctx, e.$1)),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    switch (v) {
      case 'concept':
        final text = await withProgress(context, 'Leggo il quaderno…', () => _allText(max: 20000));
        if (text == null || text.trim().isEmpty || !mounted) {
          _snack('Non trovo testo da cui partire');
          return;
        }
        final map = await withProgress(context, 'Creo la mappa…', () => ConceptMap.fromText(text));
        if (map == null || !mounted) return;
        ctl.insertBlankPage(_current, template: PageTemplate.plain, paper: 0xFFFFFFFF);
        final page = nb.pages[_current + 1];
        final pos = ConceptMap.layout(map.$1.length, page.w, page.h);
        for (final e in map.$2) {
          if (e.$1 >= pos.length || e.$2 >= pos.length) continue;
          final a = pos[e.$1], b = pos[e.$2];
          ctl.addStroke(page, Stroke(id: newId(), type: PenType.ballpoint, color: 0xFF8A8F99, width: 1.4, opacity: 1, pts: [a.dx, a.dy, 0.5, 0, 0, b.dx, b.dy, 0.5, 0, 0]));
          if (e.$3.isNotEmpty) {
            final m = (a + b) / 2;
            ctl.addItem(page, PageItem(id: newId(), kind: 'text', x: m.dx - 45, y: m.dy - 8, w: 90, h: 16, text: e.$3, fontSize: 8, color: 0xFF6B6F78));
          }
        }
        for (var i = 0; i < map.$1.length && i < pos.length; i++) {
          final w = i == 0 ? 170.0 : 130.0;
          ctl.addItem(page, PageItem(id: newId(), kind: 'text', x: pos[i].dx - w / 2, y: pos[i].dy - 14, w: w, h: 30, text: map.$1[i], fontSize: i == 0 ? 15 : 11, color: i == 0 ? 0xFFC43E1C : 0xFF1B2A4A));
        }
        _goToPage(_current + 1);
        _snack('Mappa creata nella pagina successiva: puoi spostare e modificare i concetti');
        break;
      case 'occlusion':
        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => OcclusionScreen(notebookId: nb.id)));
        break;
      case 'stamp':
        final st = await StudyStamps.pick(context);
        if (st == null || !mounted) return;
        final pg = _currentPage;
        ctl.addItem(pg, stampItem(st.$1, st.$2, pg.w - 60 - st.$1.length * 7.2, 24));
        ctl.setTool(Tool.lasso);
        _snack('Timbro messo in alto a destra: col lazo lo sposti dove vuoi');
        break;
      case 'anest':
        await AnestesiaLink.open(context);
        break;
      case 'mnotes':
        await MarginNotes.open(context, ctl, _currentPage, goTo: _goToPage);
        break;
      case 'recall':
        await _startRecall();
        break;
      case 'drug':
        final at = _current.clamp(0, ctl.notebook.pages.length - 1);
        ctl.insertBlankPage(at, template: PageTemplate.anDrug, paper: 0xFFFFFFFF);
        final pg = ctl.notebook.pages[at + 1];
        if (AnestesiaLink.available) {
          const label = '→ Calcola la dose nell\'app Anestesia';
          ctl.addItem(pg, PageItem(id: newId(), kind: 'text', x: pg.w - 300, y: 30, w: 260, h: 20, text: label, fontSize: 12, color: 0xFF1E4FD8));
          ctl.addItem(pg, PageItem(id: newId(), kind: 'link', x: pg.w - 303, y: 27, w: 266, h: 26, text: 'app:anestesia'));
        }
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _goToPage(at + 1);
        });
        _snack(AnestesiaLink.available ? 'Scheda farmaco aggiunta: il link in alto apre il calcolatore' : 'Scheda farmaco aggiunta');
        break;
      case 'report':
        await ProblemReport.open(context);
        break;
      case 'listen':
        await SearchIndex.update(nb, _media!);
        final texts = await SearchIndex.texts(nb.id);
        if (!mounted) return;
        await ListenSheet.show(context, nb, (i) async => texts[nb.pages[i].id] ?? '', start: _current);
        break;
      case 'focus':
        _setFocus(true);
        break;
      case 'transcribeAll':
        var n = 0;
        for (final p in nb.pages) {
          for (final it in p.items.where((i) => i.kind == 'audio' && i.text.trim().isEmpty).toList()) {
            await _transcribe(it, quiet: true);
            n++;
          }
        }
        _snack(n == 0 ? 'Tutte le note vocali sono già trascritte' : '$n note vocali trascritte: ora le trovi con la ricerca');
        break;
      case 'guideline':
        final id = await GuidelineReader.run(context, nb.title, () async {
          await SearchIndex.update(nb, _media!);
          final t = await SearchIndex.texts(nb.id);
          return [for (var i = 0; i < nb.pages.length; i++) (i + 1, t[nb.pages[i].id] ?? '')];
        });
        if (id != null && mounted) await FolioOpen.open(context, id);
        break;
      case 'congress':
        final id = await Congress.run(context, nb.title, () => _allText(max: 60000));
        if (id != null && mounted) await FolioOpen.open(context, id);
        break;
      case 'deadlines':
        final t = await withProgress(context, 'Leggo il quaderno…', () => _allText());
        if (t != null && mounted) await Deadlines.scan(context, t);
        break;
      case 'event':
        final evs = await StudyReminder.todayEvents();
        if (!mounted) return;
        if (evs.isEmpty) {
          _snack('Nessun evento oggi nel calendario del telefono');
          return;
        }
        final pick = await showModalBottomSheet<(String, DateTime)>(
          context: context,
          builder: (ctx) => SafeArea(
            child: ListView(shrinkWrap: true, children: [
              for (final e in evs)
                ListTile(
                  leading: const Icon(Icons.event),
                  title: Text(e.$1),
                  subtitle: Text('${e.$2.hour}:${e.$2.minute.toString().padLeft(2, '0')}'),
                  onTap: () => Navigator.pop(ctx, e),
                ),
            ]),
          ),
        );
        if (pick == null) return;
        final d = pick.$2;
        final tag = 'Evento ${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} ${pick.$1}';
        if (!nb.tags.contains(tag)) nb.tags.add(tag);
        await ctl.saveNow();
        _snack('Collegato a "${pick.$1}": lo ritrovi oggi nel riquadro Oggi');
        break;
      case 'toword':
        final id = await NotebookToWord.run(context, nb, _media!);
        if (id != null && mounted) await FolioOpen.open(context, id);
        break;
      case 'ocrpdf':
        final status = ValueNotifier<String>('Preparo il PDF…');
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => AlertDialog(content: ValueListenableBuilder<String>(valueListenable: status, builder: (_, v, __) => Row(children: [const CircularProgressIndicator(), const SizedBox(width: 16), Expanded(child: Text(v))]))),
        );
        try {
          await ctl.saveNow();
          final p = await PdfExporter.export(nb, media: _media);
          final out = await OcrLayer.apply(p, nb, _media!, progress: (m) => status.value = 'Riconosco il testo · $m');
          if (mounted) Navigator.of(context).pop();
          await Share.shareXFiles([xFile(out, mimeType: 'application/pdf')], subject: nb.title);
        } catch (e) {
          if (mounted) {
            Navigator.of(context).pop();
            _snack('Esportazione non riuscita: $e');
          }
        }
        break;
      case 'publink':
        await ctl.saveNow();
        final p = await PdfExporter.export(nb, media: _media);
        if (mounted) await ReadOnlyLink.share(context, p, nb.title);
        break;
      case 'doubt':
        await Doubts.add(context, where: '${nb.title} · pagina ${_current + 1}', nbId: nb.id, page: _current);
        break;
      case 'calc':
        await QuickCalc.show(context);
        break;
      case 'call':
        await _joinCall();
        break;
      case 'snip':
        _snack('Seleziona la zona dello schermo da ritagliare');
        final path = await WinSnip.capture();
        if (path == null) {
          _snack('Nessun ritaglio ricevuto');
          return;
        }
        await _insertImageFromPath(path);
        break;
      case 'chat':
        await ShareChat.show(context, nb, 'Pagina ${_current + 1}');
        break;
    }
  }

  Future<void> _insertImageFromPath(String path) async {
    final ctl = _ctl!;
    final name = await Storage.instance.addMedia(ctl.notebook.id, path, 'img');
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final iw = frame.image.width.toDouble(), ih = frame.image.height.toDouble();
    frame.image.dispose();
    final page = _currentPage;
    final w = math.min(page.w * 0.8, iw * 0.75);
    final h = w * ih / iw;
    ctl.addItem(page, PageItem(id: newId(), kind: 'image', x: (page.w - w) / 2, y: math.max(20, (page.h - h) / 3), w: w, h: h, file: name));
    ctl.setTool(Tool.lasso);
  }

  Future<void> _summarizeAudio(PageItem it) async {
    if (it.text.trim().isEmpty) await _transcribe(it, quiet: true);
    final page = _pageOfItem(it);
    final text = page?.items.firstWhere((i) => i.id == it.id, orElse: () => it).text ?? it.text;
    if (text.trim().isEmpty || !mounted) return;
    await _lectureNotes(text, marks: page?.items.firstWhere((i) => i.id == it.id, orElse: () => it).marks ?? it.marks);
  }

  /// Riassunto strutturato di un articolo scientifico in una pagina.
  Future<void> _articleCard() async {
    final ctl = _ctl!;
    final out = await withProgress(context, 'Leggo l\'articolo…', () async {
      await SearchIndex.update(ctl.notebook, _media!);
      final texts = await SearchIndex.texts(ctl.notebook.id);
      final pages = ctl.notebook.pages.where((p) => p.isPdf).take(20).toList();
      var text = pages.map((p) => texts[p.id] ?? '').join('\n\n');
      if (text.length > 60000) text = text.substring(0, 60000);
      if (text.trim().length < 200) {
        final png = await NotebookMaterial.renderPagePng(_currentPage, _media!, 1400);
        return AiQuick.ask(_picoSystem, 'Scheda dell\'articolo in questa pagina:', png: png);
      }
      return AiQuick.ask(_picoSystem, 'Testo dell\'articolo:\n\n$text');
    });
    if (out == null || out.isEmpty || !mounted) return;
    final res = await showTextResult(context, title: 'Scheda dell\'articolo', text: out, actions: {'page': 'Inserisci come pagina'});
    if (res != null) _insertTextPages(SmartInk.markdownToPlain(res.$2), heading: 'SCHEDA DELL\'ARTICOLO');
  }

  static const _picoSystem = 'Sei un medico esperto di medicina basata sulle evidenze. Prepara in italiano una scheda di una pagina per un journal club con: '
      'citazione (autori, titolo, rivista, anno); domanda di ricerca in formato PICO (Popolazione, Intervento, Confronto, Outcome); '
      'disegno dello studio; metodi essenziali; risultati principali con i numeri (effetti, IC 95%, p); limiti e rischio di bias; '
      'conclusioni degli autori; valutazione critica e applicabilità clinica; livello di evidenza. Usa titoletti brevi ed elenchi.';

  Future<void> _translatePage() async {
    const langs = ['Inglese', 'Tedesco', 'Italiano', 'Francese', 'Spagnolo', 'Portoghese'];
    final lang = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Traduci in'),
        children: [
          for (final l in langs)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, l),
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(l)),
            ),
        ],
      ),
    );
    if (lang == null || !mounted) return;
    final page = _currentPage;
    final media = _media!;
    final out = await withProgress(context, 'Traduco…', () async {
      final png = await NotebookMaterial.renderPagePng(page, media, 1400);
      if (png == null) return '';
      return AiQuick.ask(
          'Sei un traduttore esperto, anche di testi medici e scientifici.',
          'Leggi tutto il testo della pagina (anche la scrittura a mano) e traducilo in $lang. '
              'Mantieni titoli ed elenchi. Rispondi solo con la traduzione.',
          png: png);
    });
    if (out == null || out.isEmpty || !mounted) return;
    final res = await showTextResult(context,
        title: 'Traduzione in $lang', text: out, actions: {'page': 'Inserisci in una pagina'});
    if (res != null) _insertTextPages(SmartInk.markdownToPlain(res.$2), heading: 'TRADUZIONE · ${lang.toUpperCase()}');
  }

  Future<void> _historySheet() async {
    final ctl = _ctl!;
    final page = _currentPage;
    await HistoryStore.snapshot(ctl.notebook);
    final vs = await HistoryStore.versions(ctl.notebook.id, page.id);
    if (!mounted) return;
    if (vs.length < 2) {
      _snack('Non ci sono ancora versioni precedenti di questa pagina (se ne salva una ogni mezz\'ora di lavoro)');
      return;
    }
    String when(int t) {
      final d = DateTime.fromMillisecondsSinceEpoch(t);
      final now = DateTime.now();
      final hm = '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
      if (d.year == now.year && d.month == now.month && d.day == now.day) return 'Oggi alle $hm';
      return '${d.day}/${d.month}/${d.year} alle $hm';
    }

    final pick = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (ctx, sc) => ListView.builder(
          controller: sc,
          itemCount: vs.length,
          itemBuilder: (_, i) {
            final v = vs[i];
            final temp = PageModel(
                id: '${page.id}_v$i', kind: page.kind, w: page.w, h: page.h, pdfIndex: page.pdfIndex,
                template: page.template, paper: page.paper, src: page.src, date: page.date,
                strokes: v.$2, items: v.$3);
            return ListTile(
              leading: PageThumb(page: temp, ctl: ctl, media: _media!, width: 48),
              title: Text(i == 0 ? 'Adesso' : when(v.$1)),
              subtitle: Text('${v.$2.length} tratti · ${v.$3.length} elementi'),
              onTap: i == 0 ? null : () => Navigator.pop(ctx, i),
            );
          },
        ),
      ),
    );
    if (pick == null) return;
    final v = vs[pick];
    final before = ctl.snap(page);
    page.strokes = v.$2;
    page.items = v.$3;
    ctl.commit(page, before);
    _snack('Pagina riportata a ${when(v.$1)} (puoi annullare)');
  }

  Future<void> _stickerSheet() async {
    final ctl = _ctl!;
    var list = await StickerStore.load();
    if (!mounted) return;
    final page = _currentPage;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.55,
          builder: (ctx, sc) => list.isEmpty
              ? ListView(controller: sc, children: const [
                  ListTile(
                    title: Text('Nessun adesivo'),
                    subtitle: Text('Seleziona un disegno col lazo e tocca "Salva come adesivo".'),
                  ),
                ])
              : GridView.builder(
                  controller: sc,
                  padding: const EdgeInsets.all(16),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 130, mainAxisSpacing: 12, crossAxisSpacing: 12),
                  itemCount: list.length,
                  itemBuilder: (_, i) => InkWell(
                    onTap: () {
                      StickerStore.place(ctl, page, list[i]);
                      Navigator.pop(ctx);
                    },
                    onLongPress: () async {
                      await StickerStore.remove(list[i].id);
                      list = await StickerStore.load();
                      setS(() {});
                    },
                    child: Column(children: [
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Theme.of(ctx).colorScheme.outlineVariant),
                          ),
                          padding: const EdgeInsets.all(8),
                          child: CustomPaint(painter: StickerPreview(list[i]), size: Size.infinite),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(list[i].name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                    ]),
                  ),
                ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Calendario, esportazioni, pagine scure, modelli personali, ritagli

  static const List<double> _nightMatrix = [
    0.574, -1.43, -0.144, 0, 255, //
    -0.426, -0.43, -0.144, 0, 255, //
    -0.426, -1.43, 0.856, 0, 255, //
    0, 0, 0, 1, 0,
  ];

  Widget _darkWrap(EditorController ctl, Widget child) =>
      ctl.darkPages ? ColorFiltered(colorFilter: const ColorFilter.matrix(_nightMatrix), child: child) : ReadingMode.wrap(child);

  final ValueNotifier<ProtractorPos?> _protractor = ValueNotifier(null);

  void _toggleProtractor() {
    if (_protractor.value != null) {
      _protractor.value = null;
    } else {
      final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
      final c = box == null ? const Offset(300, 400) : box.localToGlobal(box.size.center(Offset.zero));
      _protractor.value = ProtractorPos(c, 0);
      _snack('Goniometro: spostalo con un dito, ruotalo con due, tocca l\'arco per misurare un angolo');
    }
    setState(() {});
  }

  // ---------------------------------------------------------------------------
  // Condivisione in tempo reale

  Future<void> _shareSheet() async {
    final ctl = _ctl!;
    final sync = SyncService.instance;
    if (!sync.signedIn) {
      _snack('Prima accedi con Google: icona della nuvola in alto nella libreria');
      return;
    }
    var nb = ctl.notebook;
    if (!nb.isShared) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Condividi in tempo reale'),
          content: const Text(
              'Chi ha il codice potrà vedere e scrivere su questo quaderno insieme a te: i tratti '
              'compaiono sull\'altro dispositivo dopo un paio di secondi.\n\n'
              'L\'altra persona deve installare Folio e accedere con il suo account Google.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Condividi')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      await ctl.saveNow();
      final code = await withProgress(context, 'Preparo il quaderno condiviso…', () => sync.shareNotebook(nb.id));
      if (code == null || !mounted) return;
      nb.share = code;
      setState(() {});
    }
    final code = nb.share;
    final info = await sync.members(code).catchError((_) => ('', <String, String>{}, <String>[]));
    if (!mounted) return;
    final owner = info.$1 == sync.uid;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => ScrollSheet(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.people_alt_rounded),
                  title: Text('Quaderno condiviso'),
                  subtitle: Text('Codice d\'invito'),
                ),
                SelectableText(
                  code.replaceAllMapped(RegExp(r'.{4}'), (m) => '${m[0]} ').trim(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: 2),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.copy_rounded),
                      label: const Text('Copia'),
                      onPressed: () => Clipboard.setData(ClipboardData(text: code)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      icon: const Icon(Icons.send_rounded),
                      label: const Text('Invia invito'),
                      onPressed: () => Share.share(
                          'Scriviamo insieme su "${nb.title}" con Folio.\n'
                          'Apri l\'app → + → "Unisciti con un codice" e inserisci: $code'),
                    ),
                  ),
                ]),
                const Divider(height: 28),
                Text('Partecipanti', style: Theme.of(ctx).textTheme.titleSmall),
                for (final m in info.$3)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(m == info.$1 ? Icons.star_rounded : Icons.person_outline_rounded),
                    title: Text(info.$2[m] ?? 'Partecipante'),
                    subtitle: Text(m == info.$1 ? 'Proprietario' : (m == sync.uid ? 'Tu' : 'Partecipante')),
                    trailing: owner && m != sync.uid
                        ? IconButton(
                            tooltip: 'Togli dalla condivisione',
                            icon: const Icon(Icons.person_remove_outlined),
                            onPressed: () async {
                              await sync.removeMember(code, m);
                              info.$3.remove(m);
                              setS(() {});
                            },
                          )
                        : null,
                  ),
                const SizedBox(height: 8),
                TextButton.icon(
                  icon: const Icon(Icons.logout_rounded),
                  label: const Text('Esci dalla condivisione (tieni una copia)'),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await sync.leave(nb.id);
                    if (!mounted) return;
                    final fresh = await Storage.instance.load(nb.id);
                    ctl.replaceFromRemote(fresh);
                    _snack('Non è più condiviso: hai una copia tutta tua');
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _fillCalendar({bool quiet = false}) async {
    final ctl = _ctl!;
    if (!CalendarFill.hasDatedPages(ctl.notebook)) {
      if (!quiet) _snack('Funziona con le pagine dell\'agenda (giorno, settimana, mese)');
      return;
    }
    try {
      final n = await CalendarFill.fill(ctl, askPermission: !quiet, onlyDays: quiet ? 60 : null);
      if (!quiet) _snack(n == 0 ? 'Appuntamenti già aggiornati' : 'Appuntamenti aggiornati su $n pagine');
    } catch (e) {
      if (!quiet) _snack('$e');
    }
  }

  Future<void> _exportPng() async {
    final page = _currentPage;
    final media = _media!;
    final path = await withProgress(context, 'Preparo l\'immagine…', () async {
      final png = await SmartInk.renderRegion(page, media, Rect.fromLTWH(0, 0, page.w, page.h),
          maxPx: 2400, pad: 0);
      if (png == null) throw 'Pagina vuota';
      final f = File('${(await getTemporaryDirectory()).path}/${_ctl!.notebook.title.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '')} pag ${_current + 1}.png');
      await f.writeAsBytes(png);
      return f.path;
    });
    if (path == null) return;
    await Share.shareXFiles([xFile(path)]);
  }

  Future<void> _exportText() async {
    final page = _currentPage;
    final text = await withProgress(context, 'Leggo la pagina…', () async {
      await _ctl!.saveNow();
      return _pageText(page);
    });
    if (text == null || !mounted) return;
    if (text.trim().isEmpty) {
      _snack('In questa pagina non c\'è testo');
      return;
    }
    final res = await showTextResult(context, title: 'Testo della pagina', text: text, actions: {'send': 'Invia'});
    if (res != null) await Share.share(res.$2);
  }

  Future<void> _pasteClip() async {
    final ctl = _ctl!;
    final c = await ClipStore.last();
    if (c == null) {
      _snack('Nessun ritaglio: seleziona col lazo e tocca le forbici');
      return;
    }
    final name = await Storage.instance.addMedia(ctl.notebook.id, c.$1, 'clip');
    final page = _currentPage;
    var w = c.$2, h = c.$3;
    if (w > page.w * 0.9) {
      h *= page.w * 0.9 / w;
      w = page.w * 0.9;
    }
    ctl.addItem(
        page,
        PageItem(
            id: newId(), kind: 'image', x: (page.w - w) / 2, y: math.max(20, (page.h - h) / 3), w: w, h: h,
            file: name));
    ctl.setTool(Tool.lasso);
    _snack('Ritaglio incollato: spostalo col lazo o tenendolo premuto');
  }

  Future<void> _customTemplateSheet() async {
    final ctl = _ctl!;
    var list = await TemplateStore.load();
    if (!mounted) return;
    final pick = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => ScrollSheet(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text('Modelli personali'),
                subtitle: Text('Tieni premuto un modello per eliminarlo'),
              ),
              ListTile(
                leading: const Icon(Icons.add_photo_alternate_outlined),
                title: const Text('Importa un nuovo modello'),
                subtitle: const Text('PDF (prima pagina) o foto di un modulo, di un foglio…'),
                onTap: () => Navigator.pop(ctx, 'import'),
              ),
              const Divider(),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.45),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final t in list)
                      ListTile(
                        leading: const Icon(Icons.description_outlined),
                        title: Text(t.name),
                        onTap: () => Navigator.pop(ctx, t),
                        onLongPress: () async {
                          await TemplateStore.remove(t);
                          list = await TemplateStore.load();
                          setS(() {});
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (pick == null || !mounted) return;
    if (pick == 'import') {
      final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf', 'png', 'jpg', 'jpeg']);
      final path = res?.files.single.path;
      if (path == null || !mounted) return;
      final c = TextEditingController(text: res!.files.single.name.replaceAll(RegExp(r'\.[^.]+$'), ''));
      final name = await showDialog<String>(
        context: context,
        builder: (dctx) => AlertDialog(
          title: const Text('Nome del modello'),
          content: TextField(controller: c, autofocus: true),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(dctx, c.text), child: const Text('Salva')),
          ],
        ),
      );
      if (name == null) return;
      final ok = await withProgress(context, 'Importo il modello…', () async {
        await TemplateStore.import(path, name.trim().isEmpty ? 'Modello' : name.trim());
        return true;
      });
      if (ok == true && mounted) await _customTemplateSheet();
      return;
    }
    final t = pick as CustomTemplate;
    setState(() => _busy = true);
    try {
      final pages = await Storage.instance.addPdf(ctl.notebook.id, await TemplateStore.pathOf(t));
      ctl.insertPages(_current, pages.take(1).toList());
      _snack('Pagina "${t.name}" aggiunta');
    } catch (e) {
      _snack('Non riuscito: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  /// 132. Schede dei quaderni aperti, come in un browser.
  Widget _tabsBar(EditorController ctl) {
    return ValueListenableBuilder<List<(String, String)>>(
      valueListenable: OpenTabs.tabs,
      builder: (context, tabs, _) {
        if (tabs.length < 2) return const SizedBox.shrink();
        final cs = Theme.of(context).colorScheme;
        return SizedBox(
          height: 38,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            children: [
              for (final t in tabs)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InputChip(
                    visualDensity: VisualDensity.compact,
                    selected: t.$1 == ctl.notebook.id,
                    showCheckmark: false,
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: Text(t.$1 == ctl.notebook.id ? ctl.notebook.title : t.$2, overflow: TextOverflow.ellipsis),
                    ),
                    onPressed: t.$1 == ctl.notebook.id ? null : () => _switchTab(t.$1),
                    onDeleted: () {
                      OpenTabs.close(t.$1);
                      if (t.$1 == ctl.notebook.id) Navigator.of(context).maybePop();
                    },
                    deleteIcon: Icon(Icons.close_rounded, size: 16, color: cs.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _switchTab(String id) async {
    final ctl = _ctl!;
    OpenTabs.setPage(ctl.notebook.id, _current);
    await ctl.saveNow();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      pageBuilder: (_, __, ___) => EditorScreen(notebookId: id, initialPage: OpenTabs.pageOf(id)),
      transitionDuration: const Duration(milliseconds: 120),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    ));
  }

  // 127. Tocco con due dita = annulla, con tre dita = ripeti (come GoodNotes).
  final _gDown = <int, Offset>{};
  int _gMax = 0;
  bool _gMoved = false;
  Duration? _gStart;

  void _gestureDown(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch) return;
    if (_gDown.isEmpty) {
      _gMax = 0;
      _gMoved = false;
      _gStart = e.timeStamp;
    }
    _gDown[e.pointer] = e.position;
    _gMax = math.max(_gMax, _gDown.length);
  }

  void _gestureMove(PointerMoveEvent e) {
    final d = _gDown[e.pointer];
    if (d != null && (e.position - d).distance > 14) _gMoved = true;
  }

  void _gestureUp(PointerEvent e, {bool cancel = false}) {
    if (_gDown.remove(e.pointer) == null) return;
    if (cancel) _gMoved = true;
    if (_gDown.isNotEmpty) return;
    final st = _gStart;
    if (_gMoved || st == null || _gMax < 2 || e.timeStamp - st > const Duration(milliseconds: 400)) return;
    final ctl = _ctl;
    if (ctl == null || widget.restricted || !ctl.tapGestures) return;
    if (_gMax == 2 && ctl.canUndo) {
      ctl.undo();
      HapticFeedback.selectionClick();
      _snack('Annullato');
    } else if (_gMax == 3 && ctl.canRedo) {
      ctl.redo();
      HapticFeedback.selectionClick();
      _snack('Ripetuto');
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

const toolById = {
  'pen': Tool.pen,
  'highlighter': Tool.highlighter,
  'eraser': Tool.eraser,
  'lasso': Tool.lasso,
  'text': Tool.text,
  'pdfText': Tool.pdfText,
  'redact': Tool.redact,
  'tape': Tool.tape,
  'laser': Tool.laser,
  'dict': Tool.dict,
  'speak': Tool.speak,
  'hand': Tool.hand,
};

const toolMeta = <String, (IconData, String)>{
  'pen': (Icons.edit_rounded, 'Penna'),
  'highlighter': (Icons.border_color_rounded, 'Evidenziatore'),
  'eraser': (Icons.cleaning_services_rounded, 'Gomma'),
  'lasso': (Icons.highlight_alt_rounded, 'Lazo'),
  'text': (Icons.text_fields_rounded, 'Testo'),
  'pdfText': (Icons.find_replace_rounded, 'Modifica testo del PDF'),
  'redact': (Icons.rectangle_rounded, 'Oscura'),
  'tape': (Icons.texture_rounded, 'Nastro adesivo (tocca per scoprire)'),
  'laser': (Icons.adjust_rounded, 'Puntatore laser'),
  'dict': (Icons.translate_rounded, 'Dizionario: tocca una parola'),
  'speak': (Icons.record_voice_over_outlined, 'Pronuncia: tocca una parola tedesca'),
  'hand': (Icons.pan_tool_alt_rounded, 'Sposta'),
  'zoomwin': (Icons.zoom_in_map_rounded, 'Finestra ingrandita: scrivi grande, sulla pagina viene piccolo'),
};

/// Strumenti disponibili in questo quaderno, nell'ordine scelto (i nuovi in fondo).
List<String> toolbarIds(EditorController ctl, bool restricted) {
  final avail = <String>[
    'pen', 'highlighter', 'eraser', 'lasso', 'text',
    if (!restricted && ctl.notebook.pages.any((p) => p.isPdf)) 'pdfText',
    if (!restricted) 'redact',
    if (!restricted) 'tape',
    if (!restricted) 'laser',
    'dict',
    if (ctl.notebook.pages.any((p) => p.template.name.startsWith('de')) ||
        RegExp('deutsch|tedesco', caseSensitive: false).hasMatch(ctl.notebook.title))
      'speak',
    'hand',
    if (!restricted) 'zoomwin',
  ];
  return [
    for (final id in ctl.toolbarOrder)
      if (avail.contains(id)) id,
    for (final id in avail)
      if (!ctl.toolbarOrder.contains(id)) id,
  ];
}

/// 129. Ordine e strumenti visibili della barra, più i gesti con le dita.
Future<void> showToolbarSheet(BuildContext context, EditorController ctl, bool restricted) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final ids = toolbarIds(ctl, restricted);
      void save(List<String> order) {
        ctl.toolbarOrder = order;
        ctl.settingsChanged();
        setS(() {});
      }

      return SafeArea(
        child: SizedBox(
          height: MediaQuery.of(ctx).size.height * 0.75,
          child: Column(children: [
            const ListTile(
              title: Text('Barra degli strumenti', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('Trascina per cambiare l\'ordine, spegni quelli che non usi'),
            ),
            Expanded(
              child: ReorderableListView(
                buildDefaultDragHandles: false,
                onReorder: (a, b) {
                  final l = List<String>.of(ids);
                  if (b > a) b--;
                  l.insert(b, l.removeAt(a));
                  save(l);
                },
                children: [
                  for (var i = 0; i < ids.length; i++)
                    ListTile(
                      key: ValueKey(ids[i]),
                      leading: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_indicator_rounded)),
                      title: Row(children: [
                        Icon(toolMeta[ids[i]]!.$1, size: 20),
                        const SizedBox(width: 12),
                        Flexible(child: Text(toolMeta[ids[i]]!.$2)),
                      ]),
                      trailing: ids[i] == 'pen'
                          ? null
                          : Switch(
                              value: !ctl.toolbarHidden.contains(ids[i]),
                              onChanged: (v) {
                                v ? ctl.toolbarHidden.remove(ids[i]) : ctl.toolbarHidden.add(ids[i]);
                                save(ids);
                              },
                            ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            SwitchListTile(
              secondary: const Icon(Icons.touch_app_outlined),
              title: const Text('Tocco a due dita: annulla · tre dita: ripeti'),
              value: ctl.tapGestures,
              onChanged: (v) {
                ctl.tapGestures = v;
                ctl.settingsChanged();
                setS(() {});
              },
            ),
            TextButton(
              onPressed: () {
                ctl.toolbarHidden.clear();
                save([]);
              },
              child: const Text('Ripristina la barra di partenza'),
            ),
          ]),
        ),
      );
    }),
  );
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.ctl, required this.onEraserSheet, this.restricted = false, this.onZoomWin, this.zoomWinOn = false});
  final EditorController ctl;
  final VoidCallback onEraserSheet;
  final bool restricted;
  final VoidCallback? onZoomWin;
  final bool zoomWinOn;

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

    Widget buildTool(String id) {
      switch (id) {
        case 'pen':
          return toolBtn(Tool.pen, Icons.edit_rounded, 'Penna', again: () => showPenSheet(context, ctl, ctl.penSlots[ctl.penIndex]));
        case 'highlighter':
          return toolBtn(Tool.highlighter, Icons.border_color_rounded, 'Evidenziatore',
              again: () => showPenSheet(context, ctl, ctl.highlighterSlots[ctl.highlighterIndex]));
        case 'eraser':
          return toolBtn(Tool.eraser, Icons.cleaning_services_rounded, 'Gomma', again: onEraserSheet);
        case 'zoomwin':
          return Tooltip(
            message: toolMeta['zoomwin']!.$2,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Material(
                color: zoomWinOn ? cs.primary : Colors.transparent,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onZoomWin,
                  child: SizedBox(
                      width: 42,
                      height: 42,
                      child: Icon(toolMeta['zoomwin']!.$1, size: 21, color: zoomWinOn ? cs.onPrimary : cs.onSurfaceVariant)),
                ),
              ),
            ),
          );
        default:
          final m = toolMeta[id]!;
          return toolBtn(toolById[id]!, m.$1, m.$2);
      }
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
          return ctl.eraserMode == EraserMode.stroke ? 'Gomma: tutta la linea' : 'Gomma: solo dove passi';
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
        case Tool.dict:
          return 'Tocca una parola per tradurla';
        case Tool.speak:
          return 'Tocca una parola tedesca per sentirla';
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
                for (final id in toolbarIds(ctl, restricted))
                  if ((id != 'zoomwin' || onZoomWin != null) && (!ctl.toolbarHidden.contains(id) || ctl.tool == toolById[id]))
                    buildTool(id),
                Tooltip(
                  message: 'Personalizza la barra',
                  child: IconButton(
                    icon: Icon(Icons.tune_rounded, size: 20, color: cs.onSurfaceVariant),
                    onPressed: () => showToolbarSheet(context, ctl, restricted),
                  ),
                ),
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
  late final VideoPlayerController _vc = videoFromPath(widget.path);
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
            if (v) ctl.checkMode = false;
            ctl.settingsChanged();
          },
        ),
        const SizedBox(width: 8),
        FilterChip(
          avatar: const Icon(Icons.check_box_outlined, size: 18),
          label: const Text('Lista con caselle'),
          selected: ctl.checkMode,
          onSelected: (v) {
            ctl.checkMode = v;
            if (v) ctl.textFlowMode = false;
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


/// 131. Barra laterale per scorrere veloce: trascini la maniglia e vedi la pagina in anteprima.
class _Scrubber extends StatefulWidget {
  const _Scrubber({required this.count, required this.current, required this.thumb, required this.onGo});
  final int count, current;
  final Widget Function(int index) thumb;
  final void Function(int index) onGo;
  @override
  State<_Scrubber> createState() => _ScrubberState();
}

class _ScrubberState extends State<_Scrubber> {
  int? _drag;
  double _y = 0;
  double _h = 1;
  Timer? _jump;

  int _indexAt(double y) => ((y / _h) * (widget.count - 1)).round().clamp(0, widget.count - 1);

  void _update(double y) {
    final i = _indexAt(y);
    if (i == _drag) return;
    setState(() => _drag = i);
    HapticFeedback.selectionClick();
    _jump?.cancel();
    _jump = Timer(const Duration(milliseconds: 160), () => widget.onGo(i));
  }

  @override
  void dispose() {
    _jump?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      const handle = 54.0;
      _h = math.max(1, c.maxHeight - handle);
      final idx = _drag ?? widget.current.clamp(0, widget.count - 1);
      final top = _h * (widget.count <= 1 ? 0 : idx / (widget.count - 1));
      return SizedBox(
        width: _drag != null ? 190 : 26,
        child: Stack(clipBehavior: Clip.none, children: [
          if (_drag != null)
            Positioned(
              key: const ValueKey('bubble'),
              right: 34,
              top: (top - 40).clamp(0.0, math.max(0.0, c.maxHeight - 190)),
              child: Material(
                elevation: 6,
                borderRadius: BorderRadius.circular(12),
                color: const Color(0xEE1B2A4A),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    ClipRRect(borderRadius: BorderRadius.circular(6), child: SizedBox(width: 110, child: widget.thumb(idx))),
                    const SizedBox(height: 6),
                    Text('Pagina ${idx + 1}', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ),
          Positioned(
            key: const ValueKey('handle'),
            right: 2,
            top: top,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragStart: (d) {
                _y = top;
                _update(_y);
              },
              onVerticalDragUpdate: (d) {
                _y = (_y + d.delta.dy).clamp(0.0, _h);
                _update(_y);
              },
              onVerticalDragEnd: (_) {
                final i = _drag;
                _jump?.cancel();
                setState(() => _drag = null);
                if (i != null) widget.onGo(i);
              },
              child: Container(
                width: 22,
                height: handle,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: const Color(0xCC1B2A4A),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: const Color(0x55D4B47E)),
                ),
                child: const Icon(Icons.unfold_more_rounded, size: 16, color: Colors.white),
              ),
            ),
          ),
        ]),
      );
    });
  }
}


/// Quaderni aperti di recente (schede), con la pagina a cui eri.
class OpenTabs {
  static final tabs = ValueNotifier<List<(String, String)>>([]);
  static final _page = <String, int>{};
  static bool _loaded = false;

  static Future<void> _load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final st = await Storage.instance.loadSettings();
      final l = <(String, String)>[];
      for (final e in (st['openTabs'] as List? ?? const [])) {
        final m = Map<String, dynamic>.from(e as Map);
        l.add(('${m['id']}', '${m['t']}'));
        _page['${m['id']}'] = (m['p'] as num?)?.toInt() ?? 0;
      }
      final ids = {for (final n in await Storage.instance.list()) n.id};
      tabs.value = l.where((t) => ids.contains(t.$1)).toList();
    } catch (_) {}
  }

  static Future<void> _save() => Storage.instance.saveSettings({
        'openTabs': [
          for (final t in tabs.value) {'id': t.$1, 't': t.$2, 'p': _page[t.$1] ?? 0}
        ]
      });

  static Future<void> open(String id, String title) async {
    await _load();
    final l = tabs.value.where((t) => t.$1 != id).toList();
    final at = tabs.value.indexWhere((t) => t.$1 == id);
    if (at >= 0) {
      l.insert(at, (id, title));
    } else {
      l.add((id, title));
      if (l.length > 8) l.removeAt(0);
    }
    tabs.value = l;
    await _save();
  }

  static void close(String id) {
    tabs.value = tabs.value.where((t) => t.$1 != id).toList();
    _save();
  }

  static void setPage(String id, int p) {
    _page[id] = p;
    _save();
  }

  static int pageOf(String id) => _page[id] ?? 0;
}
