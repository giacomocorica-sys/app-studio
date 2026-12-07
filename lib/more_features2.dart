// Folio 3.0 — documenti: esporta tutto, confronta PDF, quaderno → Word,
// PDF con testo cercabile, statistica in Excel, PDF → diapositive, codice QR,
// articolo web → documento, mappa concettuale, tabella disegnata a mano.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart' as pdfrx;
import 'package:qr/qr.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ai.dart';
import 'export.dart';
import 'folio_plus.dart';
import 'formulas.dart';
import 'media_cache.dart';
import 'models.dart';
import 'office_extras.dart' show Revisions, DocChange, WinNative;
import 'search_index.dart';
import 'sheet_model.dart';
import 'slides_model.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'word_doc.dart';

void _snack(BuildContext context, String s) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3)));

String _safe(String s) {
  final t = s.replaceAll(RegExp(r'[^\p{L}\p{N} ._-]', unicode: true), '').trim();
  return t.isEmpty ? 'File' : t;
}

// =============================================================================
// 18. Esporta tutti i file insieme (ZIP)

class ExportAll {
  static Future<void> run(BuildContext context) async {
    final metas = (await Storage.instance.list()).where((m) => !m.locked).toList();
    if (!context.mounted) return;
    final progress = ValueNotifier<String>('');
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Esporto tutto…'),
        content: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [const LinearProgressIndicator(), const SizedBox(height: 8), Text(v)])),
      ),
    );
    try {
      final tmp = Directory('${(await getTemporaryDirectory()).path}/esporta_tutto');
      if (await tmp.exists()) await tmp.delete(recursive: true);
      await tmp.create(recursive: true);
      final used = <String>{};
      String unique(String base, String ext) {
        var n = '$base.$ext';
        var i = 2;
        while (used.contains(n)) {
          n = '$base ($i).$ext';
          i++;
        }
        used.add(n);
        return n;
      }

      var k = 0;
      for (final m in metas) {
        k++;
        progress.value = '$k di ${metas.length}: ${m.title}';
        try {
          final dir = (await Storage.instance.dirOf(m.id)).path;
          final base = _safe(m.title);
          if (m.isDoc) {
            final nb = await Storage.instance.load(m.id);
            await WordDoc.write(await Storage.instance.loadDoc(m.id), dir, '${tmp.path}/${unique(base, 'docx')}', header: nb.docHeader, footer: nb.docFooter);
          } else if (m.isSheet) {
            await File('${tmp.path}/${unique(base, 'xlsx')}').writeAsBytes(Workbook.fromJson(await Storage.instance.loadOffice(m.id)).toXlsx());
          } else if (m.isSlides) {
            await File('${tmp.path}/${unique(base, 'pptx')}').writeAsBytes(await PptxExport.build(Deck.fromJson(await Storage.instance.loadOffice(m.id)), dir));
          } else {
            final nb = await Storage.instance.load(m.id);
            final media = MediaCache(dir);
            final p = await PdfExporter.export(nb, media: media);
            await File(p).copy('${tmp.path}/${unique(base, 'pdf')}');
            media.dispose();
          }
        } catch (_) {}
      }
      final d = DateTime.now();
      final zip = '${(await getTemporaryDirectory()).path}/Folio-tutti-i-file-${d.year}-${d.month}-${d.day}.zip';
      final enc = ZipFileEncoder()..create(zip);
      await enc.addDirectory(tmp, includeDirName: false);
      await enc.close();
      if (context.mounted) Navigator.of(context).pop();
      await Share.shareXFiles([XFile(zip)], text: '${metas.length} file esportati da Folio');
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context).pop();
        _snack(context, 'Esportazione non riuscita: $e');
      }
    }
  }
}

// =============================================================================
// 19. Confronta due PDF (o due documenti Word)

class CompareScreen extends StatelessWidget {
  const CompareScreen({super.key, required this.titleA, required this.titleB, required this.pages});
  final String titleA, titleB;
  final List<(int, List<DocChange>)> pages;

  static Future<List<String>> _pdfPages(String path) async {
    final doc = sf.PdfDocument(inputBytes: await File(path).readAsBytes());
    try {
      final ex = sf.PdfTextExtractor(doc);
      return [for (var i = 0; i < doc.pages.count; i++) ex.extractText(startPageIndex: i, endPageIndex: i)];
    } finally {
      doc.dispose();
    }
  }

