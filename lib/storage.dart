import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show Color;

import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'models.dart';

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
  });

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
      };

  factory NotebookMeta.fromJson(Map<String, dynamic> j) => NotebookMeta(
        id: j['id'] as String,
        title: j['title'] as String? ?? 'Senza titolo',
        updated: (j['updated'] as num?)?.toInt() ?? 0,
        pageCount: (j['pageCount'] as num?)?.toInt() ?? 0,
        hasPdf: j['hasPdf'] as bool? ?? false,
        firstTemplate: PageTemplateInfo.fromName(j['tp'] as String?),
        firstPaper: (j['pa'] as num?)?.toInt() ?? 0xFFFFFFFF,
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
      );
}

class Storage {
  Storage._();
  static final Storage instance = Storage._();

  Directory? _root;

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
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final nb = Notebook(
      id: newId(),
      title: title,
      created: now,
      updated: now,
      hasPdf: false,
      pages: List.generate(
        pages,
        (_) => PageModel(
          id: newId(),
          kind: 'blank',
          w: a4w,
          h: a4h,
          template: template,
          paper: paper,
        ),
      ),
    );
    await (await dirOf(nb.id)).create(recursive: true);
    await save(nb);
    return nb;
  }

  Future<Notebook> importPdf(String sourcePath, String title) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = newId();
    final dir = await dirOf(id);
    await dir.create(recursive: true);
    final dest = '${dir.path}/source.pdf';
    await File(sourcePath).copy(dest);
    final doc = await PdfDocument.openFile(dest);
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
    );
    await save(nb);
    return nb;
  }

  /// Copia un altro PDF nel quaderno e restituisce le sue pagine (per unire file).
  Future<List<PageModel>> addPdf(String nbId, String sourcePath) async {
    final dir = await dirOf(nbId);
    final name = 'src_${newId()}.pdf';
    final dest = '${dir.path}/$name';
    await File(sourcePath).copy(dest);
    final doc = await PdfDocument.openFile(dest);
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
  Future<void> save(Notebook nb) async {
    final dir = await dirOf(nb.id);
    if (!await dir.exists()) await dir.create(recursive: true);
    await _writeAtomic(File('${dir.path}/notebook.json'), jsonEncode(nb.toJson()));
    await _writeAtomic(
        File('${dir.path}/meta.json'), jsonEncode(NotebookMeta.of(nb).toJson()));
  }

  Future<void> rename(String id, String title) async {
    final nb = await load(id);
    nb.title = title;
    nb.updated = DateTime.now().millisecondsSinceEpoch;
    await save(nb);
  }

  Future<void> delete(String id) async {
    final dir = await dirOf(id);
    if (await dir.exists()) await dir.delete(recursive: true);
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

  Future<void> saveSettings(Map<String, dynamic> s) async {
    await _writeAtomic(await _settingsFile(), jsonEncode(s));
  }
}
