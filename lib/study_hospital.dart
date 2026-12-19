// Studio e ospedale: flashcard da immagini, piano di studio, "spiegamelo",
// tutor ECG/EGA, statistiche e concentrazione, ascolto, checklist, SBAR e
// modelli Word, glossario medico, interprete, turni da foto, scadenze,
// ripasso settimanale, protocolli fissati, crediti DFP/ECM, congresso,
// rimborsi, calibro ECG, chat dei quaderni condivisi.

import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'paths.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai_screen.dart' show Flashcard;
import 'extras.dart';
import 'folio_plus.dart';
import 'formulas.dart';
import 'models.dart';
import 'search_index.dart';
import 'sheet_model.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'sync.dart';
import 'io_helpers.dart';

void _snack(BuildContext context, String s) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3)));

CellStyleData _head(int fill) => CellStyleData(bold: true, color: 0xFFFFFFFF, fill: fill, align: 'c');

Future<String?> _askText(BuildContext context, String title, {String hint = '', String initial = '', int lines = 1}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
          controller: c,
          autofocus: true,
          minLines: lines,
          maxLines: math.max(lines, 1) + 4,
          decoration: InputDecoration(hintText: hint, border: lines > 1 ? const OutlineInputBorder() : null)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
      ],
    ),
  );
}

// =============================================================================
// 39. Flashcard da immagini (occlusione)

class OcclusionCard {
  OcclusionCard(this.image, this.masks, this.cards, {this.title = ''});
  final String image;
  String title;
  final List<Rect> masks; // coordinate 0..1
  final List<Flashcard> cards;

  Map<String, dynamic> toJson() => {
        'img': image,
        't': title,
        'm': [for (final r in masks) [r.left, r.top, r.width, r.height]],
        'c': cards.map((c) => c.toJson()).toList(),
      };
  factory OcclusionCard.fromJson(Map j) => OcclusionCard(
        '${j['img']}',
        [for (final m in (j['m'] as List)) Rect.fromLTWH((m[0] as num).toDouble(), (m[1] as num).toDouble(), (m[2] as num).toDouble(), (m[3] as num).toDouble())],
        [for (final c in (j['c'] as List)) Flashcard.fromJson(Map<String, dynamic>.from(c as Map))],
        title: '${j['t'] ?? ''}',
      );
}

class OcclusionScreen extends StatefulWidget {
  const OcclusionScreen({super.key, required this.notebookId});
  final String notebookId;
  @override
  State<OcclusionScreen> createState() => _OcclusionScreenState();
}

class _OcclusionScreenState extends State<OcclusionScreen> {
  List<OcclusionCard> _sets = [];
  String _dir = '';
  // ripasso
  (OcclusionCard, int)? _cur;
  bool _revealed = false;

  Future<File> _file() async => File('$_dir/occlusione.json');

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _dir = (await Storage.instance.dirOf(widget.notebookId)).path;
    try {
      final f = await _file();
      if (await f.exists()) _sets = (jsonDecode(await f.readAsString()) as List).map((e) => OcclusionCard.fromJson(e as Map)).toList();
    } catch (_) {}
    _next();
    if (mounted) setState(() {});
  }

  Future<void> _save() async => (await _file()).writeAsString(jsonEncode(_sets.map((e) => e.toJson()).toList()));

  void _next() {
    final now = DateTime.now().millisecondsSinceEpoch;
    (OcclusionCard, int)? best;
    var bestDue = 1 << 62;
    for (final s in _sets) {
      for (var i = 0; i < s.cards.length; i++) {
        final d = s.cards[i].due;
        if (d <= now && d < bestDue) {
          bestDue = d;
          best = (s, i);
        }
      }
    }
    _cur = best;
    _revealed = false;
  }

  Future<void> _add() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2200);
    if (x == null || !mounted) return;
    final name = await Storage.instance.addMedia(widget.notebookId, x.path, 'occ');
    if (!mounted) return;
    final res = await Navigator.of(context).push<OcclusionCard>(MaterialPageRoute(builder: (_) => _MaskEditor(file: '$_dir/$name', image: name)));
    if (res == null) return;
    _sets.add(res);
    await _save();
    setState(_next);
  }

  Future<void> _grade(int g) async {
    final c = _cur!;
    c.$1.cards[c.$2].review(g);
    await _save();
    setState(_next);
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final total = _sets.fold<int>(0, (a, s) => a + s.cards.length);
    final now = DateTime.now().millisecondsSinceEpoch;
    final due = _sets.fold<int>(0, (a, s) => a + s.cards.where((c) => c.due <= now).length);
    return Scaffold(
      appBar: AppBar(title: Text('Flashcard da immagini · $due da ripassare')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add_photo_alternate_outlined), label: const Text('Nuova')),
      body: _cur == null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Text(
                    total == 0
                        ? 'Scegli un\'immagine (anatomia, ECG, ecografia), copri con dei rettangoli le parti da ricordare: ogni rettangolo diventa una domanda.'
                        : 'Hai ripassato tutto per oggi ($total carte in totale).',
                    textAlign: TextAlign.center,
                    style: th.textTheme.titleMedium),
              ),
            )
          : Column(children: [
              if (_cur!.$1.title.isNotEmpty) Padding(padding: const EdgeInsets.all(8), child: Text(_cur!.$1.title, style: th.textTheme.titleMedium)),
              Expanded(
                child: Center(
                  child: GestureDetector(
                    onTap: () => setState(() => _revealed = true),
                    child: _OccImage(file: '$_dir/${_cur!.$1.image}', masks: _cur!.$1.masks, target: _cur!.$2, revealed: _revealed),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: _revealed
                    ? Row(children: [
                        for (final g in const [(0, 'Di nuovo'), (1, 'Difficile'), (2, 'Bene'), (3, 'Facile')])
                          Expanded(child: Padding(padding: const EdgeInsets.all(3), child: FilledButton.tonal(onPressed: () => _grade(g.$1), child: Text(g.$2)))),
                      ])
                    : FilledButton(onPressed: () => setState(() => _revealed = true), child: const Text('Mostra la risposta')),
              ),
            ]),
    );
  }
}

class _OccImage extends StatelessWidget {
  const _OccImage({required this.file, required this.masks, required this.target, required this.revealed});
  final String file;
  final List<Rect> masks;
  final int target;
  final bool revealed;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ui.Image>(
      future: decodeImageFromList(File(file).readAsBytesSync()),
      builder: (_, s) {
        if (!s.hasData) return const CircularProgressIndicator();
        final img = s.data!;
        return AspectRatio(
          aspectRatio: img.width / img.height,
          child: LayoutBuilder(builder: (_, c) {
            return Stack(children: [
              Positioned.fill(child: imageFile(File(file), fit: BoxFit.fill)),
              for (var i = 0; i < masks.length; i++)
                if (!(revealed && i == target))
                  Positioned(
                    left: masks[i].left * c.maxWidth,
                    top: masks[i].top * c.maxHeight,
                    width: masks[i].width * c.maxWidth,
                    height: masks[i].height * c.maxHeight,
                    child: Container(
                      decoration: BoxDecoration(
                        color: i == target ? const Color(0xFFC43E1C) : const Color(0xFFB08D57),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                      child: i == target ? const Center(child: Icon(Icons.help_outline, color: Colors.white)) : null,
                    ),
                  ),
            ]);
          }),
        );
      },
    );
  }
}

class _MaskEditor extends StatefulWidget {
  const _MaskEditor({required this.file, required this.image});
  final String file, image;
  @override
  State<_MaskEditor> createState() => _MaskEditorState();
}

class _MaskEditorState extends State<_MaskEditor> {
  final List<Rect> _masks = [];
  Offset? _a;
  Rect? _drag;
  final TextEditingController _title = TextEditingController();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Copri le parti da ricordare'),
        actions: [
          IconButton(tooltip: 'Annulla l\'ultimo', icon: const Icon(Icons.undo), onPressed: _masks.isEmpty ? null : () => setState(() => _masks.removeLast())),
          TextButton(
            onPressed: _masks.isEmpty
                ? null
                : () => Navigator.pop(
                    context,
                    OcclusionCard(widget.image, List.of(_masks), [for (var i = 0; i < _masks.length; i++) Flashcard('img$i', '', 0)],
                        title: _title.text.trim())),
            child: const Text('Salva'),
          ),
        ],
      ),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(8), child: TextField(controller: _title, decoration: const InputDecoration(labelText: 'Titolo (facoltativo)'))),
        const Text('Trascina per disegnare un rettangolo sopra ogni parte da nascondere'),
        Expanded(
          child: Center(
            child: FutureBuilder<ui.Image>(
              future: decodeImageFromList(File(widget.file).readAsBytesSync()),
              builder: (_, s) {
                if (!s.hasData) return const CircularProgressIndicator();
                final img = s.data!;
                return AspectRatio(
                  aspectRatio: img.width / img.height,
                  child: LayoutBuilder(builder: (_, c) {
                    Offset norm(Offset p) => Offset((p.dx / c.maxWidth).clamp(0, 1), (p.dy / c.maxHeight).clamp(0, 1));
                    return GestureDetector(
                      onPanStart: (d) => _a = norm(d.localPosition),
                      onPanUpdate: (d) => setState(() => _drag = Rect.fromPoints(_a!, norm(d.localPosition))),
                      onPanEnd: (_) => setState(() {
                        if (_drag != null && _drag!.width > 0.01 && _drag!.height > 0.01) _masks.add(_drag!);
                        _drag = null;
                      }),
                      child: Stack(children: [
                        Positioned.fill(child: imageFile(File(widget.file), fit: BoxFit.fill)),
                        for (final r in [..._masks, if (_drag != null) _drag!])
                          Positioned(
                            left: r.left * c.maxWidth,
                            top: r.top * c.maxHeight,
                            width: r.width * c.maxWidth,
                            height: r.height * c.maxHeight,
                            child: Container(color: const Color(0xCCB08D57)),
                          ),
                      ]),
                    );
                  }),
                );
              },
            ),
          ),
        ),
      ]),
    );
  }
}

// =============================================================================
// 41. Piano di studio automatico

