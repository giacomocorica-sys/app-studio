  Future<void> _toServus() async {
    final r = _r;
    final word = '${r?['lemma'] ?? widget.word}';
    final ex = widget.sentence.isNotEmpty ? widget.sentence : '${r?['esempio'] ?? ''}';
    String res = 'fail';
    try {
      res = '${await _servusCh.invokeMethod('addWord', {'de': word, 'it': '${r?['traduzione'] ?? ''}', 'ex': ex})}';
    } catch (_) {}
    if (mounted) {
      Navigator.pop(context);
      _snack(
          context,
          res == 'ok' || res == 'true'
              ? '«$word» aggiunta al ripasso di Servus Deutsch'
              : res == 'opened'
                  ? 'Servus Deutsch non rispondeva in sottofondo: l\'ho aperto per aggiungere «$word»'
                  : 'Non riesco a raggiungere Servus Deutsch');
    }
  }

// Funzioni aggiuntive per Word, Excel, PowerPoint e quaderni:
// modelli Excel, tabella da foto, bibliografia, revisioni e commenti,
// cestino, telecomando della presentazione, aiuto per il tedesco.

import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'paths.dart';
import 'package:url_launcher/url_launcher.dart';

import 'folio_plus.dart' show VocabStore, SourcesLibrary;
import 'more_features.dart' show Doubts;
import 'study_hospital.dart' show ExplainSimple, searchPubMed;
import 'extras.dart';
import 'formulas.dart';
import 'models.dart';
import 'sheet_model.dart';
import 'ai.dart' show GeminiError;
import 'smart_ink.dart';
import 'storage.dart';
import 'sync.dart';

bool get _mlkit => !kIsWeb && (Platform.isAndroid || Platform.isIOS);
bool get _offlineOcr => _mlkit || (!kIsWeb && Platform.isWindows);

/// Funzioni offline di Windows: testo da immagini e scrittura a mano.
class WinNative {
  static const _ch = MethodChannel('folio/ocr');
  static bool get available => !kIsWeb && Platform.isWindows;

  /// Righe riconosciute: (testo, riquadro, parole).
  static Future<List<(String, Rect, List<(String, Rect)>)>> ocr(Uint8List image) async {
    final res = await _ch.invokeMethod<List>('ocr', {'png': image}) ?? const [];
    Rect box(Map m) => Rect.fromLTWH((m['x'] as num).toDouble(), (m['y'] as num).toDouble(), (m['w'] as num).toDouble(), (m['h'] as num).toDouble());
    return [
      for (final l in res)
        ('${(l as Map)['text']}', box(l), [for (final w in (l['words'] as List? ?? const [])) ('${(w as Map)['text']}', box(w))])
    ];
  }

  static Future<String> ink(List<Stroke> strokes) async {
    final list = [
      for (final s in strokes)
        Float64List.fromList([for (var i = 0; i < s.length; i++) ...[s.x(i), s.y(i)]])
    ];
    return await _ch.invokeMethod<String>('ink', {'strokes': list}) ?? '';
  }
}

// =============================================================================
// Modelli Excel pronti

class SheetTemplates {
  static const names = {
    'turni': 'Turni del mese',
    'logbook': 'Logbook delle procedure',
    'budget': 'Budget mensile',
    'studio': 'Piano di studio',
    'infusioni': 'Calcolo infusioni (ml/h)',
    'pediatria': 'Dosi pediatriche a peso',
    'oppioidi': 'Conversione oppioidi (MME)',
    'score': 'Score preoperatori (ASA, Apfel, STOP-BANG, RCRI)',
  };

  static const _verify = 'Strumento di calcolo: ricontrolla sempre dosi e risultati con il protocollo del tuo ospedale.';

  static CellStyleData _head(int fill) => CellStyleData(bold: true, color: 0xFFFFFFFF, fill: fill, align: 'c');

  static void _row(SheetData s, int r, List<String> values, {CellStyleData? style}) {
    for (var c = 0; c < values.length; c++) {
      if (values[c].isEmpty && style == null) continue;
      s.cells[cellName(c, r)] = Cell(raw: values[c], style: style == null ? null : CellStyleData.fromJson(style.toJson()));
    }
  }

  static void _list(SheetData s, int col, int from, int to, List<String> options) {
    for (var r = from; r <= to; r++) {
      final k = cellName(col, r);
      (s.cells[k] ??= Cell()).list = List.of(options);
    }
  }

