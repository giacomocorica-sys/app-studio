import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui show ImageByteFormat;
import 'dart:ui' show Rect, Size;
import 'package:flutter/material.dart' show Colors;
import 'package:image/image.dart' as imglib;
import 'package:pdfrx/pdfrx.dart' as rx;
import 'io_helpers.dart' show openPdfFile;

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ai.dart' show NotebookMaterial;
import 'io.dart';
import 'media_cache.dart';
import 'models.dart';
import 'office_extras.dart' show WinNative;
import 'paths.dart';
import 'storage.dart';
import 'web_ocr.dart';

/// Testo dei PDF scansionati: riconosce il testo dalle immagini delle pagine
/// (Android: ML Kit offline; Windows: OCR di sistema; iPhone/web: Tesseract)
/// e lo salva in ocr.json nella cartella del quaderno, pagina per pagina.
/// Serve alla ricerca e ai segnalibri automatici.
class ScanOcr {
  /// Quaderni in lettura ora (la ricerca aspetta invece di rifare l'OCR).
  static final Set<String> busy = {};

  static bool get available => kIsWeb || Platform.isAndroid || WinNative.available;

  static Future<File> _file(String id) async => File('${(await Storage.instance.dirOf(id)).path}/ocr.json');

  /// true se il testo di questo quaderno è già stato letto (anche in parte).
  static Future<bool> done(String id) async {
    try {
      return await (await _file(id)).exists();
    } catch (_) {
      return false;
    }
  }

  /// Segna il quaderno come già controllato (PDF con testo: niente OCR).
  static Future<void> markChecked(String id) async {
    if (!await done(id)) await _save(id, {});
  }

  static String key(PageModel p) => '${p.src}|${p.pdfIndex}';

