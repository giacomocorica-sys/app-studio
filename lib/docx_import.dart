import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:xml/xml.dart';

/// Converte un documento Word (.docx) in PDF sul dispositivo: titoli,
/// paragrafi, grassetto/corsivo, elenchi, tabelle e immagini (PNG/JPEG).
class DocxConverter {
  static Future<String> toPdf(String docxPath, String name) async {
    final bytes = await File(docxPath).readAsBytes();
    final zip = ZipDecoder().decodeBytes(bytes);
    final docFile = zip.findFile('word/document.xml');
    if (docFile == null) throw Exception('Il file non sembra un documento Word valido');
    final xml = XmlDocument.parse(utf8.decode(docFile.content as List<int>, allowMalformed: true));
    // Relazioni: id -> file dell'immagine dentro il documento.
    final rels = <String, String>{};
    final relFile = zip.findFile('word/_rels/document.xml.rels');
    if (relFile != null) {
      final rx = XmlDocument.parse(utf8.decode(relFile.content as List<int>, allowMalformed: true));
      for (final r in rx.findAllElements('Relationship')) {
        final id = r.getAttribute('Id'), target = r.getAttribute('Target');
        if (id != null && target != null) rels[id] = target.startsWith('/') ? target.substring(1) : 'word/$target';
      }
    }

    final out = sf.PdfDocument();
    out.pageSettings.size = const Size(595, 842);
    out.pageSettings.margins.all = 56;
    var page = out.pages.add();
    var y = 0.0;
    final width = page.getClientSize().width;
    final pageH = page.getClientSize().height;

    void ensure(double h) {
      if (y + h > pageH) {
        page = out.pages.add();
        y = 0;
      }
    }

    void drawText(String text, sf.PdfFont font, {double indent = 0, double after = 6}) {
      if (text.trim().isEmpty) {
        y += font.size * 0.8;
        return;
      }
      final el = sf.PdfTextElement(text: text, font: font, brush: sf.PdfSolidBrush(sf.PdfColor(20, 20, 20)));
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

    final body = xml.findAllElements('w:body').first;
    for (final node in body.children.whereType<XmlElement>()) {
      if (node.name.qualified == 'w:p') {
        final style = node.findAllElements('w:pStyle').firstOrNull?.getAttribute('w:val') ?? '';
        final isList = node.findAllElements('w:numPr').isNotEmpty;
        final buf = StringBuffer();
        var bold = false, italic = false;
        for (final r in node.findAllElements('w:r')) {
          if (r.findElements('w:rPr').firstOrNull?.findElements('w:b').isNotEmpty ?? false) bold = true;
          if (r.findElements('w:rPr').firstOrNull?.findElements('w:i').isNotEmpty ?? false) italic = true;
          for (final c in r.children.whereType<XmlElement>()) {
            if (c.name.qualified == 'w:t') buf.write(c.innerText);
            if (c.name.qualified == 'w:tab') buf.write('    ');
            if (c.name.qualified == 'w:br') buf.write('\n');
          }
        }
        final text = buf.toString();
        double size = 11;
        var b = bold && text.length < 200;
        final s = style.toLowerCase();
        if (s.contains('title') || s.contains('titolo') && !s.contains('2')) {
          size = 20;
          b = true;
        } else if (s.contains('heading1') || s == 'titolo1') {
          size = 16;
          b = true;
        } else if (s.contains('heading2') || s == 'titolo2') {
          size = 14;
          b = true;
        } else if (s.contains('heading')) {
          size = 12.5;
          b = true;
        }
        final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, size,
            style: b
                ? sf.PdfFontStyle.bold
                : italic
                    ? sf.PdfFontStyle.italic
                    : sf.PdfFontStyle.regular);
        ensure(size * 1.6);
        if (size > 11) y += size * 0.4;
        if (text.isNotEmpty || node.findAllElements('w:drawing').isEmpty) {
          drawText(isList ? '•  $text' : text, font, indent: isList ? 14 : 0, after: size > 11 ? 8 : 5);
        }
        // Immagini del paragrafo
        for (final d in node.findAllElements('w:drawing')) {
          final blip = d.findAllElements('a:blip').firstOrNull;
          final rid = blip?.getAttribute('r:embed');
          final path = rid == null ? null : rels[rid];
          final f = path == null ? null : zip.findFile(path);
          if (f == null) continue;
          final low = path!.toLowerCase();
          if (!(low.endsWith('.png') || low.endsWith('.jpg') || low.endsWith('.jpeg'))) continue;
          final ext = d.findAllElements('wp:extent').firstOrNull;
          var w = (double.tryParse(ext?.getAttribute('cx') ?? '') ?? 0) / 12700;
          var h = (double.tryParse(ext?.getAttribute('cy') ?? '') ?? 0) / 12700;
          if (w <= 0 || h <= 0) {
            w = width * 0.6;
            h = w * 0.66;
          }
          if (w > width) {
            h = h * width / w;
            w = width;
          }
          if (h > pageH) {
            w = w * pageH / h;
            h = pageH;
          }
          try {
            final bmp = sf.PdfBitmap(f.content as List<int>);
            ensure(h + 8);
            page.graphics.drawImage(bmp, Rect.fromLTWH(0, y, w, h));
            y += h + 8;
          } catch (_) {}
        }
      } else if (node.name.qualified == 'w:tbl') {
        final rows = node.findElements('w:tr').toList();
        if (rows.isEmpty) continue;
        final grid = sf.PdfGrid();
        final cols = rows.map((r) => r.findElements('w:tc').length).fold(0, (a, b) => a > b ? a : b);
        if (cols == 0) continue;
        grid.columns.add(count: cols);
        for (final r in rows) {
          final row = grid.rows.add();
          final cells = r.findElements('w:tc').toList();
          for (var c = 0; c < cols; c++) {
            row.cells[c].value = c < cells.length
                ? cells[c].findAllElements('w:t').map((t) => t.innerText).join()
                : '';
          }
        }
        grid.style = sf.PdfGridStyle(
          font: sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 9.5),
          cellPadding: sf.PdfPaddings(left: 4, right: 4, top: 3, bottom: 3),
        );
        ensure(40);
        final res = grid.draw(page: page, bounds: Rect.fromLTWH(0, y, width, 0));
        if (res != null) {
          page = res.page;
          y = res.bounds.bottom + 10;
        }
      }
    }

    final pdf = await out.save();
    out.dispose();
    final safe = name.replaceAll(RegExp(r'[^A-Za-z0-9 _\-àèéìòù]'), '').trim();
    final path = '${(await getTemporaryDirectory()).path}/${safe.isEmpty ? 'Documento' : safe}.pdf';
    await File(path).writeAsBytes(pdf, flush: true);
    return path;
  }
}
