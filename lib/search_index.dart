import 'dart:convert';
import 'io.dart';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_digital_ink_recognition/google_mlkit_digital_ink_recognition.dart'
    as ink;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'paths.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ai.dart';
import 'media_cache.dart';
import 'models.dart';
import 'office_extras.dart' show WinNative;
import 'more_features.dart' show PenSettings;
import 'scan_ocr.dart';
import 'storage.dart';
import 'web_ink.dart';

/// Indice di ricerca: testo dei PDF, caselle di testo, scrittura a mano
/// riconosciuta e testo letto (OCR) dai PDF scansionati. Tutto sul dispositivo.
class SearchIndex {
  static final Map<String, Future<void>> _running = {};

  static Future<File> _file(String nbId) async =>
      File('${(await Storage.instance.dirOf(nbId)).path}/search.json');

  static Future<Map<String, dynamic>> load(String nbId) async {
    try {
      final f = await _file(nbId);
      if (await f.exists()) return jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  /// Testo di ogni pagina (pageId -> testo), già indicizzato.
  static Future<Map<String, String>> texts(String nbId) async {
    final idx = await load(nbId);
    return idx.map((k, v) => MapEntry(k, '${(v as Map)['t'] ?? ''}'));
  }

  /// Butta l'indice: verrà rifatto (es. dopo aver letto un PDF scansionato).
  static Future<void> forget(String nbId) async {
    try {
      final f = await _file(nbId);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static String _hash(PageModel p) {
    final b = StringBuffer('${p.kind}|${p.src}|${p.pdfIndex}|${p.strokes.length}|');
    for (final s in p.strokes) {
      b.write(s.id);
    }
    for (final it in p.items) {
      b.write('${it.id}${it.text}');
    }
    return md5.convert(utf8.encode(b.toString())).toString();
  }

  /// Aggiorna l'indice del quaderno (solo le pagine cambiate).
  static Future<void> update(Notebook nb, MediaCache media) {
    debugPrint('SI: update called, running=${_running.containsKey(nb.id)}');
    return _running[nb.id] ??= _update(nb, media).whenComplete(() {
      debugPrint('SI: wc');
      _running.remove(nb.id);
    });
  }

  static Future<void> _update(Notebook nb, MediaCache media) async {
    debugPrint('SI: load');
    final idx = await load(nb.id);
    debugPrint('SI: loaded');
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final docs = <String, sf.PdfDocument>{};
    ink.DigitalInkRecognizer? recognizer;
    TextRecognizer? ocr;
    var changed = false;
    // Su Windows (senza ML Kit) uso Gemini gratuito per leggere scrittura a mano e scansioni.
    GeminiClient? gemini;
    if (!Platform.isAndroid) {
      final st = await Storage.instance.loadSettings();
      final key = (st['geminiKey'] as String?)?.trim() ?? '';
      final model = st['geminiModel'] as String? ?? '';
      if (key.isNotEmpty && model.isNotEmpty) gemini = GeminiClient(key, model);
    }
    debugPrint('SI: settings ok');
    var geminiCalls = 0;
    Map<String, List<dynamic>>? scan;
    try {
      for (final p in nb.pages) {
        debugPrint('SI: page ${p.id}');
        final h = _hash(p);
        final old = idx[p.id] as Map?;
        if (old != null && old['h'] == h) continue;
        final parts = <String>[];
        if (p.isPdf) {
          var t = '';
          try {
            final d = docs[p.src] ??=
                sf.PdfDocument(inputBytes: await File('$dir/${p.src}').readAsBytes());
            t = sf.PdfTextExtractor(d)
                .extractText(startPageIndex: p.pdfIndex, endPageIndex: p.pdfIndex)
                .trim();
          } catch (_) {}
          if (t.isEmpty) {
            scan ??= await ScanOcr.load(nb.id);
            t = ScanOcr.pageText(scan, p).trim();
            // la lettura automatica dei PDF scansionati è in corso: ci ripasso dopo
            if (t.isEmpty && ScanOcr.busy.contains(nb.id)) continue;
          }
          if (t.isEmpty && WinNative.available) {
            // PDF scansionato su Windows: OCR offline del sistema.
            try {
              final png = await NotebookMaterial.renderPagePng(p, media, 1600);
              if (png != null) t = (await WinNative.ocr(png)).map((l) => l.$1).join('\n');
            } catch (_) {}
          }
          if (t.isEmpty && Platform.isAndroid) {
            // PDF scansionato: leggo il testo dall'immagine della pagina.
            ocr ??= TextRecognizer(script: TextRecognitionScript.latin);
            t = await _ocrPage(p, media, ocr);
          }
          if (t.isNotEmpty) parts.add(t);
        }
        for (final it in p.items) {
          if ((it.kind == 'text' || it.kind == 'textedit' || it.kind == 'audio') && it.text.isNotEmpty) parts.add(it.text);
        }
        if (p.strokes.isNotEmpty && Platform.isAndroid) {
          recognizer ??= await SearchIndex.recognizer();
          if (recognizer != null) parts.add(await handwriting(p.strokes, recognizer));
        }
        var winInk = false;
        if (p.strokes.isNotEmpty && kIsWeb) {
          final t = await WebInk.handwriting(p.strokes);
          if (t.trim().isNotEmpty) {
            parts.add(t);
            winInk = true;
          }
        }
        if (p.strokes.isNotEmpty && WinNative.available) {
          try {
            final t = await WinNative.ink(p.strokes);
            if (t.trim().isNotEmpty) {
              parts.add(t);
              winInk = true;
            }
          } catch (_) {}
        }
        final needsVision = !Platform.isAndroid &&
            ((p.strokes.isNotEmpty && !winInk) || (p.isPdf && parts.isEmpty));
        if (needsVision) {
          if (gemini == null) continue; // riproverò quando c'è la chiave
          if (geminiCalls > 0) await Future<void>.delayed(const Duration(seconds: 5));
          geminiCalls++;
          try {
            parts.add(await _geminiRead(p, media, gemini));
          } catch (e) {
            debugPrint('Lettura con Gemini rimandata: $e');
            break; // limite gratuito: continuo la prossima volta
          }
        }
        idx[p.id] = {'h': h, 't': parts.where((s) => s.trim().isNotEmpty).join('\n')};
        changed = true;
      }
      idx.removeWhere((k, _) => !nb.pages.any((p) => p.id == k));
      debugPrint('SI: write $changed');
      if (changed) await (await _file(nb.id)).writeAsString(jsonEncode(idx));
      debugPrint('SI: written');
    } catch (e) {
      debugPrint('Indicizzazione interrotta: $e');
    } finally {
      for (final d in docs.values) {
        d.dispose();
      }
      debugPrint('SI: finally');
      recognizer?.close();
      ocr?.close();
      debugPrint('SI: end');
    }
  }

  static Future<ink.DigitalInkRecognizer?> recognizer() async {
    try {
      final mm = ink.DigitalInkRecognizerModelManager();
      final lang = PenSettings.mlkitLang;
      if (!await mm.isModelDownloaded(lang)) {
        final ok = await mm.downloadModel(lang, isWifiRequired: false);
        if (!ok) return null;
      }
      return ink.DigitalInkRecognizer(languageCode: lang);
    } catch (_) {
      return null;
    }
  }

  /// Raggruppa i tratti in righe e riconosce ciascuna riga.
  static Future<String> handwriting(List<Stroke> all, ink.DigitalInkRecognizer r) async {
    final strokes = all.where((s) => s.type != PenType.highlighter && s.length > 1).toList();
    if (strokes.isEmpty) return '';
    final rows = <List<Stroke>>[];
    final bounds = <List<double>>[];
    for (final s in strokes) {
      final b = s.bounds();
      var placed = false;
      for (var i = 0; i < rows.length; i++) {
        final rb = bounds[i];
        final overlap = (b[3] < rb[3] ? b[3] : rb[3]) - (b[1] > rb[1] ? b[1] : rb[1]);
        final hgt = (b[3] - b[1]) < (rb[3] - rb[1]) ? (b[3] - b[1]) : (rb[3] - rb[1]);
        if (overlap > hgt * 0.4) {
          rows[i].add(s);
          rb[1] = rb[1] < b[1] ? rb[1] : b[1];
          rb[3] = rb[3] > b[3] ? rb[3] : b[3];
          placed = true;
          break;
        }
      }
      if (!placed) {
        rows.add([s]);
        bounds.add(List.of(b));
      }
    }
    final out = <String>[];
    for (final row in rows) {
      final i = ink.Ink();
      for (final s in row) {
        final st = ink.Stroke();
        for (var k = 0; k < s.length; k++) {
          st.points.add(ink.StrokePoint(x: s.x(k), y: s.y(k), t: s.st + s.t(k).round()));
        }
        i.strokes.add(st);
      }
      try {
        final c = await r.recognize(i);
        if (c.isNotEmpty) out.add(c.first.text);
      } catch (_) {}
    }
    return out.join('\n');
  }

  static Future<String> _geminiRead(PageModel p, MediaCache media, GeminiClient g) async {
    final png = await NotebookMaterial.renderPagePng(p, media, 1200);
    if (png == null) return '';
    return (await g.generate(
      system: 'Trascrivi fedelmente tutto il testo visibile nella pagina, compresa la scrittura a mano. '
          'Rispondi solo con il testo trascritto, senza commenti.',
      history: [
        {
          'role': 'user',
          'parts': [
            {'text': 'Trascrivi questa pagina:'},
            {
              'inline_data': {'mime_type': 'image/png', 'data': base64Encode(png)}
            },
          ]
        }
      ],
    ))
        .trim();
  }

  static Future<String> _ocrPage(PageModel p, MediaCache media, TextRecognizer ocr) async {
    try {
      final png = await NotebookMaterial.renderPagePng(p, media, 1600);
      if (png == null) return '';
      final tmp = File('${(await getTemporaryDirectory()).path}/ocr_${p.id}.png');
      await tmp.writeAsBytes(png);
      final res = await ocr.processImage(InputImage.fromFilePath(tmp.path));
      await tmp.delete();
      return res.text.trim();
    } catch (_) {
      return '';
    }
  }
}

/// Un risultato della ricerca globale.
class SearchHit {
  SearchHit(this.nbId, this.title, this.pageIndex, this.snippet);
  final String nbId;
  final String title;
  final int pageIndex; // -1 = solo titolo
  final String snippet;
}

Future<List<SearchHit>> searchAll(String query) async {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return [];
  final out = <SearchHit>[];
  for (final m in await Storage.instance.list()) {
    if (m.title.toLowerCase().contains(q)) out.add(SearchHit(m.id, m.title, -1, ''));
    if (m.locked) continue; // il contenuto dei quaderni protetti non compare nella ricerca
    if (m.isSheet || m.isSlides) {
      final d = await Storage.instance.loadOffice(m.id);
      final parts = <String>[];
      if (m.isSheet) {
        for (final sh in (d['sheets'] as List?) ?? const []) {
          final cells = (sh as Map)['cells'] as Map? ?? const {};
          for (final e in cells.entries) {
            final raw = '${(e.value as Map)['v'] ?? ''}';
            if (raw.isNotEmpty && !raw.startsWith('=')) parts.add('${sh['name'] ?? ''}!${e.key}: $raw');
          }
        }
      } else {
        var n = 0;
        for (final sl in (d['slides'] as List?) ?? const []) {
          n++;
          for (final it in ((sl as Map)['items'] as List?) ?? const []) {
            final t = '${(it as Map)['t'] ?? ''}';
            if (t.isNotEmpty) parts.add('Diapositiva $n: $t');
          }
          final notes = '${sl['notes'] ?? ''}';
          if (notes.isNotEmpty) parts.add('Note $n: $notes');
        }
      }
      for (final t in parts) {
        final pos = t.toLowerCase().indexOf(q);
        if (pos < 0) continue;
        final a = (pos - 40).clamp(0, t.length), b = (pos + q.length + 60).clamp(0, t.length);
        out.add(SearchHit(m.id, m.title, 0, t.substring(a, b).replaceAll('\n', ' ')));
        break;
      }
      continue;
    }
    if (m.isDoc) {
      final t = (await Storage.instance.loadDoc(m.id))
          .map((op) => (op as Map)['insert'])
          .whereType<String>()
          .join();
      final pos = t.toLowerCase().indexOf(q);
      if (pos >= 0) {
        final a = (pos - 40).clamp(0, t.length), b = (pos + q.length + 60).clamp(0, t.length);
        out.add(SearchHit(m.id, m.title, 0, t.substring(a, b).replaceAll('\n', ' ')));
      }
      continue;
    }
    final idx = await SearchIndex.load(m.id);
    if (idx.isEmpty) continue;
    Notebook? nb;
    for (final e in idx.entries) {
      final t = '${(e.value as Map)['t'] ?? ''}';
      final pos = t.toLowerCase().indexOf(q);
      if (pos < 0) continue;
      nb ??= await Storage.instance.load(m.id);
      final pi = nb.pages.indexWhere((p) => p.id == e.key);
      if (pi < 0) continue;
      final a = (pos - 40).clamp(0, t.length), b = (pos + q.length + 60).clamp(0, t.length);
      out.add(SearchHit(m.id, m.title, pi, t.substring(a, b).replaceAll('\n', ' ')));
    }
  }
  return out;
}