  static Workbook build(String id) {
    final now = DateTime.now();
    switch (id) {
      case 'turni':
        final s = SheetData('Turni');
        const green = 0xFF1D6F42;
        _row(s, 0, ['Data', 'Giorno', 'Turno', 'Ore', 'Note'], style: _head(green));
        const days = ['Lunedì', 'Martedì', 'Mercoledì', 'Giovedì', 'Venerdì', 'Sabato', 'Domenica'];
        final n = DateTime(now.year, now.month + 1, 0).day;
        for (var d = 1; d <= n; d++) {
          final dt = DateTime(now.year, now.month, d);
          s.cells[cellName(0, d)] = Cell(raw: '=DATA(${now.year};${now.month};$d)', style: CellStyleData(fmt: 'date'));
          s.cells[cellName(1, d)] = Cell(raw: days[dt.weekday - 1], style: CellStyleData(fill: dt.weekday >= 6 ? 0xFFF3EFE6 : null));
          s.cells[cellName(3, d)] = Cell(
              raw: '=SE(C${d + 1}="Notte";12;SE(C${d + 1}="Giorno";12;SE(C${d + 1}="Mattina";7;SE(C${d + 1}="Pomeriggio";7;0))))');
        }
        _list(s, 2, 1, n, ['Mattina', 'Pomeriggio', 'Giorno', 'Notte', 'Smonto', 'Riposo', 'Ferie', 'Reperibilità', 'Formazione']);
        final t = n + 2;
        _row(s, t, ['Totale ore', '', '', '=SOMMA(D2:D${n + 1})'], style: CellStyleData(bold: true));
        _row(s, t + 1, ['Notti', '', '', '=CONTA.SE(C2:C${n + 1};"Notte")']);
        _row(s, t + 2, ['Riposi', '', '', '=CONTA.SE(C2:C${n + 1};"Riposo")']);
        _row(s, t + 3, ['Ferie', '', '', '=CONTA.SE(C2:C${n + 1};"Ferie")']);
        s.rules.add(CondRule('C2:C${n + 1}', '=', 'Notte', '', 0xFFD9E1F7));
        s.rules.add(CondRule('C2:C${n + 1}', '=', 'Ferie', '', 0xFFDDF0DF));
        s.colW.addAll({0: 110, 1: 110, 2: 130, 3: 70, 4: 220});
        s.freezeR = 1;
        return Workbook([s]);
      case 'logbook':
        final s = SheetData('Procedure');
        const blue = 0xFF2B579A;
        _row(s, 0, ['Data', 'Procedura', 'Ruolo', 'Esito', 'Sede / reparto', 'Note (niente dati dei pazienti)'], style: _head(blue));
        const procs = [
          'Intubazione orotracheale',
          'Videolaringoscopia',
          'Intubazione con fibroscopio',
          'Presidio sovraglottico',
          'Catetere venoso centrale',
          'Catetere arterioso',
          'Accesso venoso ecoguidato',
          'Anestesia spinale',
          'Anestesia epidurale',
          'Blocco nervoso periferico',
          'Anestesia generale',
          'Sedazione',
          'Drenaggio toracico',
          'Tracheotomia percutanea',
          'Broncoscopia',
          'Ecografia POCUS',
          'Rianimazione cardiopolmonare',
        ];
        _list(s, 1, 1, 400, procs);
        _list(s, 2, 1, 400, ['Eseguita', 'Eseguita con supervisione', 'Assistita']);
        _list(s, 3, 1, 400, ['Riuscita', 'Difficile', 'Non riuscita']);
        for (var r = 1; r <= 400; r++) {
          (s.cells[cellName(0, r)] ??= Cell()).style.fmt = 'date';
        }
        s.colW.addAll({0: 110, 1: 230, 2: 190, 3: 110, 4: 150, 5: 260});
        s.freezeR = 1;
        final r = SheetData('Riepilogo');
        _row(r, 0, ['Procedura', 'Totale', 'Eseguite', 'Con supervisione', 'Assistite'], style: _head(blue));
        for (var i = 0; i < procs.length; i++) {
          final row = i + 2;
          _row(r, i + 1, [
            procs[i],
            '=CONTA.SE(Procedure!B:B;A$row)',
            '=CONTA.PIÙ.SE(Procedure!B:B;A$row;Procedure!C:C;"Eseguita")',
            '=CONTA.PIÙ.SE(Procedure!B:B;A$row;Procedure!C:C;"Eseguita con supervisione")',
            '=CONTA.PIÙ.SE(Procedure!B:B;A$row;Procedure!C:C;"Assistita")',
          ]);
        }
        final tr = procs.length + 1;
        _row(r, tr, ['Totale', '=SOMMA(B2:B$tr)', '=SOMMA(C2:C$tr)', '=SOMMA(D2:D$tr)', '=SOMMA(E2:E$tr)'], style: CellStyleData(bold: true));
        r.colW.addAll({0: 230, 1: 80, 2: 90, 3: 140, 4: 90});
        return Workbook([s, r]);
      case 'budget':
        final s = SheetData('Budget');
        const gold = 0xFF9A7B4F;
        _row(s, 0, ['Categoria', 'Previsto', 'Speso', 'Differenza'], style: _head(gold));
        const cats = ['Affitto', 'Bollette', 'Spesa', 'Trasporti', 'Telefono e internet', 'Corsi e libri', 'Ristoranti', 'Svago', 'Viaggi', 'Abbigliamento', 'Salute', 'Altro'];
        for (var i = 0; i < cats.length; i++) {
          final row = i + 2;
          s.cells[cellName(0, i + 1)] = Cell(raw: cats[i]);
          s.cells[cellName(1, i + 1)] = Cell(style: CellStyleData(fmt: 'eur'));
          s.cells[cellName(2, i + 1)] = Cell(style: CellStyleData(fmt: 'eur'));
          s.cells[cellName(3, i + 1)] = Cell(raw: '=B$row-C$row', style: CellStyleData(fmt: 'eur'));
        }
        final t = cats.length + 1;
        _row(s, t, ['Totale', '=SOMMA(B2:B$t)', '=SOMMA(C2:C$t)', '=SOMMA(D2:D$t)'], style: CellStyleData(bold: true, fmt: 'eur', fill: 0xFFF3EFE6));
        s.cells[cellName(0, t)]!.style.fmt = '';
        s.rules.add(CondRule('D2:D${t + 1}', 'neg', '', '', 0xFFF8D7D3));
        s.colW.addAll({0: 190, 1: 110, 2: 110, 3: 120});
        s.freezeR = 1;
        return Workbook([s]);
      case 'infusioni':
        final s = SheetData('Infusioni');
        const red = 0xFFB3261E;
        _row(s, 0, [_verify], style: CellStyleData(italic: true, color: red));
        _row(s, 1, ['Farmaco', 'Concentrazione (mg/ml)', 'Peso (kg)', 'Dose', 'Unità', 'Velocità (ml/h)'], style: _head(0xFF2B579A));
        _row(s, 2, ['Esempio', '0.1', '70', '0.05', 'µg/kg/min']);
        for (var r = 2; r < 32; r++) {
          final x = r + 1;
          s.cells[cellName(5, r)] = Cell(
              raw: '=SE(O(B$x="";D$x="";E$x="");"";ARROTONDA(SE(E$x="µg/kg/min";D$x*C$x*60/1000/B$x;SE(E$x="µg/kg/h";D$x*C$x/1000/B$x;'
                  'SE(E$x="mg/kg/h";D$x*C$x/B$x;SE(E$x="mg/h";D$x/B$x;SE(E$x="µg/min";D$x*60/1000/B$x;SE(E$x="UI/h";D$x/B$x;0))))));2))',
              style: CellStyleData(bold: true, fill: 0xFFE8F0FB));
        }
        _list(s, 4, 2, 31, ['µg/kg/min', 'µg/kg/h', 'mg/kg/h', 'mg/h', 'µg/min', 'UI/h']);
        _row(s, 33, ['Per le unità/h (UI/h) la concentrazione va in UI/ml.'], style: CellStyleData(italic: true));
        s.colW.addAll({0: 180, 1: 150, 2: 90, 3: 80, 4: 110, 5: 130});
        s.freezeR = 2;
        return Workbook([s]);
      case 'pediatria':
        final s = SheetData('Pediatria');
        const red = 0xFFB3261E;
        _row(s, 0, ['Peso (kg)', ''], style: CellStyleData(bold: true, size: 14));
        s.cells['B1']!.style.fill = 0xFFFFF1C9;
        _row(s, 1, [_verify], style: CellStyleData(italic: true, color: red));
        _row(s, 2, ['Farmaco', 'Dose (mg/kg)', 'Dose massima (mg)', 'Concentrazione (mg/ml)', 'Dose (mg)', 'Volume (ml)'], style: _head(0xFF6B4FA0));
        for (var r = 3; r < 33; r++) {
          final x = r + 1;
          s.cells[cellName(4, r)] = Cell(raw: '=SE(O(B$x="";\$B\$1="");"";ARROTONDA(SE(C$x="";B$x*\$B\$1;MIN(B$x*\$B\$1;C$x));2))', style: CellStyleData(bold: true));
          s.cells[cellName(5, r)] = Cell(raw: '=SE(O(E$x="";D$x="");"";ARROTONDA(E$x/D$x;2))', style: CellStyleData(bold: true, fill: 0xFFF1EBFA));
        }
        s.colW.addAll({0: 180, 1: 110, 2: 140, 3: 160, 4: 100, 5: 110});
        s.freezeR = 3;
        return Workbook([s]);
      case 'oppioidi':
        final f = SheetData('Fattori');
        _row(f, 0, ['Oppioide', 'Fattore MME', 'Unità della dose'], style: _head(0xFF0F8B8D));
        const factors = [
          ['Morfina orale', '1', 'mg/die'],
          ['Morfina ev / sc', '3', 'mg/die'],
          ['Ossicodone orale', '1.5', 'mg/die'],
          ['Idromorfone orale', '5', 'mg/die'],
          ['Tapentadolo orale', '0.4', 'mg/die'],
          ['Tramadolo orale', '0.2', 'mg/die'],
          ['Codeina orale', '0.15', 'mg/die'],
          ['Fentanyl transdermico', '2.4', 'µg/h'],
        ];
        for (var i = 0; i < factors.length; i++) {
          _row(f, i + 1, factors[i]);
        }
        _row(f, factors.length + 2, ['Fattori indicativi (CDC 2022, morfina ev 1:3). Il metadone non è incluso: la conversione non è lineare.'],
            style: CellStyleData(italic: true));
        f.colW.addAll({0: 200, 1: 110, 2: 130});
        final s = SheetData('Conversione');
        _row(s, 0, [_verify], style: CellStyleData(italic: true, color: 0xFFB3261E));
        _row(s, 1, ['Oppioide attuale', 'Dose', 'Unità', 'Fattore', 'MME/die'], style: _head(0xFF0F8B8D));
        final names = [for (final x in factors) x[0]];
        for (var r = 2; r < 8; r++) {
          final x = r + 1;
          s.cells[cellName(2, r)] = Cell(raw: '=SE(A$x="";"";CERCA.VERT(A$x;Fattori!A:C;3;FALSO))');
          s.cells[cellName(3, r)] = Cell(raw: '=SE(A$x="";"";CERCA.VERT(A$x;Fattori!A:B;2;FALSO))');
          s.cells[cellName(4, r)] = Cell(raw: '=SE(O(A$x="";B$x="");"";B$x*D$x)', style: CellStyleData(bold: true));
        }
        _list(s, 0, 2, 7, names);
        _row(s, 9, ['Totale MME/die', '', '', '', '=SOMMA(E3:E8)'], style: CellStyleData(bold: true, fill: 0xFFE0F2F1));
        _row(s, 11, ['Oppioide di arrivo', 'Riduzione per tolleranza crociata (%)', 'Fattore', 'Dose equivalente', 'Dose dopo riduzione'], style: _head(0xFF0F8B8D));
        _row(s, 12, ['Ossicodone orale', '25', '=SE(A13="";"";CERCA.VERT(A13;Fattori!A:B;2;FALSO))', '=SE(O(A13="";E10=0);"";ARROTONDA(E10/C13;1))',
            '=SE(D13="";"";ARROTONDA(D13*(1-B13/100);1))']);
        _list(s, 0, 12, 12, names);
        _row(s, 13, ['', '', '', '=SE(A13="";"";CERCA.VERT(A13;Fattori!A:C;3;FALSO))']);
        s.colW.addAll({0: 200, 1: 210, 2: 90, 3: 140, 4: 150});
        return Workbook([s, f]);
      case 'score':
        final s = SheetData('Score');
        const blue = 0xFF2B579A;
        _row(s, 0, ['Classificazione e score preoperatori: supporto alla decisione, non sostituiscono la valutazione clinica.'],
            style: CellStyleData(italic: true, color: 0xFFB3261E));
        _row(s, 2, ['ASA', ''], style: _head(blue));
        s.cells['B4'] = Cell(raw: 'ASA II', list: ['ASA I', 'ASA II', 'ASA III', 'ASA IV', 'ASA V', 'ASA VI']);
        s.cells['A4'] = Cell(raw: 'Classe');
        s.cells['C4'] = Cell(
            raw: '=SE(B4="ASA I";"Paziente sano";SE(B4="ASA II";"Malattia sistemica lieve";SE(B4="ASA III";"Malattia sistemica grave";'
                'SE(B4="ASA IV";"Malattia sistemica grave, minaccia costante per la vita";SE(B4="ASA V";"Moribondo, non sopravvive senza intervento";'
                'SE(B4="ASA VI";"Morte cerebrale, donatore di organi";""))))))');
        void yesNo(int from, int to) => _list(s, 1, from, to, ['Sì', 'No']);
        _row(s, 6, ['Apfel (PONV)', 'Sì/No'], style: _head(blue));
        const apfel = ['Sesso femminile', 'Non fumatore', 'Storia di PONV o cinetosi', 'Oppioidi postoperatori'];
        for (var i = 0; i < apfel.length; i++) {
          _row(s, 7 + i, [apfel[i], 'No']);
        }
        yesNo(7, 10);
        _row(s, 11, ['Punteggio', '=CONTA.SE(B8:B11;"Sì")', '=SCEGLI(B12+1;"Rischio PONV ~10%";"~21%";"~39%";"~61%";"~79%")'], style: CellStyleData(bold: true));
        _row(s, 13, ['STOP-BANG (OSAS)', 'Sì/No'], style: _head(blue));
        const sb = [
          'Russa forte',
          'Stanchezza diurna',
          'Apnee osservate',
          'Ipertensione',
          'BMI > 35',
          'Età > 50 anni',
          'Circonferenza collo > 40 cm',
          'Sesso maschile',
        ];
        for (var i = 0; i < sb.length; i++) {
          _row(s, 14 + i, [sb[i], 'No']);
        }
        yesNo(14, 21);
        _row(s, 22, ['Punteggio', '=CONTA.SE(B15:B22;"Sì")', '=SE(B23<=2;"Rischio basso";SE(B23<=4;"Rischio intermedio";"Rischio alto"))'], style: CellStyleData(bold: true));
        _row(s, 24, ['RCRI (Lee)', 'Sì/No'], style: _head(blue));
        const rcri = [
          'Chirurgia ad alto rischio (intraperitoneale, intratoracica, vascolare sovrainguinale)',
          'Cardiopatia ischemica',
          'Scompenso cardiaco',
          'Malattia cerebrovascolare',
          'Diabete in terapia insulinica',
          'Creatinina > 2 mg/dl',
        ];
        for (var i = 0; i < rcri.length; i++) {
          _row(s, 25 + i, [rcri[i], 'No']);
        }
        yesNo(25, 30);
        _row(s, 31, ['Punteggio', '=CONTA.SE(B26:B31;"Sì")', '=SCEGLI(MIN(B32;3)+1;"MACE ~3,9%";"~6,0%";"~10,1%";"≥15%")'], style: CellStyleData(bold: true));
        _row(s, 32, ['Rischi indicativi da letteratura (Apfel 1999; Chung 2008; Duceppe 2017).'], style: CellStyleData(italic: true));
        s.rules.add(CondRule('B8:B31', '=', 'Sì', '', 0xFFFDE2E1));
        s.colW.addAll({0: 330, 1: 110, 2: 300});
        return Workbook([s]);
      default:
        final s = SheetData('Studio');
        const purple = 0xFF6B4FA0;
        _row(s, 0, ['Argomento', 'Fonte', 'Scadenza', 'Stato', 'Ripasso', 'Note'], style: _head(purple));
        for (var r = 1; r <= 80; r++) {
          (s.cells[cellName(2, r)] ??= Cell()).style.fmt = 'date';
          (s.cells[cellName(4, r)] ??= Cell()).style.fmt = 'date';
        }
        _list(s, 3, 1, 80, ['Da fare', 'In corso', 'Fatto', 'Da ripassare']);
        s.rules.add(CondRule('D2:D81', '=', 'Fatto', '', 0xFFDDF0DF));
        s.rules.add(CondRule('D2:D81', '=', 'Da ripassare', '', 0xFFFFF1C9));
        _row(s, 0, ['', '', '', '', '', '', '', 'Avanzamento'], style: _head(purple));
        s.cells['H2'] = Cell(raw: '=SE(CONTA.VALORI(A2:A81)=0;0;CONTA.SE(D2:D81;"Fatto")/CONTA.VALORI(A2:A81))', style: CellStyleData(fmt: '%', bold: true, size: 16));
        s.colW.addAll({0: 230, 1: 170, 2: 100, 3: 110, 4: 100, 5: 200, 7: 120});
        s.freezeR = 1;
        return Workbook([s]);
    }
  }
}

