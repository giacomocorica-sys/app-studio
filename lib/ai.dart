import 'dart:convert';
import 'io.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'storage.dart';

/// Collegamento a Gemini (piano gratuito, chiave personale senza fatturazione).
class GeminiClient {
  GeminiClient(this.apiKey, this.model);
  final String apiKey;
  final String model;

  static const String base = 'https://generativelanguage.googleapis.com/v1beta';

  /// Modelli disponibili per la chiave (solo quelli che generano testo).
  static Future<List<String>> listModels(String key) async {
    final r = await http.get(Uri.parse('$base/models?key=$key&pageSize=100'));
    if (r.statusCode != 200) throw GeminiError.from(r);
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final out = <String>[];
    for (final m in (j['models'] as List? ?? [])) {
      final mm = m as Map<String, dynamic>;
      final methods = (mm['supportedGenerationMethods'] as List? ?? []).cast<String>();
      final name = (mm['name'] as String).replaceFirst('models/', '');
      if (methods.contains('generateContent') && name.startsWith('gemini')) {
        out.add(name);
      }
    }
    out.sort();
    return out;
  }

  /// Modello usato davvero nell'ultima risposta (può essere diverso da quello scelto
  /// se quello scelto ha finito la quota gratuita).
  static final ValueNotifier<String> activeModel = ValueNotifier<String>('');
  static final Map<String, DateTime> _busy = {};
  static List<String>? _models;
  static String _modelsKey = '';

  static int _rank(String n) {
    final lite = n.contains('lite'), prev = n.contains('preview') || n.contains('exp');
    if (n.contains('flash') && !lite && !prev) return 0;
    if (n.contains('flash') && lite && !prev) return 1;
    if (n.contains('flash')) return 2;
    if (n.contains('pro') && !prev) return 3;
    return 4;
  }

  static double _ver(String n) {
    final m = RegExp(r'gemini-(\d+(?:\.\d+)?)').firstMatch(n);
    return m == null ? 0 : double.tryParse(m.group(1)!) ?? 0;
  }

  Future<List<String>> _candidates() async {
    if (_models == null || _modelsKey != apiKey) {
      try {
        final all = await listModels(apiKey);
        final bad = RegExp(r'image|tts|audio|live|embedding|robotics|computer-use|native|vision|aqa');
        final l = all.where((m) => !bad.hasMatch(m)).toList()
          ..sort((a, b) {
            final r = _rank(a) - _rank(b);
            if (r != 0) return r;
            final v = _ver(b).compareTo(_ver(a));
            return v != 0 ? v : a.length - b.length;
          });
        _models = l.take(12).toList();
        _modelsKey = apiKey;
      } catch (_) {
        _models = [];
      }
    }
    final now = DateTime.now();
    final order = <String>[model, ...(_models ?? []).where((m) => m != model)];
    final free = order.where((m) => !(_busy[m]?.isAfter(now) ?? false)).toList();
    return free;
  }

  static double _retrySeconds(String body) {
    try {
      final j = jsonDecode(body) as Map;
      for (final d in ((j['error'] as Map?)?['details'] as List? ?? [])) {
        final rd = (d as Map)['retryDelay'];
        if (rd is String) return double.tryParse(rd.replaceAll('s', '')) ?? 0;
      }
    } catch (_) {}
    final m = RegExp(r'retry in ([\d.]+)s', caseSensitive: false).firstMatch(body);
    return m == null ? 0 : double.tryParse(m.group(1)!) ?? 0;
  }

  static void _notify(String text) {
    final ms = geminiMessenger.currentState;
    if (ms == null) return;
    ms.showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 5)));
  }

  /// Invia testo + immagini delle pagine e restituisce la risposta.
  /// Se il modello scelto ha finito la quota (429), non risponde o è stato ritirato,
  /// passa da solo al modello successivo (anche Flash-Lite) e lo dice con un avviso.
  Future<String> generate({
    required String system,
    required List<Map<String, dynamic>> history,
    String? jsonSchemaHint,
    bool search = false,
  }) async {
    final body = jsonEncode({
      // ricerca Google (dati aggiornati): gratuita con un limite giornaliero
      if (search) 'tools': [
        {'google_search': {}}
      ],
      'systemInstruction': {
        'parts': [
          {'text': system}
        ]
      },
      'contents': history,
      'generationConfig': {
        'temperature': 0.4,
        if (jsonSchemaHint != null && !search) 'responseMimeType': 'application/json',
      },
    });
    final tried = <String>[];
    final skipped = <String>[];
    GeminiError? last;
    var waited = false;
    for (var n = 0; n < 10; n++) {
      final cands = (await _candidates()).where((m) => !tried.contains(m)).toList();
      if (cands.isEmpty) {
        // tutti al limite: se Google chiede di aspettare poco, aspetto e riprovo una volta
        final soon = _busy.entries.where((e) => e.value.isAfter(DateTime.now())).toList()
          ..sort((a, b) => a.value.compareTo(b.value));
        if (!waited && soon.isNotEmpty) {
          final w = soon.first.value.difference(DateTime.now());
          if (w.inSeconds <= 35) {
            waited = true;
            await Future.delayed(w + const Duration(milliseconds: 300));
            tried.clear();
            continue;
          }
        }
        break;
      }
      final m = cands.first;
      tried.add(m);
      http.Response r;
      try {
        r = await http
            .post(
              Uri.parse('$base/models/$m:generateContent?key=$apiKey'),
              headers: {'Content-Type': 'application/json'},
              body: body,
            )
            .timeout(const Duration(seconds: 120));
      } catch (_) {
        _busy[m] = DateTime.now().add(const Duration(minutes: 5));
        skipped.add('$m (non risponde)');
        last = GeminiError('Gemini non risponde: controlla la connessione e riprova.');
        continue;
      }
      if (r.statusCode == 200) {
        final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
        final cands2 = j['candidates'] as List?;
        if (cands2 == null || cands2.isEmpty) {
          throw GeminiError('Nessuna risposta (il contenuto potrebbe essere stato bloccato).');
        }
        final parts = ((cands2.first as Map)['content'] as Map?)?['parts'] as List? ?? [];
        final prev = activeModel.value;
        activeModel.value = m;
        if (m != prev) {
          if (m != model) {
            _notify('🤖 Gemini: $model è al limite, ora uso $m');
          } else if (prev.isNotEmpty) {
            _notify('🤖 Gemini: di nuovo $m');
          }
        }
        return parts
            .where((p) => (p as Map)['thought'] != true)
            .map((p) => (p as Map)['text'] ?? '')
            .join();
      }
      final txt = utf8.decode(r.bodyBytes);
      if (r.statusCode == 429 || txt.contains('RESOURCE_EXHAUSTED')) {
        final sec = _retrySeconds(txt);
        final zero = RegExp(r'limit: ?0\b').hasMatch(txt);
        _busy[m] = DateTime.now().add(zero
            ? const Duration(hours: 12)
            : sec > 0
                ? Duration(milliseconds: (sec * 1000).round() + 500)
                : const Duration(minutes: 1));
        skipped.add('$m (quota)');
        last = GeminiError.from(r);
        continue;
      }
      if (r.statusCode == 404 || r.statusCode == 500 || r.statusCode == 503) {
        _busy[m] = DateTime.now().add(Duration(minutes: r.statusCode == 404 ? 24 * 60 : 2));
        skipped.add('$m (${r.statusCode})');
        last = GeminiError.from(r);
        continue;
      }
      throw GeminiError.from(r);
    }
    if (skipped.isNotEmpty) {
      throw GeminiError('${last?.message ?? 'Gemini non disponibile.'}\nModelli provati: ${skipped.join(', ')}');
    }
    throw last ?? GeminiError('Gemini non disponibile, riprova tra poco.');
  }
}