  static Future<String?> _pickPdf(BuildContext context, String title) async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(title: Text(title), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'folio'), child: const Text('Da Folio')),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'file'), child: const Text('Da un file')),
      ]),
    );
    if (choice == null || !context.mounted) return null;
    if (choice == 'file') {
      final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
      return r?.files.single.path;
    }
    final pdfs = (await Storage.instance.list()).where((m) => m.hasPdf).toList();
    if (!context.mounted) return null;
    final m = await showModalBottomSheet<NotebookMeta>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        builder: (_, sc) => ListView(controller: sc, children: [for (final x in pdfs) ListTile(title: Text(x.title), onTap: () => Navigator.pop(ctx, x))]),
      ),
    );
    return m == null ? null : Storage.instance.pdfPathOf(m.id);
  }

  static Future<void> pdfs(BuildContext context) async {
    final a = await _pickPdf(context, 'Primo PDF (versione vecchia)');
    if (a == null || !context.mounted) return;
    final b = await _pickPdf(context, 'Secondo PDF (versione nuova)');
    if (b == null || !context.mounted) return;
    final res = await withProgress(context, 'Confronto i documenti…', () async {
      final pa = await _pdfPages(a), pb = await _pdfPages(b);
      // confronto sul testo intero, poi attribuzione alla pagina del secondo PDF
      final out = <(int, List<DocChange>)>[];
      for (var i = 0; i < math.max(pa.length, pb.length); i++) {
        final ch = Revisions.diff(i < pa.length ? pa[i] : '', i < pb.length ? pb[i] : '');
        if (ch.isNotEmpty) out.add((i + 1, ch));
      }
      return out;
    });
    if (res == null || !context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => CompareScreen(titleA: a.split(Platform.pathSeparator).last, titleB: b.split(Platform.pathSeparator).last, pages: res)));
  }

  static Future<void> docs(BuildContext context, String currentId, String currentText) async {
    final others = (await Storage.instance.list()).where((m) => m.isDoc && m.id != currentId).toList();
    if (!context.mounted) return;
    final m = await showModalBottomSheet<NotebookMeta>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(title: Text('Confronta con…', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final x in others) ListTile(title: Text(x.title), onTap: () => Navigator.pop(ctx, x)),
        ]),
      ),
    );
    if (m == null || !context.mounted) return;
    final other = (await Storage.instance.loadDoc(m.id)).map((op) => (op as Map)['insert']).whereType<String>().join();
    final ch = Revisions.diff(other, currentText);
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CompareScreen(titleA: m.title, titleB: 'questo documento', pages: [(0, ch)])));
  }

  @override
  Widget build(BuildContext context) {
    final total = pages.fold<int>(0, (a, p) => a + p.$2.length);
    return Scaffold(
      appBar: AppBar(title: Text('Differenze: $total')),
      body: pages.isEmpty
          ? const Center(child: Text('Nessuna differenza nel testo'))
          : ListView(padding: const EdgeInsets.all(12), children: [
              Text('Rosso barrato: solo in "$titleA". Verde: solo in "$titleB".', style: Theme.of(context).textTheme.bodySmall),
              for (final p in pages) ...[
                if (p.$1 > 0) Padding(padding: const EdgeInsets.only(top: 14, bottom: 4), child: Text('Pagina ${p.$1}', style: const TextStyle(fontWeight: FontWeight.w700))),
                for (final c in p.$2)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(10),
                      child: Text.rich(TextSpan(children: [
                        if (c.removed.trim().isNotEmpty)
                          TextSpan(text: c.removed.trim(), style: const TextStyle(color: Color(0xFFC62828), decoration: TextDecoration.lineThrough)),
                        if (c.removed.trim().isNotEmpty && c.inserted.trim().isNotEmpty) const TextSpan(text: '  →  '),
                        if (c.inserted.trim().isNotEmpty) TextSpan(text: c.inserted.trim(), style: const TextStyle(color: Color(0xFF1D6F42))),
                      ])),
                    ),
                  ),
              ],
            ]),
    );
  }
}

// =============================================================================
// 16. Quaderno → documento Word modificabile

