import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'models.dart';
import 'storage.dart';

enum Tool { pen, highlighter, eraser, hand }

enum EraserMode { stroke, partial }

class _Edit {
  _Edit(this.pageId, this.before, this.after);
  final String pageId;
  final List<Stroke> before;
  final List<Stroke> after;
}

/// Stato dell'editor: strumenti, penne preferite, annulla/ripeti, salvataggio.
class EditorController extends ChangeNotifier {
  EditorController(this.notebook);

  final Notebook notebook;

  Tool tool = Tool.pen;
  bool fingerDraw = false;
  bool highlighterStraight = false;

  EraserMode eraserMode = EraserMode.stroke;
  double eraserSize = 18; // pixel sullo schermo
  bool eraserHighlighterOnly = false;

  List<PenPreset> penSlots = defaultPenSlots();
  List<PenPreset> highlighterSlots = defaultHighlighterSlots();
  int penIndex = 0;
  int highlighterIndex = 0;
  List<int> recentColors = [];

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
      fingerDraw = s['fingerDraw'] as bool? ?? false;
      highlighterStraight = s['hlStraight'] as bool? ?? false;
      eraserMode = (s['eraserMode'] == 'partial') ? EraserMode.partial : EraserMode.stroke;
      eraserSize = (s['eraserSize'] as num?)?.toDouble() ?? 18;
      eraserHighlighterOnly = s['eraserHlOnly'] as bool? ?? false;
      penIndex = math.min((s['penIndex'] as num?)?.toInt() ?? 0, penSlots.length - 1);
      highlighterIndex =
          math.min((s['hlIndex'] as num?)?.toInt() ?? 0, highlighterSlots.length - 1);
    } catch (_) {}
    notifyListeners();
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
        'hlStraight': highlighterStraight,
        'eraserMode': eraserMode.name,
        'eraserSize': eraserSize,
        'eraserHlOnly': eraserHighlighterOnly,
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

  void addStroke(PageModel page, Stroke s) {
    final before = List<Stroke>.from(page.strokes);
    page.strokes = [...page.strokes, s];
    _record(page, before);
  }

  /// Sostituisce i tratti della pagina (usato dalla gomma) registrando l'annullamento.
  void replaceStrokes(PageModel page, List<Stroke> before, List<Stroke> after) {
    page.strokes = after;
    _record(page, before);
  }

  /// Aggiorna i tratti senza registrare (anteprima durante la gomma).
  void previewStrokes(PageModel page, List<Stroke> strokes) {
    page.strokes = strokes;
    _bump(page.id);
    notifyListeners();
  }

  void clearPage(PageModel page) {
    if (page.strokes.isEmpty) return;
    final before = List<Stroke>.from(page.strokes);
    page.strokes = [];
    _record(page, before);
  }

  void _record(PageModel page, List<Stroke> before) {
    _undo.add(_Edit(page.id, before, List<Stroke>.from(page.strokes)));
    if (_undo.length > 200) _undo.removeAt(0);
    _redo.clear();
    _bump(page.id);
    _changed();
  }

  void undo() {
    if (_undo.isEmpty) return;
    final e = _undo.removeLast();
    final page = pageById(e.pageId);
    if (page == null) return;
    page.strokes = List<Stroke>.from(e.before);
    _redo.add(e);
    _bump(page.id);
    _changed();
  }

  void redo() {
    if (_redo.isEmpty) return;
    final e = _redo.removeLast();
    final page = pageById(e.pageId);
    if (page == null) return;
    page.strokes = List<Stroke>.from(e.after);
    _undo.add(e);
    _bump(page.id);
    _changed();
  }

  // ---------------------------------------------------------------------------
  // Pagine

  void insertBlankPage(int afterIndex, {PageTemplate? template, int? paper}) {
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
    );
    notebook.pages.insert(
        (afterIndex + 1).clamp(0, notebook.pages.length), page);
    _changed();
  }

  void deletePage(int index) {
    if (notebook.pages.length <= 1) return;
    final removed = notebook.pages.removeAt(index);
    _undo.removeWhere((e) => e.pageId == removed.id);
    _redo.removeWhere((e) => e.pageId == removed.id);
    _changed();
  }

  void setTemplate(int index, PageTemplate t, int paper) {
    final p = notebook.pages[index];
    if (p.isPdf) return;
    p.template = t;
    p.paper = paper;
    _bump(p.id);
    _changed();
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
    _saveTimer?.cancel();
    if (_settingsTimer?.isActive ?? false) _writeSettings();
    _settingsTimer?.cancel();
    super.dispose();
  }
}