class StudyPlan {
  static Future<String?> create(BuildContext context) async {
    final topicsC = TextEditingController();
    final nameC = TextEditingController(text: 'Piano per l\'esame');
    DateTime exam = DateTime.now().add(const Duration(days: 30));
    var perDay = 2;
    var calendar = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Piano di studio'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: nameC, decoration: const InputDecoration(labelText: 'Nome dell\'esame')),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Data dell\'esame: ${exam.day}/${exam.month}/${exam.year}'),
                trailing: const Icon(Icons.event),
                onTap: () async {
                  final d = await showDatePicker(context: ctx, initialDate: exam, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 730)));
                  if (d != null) setS(() => exam = d);
                },
              ),
              TextField(
                controller: topicsC,
                minLines: 5,
                maxLines: 10,
                decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Argomenti, uno per riga'),
              ),
              Row(children: [
                const Expanded(child: Text('Argomenti nuovi al giorno')),
                DropdownButton<int>(value: perDay, items: [for (final n in [1, 2, 3, 4]) DropdownMenuItem(value: n, child: Text('$n'))], onChanged: (v) => setS(() => perDay = v ?? 2)),
              ]),
              if (Platform.isAndroid)
                CheckboxListTile(contentPadding: EdgeInsets.zero, value: calendar, title: const Text('Aggiungi le giornate al calendario'), onChanged: (v) => setS(() => calendar = v ?? false)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crea')),
          ],
        ),
      ),
    );
    if (ok != true) return null;
    final topics = topicsC.text.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (topics.isEmpty) return null;
    final start = DateTime.now();
    final days = exam.difference(DateTime(start.year, start.month, start.day)).inDays;
    final plan = <DateTime, List<String>>{};
    void add(DateTime d, String t) => (plan[DateTime(d.year, d.month, d.day)] ??= []).add(t);
    var day = 0;
    for (var i = 0; i < topics.length; i++) {
      final d = start.add(Duration(days: day));
      add(d, 'Studio: ${topics[i]}');
      for (final gap in const [1, 3, 7, 14]) {
        final r = day + gap;
        if (r < days - 1) add(start.add(Duration(days: r)), 'Ripasso: ${topics[i]}');
      }
      if ((i + 1) % perDay == 0) day++;
    }
    for (var d = day + 1; d < days; d += 3) {
      add(start.add(Duration(days: d)), 'Quiz di simulazione');
    }
    add(exam.subtract(const Duration(days: 1)), 'Ripasso generale leggero, riposo');
    final s = SheetData('Piano');
    const cols = ['Data', 'Attività', 'Fatto'];
    for (var c = 0; c < cols.length; c++) {
      s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF6B4FA0));
    }
    var r = 1;
    final keys = plan.keys.toList()..sort();
    for (final d in keys) {
      for (final t in plan[d]!) {
        s.cells[cellName(0, r)] = Cell(raw: '=DATA(${d.year};${d.month};${d.day})', style: CellStyleData(fmt: 'date'));
        s.cells[cellName(1, r)] = Cell(raw: t);
        s.cells[cellName(2, r)] = Cell(raw: 'No', list: ['Sì', 'No']);
        r++;
      }
    }
    s.cells['E1'] = Cell(raw: 'Avanzamento', style: CellStyleData(bold: true));
    s.cells['E2'] = Cell(raw: '=CONTA.SE(C2:C$r;"Sì")/CONTA.VALORI(B2:B$r)', style: CellStyleData(fmt: '%', bold: true, size: 16));
    s.rules.add(CondRule('C2:C$r', '=', 'Sì', '', 0xFFDDF0DF));
    s.colW.addAll({0: 110, 1: 380, 2: 70, 4: 120});
    s.freezeR = 1;
    final nb = await Storage.instance.createOffice('sheet', nameC.text.trim(), Workbook([s]).toJson());
    if (calendar) {
      for (final d in keys) {
        await StudyReminder.addEvent('Studio: ${nameC.text.trim()}', d, d.add(const Duration(days: 1)), allDay: true, notes: plan[d]!.join('\n'));
      }
      await StudyReminder.addEvent('ESAME: ${nameC.text.trim()}', exam, exam.add(const Duration(days: 1)), allDay: true);
    }
    return nb.id;
  }
}

// =============================================================================
// 42. "Spiegamelo semplice"

class ExplainSimple {
  static Future<void> show(BuildContext context, String text) async {
    if (text.trim().isEmpty) return;
    final out = await withProgress(
        context,
        'Preparo la spiegazione…',
        () => AiQuick.ask(
            'Sei un tutor di medicina paziente e chiaro. Spieghi in italiano in modo semplice, senza banalizzare.',
            'Spiegami in modo semplice questo passaggio, con un esempio clinico concreto e, se utile, un\'analogia. '
                'Poi elenca 2-3 punti chiave da ricordare.\n\n"$text"'));
    if (out == null || !context.mounted) return;
    await showTextResult(context, title: 'Spiegazione', text: out, actions: const {});
  }
}

// =============================================================================
// 43. Tutor di ECG ed emogasanalisi (casi didattici)

class TutorScreen extends StatefulWidget {
  const TutorScreen({super.key});
  @override
  State<TutorScreen> createState() => _TutorScreenState();
}

class _TutorScreenState extends State<TutorScreen> {
  final Map<String, TextEditingController> _c = {
    for (final k in ['pH', 'pCO2 (mmHg)', 'HCO3 (mmol/l)', 'Na (mmol/l)', 'Cl (mmol/l)', 'Albumina (g/dl)', 'Lattati (mmol/l)']) k: TextEditingController()
  };
  String _ega = '';

  double? _v(String k) => double.tryParse(_c[k]!.text.replaceAll(',', '.'));

  void _analyze() {
    final ph = _v('pH'), pco2 = _v('pCO2 (mmHg)'), hco3 = _v('HCO3 (mmol/l)');
    if (ph == null || pco2 == null || hco3 == null) {
      setState(() => _ega = 'Inserisci almeno pH, pCO2 e HCO3.');
      return;
    }
    final b = StringBuffer();
    String primary;
    if (ph < 7.35) {
      primary = hco3 < 22 ? 'acidosi metabolica' : (pco2 > 45 ? 'acidosi respiratoria' : 'acidosi (quadro misto?)');
    } else if (ph > 7.45) {
      primary = hco3 > 26 ? 'alcalosi metabolica' : (pco2 < 35 ? 'alcalosi respiratoria' : 'alcalosi (quadro misto?)');
    } else {
      primary = (pco2 > 45 && hco3 > 26) || (pco2 < 35 && hco3 < 22) ? 'pH normale con alterazioni compensate o miste' : 'equilibrio acido-base nei limiti';
    }
    b.writeln('1. Disturbo primario: $primary.');
    if (primary == 'acidosi metabolica') {
      final exp = 1.5 * hco3 + 8;
      b.writeln('2. Compenso atteso (Winter): pCO2 ${(exp - 2).toStringAsFixed(0)}–${(exp + 2).toStringAsFixed(0)} mmHg → '
          '${pco2 > exp + 2 ? 'pCO2 più alta: associata acidosi respiratoria' : pco2 < exp - 2 ? 'pCO2 più bassa: associata alcalosi respiratoria' : 'compenso adeguato'}.');
      final na = _v('Na (mmol/l)'), cl = _v('Cl (mmol/l)'), alb = _v('Albumina (g/dl)');
      if (na != null && cl != null) {
        var ag = na - cl - hco3;
        final agC = alb != null ? ag + 2.5 * (4 - alb) : ag;
        b.writeln('3. Gap anionico: ${ag.toStringAsFixed(1)}${alb != null ? ' (corretto per albumina ${agC.toStringAsFixed(1)})' : ''} → '
            '${agC > 12 ? 'aumentato (AG alto: lattati, chetoni, insufficienza renale, tossici)' : 'normale (perdite di bicarbonato o eccesso di cloro)'}.');
        if (agC > 12) {
          final dr = (agC - 12) / (24 - hco3);
          b.writeln('4. Delta ratio: ${dr.toStringAsFixed(2)} → ${dr < 0.4 ? 'associata acidosi a AG normale' : dr > 2 ? 'associata alcalosi metabolica' : dr < 1 ? 'possibile componente mista a AG normale' : 'acidosi a AG alto pura'}.');
        }
      }
    } else if (primary == 'alcalosi metabolica') {
      final exp = 0.7 * hco3 + 21;
      b.writeln('2. Compenso atteso: pCO2 ≈ ${exp.toStringAsFixed(0)} ± 2 mmHg.');
    } else if (primary.contains('respiratoria')) {
      final d = (pco2 - 40) / 10;
      final acute = primary.contains('acidosi') ? 24 + d : 24 + 2 * d;
      final chronic = primary.contains('acidosi') ? 24 + 3.5 * d : 24 + 5 * d;
      b.writeln('2. HCO3 atteso: acuto ≈ ${acute.toStringAsFixed(0)}, cronico ≈ ${chronic.toStringAsFixed(0)} mmol/l.');
    }
    final lat = _v('Lattati (mmol/l)');
    if (lat != null) b.writeln('• Lattati ${lat.toStringAsFixed(1)} mmol/l ${lat >= 2 ? '(aumentati)' : '(nella norma)'}.');
    b.writeln('\nStrumento didattico: verifica sempre con il quadro clinico.');
    setState(() => _ega = b.toString());
  }

  Future<void> _ecg() async {
    final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2400);
    if (x == null || !mounted) return;
    final codec = await ui.instantiateImageCodec(await File(x.path).readAsBytes(), targetWidth: 1800);
    final img = (await codec.getNextFrame()).image;
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    if (!mounted) return;
    final out = await withProgress(
        context,
        'Analizzo il tracciato…',
        () => AiQuick.ask(
            'Sei un cardiologo tutor. Guidi uno specializzando nella lettura sistematica di un ECG didattico, in italiano.',
            'Analizza questo ECG passo passo: ritmo, frequenza, asse, onda P e PR, QRS, ST e onda T, QT/QTc, conclusione. '
                'Per ogni passo spiega come lo hai valutato. Alla fine fai 2 domande di verifica. '
                'Se l\'immagine non è leggibile, dillo.',
            png: png));
    if (out != null && mounted) await showTextResult(context, title: 'Lettura guidata dell\'ECG', text: out, actions: const {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Tutor ECG ed EGA')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Solo per casi didattici: non inserire dati che identificano il paziente.', style: TextStyle(color: Color(0xFFB3261E))),
        const SizedBox(height: 12),
        FilledButton.icon(onPressed: _ecg, icon: const Icon(Icons.monitor_heart_outlined), label: const Text('Lettura guidata di un ECG (foto)')),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const EcgCaliper())),
          icon: const Icon(Icons.straighten),
          label: const Text('Calibro ECG: misura intervalli e frequenza'),
        ),
        const Divider(height: 32),
        const Text('Emogasanalisi', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
        Wrap(spacing: 8, children: [
          for (final e in _c.entries)
            SizedBox(width: 150, child: TextField(controller: e.value, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: e.key))),
        ]),
        const SizedBox(height: 10),
        FilledButton(onPressed: _analyze, child: const Text('Interpreta passo passo')),
        if (_ega.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: SelectableText(_ega, style: const TextStyle(fontSize: 16, height: 1.45))),
      ]),
    );
  }
}

// 82. Calibro ECG

class EcgCaliper extends StatefulWidget {
  const EcgCaliper({super.key});
  @override
  State<EcgCaliper> createState() => _EcgCaliperState();
}