// =============================================================================
// Tabella da foto → foglio di calcolo

class TableFromPhoto {
  /// Scatta o sceglie una foto e restituisce le righe della tabella.
  static Future<List<List<String>>?> run(BuildContext context) async {
    final src = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Tabella da una foto', style: TextStyle(fontWeight: FontWeight.w700))),
          if (_mlkit)
            ListTile(leading: const Icon(Icons.photo_camera_outlined), title: const Text('Scatta una foto'), onTap: () => Navigator.pop(ctx, 'camera')),
          ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('Scegli un\'immagine'), onTap: () => Navigator.pop(ctx, 'gallery')),
        ]),
      ),
    );
    if (src == null) return null;
    final x = await ImagePicker().pickImage(source: src == 'camera' ? ImageSource.camera : ImageSource.gallery, maxWidth: 2600);
    if (x == null || !context.mounted) return null;
    var how = _offlineOcr ? 'device' : 'ai';
    if (_offlineOcr) {
      final v = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(title: const Text('Come leggo la tabella?'), children: [
          SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'device'),
              child: ListTile(title: Text(_mlkit ? 'Sul telefono' : 'Sul computer'), subtitle: const Text('Offline, la foto non esce dal dispositivo'))),
          SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'ai'),
              child: const ListTile(title: Text('Con l\'AI (più precisa)'), subtitle: Text('Non usarla con dati dei pazienti'))),
        ]),
      );
      if (v == null) return null;
      how = v;
    }
    if (!context.mounted) return null;
    return withProgress(context, 'Leggo la tabella…', () => how == 'ai' ? _ai(x.path) : _device(x.path));
  }

  static Future<List<List<String>>> deviceRows(String path) => _device(path);

  static Future<List<List<String>>> _device(String path) async {
    if (WinNative.available) {
      final res = await WinNative.ocr(await File(path).readAsBytes());
      return _cluster([for (final l in res) (l.$1, l.$2)]);
    }
    final ocr = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final res = await ocr.processImage(InputImage.fromFilePath(path));
      return _cluster([for (final b in res.blocks) for (final l in b.lines) (l.text, l.boundingBox)]);
    } finally {
      ocr.close();
    }
  }

  static List<List<String>> _cluster(List<(String, Rect)> lines) {
    {
      if (lines.isEmpty) return [];
      final hs = lines.map((l) => l.$2.height).toList()..sort();
      final mh = hs[hs.length ~/ 2];
      // righe: raggruppa per centro verticale
      lines.sort((a, b) => a.$2.center.dy.compareTo(b.$2.center.dy));
      final rows = <List<(String, Rect)>>[];
      for (final l in lines) {
        if (rows.isNotEmpty && (rows.last.first.$2.center.dy - l.$2.center.dy).abs() < mh * 0.6) {
          rows.last.add(l);
        } else {
          rows.add([l]);
        }
      }
      // colonne: raggruppa i bordi sinistri
      final lefts = lines.map((l) => l.$2.left).toList()..sort();
      final cols = <double>[];
      for (final x in lefts) {
        if (cols.isEmpty || x - cols.last > mh * 1.8) cols.add(x);
      }
      int colOf(double x) {
        var best = 0;
        for (var i = 0; i < cols.length; i++) {
          if ((cols[i] - x).abs() < (cols[best] - x).abs()) best = i;
        }
        return best;
      }

      return [
        for (final r in rows)
          () {
            final out = List<String>.filled(cols.length, '');
            for (final l in r..sort((a, b) => a.$2.left.compareTo(b.$2.left))) {
              final c = colOf(l.$2.left);
              out[c] = out[c].isEmpty ? l.$1 : '${out[c]} ${l.$1}';
            }
            return out;
          }(),
      ];
    }
  }

  static Future<List<List<String>>> _ai(String path) async {
    final codec = await ui.instantiateImageCodec(await File(path).readAsBytes(), targetWidth: 1800);
    final img = (await codec.getNextFrame()).image;
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    final out = await AiQuick.ask(
        'Trascrivi tabelle da immagini in modo esatto. Rispondi solo con JSON.',
        'Trascrivi la tabella dell\'immagine come array JSON di righe, ogni riga un array di stringhe: [["A1","B1"],["A2","B2"]]. '
            'Mantieni numeri e unità come scritti. Celle vuote = "".',
        png: png);
    final j = jsonDecode(out.substring(out.indexOf('['), out.lastIndexOf(']') + 1)) as List;
    return [for (final r in j) [for (final c in r as List) '$c']];
  }

  /// Converte i testi riconosciuti in valori (numeri con la virgola).
  static String clean(String s) {
    final t = s.trim();
    final n = t.replaceAll('.', '').replaceAll(',', '.');
    if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(n) && RegExp(r'\d').hasMatch(t)) return t.replaceAll('.', '').replaceAll(',', '.');
    return t;
  }
}

