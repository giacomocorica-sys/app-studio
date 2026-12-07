import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ai.dart';
import 'ink_renderer.dart';
import 'media_cache.dart';
import 'models.dart';
import 'storage.dart';
import 'templates.dart';

/// Esporta il quaderno (o alcune pagine) in un PDF con le annotazioni
/// disegnate in forma vettoriale sopra le pagine originali.
class PdfExporter {
  static Future<String> export(Notebook nb,
      {List<int>? pages, String? name, MediaCache? media, bool flatten = false, String? password}) async {
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final out = sf.PdfDocument();
    out.pageSettings.margins.all = 0;
    if (password != null && password.isNotEmpty) {
      out.security.userPassword = password;
      out.security.ownerPassword = password;
      out.security.algorithm = sf.PdfEncryptionAlgorithm.aesx256Bit;
    }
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

        if (flatten && media != null) {
          final png = await NotebookMaterial.renderPagePng(page, media, 1800);
          if (png != null) {
            g.drawImage(sf.PdfBitmap(png), Rect.fromLTWH(0, 0, page.w, page.h));
            continue;
          }
        }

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
      case 'redact':
        g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(0, 0, 0)), bounds: r);
        break;
      case 'tape':
        final a = Offset(it.x, it.y), b = Offset(it.x + it.w, it.y + it.h);
        final n = Offset(-(b - a).dy, (b - a).dx) / math.max(0.001, (b - a).distance) * (it.fontSize / 2);
        final col = it.color;
        g.save();
        g.setTransparency(it.duration == 1 ? 0.95 : 0.25);
        g.drawPolygon([a + n, b + n, b - n, a - n],
            brush: sf.PdfSolidBrush(sf.PdfColor((col >> 16) & 0xFF, (col >> 8) & 0xFF, col & 0xFF)));
        g.restore();
        break;
      case 'textedit':
        g.drawRectangle(brush: sf.PdfSolidBrush(sf.PdfColor(255, 255, 255)), bounds: r);
        g.drawString(
          it.text,
          sf.PdfStandardFont(sf.PdfFontFamily.helvetica, it.fontSize),
          brush: sf.PdfSolidBrush(_c(it.color)),
          bounds: Rect.fromLTWH(it.x + 1, it.y + (it.h - it.fontSize * 1.15) / 2, it.w + 40, it.fontSize * 1.6),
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
    drawTemplate(_PdfSink(g), p.template, p.paper, p.w, p.h, p.date);
  }
}

class _PdfSink implements TplSink {
  _PdfSink(this.g);
  final sf.PdfGraphics g;

  static sf.PdfColor _c(int argb) => sf.PdfColor(
      (argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF, (argb >> 24) & 0xFF);

  void _alpha(int argb, void Function() draw) {
    final a = ((argb >> 24) & 0xFF) / 255.0;
    if (a < 0.999) {
      g.save();
      g.setTransparency(a);
      draw();
      g.restore();
    } else {
      draw();
    }
  }

  @override
  void line(Offset a, Offset b, double width, int color) =>
      _alpha(color, () => g.drawLine(sf.PdfPen(_c(color | 0xFF000000), width: width), a, b));

  @override
  void rect(Rect r, double width, int color, {int? fill}) {
    if (fill != null) {
      _alpha(fill, () => g.drawRectangle(brush: sf.PdfSolidBrush(_c(fill | 0xFF000000)), bounds: r));
    }
    if (width > 0) {
      _alpha(color, () => g.drawRectangle(pen: sf.PdfPen(_c(color | 0xFF000000), width: width), bounds: r));
    }
  }

  @override
  void circle(Offset c, double radius, int color) => _alpha(
      color,
      () => g.drawEllipse(Rect.fromCircle(center: c, radius: radius),
          brush: sf.PdfSolidBrush(_c(color | 0xFF000000))));

  @override
  void text(String s, Offset at, double size, int color, {bool bold = false}) =>
      _alpha(
          color,
          () => g.drawString(
                s,
                sf.PdfStandardFont(sf.PdfFontFamily.helvetica, size,
                    style: bold ? sf.PdfFontStyle.bold : sf.PdfFontStyle.regular),
                brush: sf.PdfSolidBrush(_c(color | 0xFF000000)),
                bounds: Rect.fromLTWH(at.dx, at.dy, 1000, size * 1.6),
              ));
}