  /// Righe salvate: chiave "file|pagina" → [[testo, alto, altezza, sinistra, larghezza], …] (in pixel su 1600 di larghezza).
  static Future<Map<String, List<dynamic>>> load(String id) async {
    try {
      final f = await _file(id);
      if (!await f.exists()) return {};
      return Map<String, List<dynamic>>.from(jsonDecode(await f.readAsString()) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<void> _save(String id, Map<String, List<dynamic>> m) async {
    try {
      await (await _file(id)).writeAsString(jsonEncode(m));
    } catch (_) {}
  }

  /// true se la pagina [r.$2] del PDF ha già del testo (non è solo un'immagine).
  static bool pageHasText((Uint8List, int) r) {
    final doc = sf.PdfDocument(inputBytes: r.$1);
    try {
      if (r.$2 >= doc.pages.count) return true;
      return sf.PdfTextExtractor(doc).extractText(startPageIndex: r.$2, endPageIndex: r.$2).trim().length >= 30;
    } catch (_) {
      return true;
    } finally {
      doc.dispose();
    }
  }

  /// Chiavi delle pagine il cui testo è già scritto dentro il PDF.
  static const embeddedKey = '__embedded';

  static bool isEmbedded(Map<String, List<dynamic>> store, PageModel p) =>
      (store[embeddedKey] ?? const []).contains(key(p));

  /// true se il PDF non ha testo (scansione).
  static bool isScanned(Uint8List bytes) {
    final doc = sf.PdfDocument(inputBytes: bytes);
    try {
      final n = math.min(doc.pages.count, 8);
      if (n == 0) return false;
      final ex = sf.PdfTextExtractor(doc);
      var chars = 0;
      for (var i = 0; i < n; i++) {
        try {
          chars += ex.extractText(startPageIndex: i, endPageIndex: i).trim().length;
        } catch (_) {}
      }
      return chars < 30 * n;
    } finally {
      doc.dispose();
    }
  }

  /// Riconosce il testo delle pagine del file [src] che non sono ancora state lette.
  static Future<Map<String, List<dynamic>>> run(Notebook nb, String src, {Set<String>? only}) async {
    final store = await load(nb.id);
    if (!available) return store;
    busy.add(nb.id);
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final media = MediaCache(dir);
    TextRecognizer? mk;
    var sinceSave = 0;
    try {
      for (final p in nb.pages) {
        if (p.kind != 'pdf' || p.src != src || store.containsKey(key(p))) continue;
        if (only != null && !only.contains(key(p))) continue;
        Uint8List? png;
        try {
          png = await NotebookMaterial.renderPagePng(p, media, 1600);
        } catch (_) {}
        if (png == null) continue;
        final lines = <(String, Rect)>[];
        try {
          if (kIsWeb) {
            lines.addAll(await webOcr(png));
          } else if (Platform.isAndroid) {
            mk ??= TextRecognizer(script: TextRecognitionScript.latin);
            final tmp = File('${(await getTemporaryDirectory()).path}/scan_ocr.png');
            await tmp.writeAsBytes(png);
            final res = await mk.processImage(InputImage.fromFilePath(tmp.path));
            for (final b in res.blocks) {
              for (final l in b.lines) {
                lines.add((l.text, l.boundingBox));
              }
            }
          } else if (WinNative.available) {
            for (final l in await WinNative.ocr(png)) {
              lines.add((l.$1, l.$2));
            }
          }
        } catch (_) {
          continue; // riprovo la prossima volta
        }
        lines.sort((a, b) => a.$2.top.compareTo(b.$2.top));
        store[key(p)] = [
          for (final l in lines) [l.$1, l.$2.top.round(), l.$2.height.round(), l.$2.left.round(), l.$2.width.round()]
        ];
        if (++sinceSave >= 5) {
          await _save(nb.id, store);
          sinceSave = 0;
        }
      }
    } finally {
      mk?.close();
      media.dispose();
      await _save(nb.id, store);
      busy.remove(nb.id);
    }
    return store;
  }

  /// Titoli trovati nelle righe riconosciute: [[indicePagina, titolo, livello], …].
  static List<List<dynamic>> headings(Notebook nb, String src, Map<String, List<dynamic>> store) {
    final pages = <int, List<List<dynamic>>>{};
    for (final p in nb.pages) {
      if (p.kind != 'pdf' || p.src != src) continue;
      final l = store[key(p)];
      if (l != null) pages[p.pdfIndex] = l.map((e) => List<dynamic>.from(e as List)).toList();
    }
    if (pages.isEmpty) return const [];
    final hs = <int>[];
    pages.forEach((_, ls) {
      for (final l in ls) {
        final t = '${l[0]}'.trim();
        for (var k = 0; k < math.min(t.length, 40); k++) {
          hs.add((l[2] as num).toInt());
        }
      }
    });
    if (hs.isEmpty) return const [];
    hs.sort();
    final med = hs[hs.length ~/ 2].toDouble();
    final repeat = <String, int>{};
    pages.forEach((_, ls) {
      for (final t in ls.map((l) => '${l[0]}'.trim()).toSet()) {
        repeat[t] = (repeat[t] ?? 0) + 1;
      }
    });
    final chapter = RegExp(
        r'^(kapitel|chapter|capitolo|teil|part|parte|sezione|section|abschnitt|lektion|lezione|unit|unità|modul|module|appendix|anhang|appendice)\s+[\divxlcIVXLC]+\b',
        caseSensitive: false);
    final numbered = RegExp(r'^(\d{1,2}(\.\d{1,2}){0,3})\.?\s+\p{Lu}', unicode: true);
    final onlyNum = RegExp(r'^[\d\s.\-–/ivxlcIVXLC]+$');
    final cands = <(int, String, double, int)>[];
    final idxs = pages.keys.toList()..sort();
    for (final i in idxs) {
      var per = 0;
      for (final l in pages[i]!) {
        if (per >= 3) break;
        final t = '${l[0]}'.replaceAll(RegExp(r'\s+'), ' ').trim();
        final h = (l[2] as num).toDouble();
        if (t.length < 3 || t.length > 80 || onlyNum.hasMatch(t)) continue;
        if ((repeat[t] ?? 0) > 3 && pages.length > 8) continue;
        if (!RegExp(r'\p{L}{2}', unicode: true).hasMatch(t)) continue;
        final big = h >= med * 1.4;
        final ch = chapter.hasMatch(t);
        final nm = numbered.firstMatch(t);
        final isNum = nm != null && h >= med * 1.1 && t.length <= 70;
        if (!(big || (ch && h >= med) || isNum)) continue;
        cands.add((i, t, h, ch ? 0 : (nm != null ? '.'.allMatches(nm.group(1)!).length : -1)));
        per++;
      }
    }
    if (cands.isEmpty) return const [];
    final sizes = cands.map((c) => (c.$3 / 4).round() * 4.0).toSet().toList()..sort((a, b) => b.compareTo(a));
    final out = <List<dynamic>>[];
    String? last;
    for (final c in cands) {
      if (c.$2 == last) continue;
      last = c.$2;
      final int lvl = c.$4 >= 0 ? c.$4 : sizes.indexOf((c.$3 / 4).round() * 4.0).clamp(0, 2).toInt();
      out.add([c.$1, c.$2, lvl.clamp(0, 3)]);
      if (out.length >= 400) break;
    }
    if (out.length > pages.length * 1.5 && out.any((e) => e[2] == 0)) out.removeWhere((e) => (e[2] as int) > 0);
    return out;
  }

  /// Testo di una pagina dalle righe riconosciute.
  static String pageText(Map<String, List<dynamic>> store, PageModel p) =>
      (store[key(p)] ?? const []).map((l) => '${(l as List)[0]}').join('\n');

  /// Scrive il testo riconosciuto, invisibile, dentro il PDF: così si può
  /// selezionare, copiare e cercare come in un PDF normale.
  /// Scrive le righe riconosciute come testo invisibile, ognuna larga quanto la riga vera
  /// (così ogni parola cade sopra la parola della scansione). [k]: da pixel-su-1600 a punti.
  static int drawLines(sf.PdfGraphics g, List<dynamic> lines, double k) {
    var wrote = 0;
    for (final raw in lines) {
      final l = raw as List;
      final h = (l[2] as num).toDouble() * k;
      final x = (l[3] as num).toDouble() * k, y = (l[1] as num).toDouble() * k;
      final w = (l.length > 4 ? (l[4] as num).toDouble() : 1600 - (l[3] as num).toDouble()) * k;
      final txt = '${l[0]}';
      if (txt.trim().isEmpty || h <= 0 || w <= 0) continue;
      var size = math.max(4.0, h * 0.8);
      try {
        final mw = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, size).measureString(txt).width;
        if (mw > 0) size = (size * w / mw).clamp(3.0, h * 1.6);
      } catch (_) {}
      try {
        g.drawString(txt, sf.PdfStandardFont(sf.PdfFontFamily.helvetica, size),
            bounds: Rect.fromLTWH(x, y + (h - size) / 2, w + size, math.max(h, size * 1.3)));
        wrote++;
      } catch (_) {}
    }
    return wrote;
  }

  /// Riconosce le righe di un'immagine: (testo, rettangolo in pixel dell'immagine).
  static Future<List<(String, Rect)>> ocrImage(Uint8List png) async {
    final lines = <(String, Rect)>[];
    if (kIsWeb) {
      lines.addAll(await webOcr(png));
    } else if (Platform.isAndroid) {
      final mk = TextRecognizer(script: TextRecognitionScript.latin);
      try {
        final tmp = File('${(await getTemporaryDirectory()).path}/scan_ocr_r.png');
        await tmp.writeAsBytes(png);
        final res = await mk.processImage(InputImage.fromFilePath(tmp.path));
        for (final b in res.blocks) {
          for (final l in b.lines) {
            lines.add((l.text, l.boundingBox));
          }
        }
      } finally {
        mk.close();
      }
    } else if (WinNative.available) {
      for (final l in await WinNative.ocr(png)) {
        lines.add((l.$1, l.$2));
      }
    }
    lines.sort((a, b) => a.$2.top.compareTo(b.$2.top));
    return lines;
  }

  // solo per le prove automatiche della versione web (?folioTestReread)
  static bool get _testReread => kIsWeb && Uri.base.queryParameters.containsKey('folioTestReread');

  /// Pagine lette con le versioni prima della 3.3.2: il testo c'è ma non è allineato alle parole.
  static List<PageModel> legacy(Notebook nb, Map<String, List<dynamic>> store) => [
        for (final p in nb.pages)
          if (p.isPdf && (store[key(p)]?.isNotEmpty ?? false) && (!isEmbedded(store, p) || _testReread)) p
      ];

  /// Ricrea le pagine scansionate in un PDF nuovo: l'immagine della pagina (senza il vecchio testo)
  /// più il testo riletto e allineato. Restituisce, per id di pagina, la pagina che punta al file nuovo.
  /// Scritte, evidenziazioni e oggetti sopra la pagina restano come sono.
  static Future<Map<String, PageModel>> rebuild(Notebook nb, List<PageModel> pages,
      {void Function(int done, int total)? progress, bool Function()? cancelled}) async {
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final store = await load(nb.id);
    final out = sf.PdfDocument();
    out.pageSettings.margins.all = 0;
    final newSrc = 'src_${DateTime.now().millisecondsSinceEpoch}.pdf';
    final result = <String, PageModel>{};
    final newLines = <String, List<dynamic>>{};
    final opened = <String, rx.PdfDocument>{};
    const wpx = 1800;
    var n = 0;
    try {
      for (final p in pages) {
        if (cancelled?.call() == true) break;
        progress?.call(n, pages.length);
        final d = opened[p.src] ??= await openPdfFile('$dir/${p.src}');
        if (p.pdfIndex >= d.pages.length) continue;
        final pg = d.pages[p.pdfIndex];
        final hpx = (wpx * pg.height / pg.width).round();
        final raw = await pg.render(
            width: wpx, height: hpx, fullWidth: wpx.toDouble(), fullHeight: hpx.toDouble(), backgroundColor: Colors.white);
        if (raw == null) continue;
        final uiImg = await raw.createImage();
        final pngData = await uiImg.toByteData(format: ui.ImageByteFormat.png);
        uiImg.dispose();
        final rgba = Uint8List.fromList(raw.pixels);
        final fmtBgra = raw.format.toString().toLowerCase().contains('bgra');
        raw.dispose();
        if (pngData == null) continue;
        final png = pngData.buffer.asUint8List();
        List<(String, Rect)> lines;
        try {
          lines = await ocrImage(png);
        } catch (_) {
          continue;
        }
        final jpg = await compute(_jpeg, (rgba, wpx, hpx, fmtBgra));
        out.pageSettings.size = Size(pg.width, pg.height);
        final page = out.pages.add();
        page.graphics.drawImage(sf.PdfBitmap(jpg), Rect.fromLTWH(0, 0, pg.width, pg.height));
        final k1600 = 1600 / wpx;
        final stored = [
          for (final l in lines)
            [l.$1, (l.$2.top * k1600).round(), (l.$2.height * k1600).round(), (l.$2.left * k1600).round(), (l.$2.width * k1600).round()]
        ];
        final g = page.graphics;
        g.save();
        g.setTransparency(0);
        drawLines(g, stored, pg.width / 1600);
        g.restore();
        final np = PageModel.fromJson({...p.toJson(), 'src': newSrc, 'pi': out.pages.count - 1});
        newLines[key(np)] = stored;
        result[p.id] = np;
        n++;
      }
      if (result.isEmpty) return result;
      final bytes = Uint8List.fromList(await out.save());
      if (_testReread) {
        final chk = sf.PdfDocument(inputBytes: bytes);
        debugPrint('REREAD lines=${newLines.values.map((l) => l.length).toList()} text="${sf.PdfTextExtractor(chk).extractText().replaceAll('\n', ' | ')}"');
        chk.dispose();
      }
      await File('$dir/$newSrc').writeAsBytes(bytes, flush: true);
      store.addAll(newLines);
      store[embeddedKey] = [...(store[embeddedKey] ?? const []), ...newLines.keys];
      await _save(nb.id, store);
      progress?.call(n, pages.length);
      return result;
    } finally {
      out.dispose();
      for (final d in opened.values) {
        d.dispose();
      }
    }
  }

  static Uint8List _jpeg((Uint8List, int, int, bool) a) {
    final im = imglib.Image.fromBytes(
        width: a.$2, height: a.$3, bytes: a.$1.buffer, numChannels: 4, order: a.$4 ? imglib.ChannelOrder.bgra : imglib.ChannelOrder.rgba);
    return imglib.encodeJpg(im, quality: 82);
  }

  static Future<void> embed(Notebook nb, String src, Map<String, List<dynamic>> store, {Set<String>? only}) async {
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final path = '$dir/${src.isEmpty ? 'source.pdf' : src}';
    final f = File(path);
    if (!await f.exists()) return;
    final doc = sf.PdfDocument(inputBytes: await f.readAsBytes());
    var wrote = 0;
    final wroteKeys = <String>[];
    try {
      for (final p in nb.pages) {
        if (p.kind != 'pdf' || p.src != src || p.pdfIndex >= doc.pages.count) continue;
        if (only != null && !only.contains(key(p))) continue;
        if (isEmbedded(store, p)) continue; // già scritto: non lo duplico
        final lines = store[key(p)];
        if (lines == null || lines.isEmpty) continue;
        wroteKeys.add(key(p));
        final page = doc.pages[p.pdfIndex];
        final size = page.getClientSize();
        final g = page.graphics;
        g.save();
        g.setTransparency(0);
        wrote += drawLines(g, lines, size.width / 1600); // le righe sono in pixel su 1600 di larghezza
        g.restore();
      }
      if (wrote == 0) return;
      final bytes = Uint8List.fromList(await doc.save());
      // file nuovo + rinomina: il PDF eventualmente aperto non si rovina
      final tmp = File('$path.ocr');
      await tmp.writeAsBytes(bytes);
      try {
        await tmp.rename(path);
      } catch (_) {
        try {
          await f.writeAsBytes(bytes);
        } catch (_) {}
        try {
          await tmp.delete();
        } catch (_) {}
      }
      store[embeddedKey] = [...(store[embeddedKey] ?? const []), ...wroteKeys];
      await _save(nb.id, store);
    } finally {
      doc.dispose();
    }
  }
}