// =============================================================================
// Bibliografia in stile Vancouver nei documenti Word

class Bibliography {
  static const heading = 'Bibliografia';

  static Future<void> cite(BuildContext context, QuillController c) async {
    final q = await showDialog<String>(context: context, builder: (ctx) {
      final t = TextEditingController();
      return AlertDialog(
        title: const Text('Inserisci una citazione'),
        content: TextField(
          controller: t,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'DOI, PMID o link dell\'articolo', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, '@fonti'), child: const Text('Dalle mie fonti')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, t.text), child: const Text('Cita')),
        ],
      );
    });
    if (q == null || q.trim().isEmpty || !context.mounted) return;
    String citation, doi;
    if (q == '@fonti') {
      final src = await SourcesLibrary.pickSource(context);
      if (src == null || !context.mounted) return;
      doi = '${src['doi'] ?? ''}';
      citation = '${src['citation'] ?? ''}'.isNotEmpty ? '${src['citation']}' : '${src['title'] ?? ''}${doi.isEmpty ? '' : '. doi:$doi'}';
    } else {
      final info = await withProgress(context, 'Cerco l\'articolo…', () => ArticleImport.resolve(q.trim()));
      if (info == null || info.title.isEmpty) {
        if (context.mounted) _snack(context, 'Articolo non trovato: controlla DOI o PMID');
        return;
      }
      citation = info.citation;
      doi = info.doi;
    }
    final cursor = c.selection.baseOffset.clamp(0, c.document.length - 1);
    final n = _addRef(c, citation, doi);
    final pos = math.min(cursor, _headingOffset(c) ?? cursor);
    c.replaceText(pos, 0, ' [$n]', TextSelection.collapsed(offset: pos + 3 + '$n'.length));
    if (context.mounted) _snack(context, 'Citazione [$n] inserita, bibliografia aggiornata in fondo');
  }

  static int? _headingOffset(QuillController c) {
    final plain = c.document.toPlainText();
    final i = plain.lastIndexOf('\n$heading\n');
    if (i >= 0) return i + 1;
    if (plain.startsWith('$heading\n')) return 0;
    return null;
  }

  static int _addRef(QuillController c, String citation, String doi) {
    var plain = c.document.toPlainText();
    var h = _headingOffset(c);
    if (h == null) {
      final end = c.document.length - 1;
      final lead = plain.endsWith('\n\n') || plain.trim().isEmpty ? '' : '\n';
      c.replaceText(end, 0, '$lead$heading\n', null);
      h = end + lead.length;
      c.formatText(h, heading.length, Attribute.h2);
      plain = c.document.toPlainText();
    }
    final after = plain.substring(h + heading.length + 1);
    var maxN = 0;
    for (final line in after.split('\n')) {
      final m = RegExp(r'^(\d+)\.\s').firstMatch(line);
      if (m == null) continue;
      final k = int.parse(m.group(1)!);
      maxN = math.max(maxN, k);
      if (doi.isNotEmpty && line.toLowerCase().contains(doi.toLowerCase())) return k;
    }
    final n = maxN + 1;
    final end = c.document.length - 1;
    final lead = plain.endsWith('\n\n') || plain.endsWith('$heading\n') ? '' : '\n';
    c.replaceText(end, 0, '$lead$n. $citation', null);
    return n;
  }
}

// =============================================================================
// Revisioni (modifiche tracciate) nei documenti Word

class DocChange {
  DocChange(this.offset, this.removed, this.inserted);
  final int offset; // nel testo attuale
  final String removed, inserted;
}

class Revisions {
  /// La revisione è salvata nel documento, quindi la vedono tutti i dispositivi
  /// e le persone con cui il documento è condiviso.
  static bool active(Notebook nb) => nb.revBase != null;

  static Future<void> start(Notebook nb, QuillController c, Future<void> Function() save) async {
    nb.revBase = c.document.toPlainText();
    nb.revBy = SyncService.instance.displayName;
    await save();
  }

  static Future<void> stop(Notebook nb, Future<void> Function() save) async {
    nb.revBase = null;
    nb.revBy = '';
    await save();
  }

  static List<String> _tok(String s) => RegExp(r'\s+|[^\s]+').allMatches(s).map((m) => m[0]!).toList();

  /// Differenze parola per parola tra il testo di partenza e quello attuale.
  static List<DocChange> diff(String base, String now) {
    final a = _tok(base), b = _tok(now);
    var p = 0;
    while (p < a.length && p < b.length && a[p] == b[p]) {
      p++;
    }
    var sa = a.length, sb = b.length;
    while (sa > p && sb > p && a[sa - 1] == b[sb - 1]) {
      sa--;
      sb--;
    }
    final ma = a.sublist(p, sa), mb = b.sublist(p, sb);
    var off = b.take(p).fold<int>(0, (s, t) => s + t.length);
    final out = <DocChange>[];
    if (ma.length * mb.length > 4000000) {
      return [DocChange(off, ma.join(), mb.join())];
    }
    // LCS
    final n = ma.length, m = mb.length;
    final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
    for (var i = n - 1; i >= 0; i--) {
      for (var j = m - 1; j >= 0; j--) {
        dp[i][j] = ma[i] == mb[j] ? dp[i + 1][j + 1] + 1 : math.max(dp[i + 1][j], dp[i][j + 1]);
      }
    }
    var i = 0, j = 0;
    final rem = StringBuffer(), ins = StringBuffer();
    var start = off;
    void flush() {
      if (rem.isNotEmpty || ins.isNotEmpty) out.add(DocChange(start, rem.toString(), ins.toString()));
      rem.clear();
      ins.clear();
    }

    while (i < n || j < m) {
      if (i < n && j < m && ma[i] == mb[j]) {
        flush();
        off += mb[j].length;
        i++;
        j++;
        start = off;
      } else if (j < m && (i >= n || dp[i][j + 1] >= dp[i + 1][j])) {
        if (rem.isEmpty && ins.isEmpty) start = off;
        ins.write(mb[j]);
        off += mb[j].length;
        j++;
      } else {
        if (rem.isEmpty && ins.isEmpty) start = off;
        rem.write(ma[i]);
        i++;
      }
    }
    flush();
    return out.where((c) => c.removed.trim().isNotEmpty || c.inserted.trim().isNotEmpty).toList();
  }

  static Future<void> showPanel(BuildContext context, Notebook nb, QuillController c, Future<void> Function() save) async {
    if (!active(nb)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Revisione'),
          content: const Text('Da ora Folio tiene traccia delle modifiche al documento, su tutti i tuoi dispositivi '
              'e per chi condivide il documento. Potrai rivederle una per una e accettarle o rifiutarle.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Attiva')),
          ],
        ),
      );
      if (ok == true) {
        await start(nb, c, save);
        if (context.mounted) _snack(context, 'Revisione attiva: le modifiche vengono registrate');
      }
      return;
    }
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _RevisionSheet(nb: nb, c: c, save: save),
    );
  }
}

class _RevisionSheet extends StatefulWidget {
  const _RevisionSheet({required this.nb, required this.c, required this.save});
  final Notebook nb;
  final QuillController c;
  final Future<void> Function() save;
  @override
  State<_RevisionSheet> createState() => _RevisionSheetState();
}