class _EcgCaliperState extends State<EcgCaliper> {
  String? _file;
  double? _pxPerBig; // pixel per quadrato grande (5 mm = 200 ms a 25 mm/s)
  final List<double> _cal = [];
  double _a = 0.3, _b = 0.5; // posizione dei due cursori (0..1 della larghezza)
  double _speed = 25;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Calibro ECG'), actions: [
        DropdownButton<double>(
          value: _speed,
          underline: const SizedBox(),
          items: const [DropdownMenuItem(value: 25, child: Text('25 mm/s')), DropdownMenuItem(value: 50, child: Text('50 mm/s'))],
          onChanged: (v) => setState(() => _speed = v ?? 25),
        ),
        IconButton(
          icon: const Icon(Icons.photo_library_outlined),
          onPressed: () async {
            final x = await ImagePicker().pickImage(source: ImageSource.gallery);
            if (x != null) setState(() {
              _file = x.path;
              _pxPerBig = null;
              _cal.clear();
            });
          },
        ),
      ]),
      body: _file == null
          ? const Center(child: Text('Scegli la foto di un tracciato (in alto a destra)'))
          : LayoutBuilder(builder: (_, c) {
              final w = c.maxWidth;
              final msPerBig = 5 / _speed * 1000;
              final dist = (_b - _a).abs() * w;
              final ms = _pxPerBig == null ? null : dist / _pxPerBig! * msPerBig;
              return Column(children: [
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(
                    _pxPerBig == null
                        ? 'Calibrazione: tocca l\'inizio e la fine di UN quadrato grande (5 mm)'
                        : 'Intervallo: ${ms!.toStringAsFixed(0)} ms · frequenza se R-R: ${(60000 / ms).toStringAsFixed(0)} bpm',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                Expanded(
                  child: GestureDetector(
                    onTapUp: (d) {
                      if (_pxPerBig != null) return;
                      _cal.add(d.localPosition.dx);
                      if (_cal.length == 2) setState(() => _pxPerBig = (_cal[1] - _cal[0]).abs());
                      setState(() {});
                    },
                    onHorizontalDragUpdate: (d) {
                      if (_pxPerBig == null) return;
                      final x = (d.localPosition.dx / w).clamp(0.0, 1.0);
                      setState(() => ((x - _a).abs() < (x - _b).abs()) ? _a = x : _b = x);
                    },
                    child: Stack(children: [
                      Positioned.fill(child: InteractiveViewer(panEnabled: false, scaleEnabled: false, child: imageFile(File(_file!), fit: BoxFit.contain))),
                      for (final x in _cal) Positioned(left: x - 1, top: 0, bottom: 0, child: Container(width: 2, color: Colors.blue)),
                      if (_pxPerBig != null) ...[
                        Positioned(left: _a * w - 1.5, top: 0, bottom: 0, child: Container(width: 3, color: const Color(0xFFC62828))),
                        Positioned(left: _b * w - 1.5, top: 0, bottom: 0, child: Container(width: 3, color: const Color(0xFFC62828))),
                      ],
                    ]),
                  ),
                ),
                if (_pxPerBig != null)
                  TextButton(onPressed: () => setState(() {
                        _pxPerBig = null;
                        _cal.clear();
                      }), child: const Text('Ricalibra')),
              ]);
            }),
    );
  }
}

// =============================================================================
// 44 e 45. Statistiche di studio e modalità concentrazione

class StudyStats {
  static int? _start;
  static String _nb = '';

  static void start(String nbId) {
    _start = DateTime.now().millisecondsSinceEpoch;
    _nb = nbId;
  }

  static Future<void> stop() async {
    final s = _start;
    if (s == null) return;
    _start = null;
    final mins = (DateTime.now().millisecondsSinceEpoch - s) / 60000;
    if (mins < 0.5) return;
    final st = await Storage.instance.loadSettings();
    final days = Map<String, dynamic>.from((st['studyDays'] as Map?) ?? {});
    final nbs = Map<String, dynamic>.from((st['studyNb'] as Map?) ?? {});
    final d = DateTime.now();
    final key = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    days[key] = ((days[key] as num?) ?? 0) + mins;
    nbs[_nb] = ((nbs[_nb] as num?) ?? 0) + mins;
    await Storage.instance.saveSettings({'studyDays': days, 'studyNb': nbs});
  }

  static Future<void> screen(BuildContext context) async {
    final st = await Storage.instance.loadSettings();
    final days = Map<String, dynamic>.from((st['studyDays'] as Map?) ?? {});
    final nbs = Map<String, dynamic>.from((st['studyNb'] as Map?) ?? {});
    final metas = {for (final m in await Storage.instance.list()) m.id: m.title};
    String k(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final now = DateTime.now();
    var streak = 0;
    for (var i = 0; i < 365; i++) {
      final v = (days[k(now.subtract(Duration(days: i)))] as num?) ?? 0;
      if (v >= 5) {
        streak++;
      } else if (i > 0) {
        break;
      }
    }
    final week = [for (var i = 6; i >= 0; i--) now.subtract(Duration(days: i))];
    final top = nbs.entries.toList()..sort((a, b) => (b.value as num).compareTo(a.value as num));
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (ctx) {
        final th = Theme.of(ctx);
        final maxV = week.map((d) => ((days[k(d)] as num?) ?? 0).toDouble()).fold(30.0, math.max);
        return Scaffold(
          appBar: AppBar(title: const Text('Statistiche di studio')),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            Text('🔥 $streak giorni di fila', style: th.textTheme.headlineSmall),
            const Text('Conta un giorno se studi almeno 5 minuti in un quaderno.'),
            const SizedBox(height: 16),
            SizedBox(
              height: 160,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final d in week)
                  Expanded(
                    child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                      Text('${((days[k(d)] as num?) ?? 0).round()}′', style: const TextStyle(fontSize: 11)),
                      Container(
                        margin: const EdgeInsets.symmetric(horizontal: 6),
                        height: 120 * (((days[k(d)] as num?) ?? 0) / maxV).clamp(0.02, 1.0),
                        decoration: BoxDecoration(color: th.colorScheme.primary, borderRadius: BorderRadius.circular(4)),
                      ),
                      Text(const ['lun', 'mar', 'mer', 'gio', 'ven', 'sab', 'dom'][d.weekday - 1], style: const TextStyle(fontSize: 12)),
                    ]),
                  ),
              ]),
            ),
            const SizedBox(height: 20),
            Text('Dove hai studiato di più', style: th.textTheme.titleMedium),
            for (final e in top.take(8))
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(metas[e.key] ?? 'File eliminato'),
                trailing: Text('${((e.value as num) / 60).toStringAsFixed(1)} h'),
              ),
          ]),
        );
      },
    ));
  }
}

class Pomodoro extends StatefulWidget {
  const Pomodoro({super.key, required this.onClose});
  final VoidCallback onClose;
  @override
  State<Pomodoro> createState() => _PomodoroState();
}

class _PomodoroState extends State<Pomodoro> {
  bool _work = true;
  int _left = 25 * 60;
  int _done = 0;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _left--;
        if (_left <= 0) {
          if (_work) _done++;
          _work = !_work;
          _left = (_work ? 25 : (_done % 4 == 0 ? 15 : 5)) * 60;
          ReadAloud.speak(_work ? 'Si riparte' : 'Pausa');
        }
      });
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: _work ? const Color(0xE61B2A4A) : const Color(0xE61D6F42),
      borderRadius: BorderRadius.circular(24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('${_work ? 'Studio' : 'Pausa'} ${_left ~/ 60}:${(_left % 60).toString().padLeft(2, '0')}  · $_done 🍅',
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          IconButton(onPressed: widget.onClose, icon: const Icon(Icons.close, color: Colors.white70, size: 18)),
        ]),
      ),
    );
  }
}

// =============================================================================
// 46. Ascolto in sottofondo di un quaderno

class ListenSheet {
  static Future<void> show(BuildContext context, Notebook nb, Future<String> Function(int page) textOf, {int start = 0}) async {
    await showModalBottomSheet(
      context: context,
      isDismissible: false,
      builder: (ctx) => _Listen(nb: nb, textOf: textOf, start: start),
    );
  }
}

class _Listen extends StatefulWidget {
  const _Listen({required this.nb, required this.textOf, required this.start});
  final Notebook nb;
  final Future<String> Function(int page) textOf;
  final int start;
  @override
  State<_Listen> createState() => _ListenState();
}

class _ListenState extends State<_Listen> {
  late int _p = widget.start;
  bool _playing = false;
  String _lang = 'it-IT';

  Future<void> _play() async {
    setState(() => _playing = true);
    while (_playing && _p < widget.nb.pages.length && mounted) {
      final t = await widget.textOf(_p);
      if (t.trim().isNotEmpty) {
        await ReadAloud.speak(t, lang: _lang);
        while (ReadAloud.speaking && _playing && mounted) {
          await Future.delayed(const Duration(milliseconds: 300));
        }
      }
      if (!_playing || !mounted) break;
      setState(() => _p++);
    }
    if (mounted) setState(() => _playing = false);
  }

  @override
  void dispose() {
    ReadAloud.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('Ascolto · pagina ${math.min(_p + 1, widget.nb.pages.length)} di ${widget.nb.pages.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text('Puoi spegnere lo schermo: la lettura continua con le cuffie.', style: TextStyle(fontSize: 12)),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [ButtonSegment(value: 'it-IT', label: Text('Italiano')), ButtonSegment(value: 'de-DE', label: Text('Tedesco')), ButtonSegment(value: 'en-US', label: Text('Inglese'))],
            selected: {_lang},
            onSelectionChanged: (v) => setState(() => _lang = v.first),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(iconSize: 36, onPressed: _p > 0 ? () => setState(() => _p--) : null, icon: const Icon(Icons.skip_previous)),
            IconButton(
              iconSize: 52,
              onPressed: () {
                if (_playing) {
                  _playing = false;
                  ReadAloud.stop();
                  setState(() {});
                } else {
                  _play();
                }
              },
              icon: Icon(_playing ? Icons.pause_circle : Icons.play_circle),
            ),
            IconButton(
                iconSize: 36,
                onPressed: () {
                  ReadAloud.stop();
                  setState(() => _p = math.min(_p + 1, widget.nb.pages.length - 1));
                },
                icon: const Icon(Icons.skip_next)),
          ]),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Chiudi')),
        ]),
      ),
    );
  }
}

// =============================================================================
// 48. Checklist operative

class Checklist {
  Checklist(this.title, this.items, {this.done = const {}});
  String title;
  List<String> items;
  Set<int> done;
  Map<String, dynamic> toJson() => {'t': title, 'i': items};
  factory Checklist.fromJson(Map j) => Checklist('${j['t']}', ((j['i'] as List?) ?? []).map((e) => '$e').toList(), done: {});

