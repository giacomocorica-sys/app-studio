import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'io.dart';
import 'models.dart';
import 'scan_ocr.dart';
import 'search_index.dart';
import 'storage.dart';

/// Segnalibri automatici per i PDF che non ne hanno: cerca i titoli nel testo
/// (scritte più grandi o in grassetto, "Kapitel 3", "1.2 Introduzione"…).
/// Il risultato sta in toc_auto.json nella cartella del quaderno.
class AutoToc {
  static final Map<String, Future<List<Map<String, dynamic>>>> _running = {};

  /// Quaderni di cui sto leggendo il testo da una scansione (per mostrarlo).
  static final ValueNotifier<Set<String>> scanning = ValueNotifier(<String>{});

  static Future<File> _file(String id) async => File('${(await Storage.instance.dirOf(id)).path}/toc_auto.json');

  /// Segnalibri già calcolati (null = non ancora calcolati).
  static Future<List<Map<String, dynamic>>?> cached(String id) async {
    try {
      final f = await _file(id);
      if (!await f.exists()) return null;
      return ((jsonDecode(await f.readAsString()) as List)).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {
      return null;
    }
  }

  /// Dimentica i segnalibri automatici (es. dopo aver aggiunto un altro PDF).
  static Future<void> reset(String id) async {
    try {
      final f = await _file(id);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Calcola (una volta sola) i segnalibri automatici del quaderno.
  static Future<List<Map<String, dynamic>>> build(Notebook nb) =>
      _running[nb.id] ??= _build(nb).whenComplete(() => _running.remove(nb.id));

  static Future<List<Map<String, dynamic>>> _build(Notebook nb) async {
    final out = <Map<String, dynamic>>[];
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final srcs = <String>{for (final p in nb.pages) if (p.kind == 'pdf') p.src};
    for (final src in srcs) {
      final f = File('$dir/${src.isEmpty ? 'source.pdf' : src}');
      if (!await f.exists()) continue;
      final bytes = await f.readAsBytes();
      List<List<dynamic>> found;
      try {
        found = kIsWeb ? findHeadings(bytes) : await compute(findHeadings, bytes);
      } catch (_) {
        continue;
      }
      // PDF scansionato: prima riconosco il testo dalle immagini (sul dispositivo)
      if (found.isEmpty && ScanOcr.available) {
        var scanned = false;
        try {
          scanned = kIsWeb ? ScanOcr.isScanned(bytes) : await compute(ScanOcr.isScanned, bytes);
        } catch (_) {}
        if (!scanned) await ScanOcr.markChecked(nb.id);
        if (scanned) {
          scanning.value = {...scanning.value, nb.id};
          try {
            final store = await ScanOcr.run(nb, src);
            found = ScanOcr.headings(nb, src, store);
            await ScanOcr.embed(nb, src, store);
            await SearchIndex.forget(nb.id);
          } catch (e) {
            debugPrint('OCR automatico interrotto: $e');
          } finally {
            scanning.value = {...scanning.value}..remove(nb.id);
          }
        }
      }
      for (final h in found) {
        final idx = nb.pages.indexWhere((p) => p.kind == 'pdf' && p.src == src && p.pdfIndex == h[0]);
        if (idx >= 0) out.add({'t': h[1], 'p': nb.pages[idx].id, 'l': h[2], 'a': 1});
      }
    }
    try {
      await (await _file(nb.id)).writeAsString(jsonEncode(out));
    } catch (_) {}
    return out;
  }

  static final _chapter = RegExp(
      r'^(kapitel|chapter|capitolo|teil|part|parte|sezione|section|abschnitt|lektion|lezione|unit|unità|modul|module|appendix|anhang|appendice)\s+[\divxlcIVXLC]+\b',
      caseSensitive: false);
  static final _numbered = RegExp(r'^(\d{1,2}(\.\d{1,2}){0,3})\.?\s+\p{Lu}', unicode: true);
  static final _onlyNumber = RegExp(r'^[\d\s.\-–/ivxlcIVXLC]+$');

  /// Lavoro pesante (anche in un isolate): [[indicePagina, titolo, livello], …].
  static List<List<dynamic>> findHeadings(Uint8List bytes) {
    final doc = sf.PdfDocument(inputBytes: bytes);
    try {
      final n = doc.pages.count;
      final ex = sf.PdfTextExtractor(doc);
      final pages = <List<sf.TextLine>>[];
      final sizeWeight = <double, int>{};
      for (var i = 0; i < n && i < 1500; i++) {
        List<sf.TextLine> lines;
        try {
          lines = ex.extractTextLines(startPageIndex: i, endPageIndex: i);
        } catch (_) {
          lines = const [];
        }
        pages.add(lines);
        for (final l in lines) {
          final s = (l.fontSize * 2).round() / 2;
          sizeWeight[s] = (sizeWeight[s] ?? 0) + l.text.trim().length;
        }
      }
      if (sizeWeight.isEmpty) return const []; // PDF scansionato: niente testo
      final body = sizeWeight.entries.reduce((a, b) => a.value >= b.value ? a : b).key;

      // testi che si ripetono su molte pagine = intestazioni/piè di pagina, non titoli
      final repeat = <String, int>{};
      for (final lines in pages) {
        for (final t in lines.map((l) => _clean(l.text)).toSet()) {
          repeat[t] = (repeat[t] ?? 0) + 1;
        }
      }

      final cands = <(int, String, double, int)>[]; // pagina, titolo, dimensione, livello da numerazione
      for (var i = 0; i < pages.length; i++) {
        var perPage = 0;
        final lines = pages[i];
        for (var k = 0; k < lines.length && perPage < 3; k++) {
          final l = lines[k];
          final t = _clean(l.text);
          if (t.length < 3 || t.length > 90 || _onlyNumber.hasMatch(t)) continue;
          if ((repeat[t] ?? 0) > 3 && pages.length > 8) continue;
          if (!RegExp(r'\p{L}', unicode: true).hasMatch(t)) continue;
          final bold = l.fontStyle.contains(sf.PdfFontStyle.bold) || l.fontName.toLowerCase().contains('bold');
          final big = l.fontSize >= body * 1.3;
          final chapter = _chapter.hasMatch(t);
          final num = _numbered.firstMatch(t);
          final numbered = num != null && (bold || l.fontSize >= body * 1.1) && t.length <= 70;
          if (!(big || chapter || numbered || (bold && l.fontSize >= body * 1.15 && t.length <= 60))) continue;
          if (t.endsWith(',') || t.endsWith(';')) continue;
          final lvlNum = num != null ? '.'.allMatches(num.group(1)!).length : -1;
          cands.add((i, t, l.fontSize, chapter ? 0 : lvlNum));
          perPage++;
        }
      }
      if (cands.isEmpty) return const [];

      // livelli: dalla numerazione se c'è, altrimenti dalla dimensione del carattere
      final sizes = cands.map((c) => (c.$3 * 2).round() / 2).toSet().toList()..sort((a, b) => b.compareTo(a));
      final out = <List<dynamic>>[];
      String? last;
      for (final c in cands) {
        if (c.$2 == last) continue;
        last = c.$2;
        final lvl = c.$4 >= 0 ? c.$4 : sizes.indexOf((c.$3 * 2).round() / 2).clamp(0, 2);
        out.add([c.$1, c.$2, lvl.clamp(0, 3)]);
        if (out.length >= 400) break;
      }
      // troppi "titoli" in rapporto alle pagine: tengo solo i livelli più alti
      if (out.length > pages.length * 1.5 && out.any((e) => e[2] == 0)) {
        out.removeWhere((e) => (e[2] as int) > 0);
      }
      return out;
    } finally {
      doc.dispose();
    }
  }

  static String _clean(String s) => s.replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[\s.·…_]{3,}\d+$'), '').trim();
}