class _RevisionSheetState extends State<_RevisionSheet> {
  List<DocChange> _changes = [];
  String _base = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await widget.save();
    _base = widget.nb.revBase ?? '';
    final ch = await compute((List<String> v) => Revisions.diff(v[0], v[1]), [_base, widget.c.document.toPlainText()]);
    if (mounted) {
      setState(() {
        _changes = ch;
        _loading = false;
      });
    }
  }

  /// Accettare = la modifica entra nel testo di partenza.
  Future<void> _accept(DocChange ch) async {
    _base = widget.c.document.toPlainText();
    // ricostruisce il testo di partenza tenendo le altre modifiche rifiutabili
    final others = _changes.where((x) => x != ch).toList()..sort((a, b) => b.offset.compareTo(a.offset));
    var t = _base;
    for (final o in others) {
      t = t.replaceRange(o.offset, o.offset + o.inserted.length, o.removed);
    }
    widget.nb.revBase = t;
    await _load();
  }

  Future<void> _reject(DocChange ch) async {
    widget.c.replaceText(ch.offset, ch.inserted.length, ch.removed, null);
    await _load();
  }

  Future<void> _all(bool accept) async {
    if (accept) {
      await Revisions.start(widget.nb, widget.c, widget.save);
    } else {
      for (final ch in List.of(_changes)..sort((a, b) => b.offset.compareTo(a.offset))) {
        widget.c.replaceText(ch.offset, ch.inserted.length, ch.removed, null);
      }
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      builder: (ctx, sc) => Column(children: [
        ListTile(
          title: Text('Revisione · ${_changes.length} modifiche', style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: widget.nb.revBy.isEmpty ? null : Text('Avviata da ${widget.nb.revBy} · visibile su tutti i dispositivi'),
          trailing: PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'acc') await _all(true);
              if (v == 'rej') await _all(false);
              if (v == 'stop') {
                await Revisions.stop(widget.nb, widget.save);
                if (context.mounted) Navigator.pop(context);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'acc', child: Text('Accetta tutte')),
              PopupMenuItem(value: 'rej', child: Text('Rifiuta tutte')),
              PopupMenuItem(value: 'stop', child: Text('Termina la revisione')),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _changes.isEmpty
                  ? const Center(child: Text('Nessuna modifica dall\'inizio della revisione'))
                  : ListView.separated(
                      controller: sc,
                      itemCount: _changes.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final ch = _changes[i];
                        return ListTile(
                          onTap: () => widget.c.updateSelection(
                              TextSelection(baseOffset: ch.offset, extentOffset: ch.offset + ch.inserted.length), ChangeSource.local),
                          title: Text.rich(TextSpan(children: [
                            if (ch.removed.trim().isNotEmpty)
                              TextSpan(
                                  text: ch.removed.trim(),
                                  style: const TextStyle(color: Color(0xFFC62828), decoration: TextDecoration.lineThrough)),
                            if (ch.removed.trim().isNotEmpty && ch.inserted.trim().isNotEmpty) const TextSpan(text: '  →  '),
                            if (ch.inserted.trim().isNotEmpty)
                              TextSpan(text: ch.inserted.trim(), style: const TextStyle(color: Color(0xFF1D6F42), decoration: TextDecoration.underline)),
                          ])),
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(tooltip: 'Accetta', icon: Icon(Icons.check_circle_outline, color: cs.primary), onPressed: () => _accept(ch)),
                            IconButton(tooltip: 'Rifiuta', icon: const Icon(Icons.undo), onPressed: () => _reject(ch)),
                          ]),
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}

// =============================================================================
// Commenti nei documenti Word (sincronizzati con il documento)

class DocComments {
  static const _bg = '#FFF3B0';

  static Future<void> add(BuildContext context, Notebook nb, QuillController c, Future<void> Function() save) async {
    final sel = c.selection;
    if (sel.isCollapsed) {
      _snack(context, 'Seleziona prima il testo da commentare');
      return;
    }
    final a = math.min(sel.baseOffset, sel.extentOffset), b = math.max(sel.baseOffset, sel.extentOffset);
    final quote = c.document.toPlainText().substring(a, b);
    final t = await _ask(context, 'Commento', quote);
    if (t == null || t.trim().isEmpty) return;
    c.formatText(a, b - a, const BackgroundAttribute(_bg));
    nb.comments.add({
      'id': newId(),
      'q': quote,
      't': t.trim(),
      'by': SyncService.instance.displayName,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
    await save();
  }

  static Future<String?> _ask(BuildContext context, String title, String quote) {
    final ctl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('«${quote.length > 120 ? '${quote.substring(0, 120)}…' : quote}»', style: const TextStyle(fontStyle: FontStyle.italic)),
          const SizedBox(height: 10),
          TextField(controller: ctl, autofocus: true, minLines: 2, maxLines: 6, decoration: const InputDecoration(border: OutlineInputBorder())),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Salva')),
        ],
      ),
    );
  }

  static Future<void> panel(BuildContext context, Notebook nb, QuillController c, Future<void> Function() save) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        final list = nb.comments;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.65,
          builder: (_, sc) => Column(children: [
            ListTile(title: Text('Commenti · ${list.length}', style: const TextStyle(fontWeight: FontWeight.w700))),
            const Divider(height: 1),
            Expanded(
              child: list.isEmpty
                  ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Seleziona del testo e tocca "Commenta"')))
                  : ListView.builder(
                      controller: sc,
                      itemCount: list.length,
                      itemBuilder: (_, i) {
                        final m = list[i];
                        final d = DateTime.fromMillisecondsSinceEpoch((m['ts'] as num?)?.toInt() ?? 0);
                        return Card(
                          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('«${m['q']}»', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontStyle: FontStyle.italic, fontSize: 13)),
                              const SizedBox(height: 6),
                              Text('${m['t']}'),
                              const SizedBox(height: 6),
                              Row(children: [
                                Expanded(
                                    child: Text('${m['by'] ?? ''} · ${d.day}/${d.month} ${d.hour}:${d.minute.toString().padLeft(2, '0')}',
                                        style: const TextStyle(fontSize: 12, color: Colors.grey))),
                                TextButton(
                                  onPressed: () {
                                    final p = c.document.toPlainText().indexOf('${m['q']}');
                                    if (p >= 0) {
                                      c.updateSelection(TextSelection(baseOffset: p, extentOffset: p + '${m['q']}'.length), ChangeSource.local);
                                      Navigator.pop(ctx);
                                    }
                                  },
                                  child: const Text('Vai'),
                                ),
                                TextButton(
                                  onPressed: () async {
                                    final q = '${m['q']}';
                                    final p = c.document.toPlainText().indexOf(q);
                                    if (p >= 0) c.formatText(p, q.length, const BackgroundAttribute(null));
                                    nb.comments.removeAt(i);
                                    await save();
                                    setS(() {});
                                  },
                                  child: const Text('Risolvi'),
                                ),
                              ]),
                            ]),
                          ),
                        );
                      },
                    ),
            ),
          ]),
        );
      }),
    );
  }
}

// =============================================================================
// Versioni precedenti di Word, Excel e PowerPoint

class OfficeHistory {
  static const _every = Duration(minutes: 15);
  static const _keep = 60;
  static final Map<String, int> _last = {};

  static Directory _dir(String nbDir) => Directory('$nbDir/versioni');

