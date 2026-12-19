import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';

/// Superficie su cui disegnare i modelli: lo schermo o il PDF esportato.
abstract class TplSink {
  void line(Offset a, Offset b, double width, int color);
  void rect(Rect r, double width, int color, {int? fill});
  void circle(Offset c, double radius, int color);
  void text(String s, Offset at, double size, int color, {bool bold = false});
}

class CanvasSink implements TplSink {
  CanvasSink(this.canvas);
  final Canvas canvas;

  @override
  void line(Offset a, Offset b, double width, int color) => canvas.drawLine(
      a,
      b,
      Paint()
        ..color = Color(color)
        ..strokeWidth = width);

  @override
  void rect(Rect r, double width, int color, {int? fill}) {
    if (fill != null) canvas.drawRect(r, Paint()..color = Color(fill));
    if (width > 0) {
      canvas.drawRect(
          r,
          Paint()
            ..color = Color(color)
            ..style = PaintingStyle.stroke
            ..strokeWidth = width);
    }
  }

  @override
  void circle(Offset c, double radius, int color) =>
      canvas.drawCircle(c, radius, Paint()..color = Color(color));

  @override
  void text(String s, Offset at, double size, int color, {bool bold = false}) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(
            fontFamily: 'Jakarta', // carattere incluso nell'app: si vede anche offline
            fontSize: size,
            color: Color(color),
            fontWeight: bold ? FontWeight.w600 : FontWeight.w400),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, at);
  }
}

const _mesi = [
  'Gennaio', 'Febbraio', 'Marzo', 'Aprile', 'Maggio', 'Giugno',
  'Luglio', 'Agosto', 'Settembre', 'Ottobre', 'Novembre', 'Dicembre'
];
const _giorni = ['Lunedì', 'Martedì', 'Mercoledì', 'Giovedì', 'Venerdì', 'Sabato', 'Domenica'];
const _giorniBrevi = ['L', 'M', 'M', 'G', 'V', 'S', 'D'];

String meseNome(int m) => _mesi[(m - 1) % 12];

