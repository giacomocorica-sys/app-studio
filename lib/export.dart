import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ink_renderer.dart';
import 'models.dart';
import 'storage.dart';

/// Esporta il quaderno (o alcune pagine) in un PDF con le annotazioni
/// disegnate in forma vettoriale sopra le pagine originali.
class PdfExporter {
  static Future<String> export(Notebook nb, {List<int>? pages, String? name}) async {
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final out = sf.PdfDocument();
    out.pageSettings.margins.all = 0;
    final sources = <String, sf.PdfDocument>{};
    try {
      final indices = pages ?? List<int>.generate(nb.pages.length, (i) => i);
      for (final idx in indices) {
        final page = nb.pages[idx];
        final section = out.sections!.add();
        section.pageSettings.margins.all = 0;
        final landscape = page.w > page.h;
        section.pageSettings.orientation = landscape
            ? sf.PdfPageOrientation.landscape
            : sf.PdfPageOrientation.portrait;
        section.pageSettings.size =
            Size(math.min(page.w, page.h), math.max(page.w, page.h));
        final pg = section.pages.add();
        final g = pg.graphics;
        final sz = Size(page.w, page.h);

        if (page.isPdf) {
          final src = sources[page.src] ??= sf.PdfDocument(
              inputBytes: await File('$dir/${page.src}').readAsBytes());
          if (page.pdfIndex < src.pages.count) {
            final tpl = src.pages[page.pdfIndex].createTemplate();
            g.drawPdfTemplate(tpl, Offset.zero, sz);
          }
        } else {
          g.drawRectangle(
              brush: sf.PdfSolidBrush(_c(page.paper)),
              bounds: Rect.fromLTWH(0, 0, page.w, page.h));
          _template(g, page);
        }

        for (final it in page.items) {
          await _item(g, it, dir);
        }
        for (final s in page.strokes) {
          _stroke(g, s);
        }
      }
      final bytes = await out.save();
      final tmp = await getTemporaryDirectory();
      final safe = (name ?? nb.title)
          .replaceAll(RegExp(r'[^A-Za-z0-9 _\-àèéìòùÀÈÉÌÒÙ]'), '')
          .trim();
      final path = '${tmp.path}/${safe.isEmpty ? 'Quaderno' : safe}.pdf';
      await File(path).writeAsBytes(bytes, flush: true);
      return path;
    } finally {
      out.dispose();
      for (final d in sources.values) {
        d.dispose();
      }
    }
  }