class NotebookToWord {
  static Future<String?> run(BuildContext context, Notebook nb, MediaCache media) async {
    return withProgress(context, 'Converto il quaderno in Word…', () async {
      final ops = <Map<String, dynamic>>[
        {'insert': '${nb.title}\n', 'attributes': {'header': 1}}
      ];
      final dir = (await Storage.instance.dirOf(nb.id)).path;
      await SearchIndex.update(nb, media);
      final texts = await SearchIndex.texts(nb.id);
      for (var i = 0; i < nb.pages.length; i++) {
        final p = nb.pages[i];
        ops.add({'insert': 'Pagina ${i + 1}\n', 'attributes': {'header': 2}});
        final blocks = <(double, Map<String, dynamic>)>[];
        for (final it in p.items) {
          if ((it.kind == 'text' || it.kind == 'textedit') && it.text.trim().isNotEmpty) {
            blocks.add((it.y, {'insert': '${it.text.trim()}\n'}));
          } else if (it.kind == 'image' && it.file.isNotEmpty && File('$dir/${it.file}').existsSync()) {
            final name = 'img_${newId()}.${it.file.split('.').last}';
            blocks.add((it.y, {'insert': {'image': name}}));
            blocks.add((it.y + 0.1, {'insert': '\n'}));
            await File('$dir/${it.file}').copy('$dir/__w_$name');
          }
        }
        if (p.strokes.isNotEmpty) {
          var t = '';
          try {
            t = await SmartInk.readHandwriting(p.strokes, p, media);
          } catch (_) {}
          if (t.trim().isNotEmpty) {
            final top = p.strokes.map((s) => s.bounds()[1]).reduce(math.min);
            blocks.add((top, {'insert': '${t.trim()}\n'}));
          }
        }
        if (p.isPdf) {
          final t = texts[p.id] ?? '';
          if (t.trim().isNotEmpty && blocks.isEmpty) blocks.add((0, {'insert': '${t.trim()}\n'}));
        }
        blocks.sort((a, b) => a.$1.compareTo(b.$1));
        ops.addAll(blocks.map((b) => b.$2));
      }
      final doc = await Storage.instance.createDoc('${nb.title} (Word)', ops, folder: nb.folder);
      // sposta le immagini nella cartella del nuovo documento
      final ndir = (await Storage.instance.dirOf(doc.id)).path;
      for (final f in Directory(dir).listSync().whereType<File>().where((f) => f.path.contains('__w_'))) {
        final name = f.path.split(Platform.pathSeparator).last.split('/').last.replaceFirst('__w_', '');
        await f.copy('$ndir/$name');
        await f.delete();
      }
      return doc.id;
    });
  }
}

// =============================================================================
// 17. PDF con testo cercabile (OCR invisibile)

class OcrLayer {
  static Future<String> apply(String pdfPath, Notebook nb, MediaCache media, {void Function(String)? progress}) async {
    final doc = sf.PdfDocument(inputBytes: await File(pdfPath).readAsBytes());
    TextRecognizer? ocr;
    try {
      final ex = sf.PdfTextExtractor(doc);
      for (var i = 0; i < doc.pages.count && i < nb.pages.length; i++) {
        final existing = ex.extractText(startPageIndex: i, endPageIndex: i).trim();
        final p = nb.pages[i];
        if (existing.length > 50 && p.strokes.isEmpty) continue;
        progress?.call('Pagina ${i + 1} di ${doc.pages.count}');
        final png = await NotebookMaterial.renderPagePng(p, media, 1800);
        if (png == null) continue;
        final page = doc.pages[i];
        final size = page.getClientSize();
        final codec = await ui.instantiateImageCodec(png);
        final img = (await codec.getNextFrame()).image;
        final kx = size.width / img.width, ky = size.height / img.height;
        final lines = <(String, Rect)>[];
        if (WinNative.available) {
          for (final l in await WinNative.ocr(png)) {
            lines.add((l.$1, l.$2));
          }
        } else if (Platform.isAndroid) {
          ocr ??= TextRecognizer(script: TextRecognitionScript.latin);
          final tmp = File('${(await getTemporaryDirectory()).path}/ocr_layer.png');
          await tmp.writeAsBytes(png);
          final res = await ocr.processImage(InputImage.fromFilePath(tmp.path));
          for (final b in res.blocks) {
            for (final l in b.lines) {
              lines.add((l.text, l.boundingBox));
            }
          }
        }
        final g = page.graphics;
        g.save();
        g.setTransparency(0);
        for (final l in lines) {
          final h = l.$2.height * ky;
          final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, math.max(4, h * 0.8));
          try {
            g.drawString(l.$1, font, bounds: Rect.fromLTWH(l.$2.left * kx, l.$2.top * ky, l.$2.width * kx, h));
          } catch (_) {}
        }
        g.restore();
      }
      final out = pdfPath.replaceAll(RegExp(r'\.pdf$'), ' (cercabile).pdf');
      await File(out).writeAsBytes(await doc.save());
      return out;
    } finally {
      doc.dispose();
      ocr?.close();
    }
  }
}

