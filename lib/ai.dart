import 'dart:convert';
import 'dart:io';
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

  /// Invia testo + immagini delle pagine e restituisce la risposta.
  Future<String> generate({
    required String system,
    required List<Map<String, dynamic>> history,
    String? jsonSchemaHint,
  }) async {
    final body = {
      'systemInstruction': {
        'parts': [
          {'text': system}
        ]
      },
      'contents': history,
      'generationConfig': {
        'temperature': 0.4,
        if (jsonSchemaHint != null) 'responseMimeType': 'application/json',
      },
    };
    final r = await http
        .post(
          Uri.parse('$base/models/$model:generateContent?key=$apiKey'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 120));
    if (r.statusCode != 200) throw GeminiError.from(r);
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final cands = j['candidates'] as List?;
    if (cands == null || cands.isEmpty) {
      throw GeminiError('Nessuna risposta (il contenuto potrebbe essere stato bloccato).');
    }
    final parts = ((cands.first as Map)['content'] as Map?)?['parts'] as List? ?? [];
    return parts.map((p) => (p as Map)['text'] ?? '').join();
  }
}

class GeminiError implements Exception {
  GeminiError(this.message);
  final String message;

  factory GeminiError.from(http.Response r) {
    if (r.statusCode == 429) {
      return GeminiError(
          'Limite gratuito raggiunto per ora. Riprova tra qualche minuto o domani: non ti viene addebitato nulla.');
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