  static final defaults = [
    Checklist('WHO – Sicurezza in sala operatoria (Sign in)', [
      'Identità, sito, procedura e consenso confermati dal paziente',
      'Sito chirurgico marcato',
      'Controllo apparecchio e farmaci di anestesia completato',
      'Pulsossimetro posizionato e funzionante',
      'Allergie note?',
      'Via aerea difficile o rischio di aspirazione? Presidi e aiuto disponibili',
      'Rischio di perdita ematica > 500 ml (7 ml/kg nei bambini)? Accessi e sangue pianificati',
    ]),
    Checklist('WHO – Time out', [
      'Tutti i membri dell\'équipe si sono presentati con nome e ruolo',
      'Conferma di paziente, sito e procedura',
      'Profilassi antibiotica eseguita negli ultimi 60 minuti?',
      'Chirurgo: passaggi critici, durata, perdite ematiche previste',
      'Anestesista: criticità specifiche del paziente',
      'Infermieri: sterilità confermata, problemi con lo strumentario',
      'Immagini essenziali visualizzate',
    ]),
    Checklist('WHO – Sign out', [
      'Nome della procedura registrato',
      'Conta di strumenti, garze e aghi corretta',
      'Campioni etichettati correttamente',
      'Problemi con lo strumentario da segnalare',
      'Punti chiave per il risveglio e la gestione postoperatoria condivisi',
    ]),
    Checklist('Controllo dell\'apparecchio di anestesia', [
      'Alimentazione elettrica e batteria',
      'Gas medicali collegati, pressioni corrette, bombola di riserva O2',
      'Aspirazione funzionante',
      'Vaporizzatori pieni e montati correttamente',
      'Test di tenuta del circuito e calce sodata',
      'Ventilatore: test automatico superato',
      'Pallone autoespansibile disponibile',
      'Monitoraggio: ECG, SpO2, NIBP, capnografia, gas',
      'Presidi vie aeree e piano B pronti',
      'Farmaci d\'emergenza disponibili',
    ]),
    Checklist('Induzione in sequenza rapida', [
      'Valutazione delle vie aeree e piano A/B/C/D condiviso',
      'Aspiratore acceso a portata di mano',
      'Accesso venoso funzionante',
      'Monitoraggio completo con capnografia',
      'Preossigenazione (EtO2 > 85–90%) / ossigenazione apnoica',
      'Farmaci preparati ed etichettati, dosi controllate',
      'Videolaringoscopio, bougie, tubi di più misure, presidio sovraglottico',
      'Ruoli assegnati, aiuto chiamato se necessario',
      'Posizionamento ottimale del paziente',
      'Piano per il fallimento dell\'intubazione esplicitato',
    ]),
    Checklist('Trasferimento intraospedaliero', [
      'Reparto di destinazione avvisato e pronto',
      'Monitor da trasporto carico e allarmi impostati',
      'Ossigeno sufficiente per la durata stimata + 30 minuti',
      'Ventilatore da trasporto controllato',
      'Accessi e drenaggi fissati',
      'Pompe infusionali cariche, infusioni sufficienti',
      'Farmaci d\'emergenza e pallone autoespansibile',
      'Documentazione e consegna pronte',
    ]),
    // Algoritmi d'emergenza (sintesi didattica: segui sempre il protocollo del tuo ospedale)
    Checklist('Emergenza – Intubazione difficile imprevista (DAS)', [
      'Chiama aiuto subito; dichiara "intubazione difficile"',
      'Piano A: max 3 tentativi (+1 di un esperto), ottimizza posizione, videolaringoscopio, bougie, BURP',
      'Mantieni ossigenazione tra i tentativi (maschera, ossigenazione apnoica)',
      'Piano B: presidio sovraglottico di 2ª generazione (max 3 tentativi)',
      'Se ventili: fermati e pensa – svegliare, intubare dal presidio con fibroscopio, tracheotomia/cricotiroidotomia?',
      'Piano C: ventilazione in maschera a 2 operatori con cannula; considera sugammadex se rocuronio',
      'CICO (non intubo, non ossigeno): dichiara CICO',
      'Piano D: cricotiroidotomia con bisturi (bisturi n.10, bougie, tubo 6.0)',
      'Dopo: documenta, informa il paziente, segnala come vie aeree difficili',
    ]),
    Checklist('Emergenza – Anafilassi perioperatoria', [
      'Chiama aiuto, sospendi i possibili trigger (antibiotico, curaro, clorexidina, lattice)',
      'ABC: O2 100%, assicura le vie aeree, solleva le gambe',
      'Adrenalina IV a boli titolati (adulto 50 µg, ripetibili) o 0,5 mg IM se senza accesso',
      'Cristalloidi rapidi (20 ml/kg), considera vasopressori/infusione di adrenalina se refrattaria',
      'Se arresto: RCP e adrenalina da protocollo ALS',
      'Terapia di seconda linea dopo la stabilizzazione (antistaminico, corticosteroide)',
      'Triptasi: subito, a 1–2 ore e dopo 24 ore',
      'Documenta e invia a consulenza allergologica',
    ]),
    Checklist('Emergenza – Ipertermia maligna', [
      'Riconosci: EtCO2 che sale senza causa, tachicardia, rigidità, acidosi, febbre tardiva',
      'Chiama aiuto, sospendi gli alogenati e la succinilcolina',
      'Iperventila con O2 100% a flussi alti; filtri a carbone se disponibili',
      'Passa a TIVA, termina o accorcia la chirurgia',
      'Dantrolene 2,5 mg/kg IV, ripeti fino a risposta (anche oltre 10 mg/kg se serve)',
      'Raffredda attivamente; tratta iperkaliemia, acidosi e aritmie',
      'Monitora diuresi, CK, mioglobina, emogas',
      'Ricovero in terapia intensiva; informa il paziente e la famiglia (test genetico)',
    ]),
    Checklist('Emergenza – Tossicità da anestetici locali (LAST)', [
      'Interrompi l\'iniezione, chiama aiuto',
      'Vie aeree e O2 100%, evita ipossia e acidosi',
      'Convulsioni: benzodiazepine (evita il propofol a dosi alte se instabile)',
      'Emulsione lipidica 20%: bolo 1,5 ml/kg in 2–3 min (peso ideale), poi infusione 0,25 ml/kg/min',
      'Se instabile: ripeti il bolo e aumenta l\'infusione secondo protocollo (dose max ~12 ml/kg)',
      'Arresto: RCP prolungata, adrenalina a dosi ridotte (≤1 µg/kg), evita vasopressina e lidocaina',
      'Considera circolazione extracorporea se refrattario',
      'Monitora per almeno 4–6 ore dopo',
    ]),
  ];

  /// Gli algoritmi d'emergenza arrivano anche a chi ha già le sue checklist.
  /// Una volta sola: se poi le elimini non ritornano.
  static Future<List<Checklist>> _withEmergency(List<Checklist> l) async {
    final st = await Storage.instance.loadSettings();
    if (st['emergencyAdded'] == true) return l;
    final have = l.map((c) => c.title).toSet();
    final out = [...l, ...defaults.where((d) => d.title.startsWith('Emergenza –') && !have.contains(d.title)).map((c) => Checklist(c.title, List.of(c.items)))];
    await save(out);
    await Storage.instance.saveSettings({'emergencyAdded': true});
    return out;
  }

  static Future<List<Checklist>> load() async {
    final s = SyncService.instance;
    if (s.signedIn) {
      try {
        final d = await s.userMeta('checklist').get();
        final l = (d.data()?['l'] as List?)?.map((e) => Checklist.fromJson(e as Map)).toList();
        if (l != null && l.isNotEmpty) return await _withEmergency(l);
      } catch (_) {}
    }
    final st = await Storage.instance.loadSettings();
    final l = ((st['checklists'] as List?) ?? []).map((e) => Checklist.fromJson(e as Map)).toList();
    return l.isEmpty ? defaults.map((c) => Checklist(c.title, List.of(c.items))).toList() : await _withEmergency(l);
  }

  static Future<void> save(List<Checklist> l) async {
    final j = l.map((c) => c.toJson()).toList();
    await Storage.instance.saveSettings({'checklists': j});
    final s = SyncService.instance;
    if (s.signedIn) {
      try {
        await s.userMeta('checklist').set({'l': j});
      } catch (_) {}
    }
  }
}

class ChecklistScreen extends StatefulWidget {
  const ChecklistScreen({super.key});
  @override
  State<ChecklistScreen> createState() => _ChecklistScreenState();
}

class _ChecklistScreenState extends State<ChecklistScreen> {
  List<Checklist> _l = [];

  @override
  void initState() {
    super.initState();
    Checklist.load().then((l) => mounted ? setState(() => _l = l) : null);
  }

  Future<void> _edit([Checklist? c]) async {
    final t = await _askText(context, c == null ? 'Nuova checklist' : 'Modifica checklist',
        hint: 'Prima riga: titolo. Poi una voce per riga.', initial: c == null ? '' : '${c.title}\n${c.items.join('\n')}', lines: 8);
    if (t == null) return;
    final lines = t.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (lines.length < 2) return;
    setState(() {
      if (c == null) {
        _l.add(Checklist(lines.first, lines.sublist(1)));
      } else {
        c.title = lines.first;
        c.items = lines.sublist(1);
      }
    });
    await Checklist.save(_l);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Checklist')),
      floatingActionButton: FloatingActionButton(onPressed: _edit, child: const Icon(Icons.add)),
      body: ListView(children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Text('Modelli generici: adattali ai protocolli del tuo ospedale (tieni premuto per modificare). Nessun dato del paziente.', style: TextStyle(fontSize: 12)),
        ),
        for (final c in _l)
          ListTile(
            leading: const Icon(Icons.checklist_rtl),
            title: Text(c.title),
            subtitle: Text('${c.items.length} voci'),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => _RunChecklist(c: c))),
            onLongPress: () => _edit(c),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                setState(() => _l.remove(c));
                await Checklist.save(_l);
              },
            ),
          ),
      ]),
    );
  }
}

class _RunChecklist extends StatefulWidget {
  const _RunChecklist({required this.c});
  final Checklist c;
  @override
  State<_RunChecklist> createState() => _RunChecklistState();
}

class _RunChecklistState extends State<_RunChecklist> {
  final Set<int> _done = {};
  @override
  Widget build(BuildContext context) {
    final all = _done.length == widget.c.items.length;
    return Scaffold(
      appBar: AppBar(title: Text(widget.c.title), actions: [TextButton(onPressed: () => setState(_done.clear), child: const Text('Azzera'))]),
      body: ListView(children: [
        for (var i = 0; i < widget.c.items.length; i++)
          CheckboxListTile(
            value: _done.contains(i),
            title: Text(widget.c.items[i], style: const TextStyle(fontSize: 17)),
            onChanged: (v) => setState(() => v == true ? _done.add(i) : _done.remove(i)),
          ),
        if (all)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text('✅ Completata alle ${TimeOfDay.now().format(context)}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Color(0xFF1D6F42))),
          ),
      ]),
    );
  }
}

