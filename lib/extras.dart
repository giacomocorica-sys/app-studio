import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';

import 'editor_controller.dart';
import 'editor_screen.dart';
import 'ink_renderer.dart';
import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'pdf_cache.dart';
import 'storage.dart';

// -----------------------------------------------------------------------------
// Adesivi: disegni e testi salvati da riusare

class Sticker {
  Sticker(this.id, this.name, this.w, this.h, this.strokes, this.items);
  final String id;
  String name;
  final double w, h;
  final List<Stroke> strokes;
  final List<PageItem> items;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'w': w,
        'h': h,
        's': strokes.map((s) => s.toJson()).toList(),
        'it': items.map((i) => i.toJson()).toList(),
      };

  factory Sticker.fromJson(Map<String, dynamic> j) => Sticker(
        j['id'] as String,
        j['name'] as String? ?? 'Adesivo',
        (j['w'] as num).toDouble(),
        (j['h'] as num).toDouble(),
        ((j['s'] as List?) ?? []).map((e) => Stroke.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
        ((j['it'] as List?) ?? []).map((e) => PageItem.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
      );
}

class StickerStore {
  static Future<File> _file() async => File('${(await Storage.instance.root()).path}/stickers.json');

  static Future<List<Sticker>> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      return (jsonDecode(await f.readAsString()) as List)
          .map((e) => Sticker.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<Sticker> l) async =>
      (await _file()).writeAsString(jsonEncode(l.map((s) => s.toJson()).toList()));

  static Stroke _shift(Stroke s, double dx, double dy, String id) {
    final p = List<double>.from(s.pts);
    for (var i = 0; i + 1 < p.length; i += Stroke.stride) {
      p[i] += dx;
      p[i + 1] += dy;
    }
    return s.copyWithPoints(p, id);
  }

  /// Salva una selezione: la porta all'origine.
  static Future<void> add(String name, List<Stroke> strokes, List<PageItem> items, Rect bounds) async {
    final l = await load();
    l.insert(
      0,
      Sticker(
        newId(),
        name,
        bounds.width,
        bounds.height,
        [for (final s in strokes) _shift(s, -bounds.left, -bounds.top, newId())],
        [
          for (final it in items)
            it.copyWith(id: newId())
              ..x = it.x - bounds.left
              ..y = it.y - bounds.top
        ],
      ),
    );
    await _save(l);
  }

  static Future<void> remove(String id) async {
    final l = await load();
    l.removeWhere((s) => s.id == id);
    await _save(l);
  }

  /// Copia l'adesivo sulla pagina, al centro.
  static void place(EditorController ctl, PageModel page, Sticker st) {
    final scale = st.w > page.w * 0.8 ? page.w * 0.8 / st.w : 1.0;
    final dx = (page.w - st.w * scale) / 2, dy = (page.h - st.h * scale) / 2;
    final before = ctl.snap(page);
    page.strokes = [
      ...page.strokes,
      for (final s in st.strokes)
        () {
          final p = List<double>.from(s.pts);
          for (var i = 0; i + 1 < p.length; i += Stroke.stride) {
            p[i] = p[i] * scale + dx;
            p[i + 1] = p[i + 1] * scale + dy;
          }
          return s.copyWithPoints(p, newId());
        }()
    ];
    page.items = [
      ...page.items,
      for (final it in st.items)
        it.copyWith(id: newId())
          ..x = it.x * scale + dx
          ..y = it.y * scale + dy
          ..w = it.w * scale
          ..h = it.h * scale
          ..fontSize = it.fontSize * scale
    ];
    ctl.commit(page, before);
  }
}

class StickerPreview extends CustomPainter {
  StickerPreview(this.st);
  final Sticker st;

  @override
  void paint(Canvas canvas, Size size) {
    if (st.w <= 0 || st.h <= 0) return;
    final k = (size.width / st.w).clamp(0.0, size.height / st.h);
    canvas.save();
    canvas.translate((size.width - st.w * k) / 2, (size.height - st.h * k) / 2);
    canvas.scale(k);
    for (final it in st.items) {
      if (it.kind == 'text') {
        TextPainter(
          text: TextSpan(text: it.text, style: TextStyle(fontSize: it.fontSize, color: Color(it.color))),
          textDirection: TextDirection.ltr,
        )
          ..layout(maxWidth: it.w)
          ..paint(canvas, Offset(it.x, it.y));
      }
    }
    for (final s in st.strokes) {
      InkRenderer.paintStroke(canvas, s);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant StickerPreview old) => old.st != st;
}

// -----------------------------------------------------------------------------
// Cronologia delle pagine

class HistoryStore {
  static Future<Directory> _dir(String nbId) async =>
      Directory('${(await Storage.instance.dirOf(nbId)).path}/history');

  /// Salva lo stato delle pagine cambiate (al massimo una versione ogni 30 minuti).
  static Future<void> snapshot(Notebook nb) async {
    try {
      final dir = await _dir(nb.id);
      if (!await dir.exists()) await dir.create(recursive: true);
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final p in nb.pages) {
        if (p.strokes.isEmpty && p.items.isEmpty) continue;
        final f = File('${dir.path}/${p.id}.json');
        final list = await f.exists()
            ? (jsonDecode(await f.readAsString()) as List).cast<Map<String, dynamic>>()
            : <Map<String, dynamic>>[];
        final data = {
          's': p.strokes.map((s) => s.toJson()).toList(),
          'it': p.items.map((i) => i.toJson()).toList(),
        };
        final enc = jsonEncode(data);
        if (list.isNotEmpty && jsonEncode(list.last['d']) == enc) continue;
        final entry = {'t': now, 'd': data};
        if (list.isNotEmpty && now - (list.last['t'] as num).toInt() < 30 * 60 * 1000 && list.length > 1) {
          list[list.length - 1] = entry;
        } else {
          list.add(entry);
        }
        while (list.length > 20) {
          list.removeAt(0);
        }
        await f.writeAsString(jsonEncode(list));
      }
    } catch (_) {}
  }

  static Future<List<(int, List<Stroke>, List<PageItem>)>> versions(String nbId, String pageId) async {
    try {
      final f = File('${(await _dir(nbId)).path}/$pageId.json');
      if (!await f.exists()) return [];
      final list = (jsonDecode(await f.readAsString()) as List).cast<Map<String, dynamic>>();
      return [
        for (final e in list.reversed)
          (
            (e['t'] as num).toInt(),
            ((e['d']['s'] as List?) ?? [])
                .map((x) => Stroke.fromJson(Map<String, dynamic>.from(x as Map)))
                .toList(),
            ((e['d']['it'] as List?) ?? [])
                .map((x) => PageItem.fromJson(Map<String, dynamic>.from(x as Map)))
                .toList(),
          )
      ];
    } catch (_) {
      return [];
    }
  }
}

// -----------------------------------------------------------------------------
// Backup completo

class BackupService {
  /// Crea un file .zip con tutti i quaderni, documenti, cartelle e adesivi.
  static Future<String> create() async {
    final root = await Storage.instance.root();
    final tmp = await getTemporaryDirectory();
    final d = DateTime.now();
    final path =
        '${tmp.path}/AppStudio-backup-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.zip';
    final f = File(path);
    if (await f.exists()) await f.delete();
    final enc = ZipFileEncoder();
    enc.create(path);
    await enc.addDirectory(root, includeDirName: false);
    await enc.close();
    return path;
  }

  /// Ripristina: aggiunge i quaderni mancanti e aggiorna quelli più vecchi
  /// del backup. Restituisce quanti quaderni sono cambiati.
  static Future<int> restore(String zipPath) async {
    final root = await Storage.instance.root();
    final tmp = Directory('${(await getTemporaryDirectory()).path}/restore_${DateTime.now().millisecondsSinceEpoch}');
    await tmp.create(recursive: true);
    await extractFileToDisk(zipPath, tmp.path);
    var changed = 0;
    await for (final e in tmp.list()) {
      final name = e.path.split(Platform.pathSeparator).last.split('/').last;
      if (e is File && (name == 'folders.json' || name == 'stickers.json')) {
        final dest = File('${root.path}/$name');
        if (!await dest.exists()) await e.copy(dest.path);
        continue;
      }
      if (e is! Directory) continue;
      final meta = File('${e.path}/meta.json');
      if (!await meta.exists()) continue;
      final bUpd = ((jsonDecode(await meta.readAsString()) as Map)['updated'] as num?)?.toInt() ?? 0;
      final dest = Directory('${root.path}/$name');
      var cur = -1;
      final curMeta = File('${dest.path}/meta.json');
      if (await curMeta.exists()) {
        cur = ((jsonDecode(await curMeta.readAsString()) as Map)['updated'] as num?)?.toInt() ?? 0;
      }
      if (cur >= bUpd) continue;
      if (await dest.exists()) await dest.delete(recursive: true);
      await _copyDir(e, dest);
      changed++;
      try {
        final nb = await Storage.instance.load(name);
        await Storage.instance.save(nb); // così parte anche la sincronizzazione
      } catch (_) {}
    }
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
    return changed;
  }

  static Future<void> _copyDir(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final e in from.list(recursive: false)) {
      final name = e.path.split(Platform.pathSeparator).last.split('/').last;
      if (e is Directory) {
        await _copyDir(e, Directory('${to.path}/$name'));
      } else if (e is File) {
        await e.copy('${to.path}/$name');
      }
    }
  }
}