  /// Salva una copia al massimo ogni 15 minuti di lavoro.
  static Future<void> maybeSnapshot(String nbDir, String content) async {
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final d = _dir(nbDir);
      var last = _last[nbDir];
      if (last == null) {
        last = 0;
        if (await d.exists()) {
          await for (final f in d.list()) {
            final t = int.tryParse(f.path.split(Platform.pathSeparator).last.split('/').last.split('.').first) ?? 0;
            if (t > last!) last = t;
          }
        }
      }
      if (now - last! < _every.inMilliseconds) return;
      await d.create(recursive: true);
      await File('${d.path}/$now.json').writeAsString(content);
      _last[nbDir] = now;
      final all = await list(nbDir);
      for (final t in all.skip(_keep)) {
        await File('${d.path}/$t.json').delete();
      }
    } catch (_) {}
  }

  static Future<List<int>> list(String nbDir) async {
    final d = _dir(nbDir);
    if (!await d.exists()) return [];
    final out = <int>[];
    await for (final f in d.list()) {
      final t = int.tryParse(f.path.split(Platform.pathSeparator).last.split('/').last.split('.').first);
      if (t != null) out.add(t);
    }
    out.sort((a, b) => b.compareTo(a));
    return out;
  }

  static String _preview(String kind, String content) {
    try {
      final j = jsonDecode(content) as List;
      if (kind == 'doc') {
        final t = j.map((op) => (op as Map)['insert']).whereType<String>().join().trim().replaceAll('\n', ' ');
        return t.length > 90 ? '${t.substring(0, 90)}…' : t;
      }
      final m = j.first as Map;
      if (kind == 'sheet') {
        final sh = (m['sheets'] as List?) ?? [];
        final cells = sh.fold<int>(0, (n, x) => n + (((x as Map)['cells'] as Map?)?.length ?? 0));
        return '${sh.length} fogli · $cells celle';
      }
      return '${((m['slides'] as List?) ?? []).length} diapositive';
    } catch (_) {
      return '';
    }
  }

  /// Mostra le versioni; restituisce il contenuto scelto (già ripristinato su disco).
  static Future<String?> show(BuildContext context, Notebook nb) async {
    final dir = (await Storage.instance.dirOf(nb.id)).path;
    final vs = await list(dir);
    if (!context.mounted) return null;
    if (vs.isEmpty) {
      _snack(context, 'Nessuna versione precedente ancora: se ne salva una ogni 15 minuti di lavoro');
      return null;
    }
    String when(int t) {
      final d = DateTime.fromMillisecondsSinceEpoch(t);
      final hm = '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
      final now = DateTime.now();
      if (d.year == now.year && d.month == now.month && d.day == now.day) return 'Oggi alle $hm';
      final y = now.subtract(const Duration(days: 1));
      if (d.year == y.year && d.month == y.month && d.day == y.day) return 'Ieri alle $hm';
      return '${d.day}/${d.month}/${d.year} alle $hm';
    }

    final pick = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, sc) => Column(children: [
          const ListTile(title: Text('Versioni precedenti', style: TextStyle(fontWeight: FontWeight.w700)), subtitle: Text('Tocca una versione per ripristinarla')),
          const Divider(height: 1),
          Expanded(
            child: ListView.builder(
              controller: sc,
              itemCount: vs.length,
              itemBuilder: (_, i) => FutureBuilder<String>(
                future: File('$dir/versioni/${vs[i]}.json').readAsString(),
                builder: (_, snap) => ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(when(vs[i])),
                  subtitle: Text(snap.hasData ? _preview(nb.kind, snap.data!) : '', maxLines: 2, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(ctx, vs[i]),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
    if (pick == null || !context.mounted) return null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Ripristinare questa versione?'),
        content: Text('Il file tornerà com\'era ${when(pick).toLowerCase()}. La versione attuale resta tra le versioni precedenti.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Ripristina')),
        ],
      ),
    );
    if (ok != true) return null;
    final cur = File('$dir/doc.json');
    if (await cur.exists()) {
      await Directory('$dir/versioni').create(recursive: true);
      await cur.copy('$dir/versioni/${DateTime.now().millisecondsSinceEpoch}.json');
    }
    return File('$dir/versioni/$pick.json').readAsString();
  }
}

// =============================================================================
// Cestino: i file eliminati restano 30 giorni

class TrashItem {
  TrashItem(this.id, this.title, this.kind, this.deleted);
  final String id, title, kind;
  final int deleted;
}

class Trash {
  static const days = 30;

  static Future<Directory> root() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/notebooks_trash');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  /// Sposta la cartella nel cestino invece di cancellarla.
  static Future<void> put(Directory dir) async {
    final id = dir.path.split(Platform.pathSeparator).last.split('/').last;
    final r = await root();
    final to = Directory('${r.path}/$id');
    if (await to.exists()) await to.delete(recursive: true);
    try {
      await dir.rename(to.path);
    } catch (_) {
      await _copy(dir, to);
      await dir.delete(recursive: true);
    }
    await File('${to.path}/eliminato.txt').writeAsString('${DateTime.now().millisecondsSinceEpoch}');
  }

  static Future<void> _copy(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final e in from.list()) {
      final name = e.path.split(Platform.pathSeparator).last.split('/').last;
      if (e is Directory) {
        await _copy(e, Directory('${to.path}/$name'));
      } else if (e is File) {
        await e.copy('${to.path}/$name');
      }
    }
  }

  static Future<List<TrashItem>> list() async {
    final r = await root();
    final out = <TrashItem>[];
    final limit = DateTime.now().subtract(const Duration(days: days)).millisecondsSinceEpoch;
    await for (final e in r.list()) {
      if (e is! Directory) continue;
      try {
        final when = int.tryParse(await File('${e.path}/eliminato.txt').readAsString()) ?? 0;
        if (when < limit) {
          await e.delete(recursive: true);
          continue;
        }
        final m = jsonDecode(await File('${e.path}/meta.json').readAsString()) as Map;
        out.add(TrashItem(e.path.split(Platform.pathSeparator).last.split('/').last, '${m['title'] ?? 'Senza titolo'}', '${m['kind'] ?? 'notebook'}', when));
      } catch (_) {}
    }
    out.sort((a, b) => b.deleted.compareTo(a.deleted));
    return out;
  }

  static Future<void> restore(String id) async {
    final r = await root();
    final from = Directory('${r.path}/$id');
    final to = await Storage.instance.dirOf(id);
    if (await to.exists()) await to.delete(recursive: true);
    await from.rename(to.path);
    final f = File('${to.path}/eliminato.txt');
    if (await f.exists()) await f.delete();
    final nb = await Storage.instance.load(id);
    nb.updated = DateTime.now().millisecondsSinceEpoch;
    await Storage.instance.save(nb);
  }

  static Future<void> purge(String id) async {
    final d = Directory('${(await root()).path}/$id');
    if (await d.exists()) await d.delete(recursive: true);
  }

  static Future<void> empty() async {
    final r = await root();
    await for (final e in r.list()) {
      await e.delete(recursive: true);
    }
  }

  static Future<bool> show(BuildContext context) async {
    var changed = false;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        return FutureBuilder<List<TrashItem>>(
          future: list(),
          builder: (_, snap) {
            final items = snap.data ?? [];
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: 0.7,
              builder: (_, sc) => Column(children: [
                ListTile(
                  title: const Text('Cestino', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: const Text('I file restano qui per 30 giorni'),
                  trailing: items.isEmpty
                      ? null
                      : TextButton(
                          onPressed: () async {
                            final ok = await showDialog<bool>(
                              context: ctx,
                              builder: (c) => AlertDialog(
                                title: const Text('Svuotare il cestino?'),
                                content: Text('${items.length} file verranno eliminati per sempre. Non si può annullare.'),
                                actions: [
                                  TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
                                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Svuota')),
                                ],
                              ),
                            );
                            if (ok == true) {
                              await empty();
                              setS(() {});
                            }
                          },
                          child: const Text('Svuota'),
                        ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: !snap.hasData
                      ? const Center(child: CircularProgressIndicator())
                      : items.isEmpty
                          ? const Center(child: Text('Il cestino è vuoto'))
                          : ListView.builder(
                              controller: sc,
                              itemCount: items.length,
                              itemBuilder: (_, i) {
                                final t = items[i];
                                final left = days - DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(t.deleted)).inDays;
                                return ListTile(
                                  leading: Icon(switch (t.kind) {
                                    'doc' => Icons.description_outlined,
                                    'sheet' => Icons.grid_on_rounded,
                                    'slides' => Icons.slideshow_rounded,
                                    _ => Icons.menu_book_outlined,
                                  }),
                                  title: Text(t.title),
                                  subtitle: Text('Eliminato definitivamente tra $left giorni'),
                                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                                    TextButton(
                                      onPressed: () async {
                                        await restore(t.id);
                                        changed = true;
                                        setS(() {});
                                      },
                                      child: const Text('Ripristina'),
                                    ),
                                    IconButton(
                                      tooltip: 'Elimina per sempre',
                                      icon: const Icon(Icons.delete_forever_outlined),
                                      onPressed: () async {
                                        final ok = await showDialog<bool>(
                                          context: ctx,
                                          builder: (c) => AlertDialog(
                                            title: const Text('Eliminare per sempre?'),
                                            content: Text('"${t.title}" non si potrà più recuperare.'),
                                            actions: [
                                              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
                                              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Elimina')),
                                            ],
                                          ),
                                        );
                                        if (ok == true) {
                                          await purge(t.id);
                                          setS(() {});
                                        }
                                      },
                                    ),
                                  ]),
                                );
                              },
                            ),
                ),
              ]),
            );
          },
        );
      }),
    );
    return changed;
  }
}

// =============================================================================
// Telecomando: il telefono guida la presentazione aperta su un altro dispositivo