// =============================================================================
// 49, 26, 80. Modelli Word (SBAR, lettere in tedesco, giro visite, consegne)

class WordTemplates {
  static const names = {
    'sbar': 'Consegna SBAR',
    'giro': 'Giro visite (scheda vuota)',
    'consegne': 'Consegne di reparto (scheda vuota)',
    'aek': 'Lettera all\'Ärztekammer (tedesco)',
    'ma35': 'Lettera alla MA 35 (tedesco)',
    'vers': 'Lettera all\'assicurazione (tedesco)',
    'arbeit': 'Lettera al datore di lavoro (tedesco)',
    'vermieter': 'Lettera al padrone di casa (tedesco)',
  };

  static List<Map<String, dynamic>> ops(String id) {
    Map<String, dynamic> h(String t, [int level = 2]) => {'insert': '$t\n', 'attributes': {'header': level}};
    Map<String, dynamic> p(String t) => {'insert': '$t\n'};
    Map<String, dynamic> b(String t) => {'insert': t, 'attributes': {'bold': true}};
    final d = DateTime.now();
    final date = '${d.day}.${d.month}.${d.year}';
    switch (id) {
      case 'sbar':
        return [
          h('Consegna SBAR', 1),
          h('S – Situazione'),
          p('Chi sono, chi è il paziente (senza dati identificativi qui se condiviso), qual è il problema adesso:'),
          p(''),
          h('B – Background'),
          p('Motivo del ricovero / intervento, storia rilevante, terapie, allergie:'),
          p(''),
          h('A – Assessment'),
          p('Parametri vitali, esame obiettivo, valutazione: cosa penso stia succedendo:'),
          p(''),
          h('R – Raccomandazione'),
          p('Cosa chiedo / cosa serve, entro quando, cosa controllare:'),
          p(''),
        ];
      case 'giro':
        return [
          h('Giro visite · $date', 1),
          for (final s in ['Letto / iniziali', 'Problema attivo', 'Parametri e bilancio', 'Esami da vedere', 'Terapia da modificare', 'Da fare oggi']) ...[
            b('$s: '),
            p(''),
          ],
          p('————————————————'),
        ];
      case 'consegne':
        return [
          h('Consegne · $date', 1),
          for (final s in ['Pazienti critici', 'In attesa di esami/consulenze', 'Terapie in corso da controllare', 'Problemi aperti', 'Da comunicare al turno successivo']) ...[
            h(s, 3),
            p('• '),
          ],
        ];
      default:
        final to = switch (id) {
          'aek' => 'Ärztekammer für Wien\nWeihburggasse 10–12\n1010 Wien',
          'ma35' => 'Magistratsabteilung 35\nEinwanderung und Staatsbürgerschaft\nDresdner Straße 93\n1200 Wien',
          'vers' => '[Name der Versicherung]\n[Adresse]',
          'arbeit' => '[Krankenhaus / Abteilung]\n[Adresse]',
          _ => '[Name des Vermieters]\n[Adresse]',
        };
        final subj = switch (id) {
          'aek' => 'Betreff: [z. B. Eintragung in die Ärzteliste / Nachreichung von Unterlagen]',
          'ma35' => 'Betreff: [z. B. Antrag auf Anmeldebescheinigung – Aktenzahl …]',
          'vers' => 'Betreff: [z. B. Versicherungsnummer … – Anfrage]',
          'arbeit' => 'Betreff: [z. B. Urlaubsantrag / Bestätigung]',
          _ => 'Betreff: [z. B. Mietvertrag / Mangel in der Wohnung]',
        };
        return [
          p('[Vorname Nachname]\n[Straße Hausnummer/Tür]\n[PLZ] Wien\n[E-Mail] · [Telefon]'),
          p(''),
          p(to),
          p(''),
          {'insert': 'Wien, $date\n', 'attributes': {'align': 'right'}},
          p(''),
          b(subj),
          p(''),
          p(''),
          p('Sehr geehrte Damen und Herren,'),
          p(''),
          p('[Text: Anliegen kurz und klar beschreiben. Tipp: mit dem KI-Assistenten (Revisione → Assistente) „formell auf Deutsch umschreiben“.]'),
          p(''),
          p('Für Rückfragen stehe ich Ihnen gerne zur Verfügung.'),
          p(''),
          p('Mit freundlichen Grüßen'),
          p(''),
          p('[Vorname Nachname]'),
          p(''),
          p('Beilagen: [Liste der Unterlagen]'),
        ];
    }
  }

  static Future<String?> create(BuildContext context, String id) async {
    final nb = await Storage.instance.createDoc(names[id]!, ops(id));
    return nb.id;
  }
}

// =============================================================================
// 24. Assistente di scrittura (Word)

class WritingAssist {
  static const actions = {
    'grammar_it': 'Correggi grammatica e ortografia (italiano)',
    'grammar_en': 'Correggi in inglese americano (medical English)',
    'grammar_de': 'Correggi in tedesco',
    'formal': 'Riscrivi in tono formale',
    'formal_de': 'Riscrivi formale in tedesco (lettera)',
    'short': 'Accorcia',
    'expand': 'Sviluppa e chiarisci',
    'simple': 'Rendi più semplice e chiaro',
    'tr_en': 'Traduci in inglese',
    'tr_de': 'Traduci in tedesco',
    'tr_it': 'Traduci in italiano',
  };

  static String prompt(String a) => switch (a) {
        'grammar_it' => 'Correggi grammatica, ortografia e punteggiatura del testo italiano. Non cambiare il contenuto né lo stile.',
        'grammar_en' => 'Correct grammar, spelling and style in American English, as in a medical journal. Keep the meaning.',
        'grammar_de' => 'Korrigiere Grammatik und Rechtschreibung auf Deutsch (österreichische Schreibweise ist ok). Inhalt nicht ändern.',
        'formal' => 'Riscrivi il testo in un registro formale e professionale, nella stessa lingua.',
        'formal_de' => 'Schreibe den Text als formellen deutschen Brieftext (Sie-Form, höflich, klar). Wenn der Text italienisch ist, übersetze ihn.',
        'short' => 'Accorcia il testo di circa la metà mantenendo le informazioni essenziali, nella stessa lingua.',
        'expand' => 'Sviluppa il testo rendendolo più chiaro e completo, senza inventare fatti, nella stessa lingua.',
        'simple' => 'Riscrivi il testo in modo più semplice e chiaro, frasi brevi, nella stessa lingua.',
        'tr_en' => 'Translate into natural American English.',
        'tr_de' => 'Übersetze ins Deutsche (natürlich, korrekt).',
        _ => 'Traduci in italiano in modo naturale.',
      };

  static Future<String?> run(BuildContext context, String text) async {
    final a = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Assistente di scrittura', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final e in actions.entries) ListTile(leading: const Icon(Icons.auto_fix_high), title: Text(e.value), onTap: () => Navigator.pop(ctx, e.key)),
        ]),
      ),
    );
    if (a == null || !context.mounted) return null;
    final out = await withProgress(context, 'Scrivo…', () => AiQuick.ask('${prompt(a)} Rispondi solo con il testo risultante, senza commenti.', text));
    if (out == null || !context.mounted) return null;
    final res = await showTextResult(context, title: actions[a]!, text: out, actions: {'replace': 'Sostituisci il testo selezionato'});
    return res?.$1 == 'replace' ? res!.$2 : null;
  }
}

// =============================================================================
// 50. Glossario medico italiano – tedesco – inglese

class GlossEntry {
  GlossEntry(this.it, this.de, this.en, {this.note = '', this.cat = ''});
  String it, de, en, note, cat;
  Map<String, dynamic> toJson() => {'it': it, 'de': de, 'en': en, 'n': note, 'c': cat};
  factory GlossEntry.fromJson(Map j) => GlossEntry('${j['it'] ?? ''}', '${j['de'] ?? ''}', '${j['en'] ?? ''}', note: '${j['n'] ?? ''}', cat: '${j['c'] ?? ''}');
}

