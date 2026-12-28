import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'layers.dart';
import 'smart_ink.dart';
import 'storage.dart';

enum Tool { pen, highlighter, eraser, lasso, text, pdfText, redact, hand, laser, tape, dict, speak }

enum EraserMode { stroke, partial }

/// Stato dell'ascolto di una nota vocale, per sincronizzarlo con i tratti.
class PlaybackState {
  PlaybackState(this.start, this.end, this.now);
  final int start;
  final int end;
  final int now;

  /// Il tratto è stato scritto durante la registrazione ma dopo il punto attuale.
  bool isFuture(int strokeStart) =>
      strokeStart >= start && strokeStart <= end && strokeStart > now;
}

/// Fotografia del contenuto di una pagina, per annulla/ripeti.
class PageSnap {
  PageSnap(List<Stroke> strokes, List<PageItem> items)
      : strokes = List<Stroke>.from(strokes),
        items = items.map((i) => i.copyWith()).toList();
  final List<Stroke> strokes;
  final List<PageItem> items;
}

class _Edit {
  _Edit(this.pageId, this.before, this.after);
  final String pageId;
  final PageSnap before;
  final PageSnap after;
}

/// Stato dell'editor: strumenti, penne preferite, annulla/ripeti, salvataggio.
class EditorController extends ChangeNotifier {
  EditorController(this.notebook);

  final Notebook notebook;

  Tool tool = Tool.pen;
  bool fingerDraw = kIsWeb; // su iPhone non c'è la S Pen: si scrive col dito
  bool lockZoom = false; // grandezza del foglio bloccata: si scorre senza ingrandire
  bool highlighterStraight = false;
  bool shapeRecognition = true;
  bool highlighterSnap = true;
  bool textFlowMode = false;

  /// Gesti con la penna: scarabocchia per cancellare, cerchia e tieni per selezionare.
  bool penGestures = true;
  bool paperTexture = false;

  /// Clic del tasto della S Pen vicino allo schermo: 'undo', 'next', 'toggle', 'none'.
  String penButtonHover = 'undo';

  /// Testo: ogni tocco crea una casella di spunta con la riga accanto.
  bool checkMode = false;

  /// Pagine scure per scrivere di notte.
  bool darkPages = false;
  bool paperHaptics = false;
  bool paperSound = false;
  int tapeColor = 0xFFF4B6C2;
  String tapePattern = 'stripes';

  /// Righello sullo schermo (null = nascosto).
  final ValueNotifier<RulerPos?> ruler = ValueNotifier(null);
  double textSize = 14;
  int textColor = 0xFF111111;

  EraserMode eraserMode = EraserMode.stroke;
  double eraserSize = 18; // pixel sullo schermo
  bool eraserHighlighterOnly = false;
  bool eraserPenOnly = false; // cancella l'inchiostro senza toccare l'evidenziatore

  /// 127. Tocco a due dita = annulla, tre dita = ripeti.
  bool tapGestures = true;

  /// 129. Barra degli strumenti personalizzata: ordine e strumenti nascosti.
  List<String> toolbarOrder = [];
  Set<String> toolbarHidden = {};

  /// 128. Finestra di ingrandimento per scrivere.
  bool zoomWindow = false;
  double zoomWindowScale = 2.5;

  List<PenPreset> penSlots = defaultPenSlots();
  List<PenPreset> highlighterSlots = defaultHighlighterSlots();
  int penIndex = 0;
  int highlighterIndex = 0;
  List<int> recentColors = [];

  final ValueNotifier<PlaybackState?> playback = ValueNotifier(null);

  /// Versione per pagina: cambia a ogni modifica, per ridisegnare solo ciò che serve.
  final Map<String, int> pageVersion = {};

  final List<_Edit> _undo = [];
  final List<_Edit> _redo = [];
  Timer? _saveTimer;
  Timer? _settingsTimer;
  bool saving = false;

  PenPreset get activePreset =>
      tool == Tool.highlighter ? highlighterSlots[highlighterIndex] : penSlots[penIndex];

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  static List<PenPreset> defaultPenSlots() => [
        PenPreset(type: PenType.fountain, color: 0xFF14213D, width: 2.2, opacity: 1),
        PenPreset(type: PenType.ballpoint, color: 0xFF1E4FD8, width: 1.4, opacity: 1),
        PenPreset(type: PenType.gel, color: 0xFFD62828, width: 1.8, opacity: 1),
        PenPreset(type: PenType.pencil, color: 0xFF3A3A3C, width: 1.6, opacity: 1),
        PenPreset(type: PenType.brush, color: 0xFF1E8C3A, width: 5, opacity: 1),
      ];