class RemoteControl {
  /// Il dispositivo che presenta pubblica lo stato e ascolta i comandi.
  static StreamSubscription? listenCommands(void Function(String cmd, int n) onCmd) {
    final s = SyncService.instance;
    if (!s.signedIn) return null;
    var last = DateTime.now().millisecondsSinceEpoch;
    return s.remoteDoc().snapshots().listen((d) {
      final m = d.data();
      if (m == null) return;
      final ts = (m['cts'] as num?)?.toInt() ?? 0;
      if (ts <= last || m['cfrom'] == s.device) return;
      last = ts;
      onCmd('${m['cmd'] ?? ''}', (m['n'] as num?)?.toInt() ?? 0);
    });
  }

  static Future<void> publish({required String deck, required String title, required int slide, required int total, required String notes, required bool on}) async {
    final s = SyncService.instance;
    if (!s.signedIn) return;
    await s.remoteDoc().set({
      'deck': deck,
      'title': title,
      'slide': slide,
      'total': total,
      'notes': notes,
      'on': on,
      'from': s.device,
      'ts': DateTime.now().millisecondsSinceEpoch,
    }, SetOptions(merge: true));
  }

  static Future<void> send(String cmd, [int n = 0]) async {
    final s = SyncService.instance;
    await s.remoteDoc().set({'cmd': cmd, 'n': n, 'cfrom': s.device, 'cts': DateTime.now().millisecondsSinceEpoch}, SetOptions(merge: true));
  }
}

class RemoteScreen extends StatefulWidget {
  const RemoteScreen({super.key});
  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> {
  StreamSubscription? _sub;
  Map<String, dynamic>? _st;
  DateTime _start = DateTime.now();
  Timer? _t;

  @override
  void initState() {
    super.initState();
    if (SyncService.instance.signedIn) {
      _sub = SyncService.instance.remoteDoc().snapshots().listen((d) {
        if (mounted) setState(() => _st = d.data());
      });
    }
    _t = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _sub?.cancel();
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = _st;
    final on = st?['on'] == true && st?['from'] != SyncService.instance.device;
    final e = DateTime.now().difference(_start);
    return Scaffold(
      backgroundColor: const Color(0xFF15171C),
      appBar: AppBar(
        backgroundColor: const Color(0xFF15171C),
        foregroundColor: Colors.white,
        title: const Text('Telecomando'),
        actions: [IconButton(tooltip: 'Azzera il tempo', onPressed: () => setState(() => _start = DateTime.now()), icon: const Icon(Icons.replay))],
      ),
      body: !SyncService.instance.signedIn
          ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Accedi con Google nelle impostazioni per usare il telecomando', style: TextStyle(color: Colors.white70), textAlign: TextAlign.center)))
          : !on
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(28),
                    child: Text('Apri una presentazione e tocca "Presenta" sul Galaxy Book o sul tablet: qui comparirà il telecomando.',
                        style: TextStyle(color: Colors.white70, fontSize: 16), textAlign: TextAlign.center),
                  ),
                )
              : SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Text('${st!['title']}', style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text('Diapositiva ${(st['slide'] as num? ?? 0).toInt() + 1} di ${st['total']}   ·   ${e.inMinutes}:${(e.inSeconds % 60).toString().padLeft(2, '0')}',
                          style: const TextStyle(color: Colors.white70)),
                      const SizedBox(height: 12),
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(color: const Color(0xFF22252C), borderRadius: BorderRadius.circular(14)),
                          child: SingleChildScrollView(
                            child: Text('${st['notes'] ?? ''}'.isEmpty ? 'Nessuna nota per questa diapositiva' : '${st['notes']}',
                                style: const TextStyle(color: Colors.white, fontSize: 18, height: 1.4)),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 120,
                        child: Row(children: [
                          Expanded(
                            child: FilledButton.tonal(
                              onPressed: () => RemoteControl.send('prev'),
                              child: const Icon(Icons.chevron_left_rounded, size: 48),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            flex: 2,
                            child: FilledButton(
                              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC43E1C)),
                              onPressed: () => RemoteControl.send('next'),
                              child: const Icon(Icons.chevron_right_rounded, size: 64),
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 8),
                      Row(children: [
                        Expanded(child: OutlinedButton.icon(onPressed: () => RemoteControl.send('black'), icon: const Icon(Icons.dark_mode_outlined), label: const Text('Schermo nero'))),
                        const SizedBox(width: 8),
                        Expanded(child: OutlinedButton.icon(onPressed: () => RemoteControl.send('first'), icon: const Icon(Icons.first_page), label: const Text('Inizio'))),
                      ]),
                    ]),
                  ),
                ),
    );
  }
}

// =============================================================================
// Presenza: chi sta lavorando sul file condiviso e dove

class PresenceBar extends StatefulWidget {
  const PresenceBar({super.key, required this.nb, required this.where});
  final Notebook nb;
  final String Function() where;
  @override
  State<PresenceBar> createState() => _PresenceBarState();
}

class _PresenceBarState extends State<PresenceBar> {
  StreamSubscription? _sub;
  Timer? _beat;
  List<Map<String, dynamic>> _others = [];
  String _lastWhere = '';
  int _lastSent = 0;

  static const _colors = [0xFF2B579A, 0xFFC43E1C, 0xFF1D6F42, 0xFF6B4FA0, 0xFF0F8B8D, 0xFFB08D57];

  @override
  void initState() {
    super.initState();
    final code = widget.nb.share;
    if (code.isEmpty) return;
    _sub = SyncService.instance.presence(code).listen((l) {
      if (mounted) setState(() => _others = l.where((m) => m['nb'] == widget.nb.id).toList());
    });
    _tick();
    _beat = Timer.periodic(const Duration(seconds: 4), (_) => _tick());
  }

  void _tick() {
    final w = widget.where();
    final now = DateTime.now().millisecondsSinceEpoch;
    if (w != _lastWhere || now - _lastSent > 20000) {
      _lastWhere = w;
      _lastSent = now;
      SyncService.instance.setPresence(widget.nb.share, widget.nb.id, w);
    }
    // toglie chi non si vede da più di un minuto
    if (_others.any((m) => now - ((m['ts'] as num?)?.toInt() ?? 0) > 60000)) {
      setState(() => _others = _others.where((m) => now - ((m['ts'] as num?)?.toInt() ?? 0) <= 60000).toList());
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _beat?.cancel();
    SyncService.instance.clearPresence(widget.nb.share);
    super.dispose();
  }

  String _initials(String n) {
    final p = n.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
    if (p.isEmpty) return '?';
    return (p.first[0] + (p.length > 1 ? p.last[0] : '')).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.nb.share.isEmpty || _others.isEmpty) return const SizedBox.shrink();
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => showModalBottomSheet(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(title: Text('Adesso nel file', style: TextStyle(fontWeight: FontWeight.w700))),
            for (var i = 0; i < _others.length; i++)
              ListTile(
                leading: CircleAvatar(
                    backgroundColor: Color(_colors[i % _colors.length]),
                    child: Text(_initials('${_others[i]['name']}'), style: const TextStyle(color: Colors.white))),
                title: Text('${_others[i]['name']}'),
                subtitle: Text('Sta lavorando su: ${_others[i]['where']}'),
              ),
          ]),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < _others.length && i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(left: 2),
              child: Tooltip(
                message: '${_others[i]['name']} · ${_others[i]['where']}',
                child: CircleAvatar(
                  radius: 14,
                  backgroundColor: Color(_colors[i % _colors.length]),
                  child: Text(_initials('${_others[i]['name']}'), style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          if (_others.length > 3) Text(' +${_others.length - 3}'),
        ]),
      ),
    );
  }
}

// =============================================================================
// Aiuto per il tedesco (e altre lingue): traduzione di una parola

class WordHelp {
  static Future<void> show(BuildContext context, String word, {String sentence = '', String? notebookId, int page = 0}) async {
    final w = word.replaceAll(RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true), '');
    if (w.isEmpty) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _WordSheet(word: w, sentence: sentence, notebookId: notebookId, page: page),
    );
  }
}

class _WordSheet extends StatefulWidget {
  const _WordSheet({required this.word, required this.sentence, this.notebookId, this.page = 0});
  final String word, sentence;
  final String? notebookId;
  final int page;
  @override
  State<_WordSheet> createState() => _WordSheetState();
}

class _WordSheetState extends State<_WordSheet> {
  Map<String, dynamic>? _r;
  String? _err;
  bool _servus = false;
  static const _servusCh = MethodChannel('folio/servus');