/// Per mostrare gli avvisi di Gemini (cambio di modello) da qualsiasi schermata.
final GlobalKey<ScaffoldMessengerState> geminiMessenger = GlobalKey<ScaffoldMessengerState>();

class GeminiError implements Exception {
  GeminiError(this.message);
  final String message;

  factory GeminiError.from(http.Response r) {
    if (r.statusCode == 429) {
      return GeminiError(
          'Limite gratuito di Gemini raggiunto per tutti i modelli di questa chiave. Riprova tra qualche minuto o domani: non ti viene addebitato nulla.');
    }
    if (r.statusCode == 400 || r.statusCode == 403) {
      try {
        final m = (jsonDecode(r.body) as Map)['error']['message'];
        return GeminiError('Errore della chiave o della richiesta: $m');
      } catch (_) {}
    }
    return GeminiError('Errore ${r.statusCode}: ${r.reasonPhrase ?? ''}');
  }

  @override
  String toString() => message;
}

/// Prepara il materiale del quaderno per l'AI: testo dei PDF, caselle di
/// testo e immagini delle pagine (così Gemini legge anche la scrittura a mano).
class NotebookMaterial {
  static Future<List<Map<String, dynamic>>> parts(
    Notebook nb,
    MediaCache media,
    List<int> pageIndices, {
    int maxImages = 16,
  }) async {
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final parts = <Map<String, dynamic>>[];
    final sources = <String, sf.PdfDocument>{};
    try {
      var images = 0;
      for (final i in pageIndices) {
        final p = nb.pages[i];
        final buf = StringBuffer('--- Pagina ${i + 1} ---\n');
        if (p.isPdf) {
          try {
            final doc = sources[p.src] ??= sf.PdfDocument(
                inputBytes: await File('$dir/${p.src}').readAsBytes());
            final t = sf.PdfTextExtractor(doc)
                .extractText(startPageIndex: p.pdfIndex, endPageIndex: p.pdfIndex);
            if (t.trim().isNotEmpty) buf.writeln(t.trim());
          } catch (_) {}
        }
        for (final it in p.items) {
          if (it.kind == 'audio' && it.text.trim().isNotEmpty) {
            buf.writeln('[Trascrizione nota vocale]: ${it.text.trim()}');
          }
          if (it.kind == 'text' && it.text.trim().isNotEmpty) {
            buf.writeln('[Nota scritta]: ${it.text.trim()}');
          }
        }
        parts.add({'text': buf.toString()});
        final hasInk = p.strokes.isNotEmpty || p.items.any((it) => it.kind == 'image');
        if (hasInk && images < maxImages) {
          final png = await renderPagePng(p, media, 1100);
          if (png != null) {
            images++;
            parts.add({
              'text': 'Immagine della pagina ${i + 1} con scrittura a mano e annotazioni:'
            });
            parts.add({
              'inline_data': {'mime_type': 'image/png', 'data': base64Encode(png)}
            });
          }
        }
      }
    } finally {
      for (final d in sources.values) {
        d.dispose();
      }
    }
    return parts;
  }

  static Future<Uint8List?> renderPagePng(
      PageModel p, MediaCache media, int widthPx) async {
    if (p.isPdf) {
      final cache = media.pdf(p.src);
      cache.request(p.pdfIndex, 1400);
      for (var k = 0; k < 40 && !cache.has(p.pdfIndex, 1400); k++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    final h = (widthPx * p.h / p.w).round();
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    PagePainter.paintPage(
        canvas, Size(widthPx.toDouble(), h.toDouble()), p, media, 1400);
    final img = await rec.endRecording().toImage(widthPx, h);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bytes?.buffer.asUint8List();
  }
}