class Glossary {
  static final List<GlossEntry> base = [
    for (final r in const [
      ['Anestesia generale', 'die Allgemeinanästhesie / Narkose', 'general anesthesia', 'Anestesia'],
      ['Sala operatoria', 'der Operationssaal (OP)', 'operating room (OR)', 'Reparto'],
      ['Sala risveglio', 'der Aufwachraum (AWR)', 'recovery room / PACU', 'Reparto'],
      ['Terapia intensiva', 'die Intensivstation (ICU/ITS)', 'intensive care unit (ICU)', 'Reparto'],
      ['Pronto soccorso', 'die Notaufnahme', 'emergency department (ED)', 'Reparto'],
      ['Digiuno preoperatorio', 'die Nüchternheit', 'preoperative fasting (NPO)', 'Anestesia'],
      ['Intubazione', 'die Intubation', 'intubation', 'Vie aeree'],
      ['Via aerea difficile', 'der schwierige Atemweg', 'difficult airway', 'Vie aeree'],
      ['Videolaringoscopio', 'das Videolaryngoskop', 'video laryngoscope', 'Vie aeree'],
      ['Maschera laringea', 'die Larynxmaske', 'laryngeal mask airway (LMA)', 'Vie aeree'],
      ['Preossigenazione', 'die Präoxygenierung', 'preoxygenation', 'Vie aeree'],
      ['Ventilazione meccanica', 'die maschinelle Beatmung', 'mechanical ventilation', 'Respiratorio'],
      ['Estubazione', 'die Extubation', 'extubation', 'Vie aeree'],
      ['Catetere venoso centrale', 'der zentrale Venenkatheter (ZVK)', 'central venous catheter (CVC)', 'Accessi'],
      ['Catetere arterioso', 'der arterielle Katheter / die Arterie', 'arterial line', 'Accessi'],
      ['Accesso venoso periferico', 'der periphere Venenzugang / Venflon', 'peripheral IV line', 'Accessi'],
      ['Anestesia spinale', 'die Spinalanästhesie', 'spinal anesthesia', 'Locoregionale'],
      ['Anestesia epidurale', 'die Periduralanästhesie (PDA)', 'epidural anesthesia', 'Locoregionale'],
      ['Blocco nervoso periferico', 'die periphere Nervenblockade', 'peripheral nerve block', 'Locoregionale'],
      ['Emogasanalisi', 'die Blutgasanalyse (BGA)', 'arterial blood gas (ABG)', 'Esami'],
      ['Emocromo', 'das Blutbild', 'complete blood count (CBC)', 'Esami'],
      ['Coagulazione', 'die Gerinnung', 'coagulation', 'Esami'],
      ['Elettrocardiogramma', 'das EKG', 'electrocardiogram (ECG)', 'Esami'],
      ['Pressione arteriosa', 'der Blutdruck (RR)', 'blood pressure (BP)', 'Parametri'],
      ['Frequenza cardiaca', 'die Herzfrequenz (HF)', 'heart rate (HR)', 'Parametri'],
      ['Saturazione', 'die Sauerstoffsättigung (SpO₂)', 'oxygen saturation', 'Parametri'],
      ['Temperatura', 'die Temperatur', 'temperature', 'Parametri'],
      ['Diuresi', 'die Diurese / Harnausscheidung', 'urine output', 'Parametri'],
      ['Ipotensione', 'die Hypotonie', 'hypotension', 'Clinica'],
      ['Shock', 'der Schock', 'shock', 'Clinica'],
      ['Arresto cardiaco', 'der Herzstillstand', 'cardiac arrest', 'Emergenza'],
      ['Rianimazione cardiopolmonare', 'die Reanimation (CPR)', 'cardiopulmonary resuscitation', 'Emergenza'],
      ['Defibrillatore', 'der Defibrillator', 'defibrillator', 'Emergenza'],
      ['Anafilassi', 'die Anaphylaxie', 'anaphylaxis', 'Emergenza'],
      ['Ipertermia maligna', 'die maligne Hyperthermie', 'malignant hyperthermia', 'Emergenza'],
      ['Nausea e vomito postoperatori', 'postoperative Übelkeit und Erbrechen (PONV)', 'postoperative nausea and vomiting', 'Anestesia'],
      ['Dolore', 'der Schmerz', 'pain', 'Clinica'],
      ['Allergie', 'die Allergien', 'allergies', 'Anamnesi'],
      ['Anamnesi', 'die Anamnese', 'medical history', 'Anamnesi'],
      ['Patologie pregresse', 'die Vorerkrankungen', 'past medical history', 'Anamnesi'],
      ['Terapia domiciliare', 'die Dauermedikation', 'home medications', 'Anamnesi'],
      ['Anticoagulanti', 'die Antikoagulantien / Blutverdünner', 'anticoagulants', 'Farmaci'],
      ['Consenso informato', 'die Einverständniserklärung / Aufklärung', 'informed consent', 'Burocrazia'],
      ['Turno di notte', 'der Nachtdienst', 'night shift', 'Lavoro'],
      ['Guardia / reperibilità', 'die Rufbereitschaft', 'on-call', 'Lavoro'],
      ['Consegna', 'die Übergabe', 'handover', 'Lavoro'],
      ['Primario', 'der Primar / Primarius', 'head of department', 'Lavoro'],
      ['Specializzando', 'der Assistenzarzt / Facharzt in Ausbildung', 'resident', 'Lavoro'],
      ['Strutturato', 'der Oberarzt / Facharzt', 'attending / consultant', 'Lavoro'],
      ['Ha dolore?', 'Haben Sie Schmerzen?', 'Are you in pain?', 'Frasi'],
      ['Respiri profondamente', 'Atmen Sie tief ein', 'Take a deep breath', 'Frasi'],
      ['Quando ha mangiato l\'ultima volta?', 'Wann haben Sie zuletzt gegessen?', 'When did you last eat?', 'Frasi'],
      ['È allergico a qualche farmaco?', 'Sind Sie gegen Medikamente allergisch?', 'Are you allergic to any medication?', 'Frasi'],
      ['Adesso si addormenta', 'Jetzt schlafen Sie ein', 'You will fall asleep now', 'Frasi'],
      ['Apra la bocca', 'Bitte machen Sie den Mund auf', 'Please open your mouth', 'Frasi'],
      ['Stringa la mia mano', 'Drücken Sie meine Hand', 'Squeeze my hand', 'Frasi'],
      ['L\'operazione è finita', 'Die Operation ist vorbei', 'The surgery is over', 'Frasi'],
    ])
      GlossEntry(r[0], r[1], r[2], cat: r[3]),
  ];

  static Future<List<GlossEntry>> load() async {
    final s = SyncService.instance;
    List<GlossEntry>? mine;
    if (s.signedIn) {
      try {
        final d = await s.userMeta('glossario').get();
        mine = (d.data()?['l'] as List?)?.map((e) => GlossEntry.fromJson(e as Map)).toList();
      } catch (_) {}
    }
    mine ??= (((await Storage.instance.loadSettings())['glossario'] as List?) ?? []).map((e) => GlossEntry.fromJson(e as Map)).toList();
    return mine.isEmpty ? List.of(base) : mine;
  }

  static Future<void> save(List<GlossEntry> l) async {
    final j = l.map((e) => e.toJson()).toList();
    await Storage.instance.saveSettings({'glossario': j});
    final s = SyncService.instance;
    if (s.signedIn) {
      try {
        await s.userMeta('glossario').set({'l': j});
      } catch (_) {}
    }
  }
}

class GlossaryScreen extends StatefulWidget {
  const GlossaryScreen({super.key});
  @override
  State<GlossaryScreen> createState() => _GlossaryScreenState();
}

class _GlossaryScreenState extends State<GlossaryScreen> {
  List<GlossEntry> _l = [];
  String _q = '', _cat = '';

  @override
  void initState() {
    super.initState();
    Glossary.load().then((l) => mounted ? setState(() => _l = l) : null);
  }

  Future<void> _add() async {
    final t = await _askText(context, 'Nuovo termine', hint: 'Scrivi il termine in una lingua: l\'AI completa le altre');
    if (t == null || t.trim().isEmpty || !mounted) return;
    final out = await withProgress(
        context,
        'Completo le traduzioni…',
        () => AiQuick.ask('Dizionario medico preciso. Rispondi solo in JSON.',
            'Termine: "$t". Dai {"it": "...", "de": "con articolo e abbreviazione usata in Austria se esiste", "en": "...", "nota": "breve uso clinico", "categoria": "..."}'));
    var e = GlossEntry(t.trim(), '', '');
    try {
      final j = jsonDecode(out!.substring(out.indexOf('{'), out.lastIndexOf('}') + 1)) as Map;
      e = GlossEntry('${j['it']}', '${j['de']}', '${j['en']}', note: '${j['nota'] ?? ''}', cat: '${j['categoria'] ?? ''}');
    } catch (_) {}
    setState(() => _l.insert(0, e));
    await Glossary.save(_l);
  }

  @override
  Widget build(BuildContext context) {
    final cats = {for (final e in _l) if (e.cat.isNotEmpty) e.cat}.toList()..sort();
    final shown = _l
        .where((e) => _cat.isEmpty || e.cat == _cat)
        .where((e) => _q.isEmpty || '${e.it} ${e.de} ${e.en}'.toLowerCase().contains(_q))
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Glossario medico IT · DE · EN')),
      floatingActionButton: FloatingActionButton(onPressed: _add, child: const Icon(Icons.add)),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Cerca in tre lingue', border: OutlineInputBorder()),
              onChanged: (v) => setState(() => _q = v.toLowerCase())),
        ),
        SizedBox(
          height: 46,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8), children: [
            Padding(padding: const EdgeInsets.all(4), child: ChoiceChip(label: const Text('Tutti'), selected: _cat.isEmpty, onSelected: (_) => setState(() => _cat = ''))),
            for (final c in cats) Padding(padding: const EdgeInsets.all(4), child: ChoiceChip(label: Text(c), selected: _cat == c, onSelected: (_) => setState(() => _cat = c))),
          ]),
        ),
        Expanded(
          child: ListView(children: [
            for (final e in shown)
              ListTile(
                title: Text(e.de, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('🇮🇹 ${e.it}\n🇬🇧 ${e.en}${e.note.isEmpty ? '' : '\n${e.note}'}'),
                isThreeLine: true,
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(icon: const Icon(Icons.volume_up_outlined), onPressed: () => ReadAloud.speak(e.de.replaceAll(RegExp(r'\(.*?\)'), ''), lang: 'de-DE')),
                  IconButton(
                    tooltip: 'Nel vocabolario',
                    icon: const Icon(Icons.style_outlined),
                    onPressed: () async {
                      final ok = await VocabStore.add(e.de, e.it, grammar: e.en);
                      if (context.mounted) _snack(context, ok ? 'Aggiunto al vocabolario' : 'Già presente');
                    },
                  ),
                ]),
              ),
          ]),
        ),
      ]),
    );
  }
}

// =============================================================================
// 51. Modalità interprete

class InterpreterScreen extends StatefulWidget {
  const InterpreterScreen({super.key});
  @override
  State<InterpreterScreen> createState() => _InterpreterScreenState();
}

class _InterpreterScreenState extends State<InterpreterScreen> {
  String _heard = '', _tr = '';
  bool _listening = false, _busy = false;
  bool _meSpeaking = true;

  Future<void> _listen(bool me) async {
    setState(() {
      _meSpeaking = me;
      _listening = true;
      _heard = '';
      _tr = '';
    });
    final ok = await Dictation.start((w, done) async {
      setState(() => _heard = w);
      if (done) {
        setState(() {
          _listening = false;
          _busy = true;
        });
        try {
          final out = await AiQuick.ask('Sei un interprete medico. Traduci fedelmente, in modo semplice e cortese. Rispondi solo con la traduzione.',
              me ? 'Traduci in tedesco (Sie-Form): $w' : 'Traduci in italiano: $w');
          setState(() => _tr = out);
          await ReadAloud.speak(out, lang: me ? 'de-DE' : 'it-IT');
        } catch (_) {
          setState(() => _tr = 'Traduzione non disponibile (serve internet e la chiave Gemini)');
        }
        if (mounted) setState(() => _busy = false);
      }
    }, locale: me ? 'it_IT' : 'de_AT');
    if (!ok && mounted) {
      setState(() => _listening = false);
      _snack(context, 'Riconoscimento vocale non disponibile su questo dispositivo');
    }
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Interprete IT ⇄ DE')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Per comunicazioni semplici. Non usarlo per il consenso informato o informazioni critiche: serve un interprete.',
              style: TextStyle(color: Color(0xFFB3261E), fontSize: 12)),
          const SizedBox(height: 12),
          if (_heard.isNotEmpty) Text(_heard, style: th.textTheme.titleMedium),
          const SizedBox(height: 12),
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Text(_tr, textAlign: TextAlign.center, style: th.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
              ),
            ),
          ),
          if (_tr.isNotEmpty)
            TextButton.icon(onPressed: () => ReadAloud.speak(_tr, lang: _meSpeaking ? 'de-DE' : 'it-IT'), icon: const Icon(Icons.replay), label: const Text('Ripeti ad alta voce')),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.all(18)),
                onPressed: _listening ? null : () => _listen(true),
                icon: const Icon(Icons.mic),
                label: const Text('Parlo io 🇮🇹'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.all(18), backgroundColor: const Color(0xFFC43E1C)),
                onPressed: _listening ? null : () => _listen(false),
                icon: const Icon(Icons.mic),
                label: const Text('Paziente 🇦🇹'),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