  static sf.PdfColor _c(int argb) => sf.PdfColor(
      (argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF, (argb >> 24) & 0xFF);

  static void _stroke(sf.PdfGraphics g, Stroke s) {
    if (s.length == 0) return;
    final color = _c(s.color | 0xFF000000);
    switch (s.type) {
      case PenType.highlighter:
        g.save();
        g.setTransparency(s.opacity.clamp(0.1, 1.0), mode: sf.PdfBlendMode.multiply);
        final pts = InkRenderer.smoothPoints(s);
        final pen = sf.PdfPen(color, width: s.width)
          ..lineCap = sf.PdfLineCap.square
          ..lineJoin = sf.PdfLineJoin.round;
        if (pts.length == 1) {
          g.drawLine(pen, pts[0], pts[0] + const Offset(0.1, 0));
        } else {
          final path = sf.PdfPath();
          for (var i = 1; i < pts.length; i++) {
            path.addLine(pts[i - 1], pts[i]);
          }
          g.drawPath(path, pen: pen);
        }
        g.restore();
        return;
      case PenType.calligraphy:
        g.save();
        if (s.opacity < 1) g.setTransparency(s.opacity);
        final brush = sf.PdfSolidBrush(color);
        for (final q in InkRenderer.calligraphyQuads(s)) {
          g.drawPolygon(q, brush: brush);
        }
        g.restore();
        return;
      default:
        g.save();
        final alpha = s.type == PenType.pencil ? s.opacity * 0.65 : s.opacity;
        if (alpha < 1) g.setTransparency(alpha.clamp(0.05, 1.0));
        final brush = sf.PdfSolidBrush(color);
        final pts = InkRenderer.smoothPoints(s);
        final (w0, w1) = InkRenderer.endWidths(s);
        if (pts.length == 1) {
          g.drawEllipse(Rect.fromCircle(center: pts[0], radius: w0 / 2), brush: brush);
        } else {
          final poly = InkRenderer.outlinePolygon(s);
          if (poly.length >= 3) g.drawPolygon(poly, brush: brush);
          g.drawEllipse(Rect.fromCircle(center: pts.first, radius: w0 / 2), brush: brush);
          g.drawEllipse(Rect.fromCircle(center: pts.last, radius: w1 / 2), brush: brush);
        }
        g.restore();
    }
  }

  static Future<void> _item(sf.PdfGraphics g, PageItem it, String dir) async {
    final r = Rect.fromLTWH(it.x, it.y, it.w, it.h);
    switch (it.kind) {
      case 'text':
        g.drawString(
          it.text,
          sf.PdfStandardFont(sf.PdfFontFamily.helvetica, it.fontSize),
          brush: sf.PdfSolidBrush(_c(it.color)),
          bounds: Rect.fromLTWH(it.x, it.y, it.w + 4, it.h + it.fontSize),
        );
        break;
      case 'image':
        try {
          final bytes = await File('$dir/${it.file}').readAsBytes();
          g.drawImage(sf.PdfBitmap(bytes), r);
        } catch (_) {}
        break;
      case 'video':
      case 'audio':
        g.drawRectangle(
            pen: sf.PdfPen(sf.PdfColor(180, 140, 0)),
            brush: sf.PdfSolidBrush(sf.PdfColor(255, 233, 176)),
            bounds: r);
        g.drawString(
          it.kind == 'video' ? 'Video' : 'Nota vocale',
          sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 10),
          brush: sf.PdfSolidBrush(sf.PdfColor(90, 67, 0)),
          bounds: r.deflate(4),
        );
        break;
    }
  }

  static void _template(sf.PdfGraphics g, PageModel p) {
    final dark = Color(p.paper).computeLuminance() < 0.4;
    final lineColor = dark ? sf.PdfColor(255, 255, 255, 60) : sf.PdfColor(58, 110, 165, 70);
    final pen = sf.PdfPen(lineColor, width: 0.6);
    final w = p.w, h = p.h;
    switch (p.template) {
      case PageTemplate.plain:
        return;
      case PageTemplate.lines:
      case PageTemplate.narrowLines:
        final gap = p.template == PageTemplate.lines ? 28.0 : 21.0;
        for (var y = 72.0; y < h - 24; y += gap) {
          g.drawLine(pen, Offset(0, y), Offset(w, y));
        }
        g.drawLine(sf.PdfPen(sf.PdfColor(224, 90, 90, 110), width: 0.8),
            const Offset(64, 0), Offset(64, h));
        return;
      case PageTemplate.grid:
      case PageTemplate.smallGrid:
        final gap = p.template == PageTemplate.grid ? 20.0 : 14.17;
        for (var y = gap; y < h; y += gap) {
          g.drawLine(pen, Offset(0, y), Offset(w, y));
        }
        for (var x = gap; x < w; x += gap) {
          g.drawLine(pen, Offset(x, 0), Offset(x, h));
        }
        return;
      case PageTemplate.dots:
        final b = sf.PdfSolidBrush(lineColor);
        for (var y = 20.0; y < h; y += 20) {
          for (var x = 20.0; x < w; x += 20) {
            g.drawEllipse(Rect.fromCircle(center: Offset(x, y), radius: 0.9), brush: b);
          }
        }
        return;
      case PageTemplate.cornell:
        for (var y = 100.0; y < h - 170; y += 26) {
          g.drawLine(pen, Offset(150, y), Offset(w, y));
        }
        final strong = sf.PdfPen(lineColor, width: 1.2);
        g.drawLine(strong, const Offset(0, 74), Offset(w, 74));
        g.drawLine(strong, const Offset(150, 74), Offset(150, h - 160));
        g.drawLine(strong, Offset(0, h - 160), Offset(w, h - 160));
        return;
    }
  }
}
