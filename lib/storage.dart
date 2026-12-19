import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show Color;

import 'paths.dart';
import 'package:pdfrx/pdfrx.dart';

import 'models.dart';
import 'office_extras.dart' show Trash, OfficeHistory;
import 'sync.dart';
import 'io_helpers.dart';
import 'auto_toc.dart';

/// Riassunto di un quaderno per la libreria (senza i tratti).
class NotebookMeta {
  NotebookMeta({
    required this.id,
    required this.title,
    required this.updated,
    required this.pageCount,
    required this.hasPdf,
    required this.firstTemplate,
    required this.firstPaper,
    this.folder = '',
    this.cover = 0xFF233D9C,
    this.firstDate = 0,
    this.kind = 'notebook',
    this.locked = false,
    this.tags = const [],
    this.shared = false,
    this.source,
  });

  /// Dati bibliografici se il file è una fonte (articolo).
  final Map<String, dynamic>? source;

  final bool shared;

  final List<String> tags;

  final bool locked;
  final String kind;
  bool get isDoc => kind == 'doc';
  bool get isSheet => kind == 'sheet';
  bool get isSlides => kind == 'slides';
  bool get isOffice => kind == 'doc' || kind == 'sheet' || kind == 'slides';
  final String folder;
  final int cover;
  final int firstDate;

  final String id;
  final String title;
  final int updated;
  final int pageCount;
  final bool hasPdf;
  final PageTemplate firstTemplate;
  final int firstPaper;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updated': updated,
        'pageCount': pageCount,
        'hasPdf': hasPdf,
        'tp': firstTemplate.name,
        'pa': firstPaper,
        'folder': folder,
        'cover': cover,
        'fd': firstDate,
        'kind': kind,
        'lk': locked,
        'tg': tags,
        'sh': shared,
        if (source != null) 'src': source,
      };

  factory NotebookMeta.fromJson(Map<String, dynamic> j) => NotebookMeta(
        id: j['id'] as String,
        title: j['title'] as String? ?? 'Senza titolo',
        updated: (j['updated'] as num?)?.toInt() ?? 0,
        pageCount: (j['pageCount'] as num?)?.toInt() ?? 0,
        hasPdf: j['hasPdf'] as bool? ?? false,
        firstTemplate: PageTemplateInfo.fromName(j['tp'] as String?),
        firstPaper: (j['pa'] as num?)?.toInt() ?? 0xFFFFFFFF,
        folder: j['folder'] as String? ?? '',
        cover: (j['cover'] as num?)?.toInt() ?? 0xFF233D9C,
        firstDate: (j['fd'] as num?)?.toInt() ?? 0,
        kind: j['kind'] as String? ?? 'notebook',
        locked: j['lk'] as bool? ?? false,
        tags: ((j['tg'] as List?) ?? []).map((e) => '$e').toList(),
        shared: j['sh'] as bool? ?? false,
        source: j['src'] == null ? null : Map<String, dynamic>.from(j['src'] as Map),
      );

  factory NotebookMeta.of(Notebook nb) => NotebookMeta(
        id: nb.id,
        title: nb.title,
        updated: nb.updated,
        pageCount: nb.pages.length,
        hasPdf: nb.hasPdf,
        firstTemplate:
            nb.pages.isEmpty ? PageTemplate.plain : nb.pages.first.template,
        firstPaper: nb.pages.isEmpty ? 0xFFFFFFFF : nb.pages.first.paper,
        folder: nb.folder,
        cover: nb.cover,
        firstDate: nb.pages.isEmpty ? 0 : nb.pages.first.date,
        kind: nb.kind,
        locked: nb.isLocked,
        tags: nb.tags,
        shared: nb.isShared,
        source: nb.source,
      );
}

class FolderInfo {
  FolderInfo(this.id, this.name, this.color);
  final String id;
  String name;
  int color;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'color': color};
  factory FolderInfo.fromJson(Map<String, dynamic> j) => FolderInfo(
      j['id'] as String, j['name'] as String? ?? 'Cartella', (j['color'] as num?)?.toInt() ?? 0xFF233D9C);
}

