// Modello delle presentazioni e conversione da/verso .pptx.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:xml/xml.dart';

import 'ink_renderer.dart';
import 'models.dart';

class SlideItem {
  SlideItem({
    required this.id,
    required this.kind,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.text = '',
    this.size = 20,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.color = 0xFF222222,
    this.align = 'l',
    this.valign = 't',
    this.fill,
    this.line,
    this.geom = 'rect',
    this.file = '',
    this.bullets = false,
    this.font = '',
    this.anim = 0,
  });
  /// Animazione: 0 = sempre visibile, n = compare al clic n.
  int anim;
  String id, kind; // text, shape, image
  double x, y, w, h, size;
  String text, align, valign, geom, file, font;
  bool bold, italic, underline, bullets;
  int color;
  int? fill, line;

  Map<String, dynamic> toJson() => {
        'id': id,
        'k': kind,
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        if (text.isNotEmpty) 't': text,
        'sz': size,
        if (bold) 'b': 1,
        if (italic) 'i': 1,
        if (underline) 'u': 1,
        'c': color,
        if (align != 'l') 'al': align,
        if (valign != 't') 'va': valign,
        if (fill != null) 'f': fill,
        if (line != null) 'ln': line,
        if (geom != 'rect') 'g': geom,
        if (file.isNotEmpty) 'file': file,
        if (bullets) 'bu': 1,
        if (font.isNotEmpty) 'font': font,
        if (anim > 0) 'an': anim,
      };

  factory SlideItem.fromJson(Map j) => SlideItem(
        id: '${j['id']}',
        kind: '${j['k']}',
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        w: (j['w'] as num).toDouble(),
        h: (j['h'] as num).toDouble(),
        text: j['t'] as String? ?? '',
        size: (j['sz'] as num?)?.toDouble() ?? 20,
        bold: j['b'] == 1,
        italic: j['i'] == 1,
        underline: j['u'] == 1,
        color: (j['c'] as num?)?.toInt() ?? 0xFF222222,
        align: j['al'] as String? ?? 'l',
        valign: j['va'] as String? ?? 't',
        fill: (j['f'] as num?)?.toInt(),
        line: (j['ln'] as num?)?.toInt(),
        geom: j['g'] as String? ?? 'rect',
        file: j['file'] as String? ?? '',
        bullets: j['bu'] == 1,
        font: j['font'] as String? ?? '',
        anim: (j['an'] as num?)?.toInt() ?? 0,
      );

  SlideItem copy({String? id}) => SlideItem.fromJson(toJson()..['id'] = id ?? this.id);
  Rect get rect => Rect.fromLTWH(x, y, w, h);
}

class Slide {
  Slide({required this.id, this.bg, this.bgImage = '', List<SlideItem>? items, List<Stroke>? ink, this.notes = '', this.hidden = false, this.transition = ''})
      : items = items ?? [],
        ink = ink ?? [];
  String id;
  int? bg;
  String bgImage;
  List<SlideItem> items;
  List<Stroke> ink;
  String notes;
  bool hidden;

  /// Transizione d'ingresso: '', fade, slide, zoom.
  String transition;
  int get steps => items.fold(0, (m, i) => i.anim > m ? i.anim : m);

  Map<String, dynamic> toJson() => {
        'id': id,
        if (bg != null) 'bg': bg,
        if (bgImage.isNotEmpty) 'bgi': bgImage,
        'items': items.map((i) => i.toJson()).toList(),
        if (ink.isNotEmpty) 'ink': ink.map((s) => s.toJson()).toList(),
        if (notes.isNotEmpty) 'notes': notes,
        if (hidden) 'hid': 1,
        if (transition.isNotEmpty) 'tr': transition,
      };

  factory Slide.fromJson(Map j) => Slide(
        id: '${j['id']}',
        bg: (j['bg'] as num?)?.toInt(),
        bgImage: j['bgi'] as String? ?? '',
        items: ((j['items'] as List?) ?? []).map((e) => SlideItem.fromJson(e as Map)).toList(),
        ink: ((j['ink'] as List?) ?? []).map((e) => Stroke.fromJson(Map<String, dynamic>.from(e as Map))).toList(),
        notes: j['notes'] as String? ?? '',
        hidden: j['hid'] == 1,
        transition: j['tr'] as String? ?? '',
      );

  Slide copy() => Slide.fromJson(jsonDecode(jsonEncode(toJson())) as Map)..id = newId();
}

class SlideTheme {
  const SlideTheme(this.name, this.bg, this.title, this.text, this.accent);
  final String name;
  final int bg, title, text, accent;
}

const List<SlideTheme> slideThemes = [
  SlideTheme('Classico', 0xFFFFFFFF, 0xFF1B2A4A, 0xFF333333, 0xFFB08D57),
  SlideTheme('Notte', 0xFF14181F, 0xFFF3E9D2, 0xFFD9DCE2, 0xFFD4B47E),
  SlideTheme('Ospedale', 0xFFF5FAFB, 0xFF0B5563, 0xFF27323A, 0xFF1F8A70),
  SlideTheme('Accademico', 0xFFFBF8F1, 0xFF7A1F2B, 0xFF2D2A26, 0xFF7A1F2B),
  SlideTheme('Moderno', 0xFFFFFFFF, 0xFF2B579A, 0xFF2E2E2E, 0xFFC43E1C),
];

class Deck {
  Deck({this.w = 960, this.h = 540, this.theme = 0, List<Slide>? slides, List<String>? media, List<Map<String, dynamic>>? recordings})
      : slides = slides ?? [],
        media = media ?? [],
        recordings = recordings ?? [];

  /// Presentazioni registrate: {file, title, dur, ts, marks: [[ms, slideId, step], ...]}
  List<Map<String, dynamic>> recordings;
  double w, h;
  int theme;
  List<Slide> slides;
  List<String> media;

  SlideTheme get th => slideThemes[theme.clamp(0, slideThemes.length - 1)];

  Map<String, dynamic> toJson() => {
        'w': w,
        'h': h,
        'theme': theme,
        'slides': slides.map((s) => s.toJson()).toList(),
        'media': media,
        if (recordings.isNotEmpty) 'rec': recordings,
      };