// =============================================================================
// 52. Turni dal PDF o dalla foto del piano turni

class ShiftImport {
  static Future<String?> run(BuildContext context) async {
    final name = await _askText(context, 'Il tuo nome nel piano turni', hint: 'es. Corica');
    if (name == null || name.trim().isEmpty || !context.mounted) return null;
    final x = await ImagePicker().pickImage(source: Platform.isAndroid ? ImageSource.camera : ImageSource.gallery, maxWidth: 2600);
    if (x == null || !context.mounted) return null;
    final codec = await ui.instantiateImageCodec(await File(x.path).readAsBytes(), targetWidth: 2000);
    final img = (await codec.getNextFrame()).image;
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    if (!context.mounted) return null;
    final out = await withProgress(
        context,
        'Leggo il piano turni…',
        () => AiQuick.ask('Leggi piani turni ospedalieri con precisione. Rispondi solo in JSON.',
            'Trova la riga di "${name.trim()}" e restituisci i suoi turni: [{"data": "AAAA-MM-GG", "turno": "testo come scritto (es. N, T, F, Nachtdienst)"}]. '
                'Se l\'anno non è indicato usa ${DateTime.now().year}.',
            png: png));
    if (out == null) return null;
    List items;
    try {
      items = jsonDecode(out.substring(out.indexOf('['), out.lastIndexOf(']') + 1)) as List;
    } catch (_) {
      if (context.mounted) _snack(context, 'Non sono riuscito a leggere i turni');
      return null;
    }
    final s = SheetData('Turni');
    const cols = ['Data', 'Giorno', 'Turno', 'Ore', 'Note'];
    for (var c = 0; c < cols.length; c++) {
      s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF1D6F42));
    }
    const days = ['Lunedì', 'Martedì', 'Mercoledì', 'Giovedì', 'Venerdì', 'Sabato', 'Domenica'];
    var r = 1;
    for (final e in items) {
      final d = DateTime.tryParse('${(e as Map)['data']}');
      if (d == null) continue;
      s.cells[cellName(0, r)] = Cell(raw: '=DATA(${d.year};${d.month};${d.day})', style: CellStyleData(fmt: 'date'));
      s.cells[cellName(1, r)] = Cell(raw: days[d.weekday - 1]);
      s.cells[cellName(2, r)] = Cell(raw: '${e['turno']}');
      r++;
    }
    s.colW.addAll({0: 110, 1: 110, 2: 160, 3: 70, 4: 220});
    s.freezeR = 1;
    final nb = await Storage.instance.createOffice('sheet', 'Turni da piano', Workbook([s]).toJson());
    if (Platform.isAndroid && context.mounted) {
      final cal = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('${r - 1} turni trovati'),
          content: const Text('Li aggiungo anche al calendario del telefono?'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('No')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Sì'))],
        ),
      );
      if (cal == true) {
        for (final e in items) {
          final d = DateTime.tryParse('${(e as Map)['data']}');
          if (d != null) await StudyReminder.addEvent('Turno: ${e['turno']}', d, d.add(const Duration(days: 1)), allDay: true);
        }
      }
    }
    return nb.id;
  }
}

// =============================================================================
// 53. Scadenze nelle note → promemoria

class Deadlines {
  static const _months = ['gennaio', 'febbraio', 'marzo', 'aprile', 'maggio', 'giugno', 'luglio', 'agosto', 'settembre', 'ottobre', 'novembre', 'dicembre'];
  static const _wd = ['lunedì', 'martedì', 'mercoledì', 'giovedì', 'venerdì', 'sabato', 'domenica'];

  static List<(String, DateTime)> find(String text) {
    final out = <(String, DateTime)>[];
    final now = DateTime.now();
    for (final line in text.split(RegExp(r'[\n.;]'))) {
      final l = line.toLowerCase();
      DateTime? d;
      final m1 = RegExp(r'\b(\d{1,2})[/.](\d{1,2})(?:[/.](\d{2,4}))?\b').firstMatch(l);
      final m2 = RegExp('\\b(\\d{1,2}) (${_months.join('|')})').firstMatch(l);
      final m3 = RegExp('entro (${_wd.map((w) => w.replaceAll('ì', '[iì]')).join('|')})').firstMatch(l);
      if (m1 != null) {
        var y = int.tryParse(m1.group(3) ?? '') ?? now.year;
        if (y < 100) y += 2000;
        final mo = int.parse(m1.group(2)!), da = int.parse(m1.group(1)!);
        if (mo >= 1 && mo <= 12 && da >= 1 && da <= 31) d = DateTime(y, mo, da, 9);
      } else if (m2 != null) {
        d = DateTime(now.year, _months.indexOf(m2.group(2)!) + 1, int.parse(m2.group(1)!), 9);
        if (d.isBefore(now)) d = DateTime(now.year + 1, d.month, d.day, 9);
      } else if (m3 != null) {
        final target = _wd.indexWhere((w) => m3.group(1)!.replaceAll('i', 'ì').startsWith(w.substring(0, 3))) + 1;
        var x = now.add(const Duration(days: 1));
        while (x.weekday != target) {
          x = x.add(const Duration(days: 1));
        }
        d = DateTime(x.year, x.month, x.day, 9);
      } else if (l.contains('domani')) {
        final x = now.add(const Duration(days: 1));
        d = DateTime(x.year, x.month, x.day, 9);
      }
      if (d != null && d.isAfter(now) && (l.contains('entro') || l.contains('scaden') || l.contains('consegn') || l.contains('ricord') || l.contains('domani') || m1 != null || m2 != null)) {
        out.add((line.trim(), d));
      }
    }
    return out;
  }

