import 'dart:async';
import 'dart:convert';
import 'io.dart';

import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:device_calendar/device_calendar.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:google_mlkit_digital_ink_recognition/google_mlkit_digital_ink_recognition.dart' as ink;
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'paths.dart';

import 'editor_controller.dart';
import 'editor_screen.dart';
import 'ink_renderer.dart';
import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'pdf_cache.dart';
import 'search_index.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'v34_tools.dart' show DailyQuestion, dailyQuestionBackground;
import 'io_helpers.dart';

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
        '${tmp.path}/Folio-backup-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.zip';
    final f = File(path);
    if (await f.exists()) await f.delete();
    await zipDirectory(root, path);
    return path;
  }

  /// Ripristina: aggiunge i quaderni mancanti e aggiorna quelli più vecchi
  /// del backup. Restituisce quanti quaderni sono cambiati.
  static Future<int> restore(String zipPath) async {
    final root = await Storage.instance.root();
    final tmp = Directory('${(await getTemporaryDirectory()).path}/restore_${DateTime.now().millisecondsSinceEpoch}');
    await tmp.create(recursive: true);
    await unzipToDir(zipPath, tmp.path);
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

  static String? _deLang;

  /// Tedesco con la voce austriaca se il telefono/PC ce l'ha, altrimenti tedesca.
  static Future<void> speakGerman(String text) async {
    if (_deLang == null) {
      _deLang = 'de-DE';
      try {
        final ok = await _tts.isLanguageAvailable('de-AT');
        if (ok == true || ok == 1) _deLang = 'de-AT';
      } catch (_) {}
    }
    try {
      await speak(text, lang: _deLang!);
    } catch (_) {
      await speak(text, lang: 'de-DE');
    }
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

// -----------------------------------------------------------------------------
// Appuntamenti dal calendario del telefono (Google Calendar, Samsung Calendar…)

class CalendarFill {
  static (DateTime, DateTime)? _range(PageModel p) {
    if (p.date == 0) return null;
    final d = DateTime.fromMillisecondsSinceEpoch(p.date);
    final day = DateTime(d.year, d.month, d.day);
    switch (p.template.dateKind) {
      case 'day':
        return (day, day.add(const Duration(days: 1)));
      case 'week':
        return (day, day.add(const Duration(days: 7)));
      case 'month':
        return (DateTime(d.year, d.month, 1), DateTime(d.year, d.month + 1, 1));
    }
    return null;
  }

  static const _wd = ['lun', 'mar', 'mer', 'gio', 'ven', 'sab', 'dom'];

  static bool hasDatedPages(Notebook nb) => nb.pages.any((p) => _range(p) != null);

  /// Scrive gli appuntamenti sulle pagine con data. Restituisce quante pagine ha aggiornato.
  static Future<int> fill(EditorController ctl, {bool askPermission = true, int? onlyDays}) async {
    if (!Platform.isAndroid) {
      throw 'Gli appuntamenti si leggono dal telefono o dal tablet: poi arrivano anche qui con la sincronizzazione.';
    }
    final plugin = DeviceCalendarPlugin();
    var perm = await plugin.hasPermissions();
    if (!(perm.data ?? false)) {
      if (!askPermission) return 0;
      perm = await plugin.requestPermissions();
      if (!(perm.data ?? false)) throw 'Serve il permesso di leggere il calendario';
    }
    final now = DateTime.now();
    final pages = <PageModel, (DateTime, DateTime)>{};
    for (final p in ctl.notebook.pages) {
      final r = _range(p);
      if (r == null) continue;
      if (onlyDays != null &&
          (r.$2.isBefore(now.subtract(const Duration(days: 1))) || r.$1.isAfter(now.add(Duration(days: onlyDays))))) {
        continue;
      }
      pages[p] = r;
    }
    if (pages.isEmpty) return 0;
    var start = pages.values.first.$1, end = pages.values.first.$2;
    for (final r in pages.values) {
      if (r.$1.isBefore(start)) start = r.$1;
      if (r.$2.isAfter(end)) end = r.$2;
    }
    final events = <(DateTime, bool, String)>[];
    final cals = (await plugin.retrieveCalendars()).data ?? [];
    for (final c in cals) {
      if (c.id == null) continue;
      final res = await plugin.retrieveEvents(c.id, RetrieveEventsParams(startDate: start, endDate: end));
      for (final e in res.data ?? <Event>[]) {
        final s = e.start;
        if (s == null) continue;
        events.add((DateTime.fromMillisecondsSinceEpoch(s.millisecondsSinceEpoch), e.allDay ?? false, e.title ?? ''));
      }
    }
    events.sort((a, b) => a.$1.compareTo(b.$1));
    var changed = 0;
    for (final entry in pages.entries) {
      final p = entry.key;
      final (a, b) = entry.value;
      final kind = p.template.dateKind;
      final lines = <String>[];
      for (final e in events) {
        if (e.$1.isBefore(a) || !e.$1.isBefore(b)) continue;
        final hm = e.$2 ? 'tutto il giorno' : '${e.$1.hour.toString().padLeft(2, '0')}:${e.$1.minute.toString().padLeft(2, '0')}';
        lines.add(switch (kind) {
          'day' => '$hm  ${e.$3}',
          'week' => '${_wd[e.$1.weekday - 1]} ${e.$1.day} · $hm  ${e.$3}',
          _ => '${e.$1.day} · ${e.$3}',
        });
        if (lines.length >= 24) break;
      }
      final id = 'cal_${p.id}';
      final old = p.items.where((i) => i.id == id).firstOrNull;
      final text = lines.isEmpty ? '' : '📅 Appuntamenti\n${lines.join('\n')}';
      if ((old?.text ?? '') == text) continue;
      p.items = p.items.where((i) => i.id != id).toList();
      if (text.isNotEmpty) {
        const fs = 7.5;
        final w = p.w * 0.44;
        final tp = TextPainter(
          text: TextSpan(text: text, style: const TextStyle(fontSize: fs)),
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: w);
        p.items = [
          ...p.items,
          PageItem(
              id: id, kind: 'text', x: p.w - w - 18, y: p.h - tp.height - 22, w: w, h: tp.height + 4,
              text: text, fontSize: fs, color: 0xFF8A6A3B),
        ];
      }
      changed++;
    }
    if (changed > 0) ctl.pagesChanged();
    return changed;
  }
}

// -----------------------------------------------------------------------------
// Testo evidenziato (per le flashcard)

class Highlights {
  static Future<String> collect(Notebook nb, MediaCache media) async {
    final out = StringBuffer();
    for (var i = 0; i < nb.pages.length; i++) {
      final p = nb.pages[i];
      final marks = [
        for (final s in p.strokes)
          if (s.type == PenType.highlighter)
            () {
              final b = s.bounds();
              return Rect.fromLTRB(b[0], b[1], b[2], b[3]).inflate(2);
            }()
      ];
      if (marks.isEmpty) continue;
      final found = <String>[];
      if (p.isPdf) {
        final lines = await media.pdfLines(p.src, p.pdfIndex);
        for (final l in lines) {
          final words = l.words.isEmpty ? [l] : l.words;
          final hit = words.where((w) => marks.any((m) => m.contains(w.bounds.center))).map((w) => w.text).join(' ');
          if (hit.trim().isNotEmpty) found.add(hit.trim());
        }
      }
      for (final it in p.items) {
        if (it.kind == 'text' && marks.any((m) => m.overlaps(it.rect))) found.add(it.text.trim());
      }
      if (found.isNotEmpty) out.writeln('Pagina ${i + 1}: ${found.join(' … ')}');
    }
    return out.toString();
  }
}

// -----------------------------------------------------------------------------
// Modelli personali (un PDF o una foto da usare come foglio)

class CustomTemplate {
  CustomTemplate(this.id, this.name, this.file);
  final String id, name, file;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'file': file};
  factory CustomTemplate.fromJson(Map<String, dynamic> j) =>
      CustomTemplate(j['id'] as String, j['name'] as String, j['file'] as String);
}

class TemplateStore {
  static Future<Directory> dir() async {
    final d = Directory('${(await Storage.instance.root()).path}/templates');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<List<CustomTemplate>> load() async {
    try {
      final f = File('${(await dir()).path}/templates.json');
      if (!await f.exists()) return [];
      return (jsonDecode(await f.readAsString()) as List)
          .map((e) => CustomTemplate.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<CustomTemplate> l) async => File('${(await dir()).path}/templates.json')
      .writeAsString(jsonEncode(l.map((t) => t.toJson()).toList()));

  static Future<String> pathOf(CustomTemplate t) async => '${(await dir()).path}/${t.file}';

  /// Importa un PDF (prima pagina) o una foto, convertita in PDF.
  static Future<void> import(String path, String name) async {
    final id = newId();
    final file = 'tpl_$id.pdf';
    final dest = '${(await dir()).path}/$file';
    final lower = path.toLowerCase();
    if (lower.endsWith('.pdf')) {
      final src = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
      final out = sf.PdfDocument();
      final first = src.pages[0];
      final size = first.size;
      out.pageSettings.margins.all = 0;
      out.pageSettings.size = size;
      final tpl = first.createTemplate();
      out.pages.add().graphics.drawPdfTemplate(tpl, Offset.zero, size);
      await File(dest).writeAsBytes(await out.save());
      out.dispose();
      src.dispose();
    } else {
      final bytes = await File(path).readAsBytes();
      final img = sf.PdfBitmap(bytes);
      final w = 595.0, h = 595.0 * img.height / img.width;
      final doc = sf.PdfDocument();
      doc.pageSettings.margins.all = 0;
      doc.pageSettings.size = Size(w, h);
      doc.pages.add().graphics.drawImage(img, Rect.fromLTWH(0, 0, w, h));
      await File(dest).writeAsBytes(await doc.save());
      doc.dispose();
    }
    final l = await load();
    l.add(CustomTemplate(id, name, file));
    await _save(l);
  }

  static Future<void> remove(CustomTemplate t) async {
    final l = await load();
    l.removeWhere((x) => x.id == t.id);
    await _save(l);
    try {
      await File(await pathOf(t)).delete();
    } catch (_) {}
  }
}

// -----------------------------------------------------------------------------
// Ritagli: una zona della pagina (anche di un PDF) da incollare altrove

class ClipStore {
  static Future<File> _file() async => File('${(await Storage.instance.root()).path}/clip.png');
  static Future<File> _meta() async => File('${(await Storage.instance.root()).path}/clip.json');

  static Future<void> save(Uint8List png, double w, double h) async {
    await (await _file()).writeAsBytes(png);
    await (await _meta()).writeAsString(jsonEncode({'w': w, 'h': h}));
  }

  static Future<(String, double, double)?> last() async {
    final f = await _file(), m = await _meta();
    if (!await f.exists() || !await m.exists()) return null;
    final j = jsonDecode(await m.readAsString()) as Map;
    return (f.path, (j['w'] as num).toDouble(), (j['h'] as num).toDouble());
  }
}

// -----------------------------------------------------------------------------
// Dettatura: parli e il testo compare sulla pagina

class Dictation {
  static final stt.SpeechToText _s = stt.SpeechToText();
  static bool _ready = false;
  static bool get listening => _s.isListening;

  static Future<bool> start(void Function(String words, bool done) onWords, {String locale = 'it_IT'}) async {
    try {
      _ready = _ready || await _s.initialize(onError: (_) {});
      if (!_ready) return false;
      await _s.listen(
        onResult: (r) => onWords(r.recognizedWords, r.finalResult),
        localeId: locale,
        listenFor: const Duration(minutes: 2),
        pauseFor: const Duration(seconds: 6),
        partialResults: true,
        cancelOnError: true,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> stop() async {
    try {
      await _s.stop();
    } catch (_) {}
  }
}

// -----------------------------------------------------------------------------
// Promemoria giornaliero per il ripasso delle flashcard

class StudyReminder {
  // ---- iPhone (web): niente notifiche programmate, uso il Calendario di iPhone (.ics con avviso) ----
  static String _icsTime(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}T${two(t.hour)}${two(t.minute)}00';
  }

  static String _icsEsc(String s) => s.replaceAll('\\', '\\\\').replaceAll('\n', '\\n').replaceAll(',', '\\,').replaceAll(';', '\\;');

  static final List<String> _icsQueue = [];
  static Timer? _icsTimer;

  /// Mette l'evento in coda: dopo un attimo tutti gli eventi in coda finiscono in un solo file .ics.
  static bool _webIcs(String title, String body, DateTime start, DateTime end, {String? rrule, bool allDay = false, bool alarm = true}) {
    final uid = '${DateTime.now().microsecondsSinceEpoch}-${_icsQueue.length}@folio';
    String d(DateTime t) => '${t.year}${t.month.toString().padLeft(2, '0')}${t.day.toString().padLeft(2, '0')}';
    _icsQueue.add([
      'BEGIN:VEVENT',
      'UID:$uid', 'DTSTAMP:${_icsTime(DateTime.now().toUtc())}Z',
      if (allDay) 'DTSTART;VALUE=DATE:${d(start)}' else 'DTSTART:${_icsTime(start)}',
      if (allDay) 'DTEND;VALUE=DATE:${d(end.isAfter(start) ? end : start.add(const Duration(days: 1)))}' else 'DTEND:${_icsTime(end)}',
      if (rrule != null) 'RRULE:$rrule',
      'SUMMARY:${_icsEsc(title)}',
      if (body.isNotEmpty) 'DESCRIPTION:${_icsEsc(body)}',
      if (alarm) ...['BEGIN:VALARM', 'ACTION:DISPLAY', 'DESCRIPTION:${_icsEsc(title)}', 'TRIGGER:-PT0M', 'END:VALARM'],
      'END:VEVENT',
    ].join('\r\n'));
    _icsTimer?.cancel();
    _icsTimer = Timer(const Duration(milliseconds: 400), () {
      final ics = ['BEGIN:VCALENDAR', 'VERSION:2.0', 'PRODID:-//Folio//IT', 'CALSCALE:GREGORIAN', ..._icsQueue, 'END:VCALENDAR'].join('\r\n');
      _icsQueue.clear();
      openIcs(ics, 'folio-promemoria.ics');
    });
    return true;
  }

  static final FlutterLocalNotificationsPlugin _n = FlutterLocalNotificationsPlugin();
  static bool _init = false;

  static Future<void> _ensure() async {
    if (_init) return;
    tzdata.initializeTimeZones();
    // stessi pulsanti della domanda del giorno, anche se il plugin parte da qui
    await _n.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: DailyQuestion.handle,
      onDidReceiveBackgroundNotificationResponse: dailyQuestionBackground,
    );
    _init = true;
  }

  /// Flashcard in scadenza entro [until] in tutti i quaderni.
  static Future<int> dueCount(DateTime until) async {
    var n = 0;
    final limit = until.millisecondsSinceEpoch;
    try {
      for (final m in await Storage.instance.list()) {
        final f = File('${(await Storage.instance.dirOf(m.id)).path}/flashcards.json');
        if (!await f.exists()) continue;
        for (final c in jsonDecode(await f.readAsString()) as List) {
          if ((((c as Map)['due'] as num?) ?? 0) <= limit) n++;
        }
      }
    } catch (_) {}
    return n;
  }

  /// Riprogramma il promemoria (all'avvio e dopo il ripasso).
  static Future<void> refresh() async {
    if (!Platform.isAndroid) return;
    final st = await Storage.instance.loadSettings();
    if (st['remind'] != true) return;
    await schedule((st['remindHour'] as num?)?.toInt() ?? 19, (st['remindMin'] as num?)?.toInt() ?? 0,
        ask: false);
  }

  static Future<bool> schedule(int hour, int minute, {bool ask = true}) async {
    if (kIsWeb) {
      final now = DateTime.now();
      final at = DateTime(now.year, now.month, now.day, hour, minute);
      _webIcs('Ripasso del giorno', 'Apri Folio: le flashcard ti aspettano', at, at.add(const Duration(minutes: 15)), rrule: 'FREQ=DAILY');
      await Storage.instance.saveSettings({'remind': true, 'remindHour': hour, 'remindMin': minute});
      return true;
    }
    if (!Platform.isAndroid) return false;
    await _ensure();
    if (ask) {
      final ok = await _n
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      if (ok == false) return false;
    }
    final now = DateTime.now();
    var at = DateTime(now.year, now.month, now.day, hour, minute);
    if (!at.isAfter(now)) at = at.add(const Duration(days: 1));
    final due = await dueCount(at);
    await _n.cancel(7);
    await _n.zonedSchedule(
      7,
      'Ripasso del giorno',
      due > 0 ? '$due flashcard ti aspettano: bastano pochi minuti' : 'Dai un\'occhiata ai tuoi appunti di oggi',
      tz.TZDateTime.from(at, tz.UTC),
      const NotificationDetails(
        android: AndroidNotificationDetails('ripasso', 'Ripasso flashcard',
            channelDescription: 'Promemoria giornaliero per il ripasso'),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.time,
    );
    await Storage.instance.saveSettings({'remind': true, 'remindHour': hour, 'remindMin': minute});
    return true;
  }

  /// Toglie un promemoria programmato.
  static Future<void> cancel(int id) async {
    if (kIsWeb || !Platform.isAndroid) return;
    await _ensure();
    await _n.cancel(id);
  }

  /// Promemoria singolo (scadenze trovate nelle note).
  static Future<bool> once(int id, String title, String body, DateTime at) async {
    if (kIsWeb) return at.isAfter(DateTime.now()) && _webIcs(title, body, at, at.add(const Duration(minutes: 15)));
    if (!Platform.isAndroid) return false;
    await _ensure();
    final ok = await _n.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
    if (ok == false) return false;
    if (!at.isAfter(DateTime.now())) return false;
    await _n.zonedSchedule(
      id,
      title,
      body,
      tz.TZDateTime.from(at, tz.UTC),
      const NotificationDetails(
        android: AndroidNotificationDetails('scadenze', 'Scadenze dalle note', channelDescription: 'Promemoria trovati nelle note'),
      ),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
    );
    return true;
  }

  /// Aggiunge un evento al calendario del telefono.
  static Future<bool> addEvent(String title, DateTime start, DateTime end, {bool allDay = false, String notes = ''}) async {
    if (kIsWeb) return _webIcs(title, notes, start, end, allDay: allDay, alarm: !allDay);
    if (!Platform.isAndroid) return false;
    final plugin = DeviceCalendarPlugin();
    var perm = await plugin.hasPermissions();
    if (!(perm.data ?? false)) {
      perm = await plugin.requestPermissions();
      if (!(perm.data ?? false)) return false;
    }
    final cals = ((await plugin.retrieveCalendars()).data ?? []).where((c) => c.isReadOnly != true && c.id != null).toList();
    if (cals.isEmpty) return false;
    final cal = cals.firstWhere((c) => c.isDefault == true, orElse: () => cals.first);
    final loc = tz.UTC;
    final ev = Event(cal.id,
        title: title,
        description: notes,
        start: tz.TZDateTime.from(start, loc),
        end: tz.TZDateTime.from(end, loc),
        allDay: allDay);
    final r = await plugin.createOrUpdateEvent(ev);
    return r?.isSuccess ?? false;
  }

  /// Eventi di oggi dal calendario del telefono.
  static Future<List<(String, DateTime)>> todayEvents() async {
    if (!Platform.isAndroid) return [];
    final plugin = DeviceCalendarPlugin();
    var perm = await plugin.hasPermissions();
    if (!(perm.data ?? false)) {
      perm = await plugin.requestPermissions();
      if (!(perm.data ?? false)) return [];
    }
    final now = DateTime.now();
    final s = DateTime(now.year, now.month, now.day), e = s.add(const Duration(days: 1));
    final out = <(String, DateTime)>[];
    for (final c in (await plugin.retrieveCalendars()).data ?? <Calendar>[]) {
      if (c.id == null) continue;
      final res = await plugin.retrieveEvents(c.id, RetrieveEventsParams(startDate: s, endDate: e));
      for (final ev in res.data ?? <Event>[]) {
        if (ev.start != null) out.add((ev.title ?? 'Evento', ev.start!.toLocal()));
      }
    }
    out.sort((a, b) => a.$2.compareTo(b.$2));
    return out;
  }

  static Future<void> disable() async {
    if (Platform.isAndroid) {
      await _ensure();
      await _n.cancel(7);
    }
    await Storage.instance.saveSettings({'remind': false});
  }
}

// -----------------------------------------------------------------------------
// Articoli scientifici da link, DOI o PubMed (Europe PMC e OpenAlex, gratuiti)

class ArticleInfo {
  String doi = '', title = '', journal = '', year = '', pdfUrl = '', landing = '';
  List<String> authors = [];

  /// Citazione in stile Vancouver.
  String get citation {
    final a = authors.length > 6 ? '${authors.take(6).join(', ')}, et al' : authors.join(', ');
    return [
      if (a.isNotEmpty) '$a.',
      if (title.isNotEmpty) '$title.',
      if (journal.isNotEmpty) '$journal${year.isNotEmpty ? '. $year' : ''}.',
      if (doi.isNotEmpty) 'doi:$doi',
    ].join(' ');
  }
}

class ArticleImport {
  static Future<Map<String, dynamic>?> _json(String url) async {
    try {
      final r = await http.get(Uri.parse(url), headers: {'User-Agent': 'Folio/2.3'});
      if (r.statusCode != 200) return null;
      return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<ArticleInfo> resolve(String input) async {
    final s = input.trim();
    final info = ArticleInfo();
    if (s.startsWith('http')) info.landing = s;
    if (RegExp(r'\.pdf(\?|$)', caseSensitive: false).hasMatch(s)) info.pdfUrl = s;
    final doiM = RegExp(r'10\.\d{4,9}/[^\s"<>]+').firstMatch(s);
    if (doiM != null) info.doi = doiM.group(0)!.replaceAll(RegExp(r'[.,;)]+$'), '');
    final pmid = RegExp(r'pubmed\.ncbi\.nlm\.nih\.gov/(\d+)').firstMatch(s)?.group(1) ??
        (RegExp(r'^\d{6,9}$').hasMatch(s) ? s : null);
    final pmc = RegExp(r'PMC\d+', caseSensitive: false).firstMatch(s)?.group(0);
    if (pmid != null || pmc != null) {
      final q = pmid != null ? 'EXT_ID:$pmid%20AND%20SRC:MED' : 'PMCID:${pmc!.toUpperCase()}';
      final j = await _json(
          'https://www.ebi.ac.uk/europepmc/webservices/rest/search?query=$q&format=json&resultType=core');
      final list = ((j?['resultList'] as Map?)?['result'] as List?) ?? [];
      if (list.isNotEmpty) {
        final r = Map<String, dynamic>.from(list.first as Map);
        if (info.doi.isEmpty) info.doi = '${r['doi'] ?? ''}';
        info.title = '${r['title'] ?? ''}'.replaceAll(RegExp(r'\.$'), '');
        info.journal = '${r['journalTitle'] ?? ''}';
        info.year = '${r['pubYear'] ?? ''}';
        final authors = ((r['authorList'] as Map?)?['author'] as List?) ?? [];
        info.authors = [
          for (final a in authors) '${(a as Map)['lastName'] ?? ''} ${a['initials'] ?? ''}'.trim()
        ].where((a) => a.isNotEmpty).toList();
        final urls = ((r['fullTextUrlList'] as Map?)?['fullTextUrl'] as List?) ?? [];
        for (final u in urls) {
          final m = u as Map;
          if (m['documentStyle'] == 'pdf' && m['availabilityCode'] == 'OA' && info.pdfUrl.isEmpty) {
            info.pdfUrl = '${m['url']}';
          }
        }
      }
    }
    if (info.doi.isNotEmpty) {
      final w = await _json('https://api.openalex.org/works/doi:${info.doi}');
      if (w != null) {
        if (info.title.isEmpty) info.title = '${w['title'] ?? ''}';
        if (info.year.isEmpty) info.year = '${w['publication_year'] ?? ''}';
        final src = ((w['primary_location'] as Map?)?['source'] as Map?);
        if (info.journal.isEmpty) info.journal = '${src?['display_name'] ?? ''}';
        if (info.authors.isEmpty) {
          info.authors = [
            for (final a in (w['authorships'] as List?) ?? [])
              () {
                final n = '${((a as Map)['author'] as Map?)?['display_name'] ?? ''}'.trim().split(RegExp(r'\s+'));
                if (n.length < 2) return n.join(' ');
                return '${n.last} ${n.take(n.length - 1).map((p) => p.isEmpty ? '' : p[0]).join()}';
              }()
          ].where((a) => a.isNotEmpty).toList();
        }
        if (info.pdfUrl.isEmpty) {
          final best = w['best_oa_location'] as Map?;
          final pdf = best?['pdf_url'];
          if (pdf != null) info.pdfUrl = '$pdf';
        }
      }
      if (info.landing.isEmpty) info.landing = 'https://doi.org/${info.doi}';
    }
    return info;
  }

  /// Scarica il PDF se è ad accesso libero. Restituisce il percorso o null.
  static Future<String?> download(ArticleInfo a) async {
    if (a.pdfUrl.isEmpty) return null;
    try {
      final r = await http.get(Uri.parse(a.pdfUrl), headers: {'User-Agent': 'Mozilla/5.0 AppStudio'});
      final b = r.bodyBytes;
      if (r.statusCode != 200 || b.length < 1000) return null;
      if (!(b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46)) return null;
      final f = File('${(await getTemporaryDirectory()).path}/articolo_${DateTime.now().millisecondsSinceEpoch}.pdf');
      await f.writeAsBytes(b);
      return f.path;
    } catch (_) {
      return null;
    }
  }
}

// -----------------------------------------------------------------------------
// Totale automatico nel modello "Spese e budget"

class BudgetTotals {
  static const double _m = 36, _top = 104, _row = 22;
  static final Map<String, double?> _cache = {};

  static bool applies(PageModel p) => p.template == PageTemplate.budget && !p.isPdf;

  static List<double> _cols(PageModel p) => [_m, _m + 70, p.w - _m - 170, p.w - _m - 85, p.w - _m];

  static double? _parse(String raw) {
    var t = raw.toLowerCase().replaceAll(RegExp(r'[€\s]'), '');
    t = t.replaceAll('o', '0').replaceAll('l', '1').replaceAll('i', '1').replaceAll('s', '5');
    final neg = t.startsWith('-');
    t = t.replaceAll(RegExp(r'[^0-9,.]'), '');
    if (t.isEmpty) return null;
    // 1.234,50 → 1234.50 ; 12,5 → 12.5
    if (t.contains(',') && t.contains('.')) {
      t = t.lastIndexOf(',') > t.lastIndexOf('.') ? t.replaceAll('.', '').replaceAll(',', '.') : t.replaceAll(',', '');
    } else {
      t = t.replaceAll(',', '.');
    }
    final v = double.tryParse(t);
    if (v == null) return null;
    return neg ? -v : v;
  }

  static String _fmt(double v) {
    final s = v.toStringAsFixed(v == v.roundToDouble() ? 0 : 2).replaceAll('.', ',');
    final parts = s.split(',');
    final intPart = parts[0].replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]}.');
    return parts.length > 1 ? '$intPart,${parts[1]}' : intPart;
  }

  /// Ricalcola entrate, uscite e saldo e li scrive nel riquadro "Totale".
  static Future<bool> update(EditorController ctl, PageModel p, MediaCache media) async {
    if (!applies(p)) return false;
    final c = _cols(p);
    final bottom = p.h - 80;
    // celle: (colonna 0 = entrate, 1 = uscite, riga) → tratti
    final cells = <(int, int), List<Stroke>>{};
    for (final s in p.strokes) {
      if (s.type == PenType.highlighter || s.length < 2) continue;
      final b = s.bounds();
      final cx = (b[0] + b[2]) / 2, cy = (b[1] + b[3]) / 2;
      if (cy < _top || cy > bottom) continue;
      final col = cx >= c[2] && cx < c[3] ? 0 : (cx >= c[3] && cx <= c[4] ? 1 : -1);
      if (col < 0) continue;
      final row = ((cy - _top) / _row).floor();
      (cells[(col, row)] ??= []).add(s);
    }
    var inc = 0.0, out = 0.0;
    var any = false;
    ink.DigitalInkRecognizer? rec;
    try {
      for (final e in cells.entries) {
        final key = '${p.id}:${e.value.map((s) => s.id).join(',')}';
        double? v;
        if (_cache.containsKey(key)) {
          v = _cache[key];
        } else {
          String text = '';
          if (Platform.isAndroid) {
            rec ??= await SearchIndex.recognizer();
            if (rec != null) text = await SearchIndex.handwriting(e.value, rec);
          } else {
            try {
              text = await SmartInk.readHandwriting(e.value, p, media);
            } catch (_) {}
          }
          v = _parse(text);
          _cache[key] = v;
        }
        if (v == null) continue;
        any = true;
        if (e.key.$1 == 0) {
          inc += v;
        } else {
          out += v;
        }
      }
    } finally {
      rec?.close();
    }
    // numeri scritti come testo nelle colonne
    for (final it in p.items) {
      if (it.kind != 'text' || it.id.startsWith('total_')) continue;
      final cx = it.x + it.w / 2, cy = it.y + it.h / 2;
      if (cy < _top || cy > bottom) continue;
      final v = _parse(it.text);
      if (v == null) continue;
      if (cx >= c[2] && cx < c[3]) {
        inc += v;
        any = true;
      } else if (cx >= c[3] && cx <= c[4]) {
        out += v;
        any = true;
      }
    }
    final id = 'total_${p.id}';
    final text = any ? 'Entrate € ${_fmt(inc)}    Uscite € ${_fmt(out)}    Saldo € ${_fmt(inc - out)}' : '';
    final old = p.items.where((i) => i.id == id).firstOrNull;
    if ((old?.text ?? '') == text) return false;
    p.items = p.items.where((i) => i.id != id).toList();
    if (text.isNotEmpty) {
      p.items = [
        ...p.items,
        PageItem(
            id: id, kind: 'text', x: _m + 70, y: p.h - 63, w: p.w - 2 * _m - 80, h: 18, text: text,
            fontSize: 10.5, color: inc - out < 0 ? 0xFFB3261E : 0xFF1B2A4A),
      ];
    }
    ctl.preview(p);
    ctl.pagesChanged();
    return true;
  }
}