  factory Deck.fromJson(Map<String, dynamic> j) => Deck(
        w: (j['w'] as num?)?.toDouble() ?? 960,
        h: (j['h'] as num?)?.toDouble() ?? 540,
        theme: (j['theme'] as num?)?.toInt() ?? 0,
        slides: ((j['slides'] as List?) ?? []).map((e) => Slide.fromJson(e as Map)).toList(),
        media: ((j['media'] as List?) ?? []).map((e) => '$e').toList(),
        recordings: ((j['rec'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList(),
      );

  /// Diapositiva nuova con uno dei layout.
  Slide newSlide(String layout) {
    final t = th;
    final s = Slide(id: newId());
    final m = w * 0.06;
    SlideItem txt(String id, double x, double y, double ww, double hh, String text, double size, {bool b = false, int? color, String al = 'l', bool bu = false, String va = 't'}) =>
        SlideItem(id: id, kind: 'text', x: x, y: y, w: ww, h: hh, text: text, size: size, bold: b, color: color ?? t.text, align: al, bullets: bu, valign: va);
    switch (layout) {
      case 'title':
        s.items.add(txt(newId(), m, h * 0.30, w - 2 * m, h * 0.22, 'Titolo della presentazione', 44, b: true, color: t.title, al: 'c', va: 'b'));
        s.items.add(txt(newId(), m, h * 0.55, w - 2 * m, h * 0.14, 'Sottotitolo', 24, color: t.text, al: 'c'));
        s.items.add(SlideItem(id: newId(), kind: 'shape', x: w / 2 - 60, y: h * 0.535, w: 120, h: 3, fill: t.accent, geom: 'rect'));
        break;
      case 'content':
        s.items.add(txt(newId(), m, h * 0.07, w - 2 * m, h * 0.15, 'Titolo', 36, b: true, color: t.title));
        s.items.add(txt(newId(), m, h * 0.26, w - 2 * m, h * 0.64, 'Primo punto\nSecondo punto\nTerzo punto', 24, bu: true));
        break;
      case 'two':
        s.items.add(txt(newId(), m, h * 0.07, w - 2 * m, h * 0.15, 'Titolo', 36, b: true, color: t.title));
        s.items.add(txt(newId(), m, h * 0.26, (w - 3 * m) / 2, h * 0.64, 'Colonna sinistra', 22, bu: true));
        s.items.add(txt(newId(), m * 2 + (w - 3 * m) / 2, h * 0.26, (w - 3 * m) / 2, h * 0.64, 'Colonna destra', 22, bu: true));
        break;
      case 'section':
        s.bg = t.title;
        s.items.add(txt(newId(), m, h * 0.38, w - 2 * m, h * 0.2, 'Nuova sezione', 40, b: true, color: t.bg, al: 'c', va: 'c'));
        break;
      case 'image':
        s.items.add(txt(newId(), m, h * 0.06, w - 2 * m, h * 0.13, 'Titolo', 32, b: true, color: t.title));
        break;
      default:
        break;
    }
    return s;
  }

  void applyTheme(int i) {
    final old = th;
    theme = i;
    final t = th;
    for (final s in slides) {
      if (s.bg == null || s.bg == old.bg) s.bg = null;
      if (s.bg == old.title) s.bg = t.title;
      for (final it in s.items) {
        if (it.color == old.title) {
          it.color = t.title;
        } else if (it.color == old.text) {
          it.color = t.text;
        } else if (it.color == old.bg) {
          it.color = t.bg;
        }
        if (it.fill == old.accent) it.fill = t.accent;
      }
    }
  }
}

// -----------------------------------------------------------------------------
// Disegno di una diapositiva

class SlidePainter extends CustomPainter {
  SlidePainter(this.deck, this.slide, this.dir, {this.images, this.selected, this.liveInk, this.skipId, this.badges = false});
  final bool badges;
  final Deck deck;
  final Slide slide;
  final String dir;
  final Map<String, ui.Image>? images;
  final String? selected;
  final Stroke? liveInk;
  final String? skipId;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / deck.w;
    canvas.save();
    canvas.scale(k);
    paintSlide(canvas, deck, slide, images ?? const {}, skipId: skipId);
    if (liveInk != null) InkRenderer.paintStroke(canvas, liveInk!);
    if (badges) {
      for (final it in slide.items.where((i) => i.anim > 0)) {
        final c = Offset(it.x - 4 / k, it.y - 4 / k);
        canvas.drawCircle(c, 10 / k, Paint()..color = const Color(0xFFC43E1C));
        final tp = TextPainter(
          text: TextSpan(text: '${it.anim}', style: TextStyle(color: Colors.white, fontSize: 11 / k, fontWeight: FontWeight.w700)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
      }
    }
    if (selected != null) {
      final it = slide.items.where((i) => i.id == selected).firstOrNull;
      if (it != null) {
        final p = Paint()
          ..color = const Color(0xFF2B6CE6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5 / k;
        canvas.drawRect(it.rect, p);
        for (final c in [it.rect.topLeft, it.rect.topRight, it.rect.bottomLeft, it.rect.bottomRight]) {
          canvas.drawCircle(c, 7 / k, Paint()..color = Colors.white);
          canvas.drawCircle(c, 7 / k, p);
        }
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

void paintSlide(Canvas canvas, Deck deck, Slide slide, Map<String, ui.Image> images, {String? skipId, int step = 1 << 20}) {
  final r = Rect.fromLTWH(0, 0, deck.w, deck.h);
  canvas.drawRect(r, Paint()..color = Color(slide.bg ?? deck.th.bg));
  final bgi = images[slide.bgImage];
  if (bgi != null) {
    paintImage(canvas: canvas, rect: r, image: bgi, fit: BoxFit.cover);
  }
  canvas.save();
  canvas.clipRect(r);
  for (final it in slide.items) {
    if (it.id == skipId || it.anim > step) continue;
    paintItem(canvas, it, images);
  }
  for (final s in slide.ink) {
    InkRenderer.paintStroke(canvas, s);
  }
  canvas.restore();
}

Path shapePath(String geom, Rect r) {
  switch (geom) {
    case 'ellipse':
      return Path()..addOval(r);
    case 'round':
      return Path()..addRRect(RRect.fromRectAndRadius(r, Radius.circular(math.min(r.width, r.height) * 0.18)));
    case 'triangle':
      return Path()
        ..moveTo(r.center.dx, r.top)
        ..lineTo(r.right, r.bottom)
        ..lineTo(r.left, r.bottom)
        ..close();
    case 'arrow':
      final hh = r.height, sh = hh * 0.25;
      final head = math.min(r.width * 0.4, hh);
      return Path()
        ..moveTo(r.left, r.top + sh)
        ..lineTo(r.right - head, r.top + sh)
        ..lineTo(r.right - head, r.top)
        ..lineTo(r.right, r.center.dy)
        ..lineTo(r.right - head, r.bottom)
        ..lineTo(r.right - head, r.bottom - sh)
        ..lineTo(r.left, r.bottom - sh)
        ..close();
    case 'line':
      return Path()
        ..moveTo(r.left, r.center.dy)
        ..lineTo(r.right, r.center.dy);
    case 'star':
      final p = Path();
      for (var i = 0; i < 10; i++) {
        final a = -math.pi / 2 + i * math.pi / 5;
        final rad = i.isEven ? 1.0 : 0.45;
        final pt = Offset(r.center.dx + math.cos(a) * r.width / 2 * rad, r.center.dy + math.sin(a) * r.height / 2 * rad);
        i == 0 ? p.moveTo(pt.dx, pt.dy) : p.lineTo(pt.dx, pt.dy);
      }
      return p..close();
    default:
      return Path()..addRect(r);
  }
}

void paintItem(Canvas canvas, SlideItem it, Map<String, ui.Image> images) {
  final r = it.rect;
  if (it.kind == 'image') {
    final img = images[it.file];
    if (img != null) {
      paintImage(canvas: canvas, rect: r, image: img, fit: BoxFit.contain);
    } else {
      canvas.drawRect(r, Paint()..color = const Color(0x22000000));
    }
    return;
  }
  if (it.kind == 'shape') {
    final path = shapePath(it.geom, r);
    if (it.fill != null && it.geom != 'line') canvas.drawPath(path, Paint()..color = Color(it.fill!));
    if (it.line != null || it.geom == 'line') {
      canvas.drawPath(
          path,
          Paint()
            ..color = Color(it.line ?? it.fill ?? 0xFF333333)
            ..style = PaintingStyle.stroke
            ..strokeWidth = it.geom == 'line' ? math.max(2, r.height) : 2);
    }
  } else if (it.fill != null) {
    canvas.drawRect(r, Paint()..color = Color(it.fill!));
  }
  if (it.text.isEmpty) return;
  final lines = it.text.split('\n');
  final spans = <TextSpan>[];
  for (var i = 0; i < lines.length; i++) {
    spans.add(TextSpan(text: '${it.bullets && lines[i].trim().isNotEmpty ? '•  ' : ''}${lines[i]}${i < lines.length - 1 ? '\n' : ''}'));
  }
  final tp = TextPainter(
    text: TextSpan(
      children: spans,
      style: TextStyle(
        fontSize: it.size,
        height: 1.18,
        color: Color(it.color),
        fontWeight: it.bold ? FontWeight.w700 : FontWeight.w400,
        fontStyle: it.italic ? FontStyle.italic : FontStyle.normal,
        decoration: it.underline ? TextDecoration.underline : null,
      ),
    ),
    textAlign: switch (it.align) { 'c' => TextAlign.center, 'r' => TextAlign.right, 'j' => TextAlign.justify, _ => TextAlign.left },
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: math.max(10, r.width - 8));
  final dy = switch (it.valign) {
    'c' => (r.height - tp.height) / 2,
    'b' => r.height - tp.height - 4,
    _ => 4.0,
  };
  tp.paint(canvas, Offset(r.left + 4, r.top + dy));
}

Future<Map<String, ui.Image>> loadDeckImages(Deck d, String dir, [Map<String, ui.Image>? cache]) async {
  final out = <String, ui.Image>{...?cache};
  final names = {
    for (final s in d.slides) ...[
      if (s.bgImage.isNotEmpty) s.bgImage,
      for (final it in s.items)
        if (it.kind == 'image' && it.file.isNotEmpty) it.file
    ]
  };
  for (final n in names) {
    if (out.containsKey(n)) continue;
    final f = File('$dir/$n');
    if (!await f.exists()) continue;
    try {
      final codec = await ui.instantiateImageCodec(await f.readAsBytes());
      out[n] = (await codec.getNextFrame()).image;
    } catch (_) {}
  }
  return out;
}

Future<Uint8List?> renderSlidePng(Deck d, Slide s, Map<String, ui.Image> images, {double scale = 2, bool inkOnly = false, int step = 1 << 20}) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.scale(scale);
  if (inkOnly) {
    for (final st in s.ink) {
      InkRenderer.paintStroke(c, st);
    }
  } else {
    paintSlide(c, d, s, images, step: step);
  }
  final img = await rec.endRecording().toImage((d.w * scale).round(), (d.h * scale).round());
  final b = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return b?.buffer.asUint8List();
}

/// [steps]: una pagina per ogni clic delle animazioni (come nella presentazione).
Future<List<int>> deckToPdf(Deck d, String dir, {bool steps = false}) async {
  final images = await loadDeckImages(d, dir);
  final doc = sf.PdfDocument();
  doc.pageSettings.margins.all = 0;
  doc.pageSettings.size = Size(d.w, d.h);
  doc.pageSettings.orientation = d.w > d.h ? sf.PdfPageOrientation.landscape : sf.PdfPageOrientation.portrait;
  for (final s in d.slides) {
    if (s.hidden) continue;
    for (var k = steps ? 0 : s.steps; k <= s.steps; k++) {
      final png = await renderSlidePng(d, s, images, scale: 2, step: k);
      if (png == null) continue;
      final page = doc.pages.add();
      page.graphics.drawImage(sf.PdfBitmap(png), Rect.fromLTWH(0, 0, page.getClientSize().width, page.getClientSize().height));
    }
  }
  final bytes = await doc.save();
  doc.dispose();
  return bytes;
}

// -----------------------------------------------------------------------------
// Importazione .pptx

class PptxImport {
  static const _emu = 12700.0; // EMU per punto

  static Future<Deck> read(String path, String dir) async {
    final arc = ZipDecoder().decodeBytes(await File(path).readAsBytes());
    String? text(String name) {
      final f = arc.findFile(name);
      if (f == null) return null;
      return utf8.decode(f.content as List<int>, allowMalformed: true);
    }

    XmlDocument? xmlOf(String name) {
      final t = text(name);
      return t == null ? null : XmlDocument.parse(t);
    }

    Map<String, (String, String)> rels(String part) {
      final i = part.lastIndexOf('/');
      final relName = '${part.substring(0, i)}/_rels/${part.substring(i + 1)}.rels';
      final x = xmlOf(relName);
      final out = <String, (String, String)>{};
      if (x == null) return out;
      for (final r in x.findAllElements('Relationship')) {
        var t = r.getAttribute('Target') ?? '';
        if (!t.startsWith('/')) t = _resolve(part.substring(0, i), t);
        out[r.getAttribute('Id') ?? ''] = (t.replaceFirst(RegExp(r'^/'), ''), r.getAttribute('Type') ?? '');
      }
      return out;
    }

    final pres = xmlOf('ppt/presentation.xml');
    if (pres == null) throw 'File PowerPoint non valido';
    final sz = pres.findAllElements('p:sldSz').firstOrNull;
    final cx = double.tryParse(sz?.getAttribute('cx') ?? '') ?? 12192000;
    final cy = double.tryParse(sz?.getAttribute('cy') ?? '') ?? 6858000;
    final deck = Deck(w: cx / _emu, h: cy / _emu);
    final presRels = rels('ppt/presentation.xml');

    // tema
    final scheme = <String, int>{};
    final themeEntry = presRels.values.where((v) => v.$2.endsWith('/theme')).firstOrNull;
    final theme = themeEntry == null ? null : xmlOf(themeEntry.$1);
    if (theme != null) {
      final cs = theme.findAllElements('a:clrScheme').firstOrNull;
      for (final e in cs?.childElements ?? <XmlElement>[]) {
        final name = e.name.local;
        final srgb = e.findElements('a:srgbClr').firstOrNull?.getAttribute('val');
        final sys = e.findElements('a:sysClr').firstOrNull?.getAttribute('lastClr');
        final hex = srgb ?? sys;
        if (hex != null) scheme[name] = 0xFF000000 | int.parse(hex, radix: 16);
      }
      scheme['tx1'] = scheme['dk1'] ?? 0xFF000000;
      scheme['bg1'] = scheme['lt1'] ?? 0xFFFFFFFF;
      scheme['tx2'] = scheme['dk2'] ?? 0xFF333333;
      scheme['bg2'] = scheme['lt2'] ?? 0xFFEEEEEE;
    }

    int? colorIn(XmlElement? e) {
      if (e == null) return null;
      final fill = e.name.local == 'solidFill' ? e : e.findElements('a:solidFill').firstOrNull;
      if (fill == null) return null;
      final srgb = fill.findElements('a:srgbClr').firstOrNull;
      int? c;
      XmlElement? clr;
      if (srgb != null) {
        c = 0xFF000000 | int.parse(srgb.getAttribute('val') ?? '000000', radix: 16);
        clr = srgb;
      }
      final sch = fill.findElements('a:schemeClr').firstOrNull;
      if (sch != null) {
        c = scheme[sch.getAttribute('val')] ?? 0xFF333333;
        clr = sch;
      }
      final sys = fill.findElements('a:sysClr').firstOrNull;
      if (sys != null) c = 0xFF000000 | int.parse(sys.getAttribute('lastClr') ?? '000000', radix: 16);
      if (c != null && clr != null) {
        final lm = clr.findElements('a:lumMod').firstOrNull?.getAttribute('val');
        final lo = clr.findElements('a:lumOff').firstOrNull?.getAttribute('val');
        if (lm != null || lo != null) {
          final hsl = HSLColor.fromColor(Color(c));
          final l = (hsl.lightness * (int.parse(lm ?? '100000') / 100000) + int.parse(lo ?? '0') / 100000).clamp(0.0, 1.0);
          c = hsl.withLightness(l).toColor().value;
        }
      }
      return c;
    }

    final notesBySlide = <String, String>{};
    final sldIds = pres.findAllElements('p:sldId').toList();
    var mediaN = 0;

    for (final sid in sldIds) {
      final rid = sid.getAttribute('r:id') ?? '';
      final part = presRels[rid]?.$1;
      if (part == null) continue;
      final sx = xmlOf(part);
      if (sx == null) continue;
      final srels = rels(part);
      final layoutPart = srels.values.where((v) => v.$2.endsWith('/slideLayout')).firstOrNull?.$1;
      final layout = layoutPart == null ? null : xmlOf(layoutPart);
      final masterPart = layoutPart == null ? null : rels(layoutPart).values.where((v) => v.$2.endsWith('/slideMaster')).firstOrNull?.$1;
      final master = masterPart == null ? null : xmlOf(masterPart);

      // segnaposto ereditati
      Map<String, XmlElement> placeholders(XmlDocument? d) {
        final m = <String, XmlElement>{};
        if (d == null) return m;
        for (final sp in d.findAllElements('p:sp')) {
          final ph = sp.findAllElements('p:ph').firstOrNull;
          if (ph == null) continue;
          final t = ph.getAttribute('type') ?? 'body';
          final idx = ph.getAttribute('idx');
          m['t:$t'] ??= sp;
          if (idx != null) m['i:$idx'] ??= sp;
        }
        return m;
      }

      final lph = placeholders(layout), mph = placeholders(master);

      final slide = Slide(id: newId());
      // sfondo
      for (final d in [sx, layout, master]) {
        if (d == null) continue;
        final bg = d.findAllElements('p:bg').firstOrNull;
        if (bg == null) continue;
        final c = colorIn(bg.findAllElements('a:solidFill').firstOrNull);
        if (c != null) {
          slide.bg = c;
          break;
        }
        final blip = bg.findAllElements('a:blip').firstOrNull;
        if (blip != null) {
          final relsOf = d == sx ? srels : rels(d == layout ? layoutPart! : masterPart!);
          final target = relsOf[blip.getAttribute('r:embed') ?? '']?.$1;
          final name = await _extract(arc, target, dir, 'bg_${mediaN++}');
          if (name != null) {
            slide.bgImage = name;
            deck.media.add(name);
          }
          break;
        }
      }

      Future<void> walk(XmlElement tree, {double ox = 0, double oy = 0, double kx = 1, double ky = 1}) async {
        for (final el in tree.childElements) {
          final tag = el.name.qualified;
          if (tag == 'p:grpSp') {
            final xf = el.findElements('p:grpSpPr').firstOrNull?.findElements('a:xfrm').firstOrNull;
            if (xf != null) {
              final off = xf.findElements('a:off').first, ext = xf.findElements('a:ext').first;
              final choff = xf.findElements('a:chOff').firstOrNull ?? off, chext = xf.findElements('a:chExt').firstOrNull ?? ext;
              double n(XmlElement e, String a) => double.tryParse(e.getAttribute(a) ?? '0') ?? 0;
              final sxk = n(chext, 'cx') == 0 ? 1.0 : n(ext, 'cx') / n(chext, 'cx');
              final syk = n(chext, 'cy') == 0 ? 1.0 : n(ext, 'cy') / n(chext, 'cy');
              await walk(el,
                  ox: ox + (n(off, 'x') - n(choff, 'x') * sxk) * kx,
                  oy: oy + (n(off, 'y') - n(choff, 'y') * syk) * ky,
                  kx: kx * sxk,
                  ky: ky * syk);
            } else {
              await walk(el, ox: ox, oy: oy, kx: kx, ky: ky);
            }
            continue;
          }
          if (tag != 'p:sp' && tag != 'p:pic' && tag != 'p:graphicFrame' && tag != 'p:cxnSp') continue;
          final ph = el.findAllElements('p:ph').firstOrNull;
          final phType = ph?.getAttribute('type') ?? (ph != null ? 'body' : '');
          final phIdx = ph?.getAttribute('idx');
          XmlElement? xfrm = (el.findElements('p:spPr').firstOrNull ?? el.findElements('p:xfrm').firstOrNull)?.name.local == 'xfrm'
              ? el.findElements('p:xfrm').firstOrNull
              : el.findElements('p:spPr').firstOrNull?.findElements('a:xfrm').firstOrNull;
          xfrm ??= el.findElements('p:xfrm').firstOrNull;
          XmlElement? inherited;
          if (ph != null) {
            inherited = (phIdx != null ? lph['i:$phIdx'] : null) ?? lph['t:$phType'] ?? (phIdx != null ? mph['i:$phIdx'] : null) ?? mph['t:$phType'];
            if (phType == 'body' && inherited == null) inherited = lph['t:obj'] ?? mph['t:body'];
          }
          xfrm ??= inherited?.findElements('p:spPr').firstOrNull?.findElements('a:xfrm').firstOrNull;
          if (xfrm == null) continue;
          final off = xfrm.findElements('a:off').firstOrNull, ext = xfrm.findElements('a:ext').firstOrNull;
          if (off == null || ext == null) continue;
          double a(XmlElement e, String n) => double.tryParse(e.getAttribute(n) ?? '0') ?? 0;
          final x = (ox + a(off, 'x') * kx) / _emu, y = (oy + a(off, 'y') * ky) / _emu;
          final w = a(ext, 'cx') * kx / _emu, h = a(ext, 'cy') * ky / _emu;
          if (['dt', 'ftr', 'sldNum'].contains(phType)) continue;

          if (tag == 'p:pic') {
            final blip = el.findAllElements('a:blip').firstOrNull;
            final target = srels[blip?.getAttribute('r:embed') ?? '']?.$1;
            final name = await _extract(arc, target, dir, 'img_${mediaN++}');
            if (name != null) {
              deck.media.add(name);
              slide.items.add(SlideItem(id: newId(), kind: 'image', x: x, y: y, w: w, h: h, file: name));
            }
            continue;
          }
          if (tag == 'p:graphicFrame') {
            final rows = <String>[];
            for (final tr in el.findAllElements('a:tr')) {
              rows.add(tr.findElements('a:tc').map((tc) => tc.findAllElements('a:t').map((t) => t.innerText).join(' ')).join('   |   '));
            }
            if (rows.isEmpty) continue;
            slide.items.add(SlideItem(id: newId(), kind: 'text', x: x, y: y, w: w, h: h, text: rows.join('\n'), size: 14, color: scheme['tx1'] ?? 0xFF222222, line: 0xFF999999));
            continue;
          }
          final spPr = el.findElements('p:spPr').firstOrNull;
          final geom = spPr?.findElements('a:prstGeom').firstOrNull?.getAttribute('prst') ?? 'rect';
          final fill = colorIn(spPr);
          final ln = colorIn(spPr?.findElements('a:ln').firstOrNull);
          final body = el.findElements('p:txBody').firstOrNull;
          final paras = <String>[];
          double? size;
          bool? bold, italic, underline;
          int? color;
          var align = 'l';
          var bullets = phType == 'body' || phType == 'obj' || (ph != null && phType.isEmpty);
          if (body != null) {
            for (final p in body.findElements('a:p')) {
              final ppr = p.findElements('a:pPr').firstOrNull;
              final al = ppr?.getAttribute('algn');
              if (al == 'ctr') align = 'c';
              if (al == 'r') align = 'r';
              if (al == 'just') align = 'j';
              if (ppr?.findElements('a:buNone').isNotEmpty == true) bullets = false;
              if (ppr?.findElements('a:buChar').isNotEmpty == true || ppr?.findElements('a:buAutoNum').isNotEmpty == true) bullets = true;
              final b = StringBuffer();
              final lvl = int.tryParse(ppr?.getAttribute('lvl') ?? '0') ?? 0;
              if (lvl > 0) b.write('    ' * lvl);
              for (final r in p.childElements) {
                if (r.name.local == 'r' || r.name.local == 'fld') {
                  final rpr = r.findElements('a:rPr').firstOrNull;
                  if (rpr != null) {
                    size ??= double.tryParse(rpr.getAttribute('sz') ?? '') == null ? null : double.parse(rpr.getAttribute('sz')!) / 100;
                    bold ??= rpr.getAttribute('b') == '1' ? true : null;
                    italic ??= rpr.getAttribute('i') == '1' ? true : null;
                    underline ??= (rpr.getAttribute('u') ?? 'none') != 'none' ? true : null;
                    color ??= colorIn(rpr);
                  }
                  b.write(r.findElements('a:t').map((t) => t.innerText).join());
                } else if (r.name.local == 'br') {
                  b.write('\n');
                }
              }
              paras.add(b.toString());
            }
          }
          var text = paras.join('\n').replaceAll(RegExp(r'\n+$'), '');
          // dimensione predefinita dal segnaposto
          if (size == null && inherited != null) {
            final s = inherited.findAllElements('a:defRPr').firstOrNull?.getAttribute('sz') ??
                inherited.findAllElements('a:rPr').firstOrNull?.getAttribute('sz');
            if (s != null) size = double.parse(s) / 100;
          }
          if (size == null && master != null) {
            final style = phType == 'title' || phType == 'ctrTitle'
                ? master.findAllElements('p:titleStyle').firstOrNull
                : (ph != null ? master.findAllElements('p:bodyStyle').firstOrNull : master.findAllElements('p:otherStyle').firstOrNull);
            final s = style?.findAllElements('a:defRPr').firstOrNull?.getAttribute('sz');
            if (s != null) size = double.parse(s) / 100;
          }
          size ??= phType == 'title' || phType == 'ctrTitle' ? 40 : (ph != null ? 24 : 18);
          // la dimensione dei titoli viene ridotta automaticamente da PowerPoint se il testo è lungo
          if (body?.findAllElements('a:normAutofit').firstOrNull != null) {
            final fs = body!.findAllElements('a:normAutofit').first.getAttribute('fontScale');
            if (fs != null) size = size! * int.parse(fs) / 100000;
          }
          if (color == null && master != null) {
            final style = phType == 'title' || phType == 'ctrTitle' ? master.findAllElements('p:titleStyle').firstOrNull : master.findAllElements('p:bodyStyle').firstOrNull;
            color = colorIn(style?.findAllElements('a:defRPr').firstOrNull);
          }
          if ((phType == 'title' || phType == 'ctrTitle') && align == 'l' && phType == 'ctrTitle') align = 'c';
          if (text.isEmpty && fill == null && ln == null) continue;
          final anchor = body?.findElements('a:bodyPr').firstOrNull?.getAttribute('anchor') ??
              inherited?.findAllElements('a:bodyPr').firstOrNull?.getAttribute('anchor');
          final isShape = geom != 'rect' || fill != null || ln != null;
          slide.items.add(SlideItem(
            id: newId(),
            kind: isShape && text.isEmpty ? 'shape' : (isShape ? 'shape' : 'text'),
            x: x,
            y: y,
            w: math.max(4, w),
            h: math.max(2, h),
            text: text,
            size: size!,
            bold: bold ?? (phType == 'title' || phType == 'ctrTitle'),
            italic: italic ?? false,
            underline: underline ?? false,
            color: color ?? scheme['tx1'] ?? 0xFF222222,
            align: align,
            valign: anchor == 'ctr' ? 'c' : (anchor == 'b' ? 'b' : (isShape && text.isNotEmpty ? 'c' : 't')),
            fill: fill,
            line: ln,
            geom: switch (geom) {
              'ellipse' => 'ellipse',
              'roundRect' => 'round',
              'triangle' => 'triangle',
              'rightArrow' => 'arrow',
              'line' || 'straightConnector1' => 'line',
              'star5' => 'star',
              _ => 'rect',
            },
            bullets: bullets && text.contains('\n') || (bullets && phType == 'body'),
          ));
          if (isShape && text.isNotEmpty && align == 'l') slide.items.last.align = 'c';
        }
      }

      final tree = sx.findAllElements('p:spTree').firstOrNull;
      if (tree != null) await walk(tree);

      // note del relatore
      final notesPart = srels.values.where((v) => v.$2.endsWith('/notesSlide')).firstOrNull?.$1;
      if (notesPart != null) {
        final nx = xmlOf(notesPart);
        if (nx != null) {
          for (final sp in nx.findAllElements('p:sp')) {
            final ph = sp.findAllElements('p:ph').firstOrNull;
            if (ph?.getAttribute('type') == 'body') {
              slide.notes = sp.findAllElements('a:p').map((p) => p.findAllElements('a:t').map((t) => t.innerText).join()).join('\n').trim();
            }
          }
        }
      }
      notesBySlide[slide.id] = slide.notes;
      final tr = sx.findAllElements('p:transition').firstOrNull;
      if (tr != null) {
        final kind = tr.childElements.firstOrNull?.name.local ?? '';
        slide.transition = switch (kind) {
          'fade' || 'dissolve' => 'fade',
          'push' || 'cover' || 'pull' || 'wipe' || 'split' => 'slide',
          'zoom' || 'circle' || 'newsflash' => 'zoom',
          '' => '',
          _ => 'fade',
        };
      }
      deck.slides.add(slide);
    }
    if (deck.slides.isEmpty) deck.slides.add(deck.newSlide('title'));
    return deck;
  }

  static String _resolve(String base, String rel) {
    final parts = base.split('/');
    for (final p in rel.split('/')) {
      if (p == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else if (p != '.') {
        parts.add(p);
      }
    }
    return parts.join('/');
  }

  static Future<String?> _extract(Archive arc, String? target, String dir, String base) async {
    if (target == null) return null;
    final f = arc.findFile(target);
    if (f == null) return null;
    final ext = target.split('.').last.toLowerCase();
    if (!['png', 'jpg', 'jpeg', 'gif', 'bmp', 'webp'].contains(ext)) return null;
    final name = '${base}_${newId()}.$ext';
    await File('$dir/$name').writeAsBytes(f.content as List<int>);
    return name;
  }
}

// -----------------------------------------------------------------------------
// Esportazione .pptx

class PptxExport {
  static String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
  static String _hex(int c) => (c & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
  static int _e(double pt) => (pt * 12700).round();

  static String _transitionXml(String t) => switch (t) {
        'fade' => '<p:transition spd="med"><p:fade/></p:transition>',
        'slide' => '<p:transition spd="med"><p:push dir="l"/></p:transition>',
        'zoom' => '<p:transition spd="med"><p:zoom/></p:transition>',
        _ => '',
      };

  /// Animazioni "compare al clic" (effetto Comparsa di PowerPoint).
  static String _timingXml(Map<int, List<int>> anim) {
    if (anim.isEmpty) return '';
    var n = 2;
    final steps = anim.keys.toList()..sort();
    final b = StringBuffer();
    for (final k in steps) {
      final outer = ++n, inner = ++n;
      b.write('<p:par><p:cTn id="$outer" fill="hold"><p:stCondLst><p:cond delay="indefinite"/></p:stCondLst><p:childTnLst>'
          '<p:par><p:cTn id="$inner" fill="hold"><p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst>');
      var first = true;
      for (final spid in anim[k]!) {
        final e = ++n, set = ++n;
        b.write('<p:par><p:cTn id="$e" presetID="1" presetClass="entr" presetSubtype="0" fill="hold" grpId="0" nodeType="${first ? 'clickEffect' : 'withEffect'}">'
            '<p:stCondLst><p:cond delay="0"/></p:stCondLst><p:childTnLst><p:set><p:cBhvr><p:cTn id="$set" dur="1" fill="hold"><p:stCondLst><p:cond delay="0"/></p:stCondLst></p:cTn>'
            '<p:tgtEl><p:spTgt spid="$spid"/></p:tgtEl><p:attrNameLst><p:attrName>style.visibility</p:attrName></p:attrNameLst></p:cBhvr>'
            '<p:to><p:strVal val="visible"/></p:to></p:set></p:childTnLst></p:cTn></p:par>');
        first = false;
      }
      b.write('</p:childTnLst></p:cTn></p:par></p:childTnLst></p:cTn></p:par>');
    }
    return '<p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot"><p:childTnLst>'
        '<p:seq concurrent="1" nextAc="seek"><p:cTn id="2" dur="indefinite" nodeType="mainSeq"><p:childTnLst>$b</p:childTnLst></p:cTn>'
        '<p:prevCondLst><p:cond evt="onPrev" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:prevCondLst>'
        '<p:nextCondLst><p:cond evt="onNext" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:nextCondLst></p:seq>'
        '</p:childTnLst></p:cTn></p:par></p:tnLst></p:timing>';
  }

  static Future<List<int>> build(Deck d, String dir) async {
    final arc = Archive();
    void add(String name, String content) {
      final b = utf8.encode(content);
      arc.addFile(ArchiveFile(name, b.length, b));
    }

    void addBytes(String name, List<int> b) => arc.addFile(ArchiveFile(name, b.length, b));
    final images = await loadDeckImages(d, dir);
    final n = d.slides.length;
    const ns = 'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"';
    const relNs = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

    add('[Content_Types].xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
<Default Extension="xml" ContentType="application/xml"/>
<Default Extension="png" ContentType="image/png"/>
<Default Extension="jpg" ContentType="image/jpeg"/>
<Default Extension="jpeg" ContentType="image/jpeg"/>
<Default Extension="gif" ContentType="image/gif"/>
<Default Extension="bmp" ContentType="image/bmp"/>
<Default Extension="webp" ContentType="image/webp"/>
<Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>
<Override PartName="/ppt/slideMasters/slideMaster1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>
<Override PartName="/ppt/slideLayouts/slideLayout1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>
<Override PartName="/ppt/theme/theme1.xml" ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>
${[for (var i = 1; i <= n; i++) '<Override PartName="/ppt/slides/slide$i.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>'].join('\n')}
</Types>''');
    add('_rels/.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$relNs/officeDocument" Target="ppt/presentation.xml"/></Relationships>''');
    add('ppt/presentation.xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:presentation $ns saveSubsetFonts="1"><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst><p:sldIdLst>${[for (var i = 1; i <= n; i++) '<p:sldId id="${255 + i}" r:id="rId${i + 2}"/>'].join()}</p:sldIdLst><p:sldSz cx="${_e(d.w)}" cy="${_e(d.h)}"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>''');
    add('ppt/_rels/presentation.xml.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$relNs/slideMaster" Target="slideMasters/slideMaster1.xml"/><Relationship Id="rId2" Type="$relNs/theme" Target="theme/theme1.xml"/>${[for (var i = 1; i <= n; i++) '<Relationship Id="rId${i + 2}" Type="$relNs/slide" Target="slides/slide$i.xml"/>'].join()}</Relationships>''');
    const emptyTree = '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>';
    add('ppt/slideMasters/slideMaster1.xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldMaster $ns><p:cSld><p:bg><p:bgRef idx="1001"><a:schemeClr val="bg1"/></p:bgRef></p:bg><p:spTree>$emptyTree</p:spTree></p:cSld><p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>''');
    add('ppt/slideMasters/_rels/slideMaster1.xml.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$relNs/slideLayout" Target="../slideLayouts/slideLayout1.xml"/><Relationship Id="rId2" Type="$relNs/theme" Target="../theme/theme1.xml"/></Relationships>''');
    add('ppt/slideLayouts/slideLayout1.xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldLayout $ns type="blank" preserve="1"><p:cSld name="Vuota"><p:spTree>$emptyTree</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>''');
    add('ppt/slideLayouts/_rels/slideLayout1.xml.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$relNs/slideMaster" Target="../slideMasters/slideMaster1.xml"/></Relationships>''');
    add('ppt/theme/theme1.xml', _theme(d.th));

    var mediaN = 0;
    for (var i = 0; i < n; i++) {
      final s = d.slides[i];
      final rels = <String>['<Relationship Id="rId1" Type="$relNs/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>'];
      final shapes = StringBuffer();
      var id = 2;
      final anim = <int, List<int>>{}; // clic → id delle forme
      String addImage(List<int> bytes, String ext) {
        mediaN++;
        final name = 'image$mediaN.$ext';
        addBytes('ppt/media/$name', bytes);
        final rid = 'rId${rels.length + 1}';
        rels.add('<Relationship Id="$rid" Type="$relNs/image" Target="../media/$name"/>');
        return rid;
      }

      String pic(String rid, double x, double y, double w, double h) =>
          '<p:pic><p:nvPicPr><p:cNvPr id="${id++}" name="Immagine ${id - 1}"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="$rid"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x="${_e(x)}" y="${_e(y)}"/><a:ext cx="${_e(w)}" cy="${_e(h)}"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr></p:pic>';

      if (s.bgImage.isNotEmpty) {
        final f = File('$dir/${s.bgImage}');
        if (await f.exists()) shapes.write(pic(addImage(await f.readAsBytes(), s.bgImage.split('.').last), 0, 0, d.w, d.h));
      }
      for (final it in s.items) {
        if (it.kind == 'image') {
          final f = File('$dir/${it.file}');
          if (!await f.exists()) continue;
          // mantiene le proporzioni come nell'app (adatta al riquadro)
          final img = images[it.file];
          var x = it.x, y = it.y, w = it.w, h = it.h;
          if (img != null) {
            final ar = img.width / img.height;
            if (w / h > ar) {
              final nw = h * ar;
              x += (w - nw) / 2;
              w = nw;
            } else {
              final nh = w / ar;
              y += (h - nh) / 2;
              h = nh;
            }
          }
          shapes.write(pic(addImage(await f.readAsBytes(), it.file.split('.').last), x, y, w, h));
          if (it.anim > 0) (anim[it.anim] ??= []).add(id - 1);
          continue;
        }
        final prst = switch (it.geom) {
          'ellipse' => 'ellipse',
          'round' => 'roundRect',
          'triangle' => 'triangle',
          'arrow' => 'rightArrow',
          'line' => 'line',
          'star' => 'star5',
          _ => 'rect',
        };
        final fill = it.fill != null && it.geom != 'line' ? '<a:solidFill><a:srgbClr val="${_hex(it.fill!)}"/></a:solidFill>' : '<a:noFill/>';
        final ln = it.line != null || it.geom == 'line'
            ? '<a:ln w="${it.geom == 'line' ? _e(math.max(2, it.h)) : 25400}"><a:solidFill><a:srgbClr val="${_hex(it.line ?? it.fill ?? 0xFF333333)}"/></a:solidFill></a:ln>'
            : '<a:ln><a:noFill/></a:ln>';
        final algn = switch (it.align) { 'c' => 'ctr', 'r' => 'r', 'j' => 'just', _ => 'l' };
        final anchor = switch (it.valign) { 'c' => 'ctr', 'b' => 'b', _ => 't' };
        final paras = it.text.isEmpty
            ? '<a:p><a:endParaRPr lang="it-IT"/></a:p>'
            : it.text.split('\n').map((line) {
                final bu = it.bullets && line.trim().isNotEmpty ? '<a:buFont typeface="Arial"/><a:buChar char="•"/>' : '<a:buNone/>';
                final ind = it.bullets ? ' marL="285750" indent="-285750"' : '';
                return '<a:p><a:pPr algn="$algn"$ind>$bu</a:pPr><a:r><a:rPr lang="it-IT" sz="${(it.size * 100).round()}" b="${it.bold ? 1 : 0}" i="${it.italic ? 1 : 0}"${it.underline ? ' u="sng"' : ''} dirty="0"><a:solidFill><a:srgbClr val="${_hex(it.color)}"/></a:solidFill></a:rPr><a:t>${_esc(line)}</a:t></a:r></a:p>';
              }).join();
        shapes.write(
            '<p:sp><p:nvSpPr><p:cNvPr id="${id++}" name="${it.kind == 'text' ? 'Testo' : 'Forma'} ${id - 1}"/><p:cNvSpPr${it.kind == 'text' ? ' txBox="1"' : ''}/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="${_e(it.x)}" y="${_e(it.y)}"/><a:ext cx="${_e(it.w)}" cy="${_e(math.max(1, it.h))}"/></a:xfrm><a:prstGeom prst="$prst"><a:avLst/></a:prstGeom>$fill$ln</p:spPr><p:txBody><a:bodyPr wrap="square" lIns="50800" tIns="50800" rIns="50800" bIns="50800" anchor="$anchor"><a:normAutofit/></a:bodyPr><a:lstStyle/>$paras</p:txBody></p:sp>');
        if (it.anim > 0) (anim[it.anim] ??= []).add(id - 1);
      }
      if (s.ink.isNotEmpty) {
        final png = await renderSlidePng(d, s, images, scale: 2, inkOnly: true);
        if (png != null) shapes.write(pic(addImage(png, 'png'), 0, 0, d.w, d.h));
      }
      final bg = '<p:bg><p:bgPr><a:solidFill><a:srgbClr val="${_hex(s.bg ?? d.th.bg)}"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>';
      add('ppt/slides/slide${i + 1}.xml', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sld $ns${s.hidden ? ' show="0"' : ''}><p:cSld>$bg<p:spTree>$emptyTree$shapes</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>${_transitionXml(s.transition)}${_timingXml(anim)}</p:sld>''');
      add('ppt/slides/_rels/slide${i + 1}.xml.rels', '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${rels.join()}</Relationships>''');
    }
    return ZipEncoder().encode(arc)!;
  }

  static String _theme(SlideTheme t) {
    String c(int v) => '<a:srgbClr val="${_hex(v)}"/>';
    String fills() => '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>' * 3;
    return '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="Folio"><a:themeElements><a:clrScheme name="Folio"><a:dk1>${c(0xFF000000)}</a:dk1><a:lt1>${c(0xFFFFFFFF)}</a:lt1><a:dk2>${c(t.title)}</a:dk2><a:lt2>${c(0xFFEEEEEE)}</a:lt2><a:accent1>${c(t.accent)}</a:accent1><a:accent2>${c(0xFF2B579A)}</a:accent2><a:accent3>${c(0xFF1D6F42)}</a:accent3><a:accent4>${c(0xFFC43E1C)}</a:accent4><a:accent5>${c(0xFF7A4BA0)}</a:accent5><a:accent6>${c(0xFF16A3A3)}</a:accent6><a:hlink>${c(0xFF0563C1)}</a:hlink><a:folHlink>${c(0xFF954F72)}</a:folHlink></a:clrScheme><a:fontScheme name="Folio"><a:majorFont><a:latin typeface="Calibri Light"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont></a:fontScheme><a:fmtScheme name="Folio"><a:fillStyleLst>${fills()}</a:fillStyleLst><a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="12700"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln><a:ln w="19050"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst>${fills()}</a:bgFillStyleLst></a:fmtScheme></a:themeElements><a:objectDefaults/><a:extraClrSchemeLst/></a:theme>''';
  }
}
