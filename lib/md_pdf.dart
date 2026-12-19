import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/material.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'io.dart';
import 'paths.dart';

/// Trasforma appunti in markdown semplice (# titoli, - elenchi, 1. numeri,
/// **grassetto**, tabelle | a | b |) in un PDF A4 pulito, con un carattere
/// che contiene accenti, umlaut e simboli (µ, ≥, →).
class MarkdownPdf {
  static Future<String> build(String md, String fileName) async {
    final reg = (await rootBundle.load('assets/fonts/AtkinsonHyperlegible-Regular.ttf')).buffer.asUint8List();
    final bold = (await rootBundle.load('assets/fonts/AtkinsonHyperlegible-Bold.ttf')).buffer.asUint8List();
    sf.PdfFont f(double size, {bool b = false}) => sf.PdfTrueTypeFont(b ? bold : reg, size);

    final doc = sf.PdfDocument();
    doc.pageSettings.size = const Size(595, 842);
    doc.pageSettings.margins.all = 50;
    var page = doc.pages.add();
    final width = page.getClientSize().width;
    final pageH = page.getClientSize().height;
    var y = 0.0;
    final ink = sf.PdfSolidBrush(sf.PdfColor(25, 28, 36));
    final accent = sf.PdfSolidBrush(sf.PdfColor(27, 42, 74));

    String clean(String t) => t.replaceAll('→', '->').replaceAll('←', '<-').replaceAll('**', '').replaceAll('__', '').replaceAll(RegExp(r'(?<!\w)\*(?!\s)|(?<!\s)\*(?!\w)'), '').trim();

    void text(String t, sf.PdfFont font, {double indent = 0, double before = 0, double after = 5, sf.PdfBrush? brush, String? bullet}) {
      y += before;
      if (y + font.height > pageH) {
        page = doc.pages.add();
        y = 0;
      }
      if (bullet != null) {
        page.graphics.drawString(bullet, font, brush: brush ?? ink, bounds: Rect.fromLTWH(indent - 14, y, 14, font.height));
      }
      final el = sf.PdfTextElement(text: t, font: font, brush: brush ?? ink);
      final res = el.draw(
        page: page,
        bounds: Rect.fromLTWH(indent, y, width - indent, 0),
        format: sf.PdfLayoutFormat(layoutType: sf.PdfLayoutType.paginate),
      );
      if (res != null) {
        page = res.page;
        y = res.bounds.bottom + after;
      }
    }

    void table(List<List<String>> rows) {
      if (rows.isEmpty) return;
      final cols = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
      final grid = sf.PdfGrid();
      grid.columns.add(count: cols);
      grid.style.font = f(10);
      grid.style.cellPadding = sf.PdfPaddings(left: 4, right: 4, top: 3, bottom: 3);
      for (var i = 0; i < rows.length; i++) {
        final r = grid.rows.add();
        for (var j = 0; j < cols; j++) {
          r.cells[j].value = j < rows[i].length ? clean(rows[i][j]) : '';
          if (i == 0) r.cells[j].style.font = f(10, b: true);
        }
      }
      y += 4;
      final res = grid.draw(page: page, bounds: Rect.fromLTWH(0, y, width, 0));
      if (res != null) {
        page = res.page;
        y = res.bounds.bottom + 10;
      }
    }

    final lines = md.replaceAll('\r', '').split('\n');
    var tbl = <List<String>>[];
    for (var i = 0; i <= lines.length; i++) {
      final raw = i < lines.length ? lines[i] : '';
      final l = raw.trim();
      if (l.startsWith('|')) {
        final cells = l.substring(1, l.endsWith('|') ? l.length - 1 : l.length).split('|').map((c) => c.trim()).toList();
        if (!cells.every((c) => RegExp(r'^:?-{2,}:?$').hasMatch(c))) tbl.add(cells);
        continue;
      }
      if (tbl.isNotEmpty) {
        table(tbl);
        tbl = [];
      }
      if (i == lines.length) break;
      if (l.isEmpty) {
        y += 5;
        continue;
      }
      final lead = raw.length - raw.trimLeft().length;
      if (l.startsWith('### ')) {
        text(clean(l.substring(4)), f(12.5, b: true), before: 6, after: 4, brush: accent);
      } else if (l.startsWith('## ')) {
        text(clean(l.substring(3)), f(15, b: true), before: 10, after: 5, brush: accent);
      } else if (l.startsWith('# ')) {
        text(clean(l.substring(2)), f(20, b: true), after: 10, brush: accent);
      } else if (RegExp(r'^[-*•] ').hasMatch(l)) {
        text(clean(l.substring(2)), f(11), indent: 16 + (lead >= 2 ? 16 : 0), bullet: lead >= 2 ? '–' : '•', after: 3);
      } else if (RegExp(r'^\d+[.)] ').hasMatch(l)) {
        final m = RegExp(r'^(\d+[.)]) (.*)$').firstMatch(l)!;
        text(clean(m.group(2)!), f(11), indent: 20, bullet: m.group(1), after: 3);
      } else {
        final allBold = l.startsWith('**') && l.endsWith('**') && l.length > 4;
        text(clean(l), f(11, b: allBold), after: 5);
      }
    }
    final bytes = await doc.save();
    doc.dispose();
    final out = File('${(await getTemporaryDirectory()).path}/$fileName.pdf');
    await out.writeAsBytes(bytes);
    return out.path;
  }
}