// =============================================================================
// 27. Analisi statistica in Excel

class SheetStats {
  static List<double> _col(Workbook wb, SheetData s, int c, int r1, int r2) {
    final out = <double>[];
    for (var r = r1; r <= r2; r++) {
      final v = wb.value(s.name, c, r);
      if (v is num) out.add(v.toDouble());
    }
    return out;
  }

  static double _mean(List<double> x) => x.reduce((a, b) => a + b) / x.length;
  static double _var(List<double> x) {
    final m = _mean(x);
    return x.map((v) => (v - m) * (v - m)).reduce((a, b) => a + b) / (x.length - 1);
  }

  // funzione beta incompleta regolarizzata (Numerical Recipes)
  static double _betacf(double a, double b, double x) {
    var qab = a + b, qap = a + 1, qam = a - 1, c = 1.0, d = 1 - qab * x / qap;
    if (d.abs() < 1e-30) d = 1e-30;
    d = 1 / d;
    var h = d;
    for (var m = 1; m <= 200; m++) {
      final m2 = 2 * m;
      var aa = m * (b - m) * x / ((qam + m2) * (a + m2));
      d = 1 + aa * d;
      if (d.abs() < 1e-30) d = 1e-30;
      c = 1 + aa / c;
      if (c.abs() < 1e-30) c = 1e-30;
      d = 1 / d;
      h *= d * c;
      aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2));
      d = 1 + aa * d;
      if (d.abs() < 1e-30) d = 1e-30;
      c = 1 + aa / c;
      if (c.abs() < 1e-30) c = 1e-30;
      d = 1 / d;
      final del = d * c;
      h *= del;
      if ((del - 1).abs() < 3e-12) break;
    }
    return h;
  }

  static double _lgamma(double x) {
    const g = [76.18009172947146, -86.50532032941677, 24.01409824083091, -1.231739572450155, 0.1208650973866179e-2, -0.5395239384953e-5];
    var y = x, tmp = x + 5.5;
    tmp -= (x + 0.5) * math.log(tmp);
    var ser = 1.000000000190015;
    for (final c in g) {
      ser += c / ++y;
    }
    return -tmp + math.log(2.5066282746310005 * ser / x);
  }

  static double _ibeta(double a, double b, double x) {
    if (x <= 0) return 0;
    if (x >= 1) return 1;
    final bt = math.exp(_lgamma(a + b) - _lgamma(a) - _lgamma(b) + a * math.log(x) + b * math.log(1 - x));
    return x < (a + 1) / (a + b + 2) ? bt * _betacf(a, b, x) / a : 1 - bt * _betacf(b, a, 1 - x) / b;
  }

  /// p bilaterale della t di Student.
  static double pT(double t, double df) => _ibeta(df / 2, 0.5, df / (df + t * t));

  static double pChi2(double x, double df) {
    // 1 - P(df/2, x/2) con la gamma incompleta
    double gammaP(double a, double x) {
      if (x <= 0) return 0;
      var sum = 1 / a, del = sum, ap = a;
      for (var n = 0; n < 500; n++) {
        ap += 1;
        del *= x / ap;
        sum += del;
        if (del.abs() < sum.abs() * 1e-12) break;
      }
      return sum * math.exp(-x + a * math.log(x) - _lgamma(a));
    }

    return 1 - gammaP(df / 2, x / 2);
  }

  static String _p(double p) => p < 0.001 ? '< 0,001' : p.toStringAsFixed(3).replaceAll('.', ',');
  static String _n(double v, [int d = 3]) => v.toStringAsFixed(d).replaceAll('.', ',');

  static Future<SheetData?> run(BuildContext context, Workbook wb, SheetData s, CellRange rg) async {
    final test = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(title: const Text('Analisi statistica'), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 't'), child: const ListTile(title: Text('Confronto tra due gruppi (t di Welch)'), subtitle: Text('Seleziona 2 colonne di valori'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'paired'), child: const ListTile(title: Text('Dati appaiati (t appaiato)'), subtitle: Text('2 colonne: prima e dopo'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'r'), child: const ListTile(title: Text('Correlazione e regressione lineare'), subtitle: Text('2 colonne: X e Y'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'chi'), child: const ListTile(title: Text('Chi-quadro su tabella di contingenza'), subtitle: Text('Seleziona solo i conteggi'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'desc'), child: const ListTile(title: Text('Statistiche descrittive'), subtitle: Text('Una o più colonne'))),
      ]),
    );
    if (test == null) return null;
    final rows = <List<String>>[];
    final hdr = wb.value(s.name, rg.c1, rg.r1) is! num;
    final r1 = hdr ? rg.r1 + 1 : rg.r1;
    String name(int c) => hdr ? wb.display(s, c, rg.r1) : colName(c);
    try {
      switch (test) {
        case 'desc':
          for (var c = rg.c1; c <= rg.c2; c++) {
            final x = _col(wb, s, c, r1, rg.r2)..sort();
            if (x.length < 2) continue;
            final m = _mean(x), sd = math.sqrt(_var(x));
            double q(double p) {
              final i = p * (x.length - 1);
              final lo = i.floor(), hi = i.ceil();
              return x[lo] + (x[hi] - x[lo]) * (i - lo);
            }

            rows.addAll([
              [name(c), ''],
              ['N', '${x.length}'],
              ['Media ± DS', '${_n(m, 2)} ± ${_n(sd, 2)}'],
              ['Mediana [IQR]', '${_n(q(0.5), 2)} [${_n(q(0.25), 2)}–${_n(q(0.75), 2)}]'],
              ['Min – max', '${_n(x.first, 2)} – ${_n(x.last, 2)}'],
              ['IC 95% della media', '${_n(m - 1.96 * sd / math.sqrt(x.length), 2)} – ${_n(m + 1.96 * sd / math.sqrt(x.length), 2)}'],
              ['', ''],
            ]);
          }
          break;
        case 't':
        case 'paired':
          final a = _col(wb, s, rg.c1, r1, rg.r2), b = _col(wb, s, rg.c1 + 1, r1, rg.r2);
          if (a.length < 2 || b.length < 2) throw 'Servono almeno 2 valori per gruppo';
          double t, df;
          if (test == 'paired') {
            final n = math.min(a.length, b.length);
            final d = [for (var i = 0; i < n; i++) a[i] - b[i]];
            t = _mean(d) / math.sqrt(_var(d) / n);
            df = n - 1.0;
            rows.add(['Differenza media', _n(_mean(d), 3)]);
          } else {
            final va = _var(a) / a.length, vb = _var(b) / b.length;
            t = (_mean(a) - _mean(b)) / math.sqrt(va + vb);
            df = math.pow(va + vb, 2) / (va * va / (a.length - 1) + vb * vb / (b.length - 1));
            rows.add(['Differenza delle medie', _n(_mean(a) - _mean(b), 3)]);
          }
          final p = pT(t.abs(), df);
          rows.insertAll(0, [
            [name(rg.c1), '${_n(_mean(a), 2)} ± ${_n(math.sqrt(_var(a)), 2)} (n = ${a.length})'],
            [name(rg.c1 + 1), '${_n(_mean(b), 2)} ± ${_n(math.sqrt(_var(b)), 2)} (n = ${b.length})'],
          ]);
          rows.addAll([
            ['t', _n(t, 3)],
            ['Gradi di libertà', _n(df, 1)],
            ['p (bilaterale)', _p(p)],
            ['Interpretazione', p < 0.05 ? 'Differenza statisticamente significativa (p < 0,05).' : 'Nessuna differenza significativa (p ≥ 0,05): non prova che i gruppi siano uguali.'],
            ['Nota', 'Il test t assume distribuzioni circa normali; con campioni piccoli e molto asimmetrici valuta un test non parametrico.'],
          ]);
          break;
        case 'r':
          final xs = <double>[], ys = <double>[];
          for (var r = r1; r <= rg.r2; r++) {
            final x = wb.value(s.name, rg.c1, r), y = wb.value(s.name, rg.c1 + 1, r);
            if (x is num && y is num) {
              xs.add(x.toDouble());
              ys.add(y.toDouble());
            }
          }
          if (xs.length < 3) throw 'Servono almeno 3 coppie di valori';
          final mx = _mean(xs), my = _mean(ys);
          var sxy = 0.0, sxx = 0.0, syy = 0.0;
          for (var i = 0; i < xs.length; i++) {
            sxy += (xs[i] - mx) * (ys[i] - my);
            sxx += (xs[i] - mx) * (xs[i] - mx);
            syy += (ys[i] - my) * (ys[i] - my);
          }
          final r = sxy / math.sqrt(sxx * syy);
          final slope = sxy / sxx, icpt = my - slope * mx;
          final t = r * math.sqrt((xs.length - 2) / (1 - r * r));
          final p = pT(t.abs(), xs.length - 2.0);
          rows.addAll([
            ['Coppie', '${xs.length}'],
            ['r di Pearson', _n(r, 3)],
            ['R²', _n(r * r, 3)],
            ['p', _p(p)],
            ['Retta', 'Y = ${_n(slope, 4)} · X ${icpt >= 0 ? '+' : '−'} ${_n(icpt.abs(), 4)}'],
            ['Interpretazione', '${r.abs() < 0.3 ? 'Correlazione debole' : r.abs() < 0.7 ? 'Correlazione moderata' : 'Correlazione forte'} ${r >= 0 ? 'positiva' : 'negativa'}${p < 0.05 ? ', significativa.' : ', non significativa.'} La correlazione non dimostra un rapporto di causa.'],
          ]);
          break;
        case 'chi':
          final t = <List<double>>[];
          for (var r = rg.r1; r <= rg.r2; r++) {
            final row = <double>[];
            for (var c = rg.c1; c <= rg.c2; c++) {
              final v = wb.value(s.name, c, r);
              if (v is num) row.add(v.toDouble());
            }
            if (row.isNotEmpty) t.add(row);
          }
          if (t.length < 2 || t.first.length < 2) throw 'Seleziona almeno una tabella 2×2 di conteggi';
          final rs = t.map((r) => r.reduce((a, b) => a + b)).toList();
          final cs = [for (var c = 0; c < t.first.length; c++) t.fold(0.0, (a, r) => a + r[c])];
          final n = rs.reduce((a, b) => a + b);
          var chi = 0.0, minE = double.infinity;
          final yates = t.length == 2 && t.first.length == 2;
          for (var i = 0; i < t.length; i++) {
            for (var j = 0; j < t.first.length; j++) {
              final e = rs[i] * cs[j] / n;
              minE = math.min(minE, e);
              final d = yates ? math.max(0, (t[i][j] - e).abs() - 0.5) : (t[i][j] - e);
              chi += d * d / e;
            }
          }
          final df = (t.length - 1) * (t.first.length - 1);
          final p = pChi2(chi, df.toDouble());
          rows.addAll([
            ['Chi-quadro${yates ? ' (correzione di Yates)' : ''}', _n(chi, 3)],
            ['Gradi di libertà', '$df'],
            ['p', _p(p)],
            ['Interpretazione', p < 0.05 ? 'Associazione significativa tra le variabili.' : 'Nessuna associazione significativa.'],
            if (minE < 5) ['Attenzione', 'Alcune frequenze attese sono < 5: il chi-quadro è poco affidabile, preferisci il test esatto di Fisher.'],
          ]);
          if (yates) {
            final a = t[0][0], b = t[0][1], c = t[1][0], d = t[1][1];
            if (b > 0 && c > 0) {
              final or = (a * d) / (b * c);
              final se = math.sqrt(1 / math.max(a, 0.5) + 1 / b + 1 / c + 1 / math.max(d, 0.5));
              rows.add(['Odds ratio [IC 95%]', '${_n(or, 2)} [${_n(math.exp(math.log(or) - 1.96 * se), 2)}–${_n(math.exp(math.log(or) + 1.96 * se), 2)}]']);
            }
          }
          break;
      }
    } catch (e) {
      if (context.mounted) _snack(context, '$e');
      return null;
    }
    final out = SheetData('Analisi ${DateTime.now().hour}.${DateTime.now().minute.toString().padLeft(2, '0')}');
    for (var i = 0; i < rows.length; i++) {
      out.cells[cellName(0, i)] = Cell(raw: rows[i][0], style: CellStyleData(bold: true));
      out.cells[cellName(1, i)] = Cell(raw: rows[i][1], style: CellStyleData(wrap: true));
    }
    out.colW.addAll({0: 220, 1: 520});
    return out;
  }
}