  static Future<void> scan(BuildContext context, String text) async {
    final found = find(text);
    if (found.isEmpty) {
      _snack(context, 'Nessuna scadenza trovata (es. "entro venerdì", "il 15/12", "3 gennaio")');
      return;
    }
    final sel = {for (var i = 0; i < found.length; i++) i};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Scadenze trovate'),
          content: SizedBox(
            width: 460,
            child: ListView(shrinkWrap: true, children: [
              for (var i = 0; i < found.length; i++)
                CheckboxListTile(
                  value: sel.contains(i),
                  title: Text(found[i].$1, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${found[i].$2.day}/${found[i].$2.month}/${found[i].$2.year} alle 9:00'),
                  onChanged: (v) => setS(() => v == true ? sel.add(i) : sel.remove(i)),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crea promemoria')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    var n = 0;
    for (final i in sel) {
      final f = found[i];
      if (await StudyReminder.once(f.$1.hashCode & 0x7fffffff, 'Scadenza', f.$1, f.$2)) n++;
      if (Platform.isAndroid) await StudyReminder.addEvent(f.$1, f.$2, f.$2.add(const Duration(hours: 1)));
    }
    if (context.mounted) _snack(context, n > 0 ? '$n promemoria creati' : 'Promemoria disponibili solo su Android');
  }
}

// =============================================================================
// 64. Ripasso settimanale dall'AI

class WeeklyReview {
  static Future<void> show(BuildContext context) async {
    final out = await withProgress(context, 'Preparo il riepilogo della settimana…', () async {
      final since = DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
      final b = StringBuffer();
      for (final m in await Storage.instance.list()) {
        if (m.updated < since || m.locked) continue;
        var t = '';
        if (m.isDoc) {
          t = (await Storage.instance.loadDoc(m.id)).map((op) => (op as Map)['insert']).whereType<String>().join();
        } else if (!m.isOffice) {
          t = (await SearchIndex.texts(m.id)).values.join('\n');
        }
        b.writeln('### ${m.title}\n${t.length > 3000 ? t.substring(0, 3000) : t}\n');
        if (b.length > 40000) break;
      }
      if (b.isEmpty) return 'Questa settimana non hai modificato quaderni o documenti.';
      return AiQuick.ask('Sei un tutor di studio. Rispondi in italiano, conciso e motivante.',
          'Ecco il materiale su cui ho lavorato questa settimana. Fai: 1) cosa ho studiato (per argomento), 2) concetti chiave da ripassare, '
              '3) lacune o punti aperti, 4) un piano breve per la prossima settimana.\n\n$b');
    });
    if (out != null && context.mounted) await showTextResult(context, title: 'La tua settimana', text: out, actions: const {});
  }
}

// =============================================================================
// 65. Protocolli fissati

class Pinned {
  static Future<List<String>> ids() async => (((await Storage.instance.loadSettings())['pinned'] as List?) ?? []).map((e) => '$e').toList();
  static Future<bool> toggle(String id) async {
    final l = await ids();
    final on = !l.contains(id);
    on ? l.add(id) : l.remove(id);
    await Storage.instance.saveSettings({'pinned': l});
    return on;
  }
}

// =============================================================================
// 66, 67, 70. Modelli Excel: crediti DFP/ECM, congresso, rimborsi

class MoreSheetTemplates {
  static const names = {
    'crediti': 'Crediti di formazione (DFP / ECM)',
    'rimborsi': 'Rimborsi spese',
  };

  static Workbook build(String id) {
    if (id == 'crediti') {
      final s = SheetData('Crediti');
      const cols = ['Data', 'Evento', 'Ente / provider', 'Tipo', 'Punti', 'Sistema', 'Attestato (link o file)'];
      for (var c = 0; c < cols.length; c++) {
        s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF2B579A));
      }
      for (var r = 1; r < 200; r++) {
        (s.cells[cellName(0, r)] ??= Cell()).style.fmt = 'date';
        (s.cells[cellName(3, r)] ??= Cell()).list = ['Congresso', 'Corso', 'E-learning', 'Literaturstudium', 'Fortbildung in der Abteilung', 'Altro'];
        (s.cells[cellName(5, r)] ??= Cell()).list = ['DFP (Austria)', 'ECM (Italia)'];
      }
      s.cells['I1'] = Cell(raw: 'Riepilogo', style: CellStyleData(bold: true));
      s.cells['I2'] = Cell(raw: 'DFP totali');
      s.cells['J2'] = Cell(raw: '=SOMMA.SE(F2:F200;"DFP (Austria)";E2:E200)', style: CellStyleData(bold: true));
      s.cells['I3'] = Cell(raw: 'DFP mancanti a 250 (5 anni)');
      s.cells['J3'] = Cell(raw: '=MAX(0;250-J2)');
      s.cells['I4'] = Cell(raw: 'ECM totali');
      s.cells['J4'] = Cell(raw: '=SOMMA.SE(F2:F200;"ECM (Italia)";E2:E200)', style: CellStyleData(bold: true));
      s.cells['I5'] = Cell(raw: 'ECM mancanti a 150 (triennio)');
      s.cells['J5'] = Cell(raw: '=MAX(0;150-J4)');
      s.cells['I7'] = Cell(raw: 'Verifica i requisiti aggiornati sul sito dell\'Ärztekammer e di Agenas.', style: CellStyleData(italic: true));
      s.colW.addAll({0: 100, 1: 260, 2: 160, 3: 150, 4: 60, 5: 120, 6: 220, 8: 220, 9: 80});
      s.freezeR = 1;
      return Workbook([s]);
    }
    final s = SheetData('Rimborsi');
    const cols = ['Data', 'Esercente', 'Categoria', 'Importo', 'Valuta', 'Note', 'Rimborsato'];
    for (var c = 0; c < cols.length; c++) {
      s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF9A7B4F));
    }
    for (var r = 1; r < 300; r++) {
      (s.cells[cellName(0, r)] ??= Cell()).style.fmt = 'date';
      (s.cells[cellName(3, r)] ??= Cell()).style.fmt = 'eur';
      (s.cells[cellName(2, r)] ??= Cell()).list = ['Viaggio', 'Alloggio', 'Pasti', 'Trasporti locali', 'Corsi e congressi', 'Documenti e pratiche', 'Altro'];
      (s.cells[cellName(6, r)] ??= Cell()).list = ['Sì', 'No'];
    }
    s.cells['I1'] = Cell(raw: 'Totale', style: CellStyleData(bold: true));
    s.cells['J1'] = Cell(raw: '=SOMMA(D2:D300)', style: CellStyleData(bold: true, fmt: 'eur'));
    s.cells['I2'] = Cell(raw: 'Da rimborsare');
    s.cells['J2'] = Cell(raw: '=SOMMA.SE(G2:G300;"No";D2:D300)', style: CellStyleData(fmt: 'eur'));
    s.colW.addAll({0: 100, 1: 200, 2: 150, 3: 100, 4: 60, 5: 220, 6: 100, 8: 120, 9: 100});
    s.freezeR = 1;
    return Workbook([s]);
  }

  /// Aggiunge uno scontrino fotografato al foglio "Rimborsi".
  static Future<String?> addReceipt(BuildContext context) async {
    final x = await ImagePicker().pickImage(source: Platform.isAndroid ? ImageSource.camera : ImageSource.gallery, maxWidth: 2000);
    if (x == null || !context.mounted) return null;
    final codec = await ui.instantiateImageCodec(await File(x.path).readAsBytes(), targetWidth: 1500);
    final img = (await codec.getNextFrame()).image;
    final png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    if (!context.mounted) return null;
    final out = await withProgress(
        context,
        'Leggo lo scontrino…',
        () => AiQuick.ask('Leggi scontrini e ricevute. Rispondi solo in JSON.',
            '{"data": "AAAA-MM-GG", "esercente": "...", "categoria": "Viaggio|Alloggio|Pasti|Trasporti locali|Corsi e congressi|Documenti e pratiche|Altro", "importo": numero, "valuta": "EUR"}',
            png: png));
    if (out == null) return null;
    Map j;
    try {
      j = jsonDecode(out.substring(out.indexOf('{'), out.lastIndexOf('}') + 1)) as Map;
    } catch (_) {
      if (context.mounted) _snack(context, 'Scontrino non leggibile');
      return null;
    }
    final metas = await Storage.instance.list();
    var target = metas.where((m) => m.isSheet && m.title.toLowerCase().contains('rimbors')).firstOrNull;
    Notebook nb;
    Workbook wb;
    if (target == null) {
      wb = build('rimborsi');
      nb = await Storage.instance.createOffice('sheet', 'Rimborsi spese', wb.toJson());
    } else {
      nb = await Storage.instance.load(target.id);
      wb = Workbook.fromJson(await Storage.instance.loadOffice(target.id));
    }
    final s = wb.sheets.firstWhere((x) => x.name == 'Rimborsi', orElse: () => wb.sheets.first);
    var r = 1;
    while ((s.cells[cellName(1, r)]?.raw ?? '').isNotEmpty) {
      r++;
    }
    final d = DateTime.tryParse('${j['data']}') ?? DateTime.now();
    (s.cells[cellName(0, r)] ??= Cell()).raw = '=DATA(${d.year};${d.month};${d.day})';
    (s.cells[cellName(1, r)] ??= Cell()).raw = '${j['esercente'] ?? ''}';
    (s.cells[cellName(2, r)] ??= Cell()).raw = '${j['categoria'] ?? 'Altro'}';
    (s.cells[cellName(3, r)] ??= Cell()).raw = '${j['importo'] ?? ''}';
    (s.cells[cellName(4, r)] ??= Cell()).raw = '${j['valuta'] ?? 'EUR'}';
    (s.cells[cellName(6, r)] ??= Cell()).raw = 'No';
    final name = await Storage.instance.addMedia(nb.id, x.path, 'scontrino');
    (s.cells[cellName(5, r)] ??= Cell()).raw = 'Foto: $name';
    await Storage.instance.saveOffice(nb, wb.toJson());
    if (context.mounted) _snack(context, 'Aggiunto: ${j['esercente']} · ${j['importo']} ${j['valuta'] ?? 'EUR'}');
    return nb.id;
  }
}

class Congress {
  static Future<String?> run(BuildContext context, String title, Future<String> Function() text) async {
    final out = await withProgress(context, 'Leggo il programma…', () async {
      var t = await text();
      if (t.length > 60000) t = t.substring(0, 60000);
      return AiQuick.ask('Estrai programmi di congressi. Rispondi solo in JSON.',
          'Dal programma estrai le sessioni: [{"giorno": "AAAA-MM-GG o testo", "ora": "HH:MM", "sala": "...", "titolo": "...", "relatori": "..."}]\n\n$t');
    });
    if (out == null) return null;
    List items;
    try {
      items = jsonDecode(out.substring(out.indexOf('['), out.lastIndexOf(']') + 1)) as List;
    } catch (_) {
      if (context.mounted) _snack(context, 'Programma non leggibile');
      return null;
    }
    final s = SheetData('Programma');
    const cols = ['Giorno', 'Ora', 'Sala', 'Sessione', 'Relatori', 'Mi interessa', 'Note'];
    for (var c = 0; c < cols.length; c++) {
      s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFFC43E1C));
    }
    for (var i = 0; i < items.length; i++) {
      final m = items[i] as Map;
      final v = ['${m['giorno'] ?? ''}', '${m['ora'] ?? ''}', '${m['sala'] ?? ''}', '${m['titolo'] ?? ''}', '${m['relatori'] ?? ''}'];
      for (var c = 0; c < v.length; c++) {
        s.cells[cellName(c, i + 1)] = Cell(raw: v[c]);
      }
      s.cells[cellName(5, i + 1)] = Cell(raw: 'No', list: ['Sì', 'No']);
    }
    s.rules.add(CondRule('F2:F${items.length + 1}', '=', 'Sì', '', 0xFFDDF0DF));
    s.colW.addAll({0: 110, 1: 60, 2: 120, 3: 420, 4: 220, 5: 100, 6: 220});
    s.freezeR = 1;
    s.tables.add(TableDef('Programma', 'A1:G${items.length + 1}'));
    final nb = await Storage.instance.createOffice('sheet', 'Programma · $title', Workbook([s]).toJson());
    return nb.id;
  }
}

// =============================================================================
// 20. Chat nei quaderni condivisi

class ShareChat {
  static Future<void> show(BuildContext context, Notebook nb, String where) async {
    if (!nb.isShared) {
      _snack(context, 'La chat è disponibile nei quaderni condivisi');
      return;
    }
    await showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) => _Chat(nb: nb, where: where));
  }
}

class _Chat extends StatefulWidget {
  const _Chat({required this.nb, required this.where});
  final Notebook nb;
  final String where;
  @override
  State<_Chat> createState() => _ChatState();
}

class _ChatState extends State<_Chat> {
  final TextEditingController _c = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final col = SyncService.instance.sharedChat(widget.nb.share);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(children: [
          const ListTile(title: Text('Chat del quaderno', style: TextStyle(fontWeight: FontWeight.w700))),
          Expanded(
            child: StreamBuilder(
              stream: col.orderBy('ts', descending: true).limit(200).snapshots(),
              builder: (_, snap) {
                final docs = snap.data?.docs ?? [];
                return ListView.builder(
                  reverse: true,
                  itemCount: docs.length,
                  itemBuilder: (_, i) {
                    final m = docs[i].data();
                    final mine = m['uid'] == (SyncService.instance.uid ?? '');
                    return Align(
                      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                        padding: const EdgeInsets.all(10),
                        constraints: const BoxConstraints(maxWidth: 320),
                        decoration: BoxDecoration(
                          color: mine ? Theme.of(context).colorScheme.primaryContainer : Theme.of(context).colorScheme.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${m['name']}${'${m['where'] ?? ''}'.isEmpty ? '' : ' · ${m['where']}'}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                          Text('${m['t']}'),
                        ]),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Expanded(child: TextField(controller: _c, decoration: const InputDecoration(hintText: 'Scrivi un messaggio', border: OutlineInputBorder()))),
                IconButton(
                  icon: const Icon(Icons.send),
                  onPressed: () async {
                    final t = _c.text.trim();
                    if (t.isEmpty) return;
                    _c.clear();
                    await col.add({'t': t, 'name': SyncService.instance.displayName, 'uid': (SyncService.instance.uid ?? ''), 'where': widget.where, 'ts': DateTime.now().millisecondsSinceEpoch});
                  },
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

// =============================================================================
// 21. Ritaglio dello schermo su Windows

class WinSnip {
  static Future<String?> capture() async {
    if (!Platform.isWindows) return null;
    final out = '${(await getTemporaryDirectory()).path}\\ritaglio_${DateTime.now().millisecondsSinceEpoch}.png';
    const clear = 'Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.Clipboard]::Clear()';
    await Process.run('powershell', ['-NoProfile', '-STA', '-Command', clear]);
    await launchUrl(Uri.parse('ms-screenclip:'));
    final save = 'Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing; '
        '\$i = [System.Windows.Forms.Clipboard]::GetImage(); if (\$i -ne \$null) { \$i.Save(\'$out\', [System.Drawing.Imaging.ImageFormat]::Png); "ok" }';
    for (var i = 0; i < 120; i++) {
      await Future.delayed(const Duration(milliseconds: 750));
      final r = await Process.run('powershell', ['-NoProfile', '-STA', '-Command', save]);
      if ('${r.stdout}'.contains('ok') && File(out).existsSync()) return out;
    }
    return null;
  }
}

// =============================================================================
// 37. Cerca in PubMed

Future<void> searchPubMed(String term) =>
    launchUrl(Uri.parse('https://pubmed.ncbi.nlm.nih.gov/?term=${Uri.encodeComponent(term)}'), mode: LaunchMode.externalApplication);

// =============================================================================
// Utilità per esportare un PNG

Future<void> sharePng(Uint8List png, String name) async {
  final f = File('${(await getTemporaryDirectory()).path}/$name.png');
  await f.writeAsBytes(png);
  await Share.shareXFiles([xFile(f.path)]);
}