  @override
  void initState() {
    super.initState();
    _load();
    if (Platform.isAndroid) {
      _servusCh.invokeMethod<bool>('installed').then((v) {
        if (mounted && v == true) setState(() => _servus = true);
      }).catchError((_) {});
    }
  }

  /// Manda la parola (con la frase in cui l'hai trovata) al ripasso di Servus Deutsch.
  Future<void> _toServus() async {
    final r = _r;
    final word = '${r?['lemma'] ?? widget.word}';
    final ex = widget.sentence.isNotEmpty ? widget.sentence : '${r?['esempio'] ?? ''}';
    bool ok = false;
    try {
      ok = await _servusCh.invokeMethod<bool>('addWord', {'de': word, 'it': '${r?['traduzione'] ?? ''}', 'ex': ex}) ?? false;
    } catch (_) {}
    if (mounted) {
      Navigator.pop(context);
      _snack(context, ok ? '«$word» salvata in Servus Deutsch' : 'Non riesco a raggiungere Servus Deutsch');
    }
  }

  Future<void> _load() async {
    try {
      final out = await AiQuick.ask(
          'Sei un dizionario bilingue preciso per un italiano che impara il tedesco. Rispondi solo con JSON.',
          'Parola: "${widget.word}"${widget.sentence.isNotEmpty ? '\nFrase in cui compare: "${widget.sentence}"' : ''}\n'
              'Rispondi con: {"lingua": "...", "lemma": "forma base con articolo se sostantivo tedesco (der/die/das)", '
              '"traduzione": "traduzione italiana nel contesto", "altri": "altri significati brevi", '
              '"grammatica": "plurale / paradigma del verbo / caso retto", "esempio": "frase d\'esempio nella lingua originale", '
              '"esempio_it": "traduzione dell\'esempio"}');
      final j = jsonDecode(out.substring(out.indexOf('{'), out.lastIndexOf('}') + 1)) as Map<String, dynamic>;
      if (mounted) setState(() => _r = j);
    } on NeedsGeminiKey {
      if (mounted) setState(() => _err = 'Per la traduzione serve la chiave Gemini (gratuita): Impostazioni → AI.');
    } on GeminiError catch (e) {
      if (mounted) setState(() => _err = 'Traduzione non disponibile: ${e.message}');
    } catch (e) {
      if (mounted) setState(() => _err = 'Traduzione non disponibile: $e');
    }
  }

  Future<void> _saveCard() async {
    final r = _r;
    if (r == null) return;
    final word = '${r['lemma'] ?? widget.word}';
    final ex = '${r['esempio'] ?? ''}${'${r['esempio_it'] ?? ''}'.isNotEmpty ? ' — ${r['esempio_it']}' : ''}';
    final added = await VocabStore.add(word, '${r['traduzione'] ?? ''}', grammar: '${r['grammatica'] ?? ''}', example: ex);
    if (mounted) {
      Navigator.pop(context);
      _snack(context, added ? 'Salvata nel vocabolario (menu laterale → Vocabolario tedesco)' : 'È già nel vocabolario');
    }
  }

  String get _ttsLang {
    final l = '${_r?['lingua'] ?? ''}'.toLowerCase();
    if (l.contains('ingl')) return 'en-US';
    if (l.contains('franc')) return 'fr-FR';
    if (l.contains('spagn')) return 'es-ES';
    if (l.contains('ital')) return 'it-IT';
    return 'de-DE';
  }

  @override
  Widget build(BuildContext context) {
    final r = _r;
    final th = Theme.of(context);
    Widget row(String label, Object? v) => '${v ?? ''}'.trim().isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: th.textTheme.labelMedium?.copyWith(color: th.colorScheme.secondary)),
              const SizedBox(height: 2),
              Text('$v', style: th.textTheme.bodyLarge),
            ]),
          );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('${r?['lemma'] ?? widget.word}', style: th.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700))),
            IconButton(tooltip: 'Ascolta', icon: const Icon(Icons.volume_up_outlined), onPressed: () => ReadAloud.speak('${r?['lemma'] ?? widget.word}', lang: _ttsLang)),
          ]),
          if (r == null && _err == null) const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator())),
          if (_err != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_err!)),
          if (r != null) ...[
            Text('${r['traduzione'] ?? ''}', style: th.textTheme.titleLarge?.copyWith(color: th.colorScheme.primary)),
            row('Altri significati', r['altri']),
            row('Grammatica', r['grammatica']),
            row('Esempio', '${r['esempio'] ?? ''}${'${r['esempio_it'] ?? ''}'.isNotEmpty ? '\n${r['esempio_it']}' : ''}'),
          ],
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(onPressed: r == null ? null : _saveCard, icon: const Icon(Icons.style_outlined), label: const Text('Salva nel vocabolario')),
            if (Platform.isAndroid && _servus)
              FilledButton.tonalIcon(onPressed: _toServus, icon: const Icon(Icons.school_outlined), label: const Text('Salva in Servus')),
            OutlinedButton.icon(
              onPressed: () => launchUrl(Uri.parse('https://www.dict.cc/?s=${Uri.encodeComponent(widget.word)}'), mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new),
              label: const Text('dict.cc'),
            ),
            OutlinedButton.icon(onPressed: () => searchPubMed(widget.word), icon: const Icon(Icons.biotech_outlined), label: const Text('PubMed')),
            if (widget.sentence.isNotEmpty)
              OutlinedButton.icon(
                  onPressed: () => ExplainSimple.show(context, widget.sentence), icon: const Icon(Icons.lightbulb_outline), label: const Text('Spiegami la frase')),
            OutlinedButton.icon(
                onPressed: () => Doubts.add(context, text: widget.sentence.isEmpty ? widget.word : widget.sentence, nbId: widget.notebookId ?? '', page: widget.page),
                icon: const Icon(Icons.help_outline),
                label: const Text('Dubbio')),
          ]),
        ]),
      ),
    );
  }
}

void _snack(BuildContext context, String s) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3)));

/// Valore di una cella riconosciuta da foto (numeri all'italiana → punto).
String photoCell(String s) => TableFromPhoto.clean(s);

/// Converte righe in un foglio.
SheetData rowsToSheet(List<List<String>> rows, String name) {
  final s = SheetData(name);
  for (var r = 0; r < rows.length; r++) {
    for (var c = 0; c < rows[r].length; c++) {
      final v = photoCell(rows[r][c]);
      if (v.isEmpty) continue;
      s.cells[cellName(c, r)] = Cell(raw: v, style: r == 0 ? CellStyleData(bold: true, fill: 0xFFE6F0E9) : null);
    }
  }
  return s;
}

/// Estrae la parola sotto il dito da righe di testo del PDF.
String? wordAt(List<({String text, Rect bounds})> words, Offset p) {
  for (final w in words) {
    if (w.bounds.inflate(2).contains(p)) return w.text;
  }
  return null;
}

/// Riconosce la parola toccata in un'immagine (scrittura o PDF scansionato).
Future<String?> ocrWordAt(Uint8List png, Offset rel) async {
  if (WinNative.available) {
    final codec = await ui.instantiateImageCodec(png);
    final img = (await codec.getNextFrame()).image;
    final p = Offset(rel.dx * img.width, rel.dy * img.height);
    String? best;
    var bd = double.infinity;
    for (final l in await WinNative.ocr(png)) {
      for (final w in l.$3) {
        if (w.$2.inflate(4).contains(p)) return w.$1;
        final d = (w.$2.center - p).distance;
        if (d < bd) {
          bd = d;
          best = w.$1;
        }
      }
    }
    return best;
  }
  if (!_mlkit) return null;
  final tmp = File('${(await getTemporaryDirectory()).path}/parola_${DateTime.now().millisecondsSinceEpoch}.png');
  await tmp.writeAsBytes(png);
  final ocr = TextRecognizer(script: TextRecognitionScript.latin);
  try {
    final codec = await ui.instantiateImageCodec(png);
    final img = (await codec.getNextFrame()).image;
    final p = Offset(rel.dx * img.width, rel.dy * img.height);
    final res = await ocr.processImage(InputImage.fromFilePath(tmp.path));
    TextElement? best;
    var bd = double.infinity;
    for (final b in res.blocks) {
      for (final l in b.lines) {
        for (final e in l.elements) {
          final d = (e.boundingBox.center - p).distance;
          if (e.boundingBox.inflate(4).contains(p)) return e.text;
          if (d < bd) {
            bd = d;
            best = e;
          }
        }
      }
    }
    return best?.text;
  } finally {
    ocr.close();
    tmp.delete().ignore();
  }
}