// =============================================================================
// 29. PDF → diapositive

class PdfToSlides {
  static Future<String?> run(BuildContext context) async {
    final r = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final path = r?.files.single.path;
    if (path == null || !context.mounted) return null;
    return withProgress(context, 'Converto le pagine in diapositive…', () async {
      final doc = await pdfrx.PdfDocument.openFile(path);
      try {
        final first = doc.pages.first;
        final deck = Deck(w: 960, h: 960 * first.height / first.width);
        if (deck.h > 720 || deck.h < 400) deck.h = 540;
        final id = newId();
        final dir = await Storage.instance.dirOf(id);
        await dir.create(recursive: true);
        for (var i = 0; i < doc.pages.length && i < 150; i++) {
          final p = doc.pages[i];
          final w = 1600, h = (1600 * p.height / p.width).round();
          final img = await p.render(fullWidth: w.toDouble(), fullHeight: h.toDouble(), width: w, height: h, backgroundColor: Colors.white);
          if (img == null) continue;
          final ui.Image im = await img.createImage();
          img.dispose();
          final b = await im.toByteData(format: ui.ImageByteFormat.png);
          im.dispose();
          final name = 'pagina_${i + 1}_$id.png';
          await File('${dir.path}/$name').writeAsBytes(b!.buffer.asUint8List());
          final s = Slide(id: newId());
          var iw = deck.w, ih = deck.w * h / w;
          if (ih > deck.h) {
            ih = deck.h;
            iw = deck.h * w / h;
          }
          s.items.add(SlideItem(id: newId(), kind: 'image', x: (deck.w - iw) / 2, y: (deck.h - ih) / 2, w: iw, h: ih, file: name));
          deck.slides.add(s);
          deck.media.add(name);
        }
        final title = path.split(Platform.pathSeparator).last.split('/').last.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
        final nb = await Storage.instance.createOffice('slides', title, deck.toJson(), id: id);
        return nb.id;
      } finally {
        doc.dispose();
      }
    });
  }
}