  static List<PenPreset> defaultHighlighterSlots() => [
        PenPreset(type: PenType.highlighter, color: 0xFFFFEB00, width: 14, opacity: 0.45),
        PenPreset(type: PenType.highlighter, color: 0xFF7CFC00, width: 14, opacity: 0.45),
        PenPreset(type: PenType.highlighter, color: 0xFFF9C6D3, width: 14, opacity: 0.6),
        PenPreset(type: PenType.highlighter, color: 0xFFB8DCF5, width: 14, opacity: 0.6),
      ];

  Future<void> loadSettings() async {
    final s = await Storage.instance.loadSettings();
    try {
      if (s['penSlots'] is List) {
        final l = (s['penSlots'] as List)
            .map((e) => PenPreset.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        if (l.isNotEmpty) penSlots = l;
      }
      if (s['hlSlots'] is List) {
        final l = (s['hlSlots'] as List)
            .map((e) => PenPreset.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
        if (l.isNotEmpty) highlighterSlots = l;
      }
      if (s['recent'] is List) {
        recentColors = (s['recent'] as List).map((e) => (e as num).toInt()).toList();
      }
      fingerDraw = s['fingerDraw'] as bool? ?? kIsWeb;
      lockZoom = s['lockZoom'] == true;
      highlighterStraight = s['hlStraight'] as bool? ?? false;
      shapeRecognition = s['shapes'] as bool? ?? true;
      highlighterSnap = s['hlSnap'] as bool? ?? true;
      textFlowMode = s['textFlow'] as bool? ?? false;
      penGestures = s['gestures'] as bool? ?? true;
      paperTexture = s['paperTex'] as bool? ?? false;
      penButtonHover = s['penBtn'] as String? ?? 'undo';
      darkPages = s['darkPages'] as bool? ?? false;
      paperHaptics = s['paperHap'] as bool? ?? false;
      paperSound = s['paperSnd'] as bool? ?? false;
      tapeColor = (s['tapeColor'] as num?)?.toInt() ?? 0xFFF4B6C2;
      tapePattern = s['tapePattern'] as String? ?? 'stripes';
      textSize = (s['textSize'] as num?)?.toDouble() ?? 14;
      textColor = (s['textColor'] as num?)?.toInt() ?? 0xFF111111;
      eraserMode = (s['eraserMode'] == 'partial') ? EraserMode.partial : EraserMode.stroke;
      eraserSize = (s['eraserSize'] as num?)?.toDouble() ?? 18;
      eraserHighlighterOnly = s['eraserHlOnly'] as bool? ?? false;
      eraserPenOnly = !eraserHighlighterOnly && (s['eraserPenOnly'] as bool? ?? false);
      tapGestures = s['tapGestures'] as bool? ?? true;
      toolbarOrder = [for (final x in (s['tbOrder'] as List? ?? const [])) '$x'];
      toolbarHidden = {for (final x in (s['tbHidden'] as List? ?? const [])) '$x'};
      zoomWindowScale = ((s['zwScale'] as num?)?.toDouble() ?? 2.5).clamp(1.5, 4.0);
      penIndex = math.min((s['penIndex'] as num?)?.toInt() ?? 0, penSlots.length - 1);
      highlighterIndex =
          math.min((s['hlIndex'] as num?)?.toInt() ?? 0, highlighterSlots.length - 1);
    } catch (_) {}
    await applyPaperFeel();
    notifyListeners();
  }

  Future<void> applyPaperFeel() async {
    PaperFeel.texture = paperTexture;
    PaperFeel.haptics = paperHaptics;
    PaperFeel.sound = paperSound;
    if (paperTexture) await PaperFeel.ensureGrain();
    if (paperSound) await PaperFeel.ensureSound();
    for (final p in notebook.pages) {
      _bump(p.id);
    }
  }

  void settingsChanged() {
    notifyListeners();
    _settingsTimer?.cancel();
    _settingsTimer = Timer(const Duration(milliseconds: 600), _writeSettings);
  }

  void _writeSettings() {
    Storage.instance.saveSettings({
        'penSlots': penSlots.map((p) => p.toJson()).toList(),
        'hlSlots': highlighterSlots.map((p) => p.toJson()).toList(),
        'recent': recentColors,
        'fingerDraw': fingerDraw,
        'lockZoom': lockZoom,
        'hlStraight': highlighterStraight,
        'shapes': shapeRecognition,
        'hlSnap': highlighterSnap,
        'textFlow': textFlowMode,
        'gestures': penGestures,
        'paperTex': paperTexture,
        'penBtn': penButtonHover,
        'darkPages': darkPages,
        'paperHap': paperHaptics,
        'paperSnd': paperSound,
        'tapeColor': tapeColor,
        'tapePattern': tapePattern,
        'textSize': textSize,
        'textColor': textColor,
        'eraserMode': eraserMode.name,
        'eraserSize': eraserSize,
        'eraserHlOnly': eraserHighlighterOnly,
        'eraserPenOnly': eraserPenOnly,
        'tapGestures': tapGestures,
        'tbOrder': toolbarOrder,
        'tbHidden': toolbarHidden.toList(),
        'zwScale': zoomWindowScale,
        'penIndex': penIndex,
        'hlIndex': highlighterIndex,
    });
  }

  void useColor(int c) {
    recentColors.remove(c);
    recentColors.insert(0, c);
    if (recentColors.length > 12) recentColors = recentColors.sublist(0, 12);
  }

  void setTool(Tool t) {
    tool = t;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Modifiche ai tratti

  PageModel? pageById(String id) {
    for (final p in notebook.pages) {
      if (p.id == id) return p;
    }
    return null;
  }

  void _bump(String pageId) {
    pageVersion[pageId] = (pageVersion[pageId] ?? 0) + 1;
  }

  int versionOf(String pageId) => pageVersion[pageId] ?? 0;

  PageSnap snap(PageModel page) => PageSnap(page.strokes, page.items);

  void addStroke(PageModel page, Stroke s) {
    final before = snap(page);
    if (notebook.isShared && s.by.isEmpty && Layers.me.isNotEmpty) s = s.withAuthor(Layers.me);
    page.strokes = [...page.strokes, s];
    commit(page, before);
  }

  /// Sostituisce i tratti della pagina (usato dalla gomma) registrando l'annullamento.
  void replaceStrokes(PageModel page, List<Stroke> before, List<Stroke> after) {
    final b = PageSnap(before, page.items);
    page.strokes = after;
    commit(page, b);
  }

  /// Aggiorna la pagina senza registrare (anteprima durante gomma e spostamenti).
  void previewStrokes(PageModel page, List<Stroke> strokes) {
    page.strokes = strokes;
    _bump(page.id);
    notifyListeners();
  }

  void preview(PageModel page) {
    _bump(page.id);
    notifyListeners();
  }

  void clearPage(PageModel page) {
    if (page.strokes.isEmpty && page.items.isEmpty) return;
    final before = snap(page);
    page.strokes = [];
    page.items = [];
    commit(page, before);
  }

  void addItem(PageModel page, PageItem item) {
    final before = snap(page);
    page.items = [...page.items, item];
    commit(page, before);
  }

  void updateItem(PageModel page, PageItem item) {
    final before = snap(page);
    page.items = [
      for (final i in page.items) i.id == item.id ? item : i,
    ];
    commit(page, before);
  }

  void removeItem(PageModel page, String id) {
    final before = snap(page);
    page.items = page.items.where((i) => i.id != id).toList();
    commit(page, before);
  }

  /// Registra una modifica già applicata alla pagina.
  void commit(PageModel page, PageSnap before) {
    _undo.add(_Edit(page.id, before, snap(page)));
    if (_undo.length > 200) _undo.removeAt(0);
    _redo.clear();
    _bump(page.id);
    _changed();
  }

  void _apply(PageModel page, PageSnap s) {
    page.strokes = List<Stroke>.from(s.strokes);
    page.items = s.items.map((i) => i.copyWith()).toList();
  }

  void undo() {
    if (_undo.isEmpty) return;
    final e = _undo.removeLast();
    final page = pageById(e.pageId);
    if (page == null) return;
    _apply(page, e.before);
    _redo.add(e);
    _bump(page.id);
    _changed();
  }

  void redo() {
    if (_redo.isEmpty) return;
    final e = _redo.removeLast();
    final page = pageById(e.pageId);
    if (page == null) return;
    _apply(page, e.after);
    _undo.add(e);
    _bump(page.id);
    _changed();
  }

  // ---------------------------------------------------------------------------
  // Pagine

  void insertBlankPage(int afterIndex, {PageTemplate? template, int? paper, int date = 0}) {
    final ref = notebook.pages.isEmpty
        ? null
        : notebook.pages[afterIndex.clamp(0, notebook.pages.length - 1)];
    final page = PageModel(
      id: newId(),
      kind: 'blank',
      w: ref?.isPdf == true ? ref!.w : Storage.a4w,
      h: ref?.isPdf == true ? ref!.h : Storage.a4h,
      template: template ?? (ref?.isPdf == false ? ref!.template : PageTemplate.lines),
      paper: paper ?? (ref?.isPdf == false ? ref!.paper : 0xFFFFFFFF),
      date: date != 0 ? date : (template == null ? _nextDate(ref) : 0),
    );
    notebook.pages.insert(
        (afterIndex + 1).clamp(0, notebook.pages.length), page);
    _changed();
  }

  /// Pagina successiva di un'agenda: giorno, settimana o mese seguente.
  int _nextDate(PageModel? ref) {
    if (ref == null || ref.date == 0) return 0;
    final d = DateTime.fromMillisecondsSinceEpoch(ref.date);
    switch (ref.template.dateKind) {
      case 'day':
        return DateTime(d.year, d.month, d.day + 1).millisecondsSinceEpoch;
      case 'week':
        return DateTime(d.year, d.month, d.day + 7).millisecondsSinceEpoch;
      case 'month':
        return DateTime(d.year, d.month + 1, 1).millisecondsSinceEpoch;
      case 'year':
        return DateTime(d.year + 1, 1, 1).millisecondsSinceEpoch;
    }
    return 0;
  }

  void deletePage(int index) {
    if (notebook.pages.length <= 1) return;
    final removed = notebook.pages.removeAt(index);
    _undo.removeWhere((e) => e.pageId == removed.id);
    _redo.removeWhere((e) => e.pageId == removed.id);
    _changed();
  }

  void duplicatePage(int index) {
    final copy = notebook.pages[index].duplicate();
    notebook.pages.insert(index + 1, copy);
    _changed();
  }

  void movePage(int from, int to) {
    if (from == to) return;
    final p = notebook.pages.removeAt(from);
    notebook.pages.insert(to.clamp(0, notebook.pages.length), p);
    _changed();
  }

  void insertPages(int afterIndex, List<PageModel> pages) {
    notebook.pages.insertAll(
        (afterIndex + 1).clamp(0, notebook.pages.length), pages);
    _changed();
  }

  void pagesChanged() => _changed();

  void setTemplate(int index, PageTemplate t, int paper, [int date = 0]) {
    final p = notebook.pages[index];
    if (p.isPdf) return;
    p.template = t;
    p.paper = paper;
    p.date = date;
    _bump(p.id);
    _changed();
  }

  /// Contenuto arrivato da un altro dispositivo.
  void replaceFromRemote(Notebook fresh) {
    notebook.pages = fresh.pages;
    notebook.title = fresh.title;
    notebook.updated = fresh.updated;
    for (final p in notebook.pages) {
      _bump(p.id);
    }
    _undo.clear();
    _redo.clear();
    notifyListeners();
  }

  void rename(String title) {
    notebook.title = title;
    _changed();
  }

  // ---------------------------------------------------------------------------
  // Salvataggio automatico

  void _changed() {
    notebook.updated = DateTime.now().millisecondsSinceEpoch;
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), saveNow);
  }

  Future<void> saveNow() async {
    _saveTimer?.cancel();
    saving = true;
    try {
      await Storage.instance.save(notebook);
    } finally {
      saving = false;
    }
  }

  @override
  void dispose() {
    playback.dispose();
    ruler.dispose();
    _saveTimer?.cancel();
    if (_settingsTimer?.isActive ?? false) _writeSettings();
    _settingsTimer?.cancel();
    super.dispose();
  }
}