/// Disegna un modello di pagina in coordinate pagina (punti).
void drawTemplate(
    TplSink s, PageTemplate t, int paper, double w, double h, int dateMs) {
  final dark = Color(paper).computeLuminance() < 0.4;
  final line = dark ? 0x33FFFFFF : 0x3D3A6EA5;
  final strong = dark ? 0x66FFFFFF : 0x803A6EA5;
  final ink = dark ? 0xCCFFFFFF : 0xFF33475B;
  final soft = dark ? 0x99FFFFFF : 0xFF7A8B9A;
  final tint = dark ? 0x14FFFFFF : 0x0F3A6EA5;
  final margin = dark ? 0x55FF8A80 : 0x66E05A5A;
  final date = dateMs == 0 ? null : DateTime.fromMillisecondsSinceEpoch(dateMs);
  const m = 36.0; // margine

  void ruled(double top, double bottom, double gap, {double left = 0, double? right}) {
    for (var y = top; y < bottom; y += gap) {
      s.line(Offset(left, y), Offset(right ?? w, y), 0.6, line);
    }
  }

  void header(String title, String? sub) {
    s.text(title, const Offset(m, 30), 20, ink, bold: true);
    if (sub != null) s.text(sub, const Offset(m, 56), 11, soft);
    s.line(const Offset(m, 76), Offset(w - m, 76), 1.2, strong);
  }

  switch (t) {
    case PageTemplate.plain:
      return;
    case PageTemplate.lines:
    case PageTemplate.narrowLines:
      ruled(72, h - 24, t == PageTemplate.lines ? 28 : 21);
      s.line(const Offset(64, 0), Offset(64, h), 0.8, margin);
      return;
    case PageTemplate.grid:
    case PageTemplate.smallGrid:
      final gap = t == PageTemplate.grid ? 20.0 : 14.17;
      for (var y = gap; y < h; y += gap) {
        s.line(Offset(0, y), Offset(w, y), 0.6, line);
      }
      for (var x = gap; x < w; x += gap) {
        s.line(Offset(x, 0), Offset(x, h), 0.6, line);
      }
      return;
    case PageTemplate.dots:
      for (var y = 20.0; y < h; y += 20) {
        for (var x = 20.0; x < w; x += 20) {
          s.circle(Offset(x, y), 0.9, strong);
        }
      }
      return;
    case PageTemplate.isometric:
      const g = 20.0;
      final dy = g * math.sqrt(3) / 2;
      var row = 0;
      for (var y = 10.0; y < h; y += dy, row++) {
        for (var x = (row.isOdd ? g / 2 : 0.0) + 10.0; x < w; x += g) {
          s.circle(Offset(x, y), 0.9, strong);
        }
      }
      return;
    case PageTemplate.music:
      var y = 70.0;
      while (y + 40 < h - 30) {
        for (var k = 0; k < 5; k++) {
          s.line(Offset(m, y + k * 7), Offset(w - m, y + k * 7), 0.7, strong);
        }
        y += 72;
      }
      return;
    case PageTemplate.calligraphy:
      var y = 70.0;
      while (y + 40 < h - 20) {
        s.line(Offset(m, y), Offset(w - m, y), 0.5, line);
        s.line(Offset(m, y + 12), Offset(w - m, y + 12), 0.5, line);
        s.line(Offset(m, y + 24), Offset(w - m, y + 24), 1.0, strong);
        s.line(Offset(m, y + 34), Offset(w - m, y + 34), 0.5, line);
        for (var x = m; x < w - m; x += 28) {
          s.line(Offset(x, y + 34), Offset(x + 20, y), 0.4, line);
        }
        y += 56;
      }
      return;
    case PageTemplate.cornell:
      ruled(100, h - 170, 26, left: 150);
      s.line(const Offset(0, 74), Offset(w, 74), 1.2, strong);
      s.line(const Offset(150, 74), Offset(150, h - 160), 1.2, strong);
      s.line(Offset(0, h - 160), Offset(w, h - 160), 1.2, strong);
      s.text('Parole chiave', const Offset(12, 80), 9, soft);
      s.text('Riassunto', Offset(12, h - 154), 9, soft);
      return;

    case PageTemplate.daily:
      final title = date == null
          ? 'Giornata'
          : '${_giorni[date.weekday - 1]} ${date.day} ${meseNome(date.month)} ${date.year}';
      header(title, 'Agenda giornaliera');
      const colX = 380.0;
      s.line(const Offset(colX, 86), Offset(colX, h - m), 0.8, strong);
      var y = 96.0;
      for (var hr = 7; hr <= 22; hr++) {
        s.text('${hr.toString().padLeft(2, '0')}:00', Offset(m, y - 2), 9, soft);
        s.line(Offset(m + 40, y + 10), Offset(colX - 10, y + 10), 0.6, line);
        s.line(Offset(m + 40, y + 26), Offset(colX - 10, y + 26), 0.3, line);
        y += 42;
      }
      s.text('Priorità', const Offset(colX + 12, 92), 11, ink, bold: true);
      for (var i = 0; i < 3; i++) {
        final yy = 118.0 + i * 26;
        s.rect(Rect.fromLTWH(colX + 12, yy, 10, 10), 0.8, strong);
        s.line(Offset(colX + 28, yy + 10), Offset(w - m, yy + 10), 0.6, line);
      }
      s.text('Da fare', const Offset(colX + 12, 210), 11, ink, bold: true);
      for (var i = 0; i < 8; i++) {
        final yy = 236.0 + i * 24;
        s.rect(Rect.fromLTWH(colX + 12, yy, 9, 9), 0.8, strong);
        s.line(Offset(colX + 28, yy + 9), Offset(w - m, yy + 9), 0.6, line);
      }
      s.text('Note', const Offset(colX + 12, 440), 11, ink, bold: true);
      ruled(470, h - m, 22, left: colX + 12, right: w - m);
      return;

    case PageTemplate.weekly:
      final mon = date;
      String day(int i) {
        if (mon == null) return _giorni[i];
        final d = mon.add(Duration(days: i));
        return '${_giorni[i]} ${d.day}/${d.month}';
      }

      header(
          mon == null
              ? 'Settimana'
              : 'Settimana dal ${mon.day} ${meseNome(mon.month)} ${mon.year}',
          'Agenda settimanale');
      final boxH = (h - 96 - m) / 4;
      final colW = (w - 2 * m) / 2;
      for (var i = 0; i < 8; i++) {
        final cx = m + (i % 2) * colW, cy = 90 + (i ~/ 2) * boxH;
        final r = Rect.fromLTWH(cx, cy, colW, boxH);
        s.rect(r, 0.8, strong, fill: i >= 5 && i < 7 ? tint : null);
        s.text(i < 7 ? day(i) : 'Note della settimana', Offset(cx + 8, cy + 6), 10, ink, bold: true);
        for (var y = cy + 40; y < cy + boxH - 6; y += 20) {
          s.line(Offset(cx + 8, y), Offset(cx + colW - 8, y), 0.4, line);
        }
      }
      return;

    case PageTemplate.monthly:
    case PageTemplate.habits:
      final d = date ?? DateTime(2000, 1, 1);
      final title = date == null ? 'Mese' : '${meseNome(d.month)} ${d.year}';
      if (t == PageTemplate.habits) {
        header(title, 'Abitudini del mese: una riga per abitudine, segna i giorni');
        final days = date == null ? 31 : DateTime(d.year, d.month + 1, 0).day;
        const nameW = 130.0;
        final cell = (w - 2 * m - nameW) / days;
        for (var k = 0; k < days; k++) {
          s.text('${k + 1}', Offset(m + nameW + k * cell + 1, 92), 6.5, soft);
        }
        for (var r = 0; r < 20; r++) {
          final y = 106.0 + r * 30;
          if (y + 30 > h - m) break;
          s.line(Offset(m, y + 30), Offset(w - m, y + 30), 0.6, line);
          for (var k = 0; k < days; k++) {
            s.rect(Rect.fromLTWH(m + nameW + k * cell + 1, y + 9, cell - 2, cell - 2),
                0.5, strong);
          }
        }
        return;
      }
      header(title, 'Calendario mensile');
      final gridTop = 110.0;
      final cw = (w - 2 * m) / 7;
      final ch = (h - gridTop - 140) / 6;
      for (var i = 0; i < 7; i++) {
        s.text(_giorni[i].substring(0, 3), Offset(m + i * cw + 6, 92), 10, soft, bold: true);
      }
      final first = date == null ? 0 : DateTime(d.year, d.month, 1).weekday - 1;
      final days = date == null ? 0 : DateTime(d.year, d.month + 1, 0).day;
      for (var r = 0; r < 6; r++) {
        for (var c = 0; c < 7; c++) {
          final rect = Rect.fromLTWH(m + c * cw, gridTop + r * ch, cw, ch);
          s.rect(rect, 0.6, strong, fill: c >= 5 ? tint : null);
          final n = r * 7 + c - first + 1;
          if (date != null && n >= 1 && n <= days) {
            s.text('$n', rect.topLeft + const Offset(5, 4), 10, ink, bold: true);
          }
        }
      }
      final notesTop = gridTop + 6 * ch + 14;
      s.text('Obiettivi e note del mese', Offset(m, notesTop), 11, ink, bold: true);
      ruled(notesTop + 34, h - m, 22, left: m, right: w - m);
      return;

    case PageTemplate.yearly:
      final y = date?.year;
      header(y == null ? 'Anno' : '$y', 'Anno a colpo d\'occhio');
      final bw = (w - 2 * m - 20) / 3, bh = (h - 100 - m - 30) / 4;
      for (var i = 0; i < 12; i++) {
        final bx = m + (i % 3) * (bw + 10), by = 92 + (i ~/ 3) * (bh + 10);
        s.text(_mesi[i], Offset(bx, by), 10, ink, bold: true);
        final cw = bw / 7, ch = (bh - 30) / 6;
        for (var k = 0; k < 7; k++) {
          s.text(_giorniBrevi[k], Offset(bx + k * cw + 3, by + 15), 6.5, soft);
        }
        if (y != null) {
          final first = DateTime(y, i + 1, 1).weekday - 1;
          final days = DateTime(y, i + 2, 0).day;
          for (var n = 1; n <= days; n++) {
            final idx = n + first - 1;
            s.text('$n', Offset(bx + (idx % 7) * cw + 2, by + 26 + (idx ~/ 7) * ch), 6.5,
                idx % 7 >= 5 ? soft : ink);
          }
        } else {
          s.rect(Rect.fromLTWH(bx, by + 26, bw, bh - 30), 0.5, line);
        }
      }
      return;

    case PageTemplate.todo:
      header('Cose da fare', null);
      for (var y = 100.0; y < h - m; y += 30) {
        s.rect(Rect.fromLTWH(m, y, 12, 12), 0.9, strong);
        s.line(Offset(m + 22, y + 12), Offset(w - m - 60, y + 12), 0.6, line);
        s.line(Offset(w - m - 50, y + 12), Offset(w - m, y + 12), 0.6, line);
      }
      s.text('Scadenza', Offset(w - m - 50, 84), 8, soft);
      return;

    case PageTemplate.project:
      header('Progetto', 'Attività e settimane');
      const nameW = 150.0;
      const weeks = 12;
      final cw = (w - 2 * m - nameW) / weeks;
      for (var k = 0; k < weeks; k++) {
        s.text('S${k + 1}', Offset(m + nameW + k * cw + 4, 88), 8, soft);
        s.line(Offset(m + nameW + k * cw, 100), Offset(m + nameW + k * cw, h - 220), 0.4, line);
      }
      for (var y = 100.0; y < h - 220; y += 26) {
        s.line(Offset(m, y), Offset(w - m, y), 0.6, line);
      }
      s.text('Obiettivo', Offset(m, h - 205), 11, ink, bold: true);
      s.text('Risorse e note', Offset(w / 2, h - 205), 11, ink, bold: true);
      ruled(h - 175, h - m, 22, left: m, right: w / 2 - 12);
      ruled(h - 175, h - m, 22, left: w / 2, right: w - m);
      return;

    case PageTemplate.meeting:
      header('Riunione', null);
      final fields = ['Data', 'Luogo', 'Partecipanti'];
      for (var i = 0; i < fields.length; i++) {
        final y = 92.0 + i * 24;
        s.text(fields[i], Offset(m, y), 10, soft, bold: true);
        s.line(Offset(m + 80, y + 12), Offset(w - m, y + 12), 0.6, line);
      }
      void section(String title, double top, double bottom) {
        s.text(title, Offset(m, top), 11, ink, bold: true);
        ruled(top + 28, bottom, 22, left: m, right: w - m);
      }

      section('Ordine del giorno', 175, 300);
      section('Discussione', 310, 530);
      section('Decisioni', 540, 640);
      s.text('Azioni', const Offset(m, 650), 11, ink, bold: true);
      s.text('Chi', Offset(w - m - 170, 652), 8, soft);
      s.text('Entro', Offset(w - m - 70, 652), 8, soft);
      for (var y = 676.0; y < h - m; y += 22) {
        s.rect(Rect.fromLTWH(m, y - 9, 9, 9), 0.8, strong);
        s.line(Offset(m + 16, y), Offset(w - m, y), 0.6, line);
      }
      return;

    case PageTemplate.budget:
      header('Spese e budget', null);
      final cols = [m, m + 70, w - m - 170, w - m - 85, w - m];
      final names = ['Data', 'Descrizione', 'Entrate', 'Uscite'];
      for (var i = 0; i < names.length; i++) {
        s.text(names[i], Offset(cols[i] + 4, 88), 9, soft, bold: true);
      }
      for (var y = 104.0; y < h - 80; y += 22) {
        s.line(Offset(m, y), Offset(w - m, y), 0.6, line);
      }
      for (final x in cols) {
        s.line(Offset(x, 84), Offset(x, h - 80), 0.5, line);
      }
      s.rect(Rect.fromLTWH(m, h - 72, w - 2 * m, 36), 1, strong, fill: tint);
      s.text('Totale', Offset(m + 8, h - 62), 11, ink, bold: true);
      return;

    case PageTemplate.storyboard:
      header('Storyboard', null);
      final bw = (w - 2 * m - 20) / 2, bh = 150.0;
      for (var i = 0; i < 6; i++) {
        final bx = m + (i % 2) * (bw + 20), by = 92 + (i ~/ 2) * (bh + 90);
        s.rect(Rect.fromLTWH(bx, by, bw, bh), 1, strong);
        s.text('${i + 1}', Offset(bx + 4, by + 4), 8, soft);
        for (var k = 1; k <= 3; k++) {
          s.line(Offset(bx, by + bh + k * 20), Offset(bx + bw, by + bh + k * 20), 0.5, line);
        }
      }
      return;

    case PageTemplate.sbar:
      header('Consegne SBAR', 'Situazione · Background · Valutazione · Raccomandazioni');
      s.text('Data / ora', const Offset(m, 90), 10, soft, bold: true);
      s.line(const Offset(m + 70, 102), Offset(w / 2 - 10, 102), 0.6, line);
      s.text('Letto / ID', Offset(w / 2, 90), 10, soft, bold: true);
      s.line(Offset(w / 2 + 70, 102), Offset(w - m, 102), 0.6, line);
      final secs = [
        ('S', 'Situazione'),
        ('B', 'Background'),
        ('A', 'Valutazione'),
        ('R', 'Raccomandazioni'),
      ];
      final bh = (h - 124 - m) / 4;
      for (var i = 0; i < 4; i++) {
        final top = 120 + i * bh;
        s.rect(Rect.fromLTWH(m, top, 28, bh - 8), 0, strong, fill: tint);
        s.text(secs[i].$1, Offset(m + 8, top + 6), 16, ink, bold: true);
        s.text(secs[i].$2, Offset(m + 38, top + 4), 10, ink, bold: true);
        ruled(top + 30, top + bh - 10, 20, left: m + 38, right: w - m);
      }
      return;
    case PageTemplate.deLesson:
      header('Deutschstunde', 'Lezione di tedesco');
      s.text('Datum', const Offset(m, 88), 10, soft, bold: true);
      s.line(const Offset(m + 42, 100), Offset(w / 2 - 12, 100), 0.6, line);
      s.text('Lektion / Thema', Offset(w / 2, 88), 10, soft, bold: true);
      s.line(Offset(w / 2 + 92, 100), Offset(w - m, 100), 0.6, line);
      void box(String t, String sub, double top, double bottom, {bool two = false, bool checks = false}) {
        s.rect(Rect.fromLTWH(m, top, w - 2 * m, 20), 0, strong, fill: tint);
        s.text(t, Offset(m + 6, top + 4), 10, ink, bold: true);
        s.text(sub, Offset(m + 12 + t.length * 6.2, top + 5), 8, soft);
        for (var y = top + 42; y < bottom; y += 22) {
          if (checks) s.rect(Rect.fromLTWH(m, y - 10, 9, 9), 0.8, strong);
          s.line(Offset(m + (checks ? 16 : 0), y), Offset(w - m, y), 0.6, line);
        }
        if (two) s.line(Offset(w / 2, top + 24), Offset(w / 2, bottom - 6), 0.6, line);
      }
      box('Neue Wörter', 'parole nuove · Deutsch | Italiano', 116, 330, two: true);
      box('Grammatik', 'regola del giorno', 340, 490);
      box('Sätze', 'frasi utili da ricordare', 500, 620);
      box('Fragen', 'domande per l\'insegnante', 630, 710);
      box('Hausaufgaben', 'compiti', 720, h - m + 4, checks: true);
      return;

    case PageTemplate.deVocab:
      header('Vokabeln', null);
      const der = 0xFF2B5FD9, die = 0xFFD0393B, das = 0xFF1F8A4C;
      var lx = m;
      for (final a in [('der', der), ('die', die), ('das', das)]) {
        s.circle(Offset(lx + 4, 62), 4, a.$2);
        s.text(a.$1, Offset(lx + 12, 55), 10, a.$2, bold: true);
        lx += 46;
      }
      s.text('articolo col suo colore · sotto ogni parola, una riga intera per l\'esempio', Offset(lx + 6, 56), 9, soft);
      final cols = [m, m + 38, m + 200, m + 300, w - m - 26, w - m];
      final names = ['Art.', 'Wort', 'Plural', 'Italiano', 'ok'];
      for (var i = 0; i < names.length; i++) {
        s.text(names[i], Offset(cols[i] + 4, 86), 9, soft, bold: true);
      }
      s.line(Offset(m, 102), Offset(w - m, 102), 0.9, strong);
      // ogni parola: riga della parola + riga intera per l'esempio
      for (var y = 102.0; y + 54 <= h - m + 1; y += 54) {
        final mid = y + 26;
        for (final x in cols) {
          s.line(Offset(x, y), Offset(x, mid), 0.5, line);
        }
        s.line(Offset(m, mid), Offset(w - m, mid), 0.4, line);
        s.text('Bsp.', Offset(m + 3, mid + 8), 8, soft);
        s.line(Offset(m + 30, y + 50), Offset(w - m, y + 50), 0.4, line);
        s.line(Offset(m, y + 54), Offset(w - m, y + 54), 0.8, strong);
      }
      return;

    case PageTemplate.deExamples:
      header('Beispielsätze', 'Esempi: frase in tedesco e traduzione');
      s.text('Wort / Thema', const Offset(m, 88), 10, soft, bold: true);
      s.line(const Offset(m + 76, 100), Offset(w - m, 100), 0.6, line);
      var n = 1;
      for (var y = 116.0; y + 62 <= h - m + 1; y += 62, n++) {
        s.text('$n', Offset(m, y + 10), 10, soft, bold: true);
        s.text('de', Offset(m + 18, y + 12), 8, soft);
        s.line(Offset(m + 36, y + 24), Offset(w - m, y + 24), 0.7, strong);
        s.text('it', Offset(m + 18, y + 36), 8, soft);
        s.line(Offset(m + 36, y + 48), Offset(w - m, y + 48), 0.4, line);
      }
      return;

    case PageTemplate.deVerb:
      header('Verb', 'Scheda verbo');
      s.text('Infinitiv', const Offset(m, 88), 10, soft, bold: true);
      s.line(const Offset(m + 52, 104), Offset(w / 2 - 12, 104), 0.8, strong);
      s.text('Italiano', Offset(w / 2, 88), 10, soft, bold: true);
      s.line(Offset(w / 2 + 50, 104), Offset(w - m, 104), 0.6, line);
      var fx = m;
      for (final f in ['trennbar', 'unregelmäßig', 'haben', 'sein', '+ Akk', '+ Dat', 'riflessivo']) {
        s.rect(Rect.fromLTWH(fx, 118, 9, 9), 0.8, strong);
        s.text(f, Offset(fx + 13, 116), 9, ink);
        fx += 22 + f.length * 5.6;
      }
      const pers = ['ich', 'du', 'er / sie / es', 'wir', 'ihr', 'sie / Sie'];
      const rh = 24.0;
      final c1 = m + 86, c2 = m + 86 + (w - 2 * m - 86) / 2;
      s.text('Präsens', Offset(c1 + 6, 144), 10, ink, bold: true);
      s.text('Präteritum', Offset(c2 + 6, 144), 10, ink, bold: true);
      for (var i = 0; i < pers.length; i++) {
        final y = 160.0 + i * rh;
        s.text(pers[i], Offset(m + 4, y + 6), 10, soft);
        s.line(Offset(m, y + rh), Offset(w - m, y + rh), 0.6, line);
      }
      s.rect(Rect.fromLTWH(m, 158, w - 2 * m, rh * pers.length + 2), 0.8, strong);
      s.line(Offset(c1, 158), Offset(c1, 160.0 + rh * pers.length), 0.6, line);
      s.line(Offset(c2, 158), Offset(c2, 160.0 + rh * pers.length), 0.6, line);
      var y0 = 160.0 + rh * pers.length + 16;
      // Perfekt e Imperativ affiancati, così resta più spazio agli esempi
      s.text('Perfekt', Offset(m, y0), 10, ink, bold: true);
      s.text('habe / bin + Partizip II', Offset(m + 48, y0 + 1), 8, soft);
      s.line(Offset(m, y0 + 30), Offset(w / 2 - 10, y0 + 30), 0.6, line);
      s.text('Imperativ', Offset(w / 2, y0), 10, ink, bold: true);
      s.text('du · ihr · Sie', Offset(w / 2 + 58, y0 + 1), 8, soft);
      s.line(Offset(w / 2, y0 + 30), Offset(w - m, y0 + 30), 0.6, line);
      y0 += 44;
      s.rect(Rect.fromLTWH(m, y0, w - 2 * m, 20), 0, strong, fill: tint);
      s.text('Beispielsätze', Offset(m + 6, y0 + 4), 10, ink, bold: true);
      s.text('frasi d\'esempio · riga piena: tedesco, riga chiara: italiano', Offset(m + 92, y0 + 5), 8, soft);
      for (var y = y0 + 44; y < h - m; y += 44) {
        s.line(Offset(m, y), Offset(w - m, y), 0.7, line);
        if (y + 20 < h - m) s.line(Offset(m + 16, y + 20), Offset(w - m, y + 20), 0.35, line);
      }
      return;

    case PageTemplate.deCases:
      header('Kasus', 'Casi e declinazioni');
      const kas = [
        ('Nominativ', 'Wer? Was?'),
        ('Akkusativ', 'Wen? Was?'),
        ('Dativ', 'Wem?'),
        ('Genitiv', 'Wessen?'),
      ];
      final gen = [('maskulin', 0xFF2B5FD9), ('feminin', 0xFFD0393B), ('neutrum', 0xFF1F8A4C), ('Plural', ink)];
      void table(String title, double top) {
        s.text(title, Offset(m, top), 11, ink, bold: true);
        final cw = (w - 2 * m - 96) / 4;
        final t0 = top + 20;
        for (var j = 0; j < 4; j++) {
          s.rect(Rect.fromLTWH(m + 96 + j * cw, t0, cw, 20), 0, strong, fill: tint);
          s.text(gen[j].$1, Offset(m + 100 + j * cw, t0 + 4), 9, gen[j].$2, bold: true);
        }
        for (var i = 0; i < 4; i++) {
          final y = t0 + 20 + i * 34;
          s.text(kas[i].$1, Offset(m + 4, y + 6), 10, ink, bold: true);
          s.text(kas[i].$2, Offset(m + 4, y + 19), 7.5, soft);
          s.line(Offset(m, y + 34), Offset(w - m, y + 34), 0.6, line);
        }
        s.rect(Rect.fromLTWH(m, t0, w - 2 * m, 20 + 4 * 34), 0.8, strong);
        for (var j = 0; j <= 4; j++) {
          s.line(Offset(m + 96 + j * cw, t0), Offset(m + 96 + j * cw, t0 + 20 + 4 * 34), 0.6, line);
        }
      }
      table('Artikel / Pronomen', 92);
      table('Adjektiv / Beispiel', 290);
      s.rect(Rect.fromLTWH(m, 490, w - 2 * m, 20), 0, strong, fill: tint);
      s.text('Präpositionen', Offset(m + 6, 494), 10, ink, bold: true);
      final pw = (w - 2 * m) / 3;
      for (final (i, p) in [('+ Akkusativ', 0), ('+ Dativ', 1), ('Wechsel (Akk/Dat)', 2)].indexed) {
        s.text(p.$1, Offset(m + p.$2 * pw + 4, 518), 9, soft, bold: true);
        if (i > 0) s.line(Offset(m + i * pw, 514), Offset(m + i * pw, h - m), 0.6, line);
      }
      ruled(556, h - m, 22, left: m, right: w - m);
      return;

    case PageTemplate.deWriting:
      header('Schreiben', 'Scrivi a sinistra · correzioni a destra');
      s.rect(Rect.fromLTWH(m, 86, w - 2 * m, 46), 0.8, strong, fill: tint);
      s.text('Aufgabe', Offset(m + 6, 90), 10, ink, bold: true);
      final split = w - m - 150;
      s.text('Korrektur', Offset(split + 8, 142), 9, margin, bold: true);
      final fehlerTop = h - 190;
      for (var y = 168.0; y < fehlerTop - 10; y += 26) {
        s.line(Offset(m, y), Offset(w - m, y), 0.6, line);
      }
      s.line(Offset(split, 140), Offset(split, fehlerTop - 14), 0.8, margin);
      s.rect(Rect.fromLTWH(m, fehlerTop, w - 2 * m, 20), 0, strong, fill: tint);
      s.text('Meine Fehler', Offset(m + 6, fehlerTop + 4), 10, ink, bold: true);
      final fc = [m, m + (w - 2 * m) * 0.33, m + (w - 2 * m) * 0.66, w - m];
      final fn = ['Falsch', 'Richtig', 'Regel'];
      for (var i = 0; i < 3; i++) {
        s.text(fn[i], Offset(fc[i] + 4, fehlerTop + 26), 9, soft, bold: true);
      }
      for (var y = fehlerTop + 62; y < h - m; y += 24) {
        s.line(Offset(m, y), Offset(w - m, y), 0.6, line);
      }
      for (final x in fc.sublist(1, 3)) {
        s.line(Offset(x, fehlerTop + 22), Offset(x, h - m), 0.5, line);
      }
      return;

    case PageTemplate.deDialog:
      header('Dialog', 'Dialogo: situazione, ruoli e frasi');
      s.text('Situation', const Offset(m, 88), 10, soft, bold: true);
      s.line(const Offset(m + 58, 100), Offset(w - m, 100), 0.6, line);
      s.text('A', const Offset(m, 112), 10, soft, bold: true);
      s.line(const Offset(m + 16, 124), Offset(w / 2 - 12, 124), 0.6, line);
      s.text('B', Offset(w / 2, 112), 10, soft, bold: true);
      s.line(Offset(w / 2 + 16, 124), Offset(w - m, 124), 0.6, line);
      var i = 0;
      for (var y = 150.0; y < h - 150; y += 52, i++) {
        final a = i.isEven;
        s.rect(Rect.fromLTWH(m, y, 22, 22), 0, strong, fill: tint);
        s.text(a ? 'A' : 'B', Offset(m + 7, y + 4), 11, ink, bold: true);
        s.line(Offset(m + 30, y + 20), Offset(w - m, y + 20), 0.6, line);
        s.line(Offset(m + 30, y + 42), Offset(w - m, y + 42), 0.4, line);
      }
      s.rect(Rect.fromLTWH(m, h - 132, w - 2 * m, 20), 0, strong, fill: tint);
      s.text('Redemittel', Offset(m + 6, h - 128), 10, ink, bold: true);
      s.text('espressioni utili', Offset(m + 80, h - 127), 8, soft);
      ruled(h - 88, h - m, 22, left: m, right: w - m);
      return;
    case PageTemplate.anPreop:
      header('Valutazione preoperatoria', 'Per lo studio e i casi: usa sigle, niente nomi o date di nascita');
      void field(String l, double x, double y, double x2) {
        s.text(l, Offset(x, y), 9, soft, bold: true);
        s.line(Offset(x + l.length * 5.4 + 8, y + 12), Offset(x2, y + 12), 0.6, line);
      }
      field('Caso / sigla', m, 88, w / 2 - 12);
      field('Intervento', w / 2, 88, w - m);
      field('Età', m, 112, m + 90);
      field('Peso kg', m + 100, 112, m + 200);
      field('Altezza cm', m + 210, 112, m + 320);
      field('BMI', m + 330, 112, w - m);
      var y = 140.0;
      void section(String t, List<String> checks, {int lines = 2}) {
        s.rect(Rect.fromLTWH(m, y, w - 2 * m, 18), 0, strong, fill: tint);
        s.text(t, Offset(m + 6, y + 3), 9.5, ink, bold: true);
        y += 24;
        var x = m;
        for (final c in checks) {
          final cw = 18 + c.length * 5.0;
          if (x + cw > w - m) {
            x = m;
            y += 16;
          }
          s.rect(Rect.fromLTWH(x, y + 1, 8, 8), 0.8, strong);
          s.text(c, Offset(x + 11, y - 1), 8.5, ink);
          x += cw + 8;
        }
        y += checks.isEmpty ? 0 : 18;
        for (var i = 0; i < lines; i++) {
          s.line(Offset(m, y + 12), Offset(w - m, y + 12), 0.5, line);
          y += 18;
        }
        y += 4;
      }
      section('ASA', ['I', 'II', 'III', 'IV', 'V', 'E'], lines: 0);
      section('Vie aeree', ['Mallampati I', 'II', 'III', 'IV', 'Apertura bocca <3 cm', 'DTM <6 cm', 'Collo rigido', 'Dentatura a rischio', 'Barba', 'OSA / STOP-BANG ≥3']);
      section('Cardiovascolare', ['Ipertensione', 'Cardiopatia ischemica', 'Scompenso', 'Valvulopatia', 'Aritmie / FA', 'PM / ICD', 'METs <4']);
      section('Respiratorio', ['BPCO', 'Asma', 'Fumo', 'Infezione recente']);
      section('Altro', ['Diabete', 'IRC', 'Epatopatia', 'Coagulopatia', 'Anticoagulanti / antiaggreganti', 'Gravidanza', 'Allergie', 'PONV pregressa', 'Reflusso / stomaco pieno']);
      section('Esami e terapia', [], lines: 3);
      s.rect(Rect.fromLTWH(m, y, w - 2 * m, 18), 0, strong, fill: tint);
      s.text('Piano proposto', Offset(m + 6, y + 3), 9.5, ink, bold: true);
      ruled(y + 36, h - m, 18, left: m, right: w - m);
      return;

    case PageTemplate.anMachine:
      header('Checklist dell\'apparecchio', 'Prima della seduta · data e sala in alto a destra');
      s.text('Data / sala', Offset(w - m - 200, 88), 9, soft, bold: true);
      s.line(Offset(w - m - 140, 100), Offset(w - m, 100), 0.6, line);
      const groups = [
        ('Alimentazione e gas', ['Apparecchio collegato alla rete e acceso', 'O₂, aria, N₂O dal centrale: pressioni ok', 'Bombola O₂ di riserva piena e chiusa']),
        ('Circuito e ventilatore', ['Autotest superato', 'Test di tenuta del circuito', 'Calce sodata: colore e scadenza', 'Valvole e pallone funzionanti', 'Allarmi di pressione e volume impostati']),
        ('Vaporizzatori', ['Livello e chiusura', 'Montati correttamente, uno solo aperto']),
        ('Aspirazione', ['Aspiratore funzionante', 'Sondino Yankauer pronto']),
        ('Monitoraggio', ['ECG, SpO₂, PA non invasiva', 'Capnografia e analisi dei gas', 'Allarmi attivi con limiti adeguati']),
        ('Vie aeree', ['Maschere e cannule di Guedel', 'Laringoscopio (luce) e lame', 'Tubi delle misure giuste, cuffia testata', 'Mandrino, bougie, presidi sovraglottici', 'Videolaringoscopio disponibile', 'Carrello vie aeree difficili verificato']),
        ('Farmaci ed emergenza', ['Farmaci preparati ed etichettati', 'Farmaci d\'emergenza e defibrillatore', 'Dantrolene: posizione nota', 'Sugammadex disponibile']),
      ];
      var yy = 118.0;
      for (final g in groups) {
        s.rect(Rect.fromLTWH(m, yy, w - 2 * m, 18), 0, strong, fill: tint);
        s.text(g.$1, Offset(m + 6, yy + 3), 9.5, ink, bold: true);
        yy += 24;
        for (final c in g.$2) {
          s.rect(Rect.fromLTWH(m + 4, yy + 1, 9, 9), 0.8, strong);
          s.text(c, Offset(m + 20, yy - 1), 9, ink);
          s.line(Offset(m, yy + 15), Offset(w - m, yy + 15), 0.3, line);
          yy += 19;
        }
        yy += 6;
      }
      s.text('Firma / note', Offset(m, yy + 4), 9, soft, bold: true);
      ruled(yy + 30, h - m, 18, left: m, right: w - m);
      return;

    case PageTemplate.anPlan:
      header('Piano anestesiologico', 'Caso di studio: sigla, niente dati identificativi');
      const rowsP = [
        ('Tecnica', 'generale · loco-regionale · combinata · sedazione'),
        ('Vie aeree', 'piano A / B / C · presidi · posizione'),
        ('Induzione', 'farmaci e dosi (mg/kg → mg)'),
        ('Mantenimento', 'TIVA / inalatoria · target · curarizzazione'),
        ('Monitoraggio', 'standard · invasivo · BIS · TOF'),
        ('Accessi', 'periferici · CVC · arteriosa'),
        ('Fluidi e sangue', 'obiettivi · emoderivati · acido tranexamico'),
        ('Analgesia', 'multimodale · blocchi · PCA'),
        ('PONV', 'Apfel · profilassi'),
        ('Rischi specifici', 'cosa può andare storto e cosa faccio'),
        ('Risveglio e destinazione', 'estubazione · recovery · terapia intensiva'),
      ];
      final rh2 = (h - 100 - m) / rowsP.length;
      for (var i = 0; i < rowsP.length; i++) {
        final top = 92 + i * rh2;
        s.text(rowsP[i].$1, Offset(m, top + 2), 10, ink, bold: true);
        s.text(rowsP[i].$2, Offset(m, top + 16), 7.5, soft);
        s.line(Offset(m + 130, top + 4), Offset(m + 130, top + rh2 - 6), 0.5, line);
        ruled(top + 18, top + rh2 - 4, 17, left: m + 138, right: w - m);
        s.line(Offset(m, top + rh2 - 2), Offset(w - m, top + rh2 - 2), 0.8, strong);
      }
      return;
    case PageTemplate.anDrug:
      header('Scheda farmaco', 'Ricontrolla sempre dosi e diluizioni col protocollo del tuo ospedale');
      void f2(String l, double y) {
        s.text(l, Offset(m, y), 9.5, ink, bold: true);
        s.line(Offset(m + 120, y + 12), Offset(w - m, y + 12), 0.6, line);
      }
      f2('Nome / classe', 88);
      f2('Meccanismo', 112);
      const blocks = [
        'Indicazioni',
        'Dose (mg/kg · bolo · infusione)',
        'Diluizione e preparazione',
        'Inizio d\'azione · picco · durata',
        'Effetti collaterali',
        'Controindicazioni e cautele',
        'Interazioni · antidoto',
        'Note pratiche (pediatria, anziani, IRC, gravidanza)',
      ];
      final bh2 = (h - 150 - m) / blocks.length;
      for (var i = 0; i < blocks.length; i++) {
        final top = 142 + i * bh2;
        s.rect(Rect.fromLTWH(m, top, w - 2 * m, 17), 0, strong, fill: tint);
        s.text(blocks[i], Offset(m + 6, top + 3), 9, ink, bold: true);
        ruled(top + 34, top + bh2 - 4, 17, left: m, right: w - m);
      }
      return;

    case PageTemplate.enVocab:
      header('Vocabulary', 'Inglese medico (americano) · word, pronunciation, Italian, example');
      final ec = [m, m + 150, m + 260, m + 390, w - m - 26, w - m];
      final en = ['Word', 'Pronunciation', 'Italiano', 'Collocation', 'ok'];
      for (var i = 0; i < en.length; i++) {
        s.text(en[i], Offset(ec[i] + 4, 86), 9, soft, bold: true);
      }
      s.line(Offset(m, 102), Offset(w - m, 102), 0.9, strong);
      for (var y = 102.0; y + 54 <= h - m + 1; y += 54) {
        final mid = y + 26;
        for (final x in ec) {
          s.line(Offset(x, y), Offset(x, mid), 0.5, line);
        }
        s.line(Offset(m, mid), Offset(w - m, mid), 0.4, line);
        s.text('e.g.', Offset(m + 3, mid + 8), 8, soft);
        s.line(Offset(m + 30, y + 50), Offset(w - m, y + 50), 0.4, line);
        s.line(Offset(m, y + 54), Offset(w - m, y + 54), 0.8, strong);
      }
      return;

    case PageTemplate.enPhrases:
      header('Clinical phrases', 'Frasi utili in inglese · situazione → frase → traduzione');
      const sits = ['History taking', 'Pre-op visit & consent', 'Induction & airway', 'Handover (SBAR)', 'Recovery & pain', 'Talking to family', 'Case presentation'];
      final sh = (h - 96 - m) / sits.length;
      for (var i = 0; i < sits.length; i++) {
        final top = 90 + i * sh;
        s.rect(Rect.fromLTWH(m, top, w - 2 * m, 17), 0, strong, fill: tint);
        s.text(sits[i], Offset(m + 6, top + 3), 9.5, ink, bold: true);
        for (var y = top + 38; y < top + sh - 4; y += 34) {
          s.line(Offset(m, y), Offset(w - m, y), 0.6, line);
          s.line(Offset(m + 16, y + 16), Offset(w - m, y + 16), 0.35, line);
        }
      }
      return;

    case PageTemplate.trItinerary:
      header('Itinerario', 'Giorno per giorno · prenotazioni · spostamenti');
      s.text('Viaggio', const Offset(m, 88), 9.5, soft, bold: true);
      s.line(const Offset(m + 52, 100), Offset(w - m, 100), 0.6, line);
      final dh = (h - 120 - m) / 5;
      for (var i = 0; i < 5; i++) {
        final top = 114 + i * dh;
        s.rect(Rect.fromLTWH(m, top, 62, dh - 8), 0, strong, fill: tint);
        s.text('Giorno', Offset(m + 6, top + 6), 8.5, soft);
        s.text('Data', Offset(m + 6, top + 30), 8.5, soft);
        final x0 = m + 70;
        s.text('Mattina', Offset(x0, top + 2), 8.5, soft, bold: true);
        s.text('Pomeriggio', Offset(x0, top + (dh - 8) / 3 + 2), 8.5, soft, bold: true);
        s.text('Sera · dove dormo', Offset(x0, top + 2 * (dh - 8) / 3 + 2), 8.5, soft, bold: true);
        ruled(top + 18, top + dh - 10, 16, left: x0, right: w - m);
      }
      return;

    case PageTemplate.trPacking:
      header('Valigia e documenti', 'Spunta mentre prepari');
      const cols2 = [
        ('Documenti', ['Carta d\'identità / passaporto', 'Permesso di soggiorno', 'Patente', 'Tessera sanitaria / assicurazione', 'Carte di credito', 'Biglietti e prenotazioni', 'Contanti']),
        ('Elettronica', ['Telefono e caricatore', 'Power bank', 'Adattatore prese', 'Cuffie', 'Tablet / S Pen', 'Orologio e caricatore']),
        ('Salute', ['Farmaci abituali', 'Antidolorifico', 'Cerotti', 'Crema solare', 'Occhiali / lenti']),
        ('Vestiti', ['Intimo', 'Magliette', 'Pantaloni', 'Felpa / giacca', 'Costume', 'Scarpe comode', 'Pigiama']),
      ];
      final cw2 = (w - 2 * m - 12) / 2;
      for (var g = 0; g < cols2.length; g++) {
        final x = m + (g % 2) * (cw2 + 12);
        var y = 90.0 + (g ~/ 2) * ((h - 100 - m) / 2);
        s.rect(Rect.fromLTWH(x, y, cw2, 18), 0, strong, fill: tint);
        s.text(cols2[g].$1, Offset(x + 6, y + 3), 9.5, ink, bold: true);
        y += 26;
        for (final it in cols2[g].$2) {
          s.rect(Rect.fromLTWH(x + 2, y + 1, 9, 9), 0.8, strong);
          s.text(it, Offset(x + 16, y - 1), 9, ink);
          y += 19;
        }
        for (var k = 0; k < 4; k++) {
          s.rect(Rect.fromLTWH(x + 2, y + 1, 9, 9), 0.8, strong);
          s.line(Offset(x + 16, y + 11), Offset(x + cw2, y + 11), 0.4, line);
          y += 19;
        }
      }
      return;

    case PageTemplate.shopping:
      header('Lista della spesa', 'Condividila in tempo reale: le spunte si vedono su tutti i telefoni');
      const reparti = ['Frutta e verdura', 'Pane e pasta', 'Latticini e uova', 'Carne e pesce', 'Dispensa', 'Bevande', 'Casa e igiene', 'Altro'];
      final rw = (w - 2 * m - 12) / 2;
      final rh3 = (h - 96 - m) / 4;
      for (var i = 0; i < reparti.length; i++) {
        final x = m + (i % 2) * (rw + 12);
        final top = 90 + (i ~/ 2) * rh3;
        s.text(reparti[i], Offset(x, top), 9.5, ink, bold: true);
        for (var y = top + 22; y < top + rh3 - 8; y += 20) {
          s.rect(Rect.fromLTWH(x, y - 9, 9, 9), 0.8, strong);
          s.line(Offset(x + 14, y), Offset(x + rw, y), 0.5, line);
        }
      }
      return;
  }
}