// =============================================================================
// 30. Codice QR come immagine

class QrImage2 {
  static Future<Uint8List?> png(String data, {int px = 800}) async {
    final qr = QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M);
    final img = QrImage(qr);
    final n = qr.moduleCount;
    final cell = px / (n + 8);
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(Rect.fromLTWH(0, 0, px.toDouble(), px.toDouble()), Paint()..color = Colors.white);
    final paint = Paint()..color = Colors.black;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (img.isDark(y, x)) c.drawRect(Rect.fromLTWH((x + 4) * cell, (y + 4) * cell, cell + 0.5, cell + 0.5), paint);
      }
    }
    final out = await rec.endRecording().toImage(px, px);
    final b = await out.toByteData(format: ui.ImageByteFormat.png);
    return b?.buffer.asUint8List();
  }
}

// =============================================================================
// 38. Articolo web → documento Word pulito

class WebClip {
  static String _strip(String h) => h
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll(RegExp(r'&#(\d+);'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static Future<String?> save(String url) async {
    final r = await http.get(Uri.parse(url), headers: {'User-Agent': 'Mozilla/5.0 (Linux; Android 15) Folio'});
    if (r.statusCode != 200) return null;
    var html = utf8.decode(r.bodyBytes, allowMalformed: true);
    final title = _strip(RegExp(r'<meta[^>]+property="og:title"[^>]+content="([^"]*)"', caseSensitive: false).firstMatch(html)?.group(1) ??
        RegExp(r'<title[^>]*>(.*?)</title>', caseSensitive: false, dotAll: true).firstMatch(html)?.group(1) ??
        url);
    html = html.replaceAll(RegExp(r'<(script|style|nav|footer|header|aside|form)[^>]*>.*?</\1>', caseSensitive: false, dotAll: true), '');
    final art = RegExp(r'<article[^>]*>(.*?)</article>', caseSensitive: false, dotAll: true).firstMatch(html)?.group(1) ?? html;
    final ops = <Map<String, dynamic>>[
      {'insert': '$title\n', 'attributes': {'header': 1}},
      {'insert': 'Fonte: '},
      {'insert': url, 'attributes': {'link': url}},
      {'insert': '\n\n'},
    ];
    for (final m in RegExp(r'<(h[1-4]|p|li)[^>]*>(.*?)</\1>', caseSensitive: false, dotAll: true).allMatches(art)) {
      final tag = m.group(1)!.toLowerCase();
      final t = _strip(m.group(2)!);
      if (t.length < (tag == 'p' ? 40 : 3)) continue;
      if (tag.startsWith('h')) {
        ops.add({'insert': '$t\n', 'attributes': {'header': 2}});
      } else if (tag == 'li') {
        ops.add({'insert': '$t\n', 'attributes': {'list': 'bullet'}});
      } else {
        ops.add({'insert': '$t\n'});
      }
    }
    if (ops.length <= 4) return null;
    final nb = await Storage.instance.createDoc(title.length > 80 ? title.substring(0, 80) : title, ops);
    nb.tags.add('Web');
    await Storage.instance.save(nb);
    return nb.id;
  }
}

// =============================================================================
// 40. Mappa concettuale dall'AI (restituisce nodi e collegamenti)

class ConceptMap {
  static Future<(List<String>, List<(int, int, String)>)?> fromText(String text) async {
    final out = await AiQuick.ask('Crei mappe concettuali chiare per lo studio medico. Rispondi solo in JSON.',
        'Crea una mappa concettuale (massimo 14 nodi, etichette brevi) del materiale: '
            '{"nodi": ["concetto centrale", "..."], "archi": [[0, 1, "relazione breve"], ...]}. Il nodo 0 è il concetto centrale.\n\n${text.length > 20000 ? text.substring(0, 20000) : text}');
    try {
      final j = jsonDecode(out.substring(out.indexOf('{'), out.lastIndexOf('}') + 1)) as Map;
      final nodes = ((j['nodi'] as List?) ?? []).map((e) => '$e').toList();
      final edges = [
        for (final e in (j['archi'] as List?) ?? [])
          if ((e as List).length >= 2) ((e[0] as num).toInt(), (e[1] as num).toInt(), e.length > 2 ? '${e[2]}' : '')
      ];
      return nodes.isEmpty ? null : (nodes, edges);
    } catch (_) {
      return null;
    }
  }

  /// Posizioni radiali dei nodi in una pagina w×h.
  static List<Offset> layout(int n, double w, double h) {
    final out = <Offset>[Offset(w / 2, h / 2)];
    final ring1 = math.min(n - 1, 7);
    for (var i = 0; i < n - 1; i++) {
      final ring = i < ring1 ? 0 : 1;
      final k = ring == 0 ? ring1 : n - 1 - ring1;
      final idx = ring == 0 ? i : i - ring1;
      final a = 2 * math.pi * idx / math.max(1, k) - math.pi / 2 + (ring == 1 ? math.pi / k : 0);
      final r = (ring == 0 ? 0.30 : 0.44) * math.min(w, h);
      out.add(Offset(w / 2 + r * math.cos(a) * (w / math.min(w, h)), h / 2 + r * math.sin(a)));
    }
    return out;
  }
}

// =============================================================================
// 14. Griglia disegnata a mano → tabella

class HandTable {
  /// Linee orizzontali e verticali tra i tratti selezionati: restituisce le celle.
  static (List<double>, List<double>)? grid(List<Stroke> strokes) {
    final hs = <double>[], vs = <double>[];
    double minX = double.infinity, maxX = -double.infinity, minY = double.infinity, maxY = -double.infinity;
    for (final s in strokes) {
      final b = s.bounds();
      final w = b[2] - b[0], h = b[3] - b[1];
      minX = math.min(minX, b[0]);
      maxX = math.max(maxX, b[2]);
      minY = math.min(minY, b[1]);
      maxY = math.max(maxY, b[3]);
      if (w > 60 && h < w * 0.12) hs.add((b[1] + b[3]) / 2);
      if (h > 40 && w < h * 0.15) vs.add((b[0] + b[2]) / 2);
    }
    List<double> merge(List<double> l) {
      l.sort();
      final out = <double>[];
      for (final v in l) {
        if (out.isEmpty || v - out.last > 12) out.add(v);
      }
      return out;
    }

    var h = merge(hs), v = merge(vs);
    if (h.length < 2 || v.length < 2) return null;
    return (h, v);
  }

  static Future<List<List<String>>> read(List<Stroke> strokes, PageModel p, MediaCache media) async {
    final g = grid(strokes);
    if (g == null) return [];
    final (h, v) = g;
    final lines = strokes.where((s) {
      final b = s.bounds();
      final w = b[2] - b[0], hh = b[3] - b[1];
      return !((w > 60 && hh < w * 0.12) || (hh > 40 && w < hh * 0.15));
    }).toList();
    final rows = <List<String>>[];
    for (var r = 0; r + 1 < h.length; r++) {
      final row = <String>[];
      for (var c = 0; c + 1 < v.length; c++) {
        final cell = Rect.fromLTRB(v[c], h[r], v[c + 1], h[r + 1]);
        final inside = lines.where((s) {
          final b = s.bounds();
          return cell.contains(Offset((b[0] + b[2]) / 2, (b[1] + b[3]) / 2));
        }).toList();
        var t = '';
        if (inside.isNotEmpty) {
          try {
            t = (await SmartInk.readHandwriting(inside, p, media)).replaceAll('\n', ' ').trim();
          } catch (_) {}
        }
        row.add(t);
      }
      rows.add(row);
    }
    return rows;
  }
}