// -----------------------------------------------------------------------------
// Lettura ad alta voce

class ReadAloud {
  static final FlutterTts _tts = FlutterTts();
  static bool speaking = false;

  static Future<void> speak(String text, {String lang = 'it-IT'}) async {
    await _tts.setLanguage(lang);
    await _tts.setSpeechRate(0.48);
    speaking = true;
    _tts.setCompletionHandler(() => speaking = false);
    await _tts.speak(text);
  }

  static Future<void> stop() async {
    speaking = false;
    await _tts.stop();
  }
}

// -----------------------------------------------------------------------------
// Miniatura di una pagina

class PageThumb extends StatelessWidget {
  const PageThumb({super.key, required this.page, required this.ctl, required this.media, this.width = 90});
  final PageModel page;
  final EditorController ctl;
  final MediaCache media;
  final double width;

  @override
  Widget build(BuildContext context) {
    final px = PdfPageCache.bucketFor(width * MediaQuery.of(context).devicePixelRatio);
    if (page.isPdf) media.pdf(page.src).request(page.pdfIndex, px);
    return SizedBox(
      width: width,
      height: width * page.h / page.w,
      child: CustomPaint(
        painter: PagePainter(page: page, version: ctl.versionOf(page.id), visible: true, media: media, wantPx: px),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Schermo diviso: due quaderni affiancati

class SplitScreen extends StatelessWidget {
  const SplitScreen({super.key, required this.left, required this.right, this.leftPage = 0});
  final String left, right;
  final int leftPage;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final horizontal = size.width >= size.height;
    final divider = Container(
      width: horizontal ? 2 : null,
      height: horizontal ? null : 2,
      color: const Color(0xFFB08D57),
    );
    final a = EditorScreen(notebookId: left, initialPage: leftPage, inSplit: true);
    final b = EditorScreen(notebookId: right, inSplit: true);
    return Scaffold(
      body: horizontal
          ? Row(children: [Expanded(child: a), divider, Expanded(child: b)])
          : Column(children: [Expanded(child: a), divider, Expanded(child: b)]),
    );
  }
}