class Storage {
  Storage._();
  static final Storage instance = Storage._();

  Directory? _root;
  String? get rootPathSync => _root?.path;

  /// Dimensioni A4 in punti.
  static const double a4w = 595.0;
  static const double a4h = 842.0;

  Future<Directory> root() async {
    if (_root != null) return _root!;
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/notebooks');
    if (!await dir.exists()) await dir.create(recursive: true);
    _root = dir;
    return dir;
  }

  Future<Directory> dirOf(String id) async {
    final r = await root();
    return Directory('${r.path}/$id');
  }

  Future<String> pdfPathOf(String id) async =>
      '${(await dirOf(id)).path}/source.pdf';

  Future<List<NotebookMeta>> list() async {
    final r = await root();
    final out = <NotebookMeta>[];
    await for (final e in r.list()) {
      if (e is! Directory) continue;
      final f = File('${e.path}/meta.json');
      if (!await f.exists()) continue;
      try {
        out.add(NotebookMeta.fromJson(
            jsonDecode(await f.readAsString()) as Map<String, dynamic>));
      } catch (_) {
        // File danneggiato: lo saltiamo.
      }
    }
    out.sort((a, b) => b.updated.compareTo(a.updated));
    return out;
  }

  Future<Notebook> createBlank({
    required String title,
    required PageTemplate template,
    required int paper,
    int pages = 1,
    int date = 0,
    String folder = '',
    int cover = 0xFF233D9C,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final nb = Notebook(
      id: newId(),
      title: title,
      created: now,
      updated: now,
      hasPdf: false,
      folder: folder,
      cover: cover,
      pages: List.generate(
        pages,
        (i) => PageModel(
          id: newId(),
          kind: 'blank',
          w: a4w,
          h: a4h,
          template: template,
          paper: paper,
          date: _shift(template, date, i),
        ),
      ),
    );
    await (await dirOf(nb.id)).create(recursive: true);
    await save(nb);
    return nb;
  }

  /// Lavagna infinita: un foglio grande che si allarga da solo mentre scrivi.
  Future<Notebook> createBoard({String title = 'Lavagna', String folder = '', int cover = 0xFF1F6F5C}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final nb = Notebook(
      id: newId(),
      title: title,
      created: now,
      updated: now,
      hasPdf: false,
      folder: folder,
      cover: cover,
      pages: [
        PageModel(id: newId(), kind: 'board', w: 2400, h: 1800, template: PageTemplate.dots, paper: 0xFFFDFCF8),
      ],
    );
    await (await dirOf(nb.id)).create(recursive: true);
    await save(nb);
    return nb;
  }

  static const String quickNotesId = 'quick_notes';

  /// Quaderno "Note rapide" con una pagina vuota pronta in fondo.
  /// Restituisce il quaderno e l'indice della pagina su cui scrivere.
  Future<(Notebook, int)> quickNotePage() async {
    Notebook nb;
    try {
      nb = await load(quickNotesId);
    } catch (_) {
      final now = DateTime.now().millisecondsSinceEpoch;
      nb = Notebook(
          id: quickNotesId, title: 'Note rapide', created: now, updated: now, hasPdf: false,
          cover: 0xFFB08D57, pages: []);
      await (await dirOf(nb.id)).create(recursive: true);
    }
    final last = nb.pages.isEmpty ? null : nb.pages.last;
    if (last == null || last.strokes.isNotEmpty || last.items.isNotEmpty) {
      nb.pages.add(PageModel(
          id: newId(), kind: 'blank', w: a4w, h: a4h, template: PageTemplate.lines,
          date: DateTime.now().millisecondsSinceEpoch));
      nb.updated = DateTime.now().millisecondsSinceEpoch;
      await save(nb);
    }
    return (nb, nb.pages.length - 1);
  }

  static int _shift(PageTemplate t, int date, int i) {
    if (date == 0 || i == 0) return date;
    final d = DateTime.fromMillisecondsSinceEpoch(date);
    switch (t.dateKind) {
      case 'day':
        return DateTime(d.year, d.month, d.day + i).millisecondsSinceEpoch;
      case 'week':
        return DateTime(d.year, d.month, d.day + 7 * i).millisecondsSinceEpoch;
      case 'month':
        return DateTime(d.year, d.month + i, 1).millisecondsSinceEpoch;
      case 'year':
        return DateTime(d.year + i, 1, 1).millisecondsSinceEpoch;
    }
    return date;
  }

  /// Agenda completa di un anno: panoramica, poi per ogni mese il calendario
  /// e le sue settimane.
  /// Quaderno per imparare il tedesco: le pagine tipiche, poi si aggiungono dal menu modelli.
  Future<Notebook> createGerman({String folder = ''}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    PageModel pg(PageTemplate t) => PageModel(id: newId(), kind: 'blank', w: a4w, h: a4h, template: t);
    final nb = Notebook(
      id: newId(),
      title: 'Deutsch',
      created: now,
      updated: now,
      hasPdf: false,
      folder: folder,
      cover: 0xFFC8102E,
      pages: [
        pg(PageTemplate.deLesson),
        pg(PageTemplate.deVocab),
        pg(PageTemplate.deVocab),
        pg(PageTemplate.deVerb),
        pg(PageTemplate.deVerb),
        pg(PageTemplate.deExamples),
        pg(PageTemplate.deCases),
        pg(PageTemplate.deWriting),
        pg(PageTemplate.deDialog),
      ],
    );
    await (await dirOf(nb.id)).create(recursive: true);
    await save(nb);
    return nb;
  }

  /// Quaderno con pagine pronte (inglese medico, viaggio, liste di casa…).
  Future<Notebook> createPreset(String title, int cover, List<PageTemplate> templates, {String folder = ''}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final nb = Notebook(
      id: newId(),
      title: title,
      created: now,
      updated: now,
      hasPdf: false,
      folder: folder,
      cover: cover,
      pages: [for (final t in templates) PageModel(id: newId(), kind: 'blank', w: a4w, h: a4h, template: t)],
    );
    await (await dirOf(nb.id)).create(recursive: true);
    await save(nb);
    return nb;
  }

  Future<Notebook> createEnglish({String folder = ''}) => createPreset('Medical English', 0xFF1F4E8C, const [
        PageTemplate.enVocab,
        PageTemplate.enVocab,
        PageTemplate.enPhrases,
        PageTemplate.enPhrases,
        PageTemplate.lines,
      ], folder: folder);

  Future<Notebook> createTravel({String folder = ''}) => createPreset('Viaggio', 0xFF2A9D8F, const [
        PageTemplate.trItinerary,
        PageTemplate.trItinerary,
        PageTemplate.trPacking,
        PageTemplate.lines,
      ], folder: folder);

  Future<Notebook> createHouseLists({String folder = ''}) => createPreset('Casa e spesa', 0xFFE9A23B, const [
        PageTemplate.shopping,
        PageTemplate.shopping,
        PageTemplate.lines,
      ], folder: folder);

  Future<Notebook> createAgenda(int year, {String folder = '', int cover = 0xFFB5462F}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    PageModel pg(PageTemplate t, DateTime d) => PageModel(
        id: newId(), kind: 'blank', w: a4w, h: a4h, template: t, date: d.millisecondsSinceEpoch);
    final pages = <PageModel>[pg(PageTemplate.yearly, DateTime(year, 1, 1))];
    var monday = DateTime(year, 1, 1);
    monday = monday.subtract(Duration(days: monday.weekday - 1));
    for (var m = 1; m <= 12; m++) {
      pages.add(pg(PageTemplate.monthly, DateTime(year, m, 1)));
      pages.add(pg(PageTemplate.habits, DateTime(year, m, 1)));
      while (true) {
        final thursday = monday.add(const Duration(days: 3));
        if (thursday.year > year || (thursday.year == year && thursday.month > m)) break;
        if (thursday.year == year && thursday.month == m) {
          pages.add(pg(PageTemplate.weekly, monday));
        }
        monday = DateTime(monday.year, monday.month, monday.day + 7);
      }
    }
    final nb = Notebook(
      id: newId(),
      title: 'Agenda $year',
      created: now,
      updated: now,
      hasPdf: false,
      pages: pages,
      folder: folder,
      cover: cover,
    );
    await (await dirOf(nb.id)).create(recursive: true);
    await save(nb);
    return nb;
  }

  // ---------------------------------------------------------------------------
  // Documenti Word modificabili (contenuto in formato Delta)

  Future<Notebook> createDoc(String title, List<dynamic> ops,
      {String folder = '', String? id, String? sourceDocx, String header = '', String footer = ''}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final nb = Notebook(
      id: id ?? newId(),
      title: title,
      created: now,
      updated: now,
      hasPdf: false,
      pages: [],
      folder: folder,
      cover: 0xFF2B579A,
      kind: 'doc',
      docHeader: header,
      docFooter: footer,
    );
    final dir = await dirOf(nb.id);
    await dir.create(recursive: true);
    if (sourceDocx != null) await File(sourceDocx).copy('${dir.path}/originale.docx');
    await File('${dir.path}/doc.json').writeAsString(jsonEncode(ops));
    await save(nb);
    return nb;
  }

  /// Fogli di calcolo ('sheet') e presentazioni ('slides'): dati in doc.json.
  Future<Notebook> createOffice(String kind, String title, Map<String, dynamic> data,
      {String folder = '', String? id, String? source}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final nb = Notebook(
      id: id ?? newId(),
      title: title,
      created: now,
      updated: now,
      hasPdf: false,
      pages: [],
      folder: folder,
      cover: kind == 'sheet' ? 0xFF1D6F42 : 0xFFC43E1C,
      kind: kind,
    );
    final dir = await dirOf(nb.id);
    await dir.create(recursive: true);
    if (source != null) {
      await File(source).copy('${dir.path}/originale.${kind == 'sheet' ? 'xlsx' : 'pptx'}');
    }
    await _writeAtomic(File('${dir.path}/doc.json'), jsonEncode([data]));
    await save(nb);
    return nb;
  }

  Future<Map<String, dynamic>> loadOffice(String id) async {
    final f = File('${(await dirOf(id)).path}/doc.json');
    if (!await f.exists()) return {};
    final l = jsonDecode(await f.readAsString()) as List;
    return l.isEmpty ? {} : Map<String, dynamic>.from(l.first as Map);
  }

  Future<void> saveOffice(Notebook nb, Map<String, dynamic> data) async {
    final dir = await dirOf(nb.id);
    final content = jsonEncode([data]);
    await _writeAtomic(File('${dir.path}/doc.json'), content);
    OfficeHistory.maybeSnapshot(dir.path, content);
    nb.updated = DateTime.now().millisecondsSinceEpoch;
    await save(nb);
  }

  Future<List<dynamic>> loadDoc(String id) async {
    final f = File('${(await dirOf(id)).path}/doc.json');
    if (!await f.exists()) return [{'insert': '\n'}];
    return jsonDecode(await f.readAsString()) as List<dynamic>;
  }

  Future<void> saveDoc(Notebook nb, List<dynamic> ops, {bool fromSync = false}) async {
    final dir = await dirOf(nb.id);
    final content = jsonEncode(ops);
    await _writeAtomic(File('${dir.path}/doc.json'), content);
    if (!fromSync) OfficeHistory.maybeSnapshot(dir.path, content);
    if (!fromSync) nb.updated = DateTime.now().millisecondsSinceEpoch;
    await save(nb, fromSync: fromSync);
  }

  Future<void> moveToFolder(String id, String folder) async {
    final nb = await load(id);
    nb.folder = folder;
    await save(nb);
  }

  // ---------------------------------------------------------------------------
  // Cartelle

  Future<File> _foldersFile() async => File('${(await root()).path}/folders.json');

  Future<List<FolderInfo>> folders() async {
    try {
      final f = await _foldersFile();
      if (!await f.exists()) return [];
      return (jsonDecode(await f.readAsString()) as List)
          .map((e) => FolderInfo.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Id della cartella con quel nome; se non esiste la crea.
  Future<String> ensureFolder(String name, {int color = 0xFF6F4E9C}) async {
    final l = await folders();
    for (final f in l) {
      if (f.name.toLowerCase() == name.toLowerCase()) return f.id;
    }
    final f = FolderInfo(newId(), name, color);
    await saveFolders([...l, f]);
    return f.id;
  }

  Future<void> saveFolders(List<FolderInfo> list, {bool fromSync = false}) async {
    await _writeAtomic(await _foldersFile(), jsonEncode(list.map((e) => e.toJson()).toList()));
    if (!fromSync) SyncService.instance.onFolders(list);
  }

  Future<Notebook> importPdf(String sourcePath, String title, {String folder = ''}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = newId();
    final dir = await dirOf(id);
    await dir.create(recursive: true);
    final dest = '${dir.path}/source.pdf';
    await File(sourcePath).copy(dest);
    final doc = await openPdfFile(dest);
    final pages = <PageModel>[];
    try {
      await _writeThumb(doc, '${dir.path}/thumb.png');
      for (var i = 0; i < doc.pages.length; i++) {
        final pg = doc.pages[i];
        pages.add(PageModel(
          id: newId(),
          kind: 'pdf',
          w: pg.width,
          h: pg.height,
          pdfIndex: i,
        ));
      }
    } finally {
      await doc.dispose();
    }
    final nb = Notebook(
      id: id,
      title: title,
      created: now,
      updated: now,
      hasPdf: true,
      pages: pages,
      folder: folder,
    );
    nb.toc = await readPdfToc(nb);
    await save(nb);
    // PDF senza segnalibri: li cerco nei titoli del testo, in sottofondo
    if (nb.toc!.isEmpty) unawaited(AutoToc.build(nb));
    return nb;
  }

  /// Legge i segnalibri (struttura) dei PDF del quaderno e li collega alle pagine.
  Future<List<Map<String, dynamic>>> readPdfToc(Notebook nb) async {
    final out = <Map<String, dynamic>>[];
    final dir = await dirOf(nb.id);
    final files = <String>{for (final p in nb.pages) if (p.kind == 'pdf') p.src};
    for (final src in files) {
      final path = '${dir.path}/${src.isEmpty ? 'source.pdf' : src}';
      if (!await File(path).exists()) continue;
      PdfDocument? doc;
      try {
        doc = await openPdfFile(path);
        final roots = await doc.loadOutline();
        void walk(List<PdfOutlineNode> nodes, int level) {
          for (final n in nodes) {
            final pn = n.dest?.pageNumber;
            if (pn != null && n.title.trim().isNotEmpty) {
              final idx = nb.pages.indexWhere((p) => p.kind == 'pdf' && p.src == src && p.pdfIndex == pn - 1);
              if (idx >= 0) out.add({'t': n.title.trim(), 'p': nb.pages[idx].id, 'l': level});
            }
            walk(n.children, level + 1);
          }
        }
        walk(roots, 0);
      } catch (_) {
        // PDF senza segnalibri leggibili
      } finally {
        await doc?.dispose();
      }
    }
    return out;
  }

  /// Copia un altro PDF nel quaderno e restituisce le sue pagine (per unire file).
  Future<List<PageModel>> addPdf(String nbId, String sourcePath) async {
    final dir = await dirOf(nbId);
    final name = 'src_${newId()}.pdf';
    final dest = '${dir.path}/$name';
    await File(sourcePath).copy(dest);
    final doc = await openPdfFile(dest);
    try {
      return [
        for (var i = 0; i < doc.pages.length; i++)
          PageModel(
            id: newId(),
            kind: 'pdf',
            w: doc.pages[i].width,
            h: doc.pages[i].height,
            pdfIndex: i,
            src: name,
          ),
      ];
    } finally {
      await doc.dispose();
    }
  }

  /// Copia un file multimediale nella cartella del quaderno.
  Future<String> addMedia(String nbId, String sourcePath, String prefix) async {
    final dir = await dirOf(nbId);
    final dot = sourcePath.lastIndexOf('.');
    final ext = dot >= 0 ? sourcePath.substring(dot).toLowerCase() : '';
    final name = '${prefix}_${newId()}$ext';
    await File(sourcePath).copy('${dir.path}/$name');
    return name;
  }

  Future<void> _writeThumb(PdfDocument doc, String path) async {
    try {
      if (doc.pages.isEmpty) return;
      final pg = doc.pages.first;
      const w = 360;
      final h = (w * pg.height / pg.width).round();
      final img = await pg.render(
        width: w,
        height: h,
        fullWidth: w.toDouble(),
        fullHeight: h.toDouble(),
        backgroundColor: const Color(0xFFFFFFFF),
      );
      if (img == null) return;
      final uiImg = await img.createImage();
      img.dispose();
      final bytes = await uiImg.toByteData(format: ui.ImageByteFormat.png);
      uiImg.dispose();
      if (bytes == null) return;
      await File(path).writeAsBytes(bytes.buffer.asUint8List());
    } catch (_) {
      // L'anteprima è facoltativa.
    }
  }

  Future<String> thumbPathOf(String id) async =>
      '${(await dirOf(id)).path}/thumb.png';

  Future<Notebook> load(String id) async {
    final f = File('${(await dirOf(id)).path}/notebook.json');
    return Notebook.fromJson(
        jsonDecode(await f.readAsString()) as Map<String, dynamic>);
  }

  /// Salvataggio sicuro: scrive su un file temporaneo e poi lo rinomina.
  Future<void> save(Notebook nb, {bool fromSync = false}) async {
    final dir = await dirOf(nb.id);
    if (!await dir.exists()) await dir.create(recursive: true);
    await _writeAtomic(File('${dir.path}/notebook.json'), jsonEncode(nb.toJson()));
    await _writeAtomic(
        File('${dir.path}/meta.json'), jsonEncode(NotebookMeta.of(nb).toJson()));
    if (!fromSync) SyncService.instance.onLocalSave(nb);
  }

  Future<void> rename(String id, String title) async {
    final nb = await load(id);
    nb.title = title;
    nb.updated = DateTime.now().millisecondsSinceEpoch;
    await save(nb);
  }

  Future<void> delete(String id, {bool fromSync = false}) async {
    final dir = await dirOf(id);
    if (await dir.exists()) await Trash.put(dir);
    if (!fromSync) SyncService.instance.onLocalDelete(id);
  }

  Future<void> _writeAtomic(File f, String content) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    await tmp.rename(f.path);
  }

  // ---------------------------------------------------------------------------
  // Impostazioni dell'app (penne preferite, colori recenti, modalità penna)

  Future<File> _settingsFile() async {
    final docs = await getApplicationDocumentsDirectory();
    return File('${docs.path}/settings.json');
  }

  Future<Map<String, dynamic>> loadSettings() async {
    try {
      final f = await _settingsFile();
      if (!await f.exists()) return {};
      return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  /// Aggiorna solo le chiavi passate: le altre (es. la chiave Gemini) restano.
  Future<void> saveSettings(Map<String, dynamic> s) async {
    final merged = {...await loadSettings(), ...s};
    await _writeAtomic(await _settingsFile(), jsonEncode(merged));
  }
}
