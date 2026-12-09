// Ricerca scientifica: screening degli abstract, diagramma PRISMA,
// modelli di estrazione e rischio di bias, forest plot con metanalisi,
// Zotero e bibliografia RIS/BibTeX, lettore di linee guida.

import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'paths.dart';
import 'package:share_plus/share_plus.dart';

import 'folio_plus.dart';
import 'formulas.dart';
import 'sheet_model.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'io_helpers.dart';
import 'picker.dart';

void _snack(BuildContext context, String s) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3)));

CellStyleData _head(int fill) => CellStyleData(bold: true, color: 0xFFFFFFFF, fill: fill, align: 'c');

// =============================================================================
// 31. Screening degli abstract

class RefRecord {
  RefRecord({this.title = '', this.abstract = '', this.authors = '', this.year = '', this.doi = '', this.journal = '', this.pmid = ''});
  String title, abstract, authors, year, doi, journal, pmid;
}

class RefParser {
  static List<RefRecord> parse(String text, String name) {
    final low = name.toLowerCase();
    if (low.endsWith('.ris') || text.contains('\nTY  - ') || text.startsWith('TY  - ')) return _ris(text);
    if (text.contains('PMID- ')) return _medline(text);
    return _csv(text);
  }

  static List<RefRecord> _ris(String t) {
    final out = <RefRecord>[];
    RefRecord? r;
    String last = '';
    for (final raw in const LineSplitter().convert(t)) {
      final m = RegExp(r'^([A-Z][A-Z0-9])  - ?(.*)$').firstMatch(raw);
      if (m == null) {
        if (r != null && raw.trim().isNotEmpty && last == 'AB') r.abstract += ' ${raw.trim()}';
        continue;
      }
      final k = m.group(1)!, v = m.group(2)!.trim();
      last = k;
      if (k == 'TY') r = RefRecord();
      if (r == null) continue;
      switch (k) {
        case 'TI':
        case 'T1':
          r.title = r.title.isEmpty ? v : r.title;
          break;
        case 'AB':
        case 'N2':
          r.abstract = r.abstract.isEmpty ? v : '${r.abstract} $v';
          break;
        case 'AU':
        case 'A1':
          r.authors = r.authors.isEmpty ? v : '${r.authors}; $v';
          break;
        case 'PY':
        case 'Y1':
        case 'DA':
          if (r.year.isEmpty) r.year = RegExp(r'\d{4}').firstMatch(v)?.group(0) ?? '';
          break;
        case 'DO':
          r.doi = v;
          break;
        case 'JO':
        case 'T2':
        case 'JF':
          if (r.journal.isEmpty) r.journal = v;
          break;
        case 'ER':
          out.add(r);
          r = null;
          break;
      }
    }
    if (r != null) out.add(r);
    return out;
  }

  static List<RefRecord> _medline(String t) {
    final out = <RefRecord>[];
    for (final block in t.split(RegExp(r'\n\s*\n(?=PMID- )'))) {
      final r = RefRecord();
      String key = '';
      final buf = <String, String>{};
      for (final line in const LineSplitter().convert(block)) {
        final m = RegExp(r'^([A-Z]{2,4})\s*- (.*)$').firstMatch(line);
        if (m != null) {
          key = m.group(1)!;
          final v = m.group(2)!;
          if (key == 'AU') {
            r.authors = r.authors.isEmpty ? v : '${r.authors}; $v';
          } else if (key == 'LID' && v.contains('[doi]')) {
            r.doi = v.replaceAll('[doi]', '').trim();
          } else {
            buf[key] = buf.containsKey(key) ? '${buf[key]} $v' : v;
          }
        } else if (line.startsWith('      ') && key.isNotEmpty && key != 'AU') {
          buf[key] = '${buf[key] ?? ''} ${line.trim()}';
        }
      }
      r.pmid = buf['PMID'] ?? '';
      r.title = buf['TI'] ?? '';
      r.abstract = buf['AB'] ?? '';
      r.year = RegExp(r'\d{4}').firstMatch(buf['DP'] ?? '')?.group(0) ?? '';
      r.journal = buf['JT'] ?? buf['TA'] ?? '';
      if (r.title.isNotEmpty) out.add(r);
    }
    return out;
  }

  static List<RefRecord> _csv(String t) {
    final lines = const LineSplitter().convert(t.replaceAll('\r', ''));
    if (lines.isEmpty) return [];
    final sep = lines.first.contains('\t') ? '\t' : (lines.first.split(';').length > lines.first.split(',').length ? ';' : ',');
    List<String> split(String l) {
      final out = <String>[];
      var cur = StringBuffer();
      var q = false;
      for (var i = 0; i < l.length; i++) {
        final ch = l[i];
        if (ch == '"') {
          if (q && i + 1 < l.length && l[i + 1] == '"') {
            cur.write('"');
            i++;
          } else {
            q = !q;
          }
        } else if (ch == sep && !q) {
          out.add(cur.toString());
          cur = StringBuffer();
        } else {
          cur.write(ch);
        }
      }
      out.add(cur.toString());
      return out;
    }

    final h = split(lines.first).map((e) => e.trim().toLowerCase()).toList();
    int col(List<String> names) => h.indexWhere((x) => names.any((n) => x.contains(n)));
    final ti = col(['title', 'titolo']), ab = col(['abstract']), au = col(['author', 'autor']), yr = col(['year', 'anno', 'date']), doi = col(['doi']);
    String at(List<String> r, int i) => i >= 0 && i < r.length ? r[i].trim() : '';
    return [
      for (final l in lines.skip(1))
        if (l.trim().isNotEmpty)
          () {
            final r = split(l);
            return RefRecord(
                title: at(r, ti),
                abstract: at(r, ab),
                authors: at(r, au),
                year: RegExp(r'\d{4}').firstMatch(at(r, yr))?.group(0) ?? '',
                doi: at(r, doi));
          }()
    ].where((r) => r.title.isNotEmpty).toList();
  }
}

class Screening {
  static const cols = ['ID', 'Titolo', 'Autori', 'Anno', 'Rivista', 'DOI', 'Abstract', 'Titolo/abstract', 'Motivo', 'Testo completo', 'Motivo FT', 'Suggerimento AI'];
  static const reasons = [
    'Popolazione non pertinente',
    'Intervento non pertinente',
    'Confronto non pertinente',
    'Outcome non pertinente',
    'Disegno dello studio',
    'Studio su animali o in vitro',
    'Revisione / editoriale / lettera',
    'Abstract di congresso',
    'Lingua',
    'Duplicato',
    'Altro',
  ];

  /// Crea un foglio di screening da un file RIS / PubMed / CSV.
  static Future<String?> create(BuildContext context) async {
    final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['ris', 'nbib', 'txt', 'csv', 'tsv']);
    final f = res?.files.single;
    if (f?.path == null || !context.mounted) return null;
    final text = await File(f!.path!).readAsString();
    final all = RefParser.parse(text, f.name);
    if (all.isEmpty) {
      _snack(context, 'Non ho trovato riferimenti: usa un export RIS, PubMed (formato PubMed/MEDLINE) o CSV');
      return null;
    }
    // duplicati per DOI o titolo
    final seen = <String>{};
    final recs = <RefRecord>[];
    for (final r in all) {
      final k = r.doi.isNotEmpty ? 'd:${r.doi.toLowerCase()}' : 't:${r.title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '')}';
      if (seen.add(k)) recs.add(r);
    }
    final dupl = all.length - recs.length;
    final crit = TextEditingController();
    final name = TextEditingController(text: 'Screening ${f.name.replaceAll(RegExp(r'\.[a-z]+$'), '')}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${recs.length} articoli (${dupl} duplicati tolti)'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Nome')),
            const SizedBox(height: 10),
            TextField(
              controller: crit,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'Criteri di inclusione (PICO)',
                  hintText: 'P: adulti in chirurgia…\nI: …\nC: …\nO: …\nDisegno: RCT'),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crea')),
        ],
      ),
    );
    if (ok != true) return null;
    final s = SheetData('Screening');
    for (var c = 0; c < cols.length; c++) {
      s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF0F8B8D));
    }
    for (var i = 0; i < recs.length; i++) {
      final r = recs[i];
      final row = i + 1;
      final v = ['${i + 1}', r.title, r.authors, r.year, r.journal, r.doi, r.abstract];
      for (var c = 0; c < v.length; c++) {
        if (v[c].isNotEmpty) s.cells[cellName(c, row)] = Cell(raw: v[c]);
      }
      (s.cells[cellName(7, row)] ??= Cell()).list = ['Includi', 'Escludi', 'Forse'];
      (s.cells[cellName(9, row)] ??= Cell()).list = ['Includi', 'Escludi'];
    }
    s.colW.addAll({0: 50, 1: 360, 2: 200, 3: 60, 4: 160, 5: 160, 6: 420, 7: 120, 8: 200, 9: 120, 10: 200, 11: 260});
    s.freezeR = 1;
    s.rules.add(CondRule('H2:H${recs.length + 1}', '=', 'Includi', '', 0xFFDDF0DF));
    s.rules.add(CondRule('H2:H${recs.length + 1}', '=', 'Escludi', '', 0xFFFDE2E1));
    final c = SheetData('Criteri');
    c.cells['A1'] = Cell(raw: 'Criteri di inclusione', style: CellStyleData(bold: true));
    c.cells['A2'] = Cell(raw: crit.text.trim());
    c.cells['A4'] = Cell(raw: 'Record identificati');
    c.cells['B4'] = Cell(raw: '${all.length}');
    c.cells['A5'] = Cell(raw: 'Duplicati rimossi');
    c.cells['B5'] = Cell(raw: '$dupl');
    c.colW.addAll({0: 520});
    final nb = await Storage.instance.createOffice('sheet', name.text.trim(), Workbook([s, c]).toJson());
    return nb.id;
  }
}

class ScreeningScreen extends StatefulWidget {
  const ScreeningScreen({super.key, required this.notebookId});
  final String notebookId;
  @override
  State<ScreeningScreen> createState() => _ScreeningScreenState();
}

class _ScreeningScreenState extends State<ScreeningScreen> {
  Workbook? _wb;
  dynamic _nb;
  int _row = 1;
  bool _fullText = false; // seconda fase: testo completo
  bool _onlyTodo = true;
  bool _busy = false;

  SheetData get _s => _wb!.sheets.firstWhere((x) => x.name == 'Screening');
  int get _n {
    var r = 1;
    while (_s.cells.containsKey(cellName(1, r))) {
      r++;
    }
    return r - 1;
  }

  String _v(int c, int r) => _s.cells[cellName(c, r)]?.raw ?? '';
  int get _decCol => _fullText ? 9 : 7;
  int get _whyCol => _fullText ? 10 : 8;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final nb = await Storage.instance.load(widget.notebookId);
    final wb = Workbook.fromJson(await Storage.instance.loadOffice(widget.notebookId));
    setState(() {
      _nb = nb;
      _wb = wb;
    });
    _jump(1);
  }

  bool _eligible(int r) => !_fullText || _v(7, r) == 'Includi' || _v(7, r) == 'Forse';

  void _jump(int from) {
    final n = _n;
    for (var r = from; r <= n; r++) {
      if (_eligible(r) && (!_onlyTodo || _v(_decCol, r).isEmpty)) {
        setState(() => _row = r);
        return;
      }
    }
    setState(() => _row = n + 1);
  }

  Future<void> _save() async => Storage.instance.saveOffice(_nb, _wb!.toJson());

  Future<void> _decide(String d, [String why = '']) async {
    (_s.cells[cellName(_decCol, _row)] ??= Cell()).raw = d;
    (_s.cells[cellName(_whyCol, _row)] ??= Cell()).raw = why;
    await _save();
    _jump(_row + 1);
  }

  Future<void> _exclude() async {
    final why = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Motivo dell\'esclusione', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final r in Screening.reasons) ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
        ]),
      ),
    );
    if (why != null) await _decide('Escludi', why);
  }

  String get _criteria => _wb!.sheets.where((x) => x.name == 'Criteri').firstOrNull?.cells['A2']?.raw ?? '';

  Future<void> _aiSuggest({int count = 1}) async {
    if (_criteria.isEmpty) {
      _snack(context, 'Scrivi i criteri nel foglio "Criteri" (cella A2)');
      return;
    }
    setState(() => _busy = true);
    try {
      final rows = <int>[];
      for (var r = _row; r <= _n && rows.length < count; r++) {
        if (_eligible(r) && _v(_decCol, r).isEmpty && _v(11, r).isEmpty) rows.add(r);
      }
      final items = [for (final r in rows) {'id': r, 'titolo': _v(1, r), 'abstract': _v(6, r)}];
      final out = await AiQuick.ask(
          'Aiuti nello screening di una revisione sistematica. Sii conservativo: nel dubbio "Forse". Rispondi solo in JSON.',
          'Criteri:\n$_criteria\n\nArticoli:\n${jsonEncode(items)}\n\nPer ognuno: [{"id": n, "decisione": "Includi|Escludi|Forse", "motivo": "breve"}]');
      final l = jsonDecode(out.substring(out.indexOf('['), out.lastIndexOf(']') + 1)) as List;
      for (final e in l) {
        final m = e as Map;
        final r = (m['id'] as num).toInt();
        (_s.cells[cellName(11, r)] ??= Cell()).raw = '${m['decisione']}: ${m['motivo']}';
      }
      await _save();
    } catch (e) {
      if (mounted) _snack(context, 'Suggerimento non disponibile (serve la chiave Gemini)');
    }
    if (mounted) setState(() => _busy = false);
  }

  Map<String, int> get _counts {
    var inc = 0, exc = 0, maybe = 0, todo = 0, ftInc = 0, ftExc = 0;
    for (var r = 1; r <= _n; r++) {
      switch (_v(7, r)) {
        case 'Includi':
          inc++;
          break;
        case 'Escludi':
          exc++;
          break;
        case 'Forse':
          maybe++;
          break;
        default:
          todo++;
      }
      if (_v(9, r) == 'Includi') ftInc++;
      if (_v(9, r) == 'Escludi') ftExc++;
    }
    return {'inc': inc, 'exc': exc, 'maybe': maybe, 'todo': todo, 'ftInc': ftInc, 'ftExc': ftExc};
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    if (_wb == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final n = _n;
    final c = _counts;
    final done = _row > n;
    final ai = done ? '' : _v(11, _row);
    return Scaffold(
      appBar: AppBar(
        title: Text(_fullText ? 'Screening · testo completo' : 'Screening · titolo e abstract'),
        actions: [
          IconButton(
            tooltip: 'Diagramma PRISMA',
            icon: const Icon(Icons.account_tree_outlined),
            onPressed: () => Prisma.show(context, _wb!),
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              setState(() {
                if (v == 'phase') _fullText = !_fullText;
                if (v == 'todo') _onlyTodo = !_onlyTodo;
              });
              if (v == 'ai20') _aiSuggest(count: 20);
              _jump(1);
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'phase', child: Text(_fullText ? 'Torna a titolo e abstract' : 'Passa al testo completo')),
              PopupMenuItem(value: 'todo', child: Text(_onlyTodo ? 'Mostra anche quelli già decisi' : 'Solo da decidere')),
              const PopupMenuItem(value: 'ai20', child: Text('Suggerimenti AI per i prossimi 20')),
            ],
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Wrap(spacing: 8, children: [
            Chip(label: Text('Inclusi ${c['inc']}')),
            Chip(label: Text('Esclusi ${c['exc']}')),
            Chip(label: Text('Forse ${c['maybe']}')),
            Chip(label: Text('Da fare ${c['todo']}')),
            if (_fullText) Chip(label: Text('Testo completo: ${c['ftInc']} inclusi, ${c['ftExc']} esclusi')),
          ]),
        ),
        if (_busy) const LinearProgressIndicator(),
        Expanded(
          child: done
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(_fullText ? 'Testo completo finito' : 'Screening di titoli e abstract finito', style: th.textTheme.titleLarge),
                      const SizedBox(height: 12),
                      if (!_fullText)
                        FilledButton(
                            onPressed: () {
                              setState(() => _fullText = true);
                              _jump(1);
                            },
                            child: const Text('Passa al testo completo')),
                      TextButton(onPressed: () => Prisma.show(context, _wb!), child: const Text('Diagramma PRISMA')),
                    ]),
                  ),
                )
              : ListView(padding: const EdgeInsets.all(16), children: [
                  Text('${_row} di $n', style: th.textTheme.labelMedium),
                  const SizedBox(height: 6),
                  SelectableText(_v(1, _row), style: th.textTheme.titleLarge),
                  const SizedBox(height: 6),
                  Text([_v(2, _row), _v(4, _row), _v(3, _row)].where((x) => x.isNotEmpty).join(' · '), style: th.textTheme.bodySmall),
                  if (_v(5, _row).isNotEmpty) Text('doi: ${_v(5, _row)}', style: th.textTheme.bodySmall),
                  const SizedBox(height: 12),
                  SelectableText(_v(6, _row).isEmpty ? 'Abstract non disponibile' : _v(6, _row), style: const TextStyle(fontSize: 16, height: 1.45)),
                  const SizedBox(height: 12),
                  if (ai.isNotEmpty)
                    Card(color: th.colorScheme.secondaryContainer, child: Padding(padding: const EdgeInsets.all(12), child: Text('Suggerimento AI · $ai'))),
                  if (ai.isEmpty)
                    TextButton.icon(onPressed: _busy ? null : () => _aiSuggest(), icon: const Icon(Icons.auto_awesome), label: const Text('Chiedi un suggerimento all\'AI')),
                  if (_v(_decCol, _row).isNotEmpty) Text('Decisione attuale: ${_v(_decCol, _row)} ${_v(_whyCol, _row)}'),
                ]),
        ),
        if (!done)
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                IconButton(onPressed: _row > 1 ? () => setState(() => _row--) : null, icon: const Icon(Icons.chevron_left)),
                Expanded(
                    child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFFC62828)), onPressed: _exclude, child: const Text('Escludi'))),
                const SizedBox(width: 8),
                if (!_fullText) Expanded(child: OutlinedButton(onPressed: () => _decide('Forse'), child: const Text('Forse'))),
                if (!_fullText) const SizedBox(width: 8),
                Expanded(
                    child: FilledButton(
                        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF1D6F42)),
                        onPressed: () => _decide('Includi'),
                        child: const Text('Includi'))),
                IconButton(onPressed: () => _jump(_row + 1), icon: const Icon(Icons.chevron_right)),
              ]),
            ),
          ),
      ]),
    );
  }
}

// =============================================================================
// 32. Diagramma PRISMA 2020

class Prisma {
  static Map<String, dynamic> counts(Workbook wb) {
    final s = wb.sheets.firstWhere((x) => x.name == 'Screening');
    final c = wb.sheets.where((x) => x.name == 'Criteri').firstOrNull;
    String v(int col, int r) => s.cells[cellName(col, r)]?.raw ?? '';
    var n = 0, excTa = 0, ft = 0, ftExc = 0, inc = 0;
    final reasons = <String, int>{};
    for (var r = 1; s.cells.containsKey(cellName(1, r)); r++) {
      n++;
      if (v(7, r) == 'Escludi') excTa++;
      if (v(7, r) == 'Includi' || v(7, r) == 'Forse') ft++;
      if (v(9, r) == 'Escludi') {
        ftExc++;
        final why = v(10, r).isEmpty ? 'Altro' : v(10, r);
        reasons[why] = (reasons[why] ?? 0) + 1;
      }
      if (v(9, r) == 'Includi') inc++;
    }
    final identified = int.tryParse(c?.cells['B4']?.raw ?? '') ?? n;
    final dupl = int.tryParse(c?.cells['B5']?.raw ?? '') ?? 0;
    return {'id': identified, 'dup': dupl, 'scr': n, 'excTa': excTa, 'ft': ft, 'ftExc': ftExc, 'inc': inc, 'why': reasons};
  }

  static Future<Uint8List?> render(Map<String, dynamic> k) async {
    const w = 1000.0, h = 1200.0;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.white);
    final line = Paint()
      ..color = const Color(0xFF333333)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    void box(Rect r, String t, {Color fill = const Color(0xFFF4F6FA)}) {
      c.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(8)), Paint()..color = fill);
      c.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(8)), line);
      final tp = TextPainter(
        text: TextSpan(text: t, style: const TextStyle(color: Colors.black, fontSize: 19, height: 1.3)),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: r.width - 24);
      tp.paint(c, Offset(r.left + (r.width - tp.width) / 2, r.top + (r.height - tp.height) / 2));
    }

    void arrow(Offset a, Offset b) {
      c.drawLine(a, b, line);
      final d = (b - a) / (b - a).distance;
      final n = Offset(-d.dy, d.dx);
      final p = Path()
        ..moveTo(b.dx, b.dy)
        ..lineTo(b.dx - d.dx * 14 + n.dx * 7, b.dy - d.dy * 14 + n.dy * 7)
        ..lineTo(b.dx - d.dx * 14 - n.dx * 7, b.dy - d.dy * 14 - n.dy * 7)
        ..close();
      c.drawPath(p, Paint()..color = const Color(0xFF333333));
    }

    final why = (k['why'] as Map<String, int>).entries.map((e) => '${e.key} (n = ${e.value})').join('\n');
    const L = 60.0, R = 560.0, bw = 400.0;
    box(const Rect.fromLTWH(L, 40, bw, 120), 'Record identificati\ndalle banche dati\n(n = ${k['id']})');
    box(const Rect.fromLTWH(R, 40, bw, 120), 'Record rimossi prima dello screening:\nduplicati (n = ${k['dup']})', fill: const Color(0xFFFFF8E7));
    box(const Rect.fromLTWH(L, 230, bw, 110), 'Record sottoposti a screening\n(n = ${k['scr']})');
    box(const Rect.fromLTWH(R, 230, bw, 110), 'Record esclusi\n(titolo e abstract)\n(n = ${k['excTa']})', fill: const Color(0xFFFFF8E7));
    box(const Rect.fromLTWH(L, 410, bw, 110), 'Articoli valutati\nnel testo completo\n(n = ${k['ft']})');
    box(Rect.fromLTWH(R, 410, bw, math.max(110, 70 + 26.0 * (k['why'] as Map).length)),
        'Articoli esclusi (n = ${k['ftExc']})${why.isEmpty ? '' : ':\n$why'}', fill: const Color(0xFFFFF8E7));
    box(const Rect.fromLTWH(L, 640, bw, 110), 'Studi inclusi\nnella revisione\n(n = ${k['inc']})', fill: const Color(0xFFE6F3EA));
    arrow(const Offset(L + bw / 2, 160), const Offset(L + bw / 2, 230));
    arrow(const Offset(L + bw, 100), const Offset(R, 100));
    arrow(const Offset(L + bw / 2, 340), const Offset(L + bw / 2, 410));
    arrow(const Offset(L + bw, 285), const Offset(R, 285));
    arrow(const Offset(L + bw / 2, 520), const Offset(L + bw / 2, 640));
    arrow(const Offset(L + bw, 465), const Offset(R, 465));
    final tp = TextPainter(
      text: const TextSpan(text: 'Diagramma di flusso PRISMA 2020', style: TextStyle(color: Colors.black54, fontSize: 16)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, const Offset(L, 790));
    final img = await rec.endRecording().toImage(w.toInt(), 840);
    final b = await img.toByteData(format: ui.ImageByteFormat.png);
    return b?.buffer.asUint8List();
  }

  static Future<void> show(BuildContext context, Workbook wb) async {
    final png = await render(counts(wb));
    if (png == null || !context.mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Diagramma PRISMA'),
        content: InteractiveViewer(child: Image.memory(png)),
        actions: [
          TextButton(
            onPressed: () async {
              final f = File('${(await getTemporaryDirectory()).path}/PRISMA.png');
              await f.writeAsBytes(png);
              await Share.shareXFiles([xFile(f.path)]);
            },
            child: const Text('Condividi'),
          ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
        ],
      ),
    );
  }
}

// =============================================================================
// 33. Modelli: estrazione dati e rischio di bias

class ResearchTemplates {
  static const names = {
    'screening': 'Screening degli abstract (da RIS / PubMed / CSV)',
    'estrazione': 'Estrazione dei dati',
    'rob2': 'Rischio di bias RoB 2 (RCT)',
    'robinsi': 'Rischio di bias ROBINS-I (non randomizzati)',
    'forest': 'Metanalisi e forest plot',
  };

  static Workbook build(String id) {
    switch (id) {
      case 'estrazione':
        final s = SheetData('Estrazione');
        const cols = [
          'Studio (autore, anno)', 'Paese', 'Disegno', 'Setting', 'N totale', 'Popolazione', 'Intervento', 'Confronto', 'Outcome',
          'Follow-up', 'Eventi I', 'Totale I', 'Eventi C', 'Totale C', 'Media I', 'DS I', 'Media C', 'DS C', 'Effetto riportato', 'Note'
        ];
        for (var c = 0; c < cols.length; c++) {
          s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF2B579A));
          s.colW[c] = c == 0 ? 180 : 120;
        }
        for (var r = 1; r < 80; r++) {
          (s.cells[cellName(2, r)] ??= Cell()).list = ['RCT', 'Coorte prospettica', 'Coorte retrospettiva', 'Caso-controllo', 'Trasversale', 'Altro'];
        }
        s.freezeR = 1;
        s.freezeC = 1;
        return Workbook([s]);
      case 'rob2':
        return _rob('RoB 2', ['D1 Randomizzazione', 'D2 Deviazioni dagli interventi', 'D3 Dati mancanti', 'D4 Misura dell\'outcome', 'D5 Selezione del risultato'],
            ['Basso', 'Alcuni dubbi', 'Alto'], const {'Basso': 0xFFDDF0DF, 'Alcuni dubbi': 0xFFFFF1C9, 'Alto': 0xFFFDE2E1});
      case 'robinsi':
        return _rob(
            'ROBINS-I',
            ['D1 Confondimento', 'D2 Selezione dei partecipanti', 'D3 Classificazione degli interventi', 'D4 Deviazioni', 'D5 Dati mancanti', 'D6 Misura dell\'outcome', 'D7 Selezione del risultato'],
            ['Basso', 'Moderato', 'Serio', 'Critico', 'Nessuna informazione'],
            const {'Basso': 0xFFDDF0DF, 'Moderato': 0xFFFFF1C9, 'Serio': 0xFFFDD9B5, 'Critico': 0xFFFDE2E1});
      default:
        final s = SheetData('Metanalisi');
        const cols = ['Studio', 'Eventi I', 'Totale I', 'Eventi C', 'Totale C'];
        for (var c = 0; c < cols.length; c++) {
          s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF6B4FA0));
        }
        s.cells['G1'] = Cell(raw: 'Seleziona i dati (con l\'intestazione) e usa Dati → Forest plot. Formati accettati: eventi 2×2, media e DS (6 colonne), oppure effetto + IC (4 colonne).');
        s.colW.addAll({0: 180, 6: 520});
        return Workbook([s]);
    }
  }

  static Workbook _rob(String title, List<String> domains, List<String> levels, Map<String, int> colors) {
    final s = SheetData(title);
    final cols = ['Studio', ...domains, 'Complessivo', 'Note'];
    for (var c = 0; c < cols.length; c++) {
      s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF1D6F42));
      s.colW[c] = c == 0 ? 180 : (c == cols.length - 1 ? 260 : 140);
    }
    final last = domains.length; // colonna del complessivo
    final first = colName(1), lastDom = colName(domains.length);
    for (var r = 1; r < 60; r++) {
      final x = r + 1;
      for (var c = 1; c <= domains.length; c++) {
        (s.cells[cellName(c, r)] ??= Cell()).list = levels;
      }
      // il giudizio complessivo è il peggiore dei domini
      final worst = levels.reversed.where((l) => l != 'Nessuna informazione').map((l) => 'SE(CONTA.SE($first$x:$lastDom$x;"$l")>0;"$l";').join();
      final close = ')' * levels.where((l) => l != 'Nessuna informazione').length;
      s.cells[cellName(last + 1, r)] = Cell(raw: '=SE(CONTA.VALORI($first$x:$lastDom$x)=0;"";$worst"")$close', style: CellStyleData(bold: true));
    }
    colors.forEach((l, col) => s.rules.add(CondRule('B2:${colName(last + 1)}60', '=', l, '', col)));
    s.freezeR = 1;
    return Workbook([s]);
  }
}

// =============================================================================
// 34. Forest plot e metanalisi (effetto fisso e casuale, DerSimonian-Laird)

class MetaStudy {
  MetaStudy(this.name, this.y, this.se);
  final String name;
  final double y, se; // y su scala logaritmica per i rapporti
}

class MetaResult {
  MetaResult(this.studies, this.ratio, this.label);
  final List<MetaStudy> studies;
  final bool ratio;
  final String label;
  late double fixed, fixedSe, random, randomSe, q, i2, tau2, pQ;

  void compute() {
    final w = studies.map((s) => 1 / (s.se * s.se)).toList();
    final sw = w.fold(0.0, (a, b) => a + b);
    fixed = [for (var i = 0; i < studies.length; i++) w[i] * studies[i].y].fold(0.0, (a, b) => a + b) / sw;
    fixedSe = math.sqrt(1 / sw);
    q = [for (var i = 0; i < studies.length; i++) w[i] * math.pow(studies[i].y - fixed, 2)].fold(0.0, (a, b) => a + b);
    final df = studies.length - 1;
    final c = sw - w.map((x) => x * x).fold(0.0, (a, b) => a + b) / sw;
    tau2 = df > 0 ? math.max(0, (q - df) / c) : 0;
    i2 = q > 0 && df > 0 ? math.max(0, (q - df) / q) * 100 : 0;
    final wr = studies.map((s) => 1 / (s.se * s.se + tau2)).toList();
    final swr = wr.fold(0.0, (a, b) => a + b);
    random = [for (var i = 0; i < studies.length; i++) wr[i] * studies[i].y].fold(0.0, (a, b) => a + b) / swr;
    randomSe = math.sqrt(1 / swr);
    pQ = df > 0 ? 1 - _chi2cdf(q, df.toDouble()) : 1;
  }

  double show(double v) => ratio ? math.exp(v) : v;
  String fmt(double y, double se) =>
      '${show(y).toStringAsFixed(2)} [${show(y - 1.96 * se).toStringAsFixed(2)}; ${show(y + 1.96 * se).toStringAsFixed(2)}]';
  static double pValue(double y, double se) => 2 * (1 - _normcdf((y / se).abs()));

  static double _normcdf(double x) => 0.5 * (1 + _erf(x / math.sqrt2));
  static double _erf(double x) {
    final t = 1 / (1 + 0.3275911 * x.abs());
    final y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * math.exp(-x * x);
    return x >= 0 ? y : -y;
  }

  static double _chi2cdf(double x, double k) => _gammaP(k / 2, x / 2);
  static double _gammaP(double a, double x) {
    if (x <= 0) return 0;
    if (x < a + 1) {
      var sum = 1 / a, del = sum, ap = a;
      for (var n = 0; n < 200; n++) {
        ap += 1;
        del *= x / ap;
        sum += del;
        if (del.abs() < sum.abs() * 1e-12) break;
      }
      return sum * math.exp(-x + a * math.log(x) - _lgamma(a));
    }
    var b = x + 1 - a, c = 1 / 1e-300, d = 1 / b, h = d;
    for (var i = 1; i < 200; i++) {
      final an = -i * (i - a);
      b += 2;
      d = an * d + b;
      if (d.abs() < 1e-300) d = 1e-300;
      c = b + an / c;
      if (c.abs() < 1e-300) c = 1e-300;
      d = 1 / d;
      final del = d * c;
      h *= del;
      if ((del - 1).abs() < 1e-12) break;
    }
    return 1 - math.exp(-x + a * math.log(x) - _lgamma(a)) * h;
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
}

class ForestPlot {
  /// Legge i dati dalla selezione: eventi 2×2 (5 colonne), media/DS (7 colonne) o effetto + IC (4 colonne).
  static MetaResult? fromRange(Workbook wb, SheetData s, CellRange rg, {String measure = 'OR'}) {
    num? n(int c, int r) {
      final v = wb.value(s.name, c, r);
      return v is num ? v : num.tryParse('$v'.replaceAll(',', '.'));
    }

    final r0 = n(rg.c1 + 1, rg.r1) == null ? rg.r1 + 1 : rg.r1;
    final cols = rg.width;
    final studies = <MetaStudy>[];
    var ratio = true;
    var label = measure;
    for (var r = r0; r <= rg.r2; r++) {
      final name = wb.display(s, rg.c1, r);
      if (name.isEmpty) continue;
      if (cols == 5) {
        final a = n(rg.c1 + 1, r), n1 = n(rg.c1 + 2, r), c0 = n(rg.c1 + 3, r), n2 = n(rg.c1 + 4, r);
        if (a == null || n1 == null || c0 == null || n2 == null) continue;
        var ea = a.toDouble(), eb = (n1 - a).toDouble(), ec = c0.toDouble(), ed = (n2 - c0).toDouble();
        if (ea == 0 || eb == 0 || ec == 0 || ed == 0) {
          ea += 0.5;
          eb += 0.5;
          ec += 0.5;
          ed += 0.5;
        }
        if (measure == 'RR') {
          studies.add(MetaStudy(name, math.log((ea / (ea + eb)) / (ec / (ec + ed))), math.sqrt(1 / ea - 1 / (ea + eb) + 1 / ec - 1 / (ec + ed))));
        } else {
          studies.add(MetaStudy(name, math.log(ea * ed / (eb * ec)), math.sqrt(1 / ea + 1 / eb + 1 / ec + 1 / ed)));
        }
      } else if (cols >= 7) {
        final m1 = n(rg.c1 + 1, r), s1 = n(rg.c1 + 2, r), n1 = n(rg.c1 + 3, r), m2 = n(rg.c1 + 4, r), s2 = n(rg.c1 + 5, r), n2 = n(rg.c1 + 6, r);
        if ([m1, s1, n1, m2, s2, n2].contains(null)) continue;
        ratio = false;
        label = 'MD';
        studies.add(MetaStudy(name, (m1! - m2!).toDouble(), math.sqrt(s1! * s1 / n1! + s2! * s2 / n2!)));
      } else if (cols == 4) {
        final e = n(rg.c1 + 1, r), lo = n(rg.c1 + 2, r), hi = n(rg.c1 + 3, r);
        if (e == null || lo == null || hi == null) continue;
        if (lo > 0 && e > 0 && measure != 'MD') {
          studies.add(MetaStudy(name, math.log(e.toDouble()), (math.log(hi.toDouble()) - math.log(lo.toDouble())) / (2 * 1.96)));
        } else {
          ratio = false;
          label = 'MD';
          studies.add(MetaStudy(name, e.toDouble(), (hi - lo) / (2 * 1.96)));
        }
      }
    }
    if (studies.length < 2) return null;
    return MetaResult(studies, ratio, label)..compute();
  }

  static Future<Uint8List?> render(MetaResult m, {bool random = true}) async {
    final n = m.studies.length;
    final w = 1100.0, h = 140.0 + n * 34 + 110;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.white);
    void text(String t, double x, double y, {double size = 16, bool bold = false, TextAlign align = TextAlign.left, double maxW = 300}) {
      final tp = TextPainter(
        text: TextSpan(text: t, style: TextStyle(color: Colors.black, fontSize: size, fontWeight: bold ? FontWeight.w700 : FontWeight.w400)),
        textDirection: TextDirection.ltr,
        textAlign: align,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxW);
      final dx = align == TextAlign.right ? x - tp.width : (align == TextAlign.center ? x - tp.width / 2 : x);
      tp.paint(c, Offset(dx, y - tp.height / 2));
    }

    const px0 = 380.0, px1 = 760.0;
    final all = [for (final s in m.studies) ...[s.y - 1.96 * s.se, s.y + 1.96 * s.se], m.random - 1.96 * m.randomSe, m.random + 1.96 * m.randomSe];
    var lo = all.reduce(math.min), hi = all.reduce(math.max);
    final nullV = 0.0;
    lo = math.min(lo, nullV);
    hi = math.max(hi, nullV);
    final pad = (hi - lo) * 0.08;
    lo -= pad;
    hi += pad;
    double X(double v) => px0 + (v - lo) / (hi - lo) * (px1 - px0);
    final ink = Paint()
      ..color = Colors.black
      ..strokeWidth = 2;
    text('Studio', 30, 40, bold: true);
    text('${m.label} [IC 95%]', 1070, 40, bold: true, align: TextAlign.right);
    text('Peso', 1070 - 230, 40, bold: true, align: TextAlign.right);
    final wts = m.studies.map((s) => 1 / (s.se * s.se + (random ? m.tau2 : 0))).toList();
    final sw = wts.fold(0.0, (a, b) => a + b);
    for (var i = 0; i < n; i++) {
      final s = m.studies[i];
      final y = 80.0 + i * 34;
      text(s.name, 30, y, maxW: 330);
      c.drawLine(Offset(X(s.y - 1.96 * s.se).clamp(px0, px1), y), Offset(X(s.y + 1.96 * s.se).clamp(px0, px1), y), ink);
      final sz = 5 + 14 * math.sqrt(wts[i] / sw);
      c.drawRect(Rect.fromCenter(center: Offset(X(s.y), y), width: sz, height: sz), Paint()..color = const Color(0xFF2B579A));
      text(m.fmt(s.y, s.se), 1070, y, align: TextAlign.right, size: 15);
      text('${(wts[i] / sw * 100).toStringAsFixed(1)}%', 1070 - 230, y, align: TextAlign.right, size: 15);
    }
    final py = 80.0 + n * 34 + 20;
    final py2 = random ? m.random : m.fixed, pse = random ? m.randomSe : m.fixedSe;
    final diamond = Path()
      ..moveTo(X(py2 - 1.96 * pse), py)
      ..lineTo(X(py2), py - 10)
      ..lineTo(X(py2 + 1.96 * pse), py)
      ..lineTo(X(py2), py + 10)
      ..close();
    c.drawPath(diamond, Paint()..color = const Color(0xFFC43E1C));
    text(random ? 'Effetto casuale (DL)' : 'Effetto fisso (IV)', 30, py, bold: true);
    text(m.fmt(py2, pse), 1070, py, bold: true, align: TextAlign.right, size: 15);
    c.drawLine(Offset(X(nullV), 60), Offset(X(nullV), py + 16), Paint()
      ..color = Colors.black54
      ..strokeWidth = 1.2);
    final axisY = py + 36;
    c.drawLine(Offset(px0, axisY), Offset(px1, axisY), ink);
    for (var k = 0; k <= 4; k++) {
      final v = lo + (hi - lo) * k / 4;
      c.drawLine(Offset(X(v), axisY), Offset(X(v), axisY + 6), ink);
      text(m.show(v).toStringAsFixed(2), X(v), axisY + 18, size: 13, align: TextAlign.center, maxW: 80);
    }
    text('I² = ${m.i2.toStringAsFixed(0)}%   τ² = ${m.tau2.toStringAsFixed(3)}   Q = ${m.q.toStringAsFixed(2)} (p = ${m.pQ.toStringAsFixed(3)})   '
        'p complessivo = ${MetaResult.pValue(py2, pse).toStringAsFixed(4)}', 30, axisY + 50, size: 14, maxW: 1040);
    final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
    final b = await img.toByteData(format: ui.ImageByteFormat.png);
    return b?.buffer.asUint8List();
  }

  static Future<void> show(BuildContext context, Workbook wb, SheetData s, CellRange rg, void Function(SheetData) addSheet) async {
    var measure = 'OR';
    if (rg.width == 5) {
      final v = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(title: const Text('Misura di effetto'), children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'OR'), child: const Text('Odds ratio (OR)')),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'RR'), child: const Text('Rischio relativo (RR)')),
        ]),
      );
      if (v == null) return;
      measure = v;
    }
    final m = fromRange(wb, s, rg, measure: measure);
    if (!context.mounted) return;
    if (m == null) {
      _snack(context, 'Seleziona almeno 2 studi: Studio + eventi I, totale I, eventi C, totale C (oppure effetto + IC, oppure media/DS/N per gruppo)');
      return;
    }
    var random = true;
    var png = await render(m, random: random);
    if (!context.mounted || png == null) return;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Forest plot'),
          content: SizedBox(width: 900, child: InteractiveViewer(child: Image.memory(png!))),
          actions: [
            TextButton(
              onPressed: () async {
                random = !random;
                png = await render(m, random: random);
                setS(() {});
              },
              child: Text(random ? 'Mostra effetto fisso' : 'Mostra effetto casuale'),
            ),
            TextButton(
              onPressed: () {
                final r = SheetData('Risultati metanalisi');
                final rows = [
                  ['Misura', m.label],
                  ['Studi', '${m.studies.length}'],
                  ['Effetto fisso (IV)', m.fmt(m.fixed, m.fixedSe)],
                  ['Effetto casuale (DerSimonian-Laird)', m.fmt(m.random, m.randomSe)],
                  ['p (effetto casuale)', MetaResult.pValue(m.random, m.randomSe).toStringAsFixed(4)],
                  ['I² (%)', m.i2.toStringAsFixed(1)],
                  ['τ²', m.tau2.toStringAsFixed(4)],
                  ['Q (p)', '${m.q.toStringAsFixed(2)} (${m.pQ.toStringAsFixed(3)})'],
                ];
                for (var i = 0; i < rows.length; i++) {
                  r.cells[cellName(0, i)] = Cell(raw: rows[i][0], style: CellStyleData(bold: true));
                  r.cells[cellName(1, i)] = Cell(raw: rows[i][1]);
                }
                r.colW.addAll({0: 280, 1: 240});
                addSheet(r);
                Navigator.pop(ctx);
              },
              child: const Text('Salva i risultati in un foglio'),
            ),
            TextButton(
              onPressed: () async {
                final f = File('${(await getTemporaryDirectory()).path}/Forest plot.png');
                await f.writeAsBytes(png!);
                await Share.shareXFiles([xFile(f.path)]);
              },
              child: const Text('Condividi'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// 35. Zotero ed esportazione della bibliografia (RIS / BibTeX)

class Zotero {
  static Future<(String, String)?> creds(BuildContext context, {bool ask = false}) async {
    final st = await Storage.instance.loadSettings();
    var id = '${st['zoteroUser'] ?? ''}', key = '${st['zoteroKey'] ?? ''}';
    if (ask || id.isEmpty || key.isEmpty) {
      if (!context.mounted) return null;
      final a = TextEditingController(text: id), b = TextEditingController(text: key);
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Collega Zotero'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Su zotero.org → Impostazioni → Feeds/API trovi il tuo ID utente e puoi creare una chiave in sola lettura.'),
            TextField(controller: a, decoration: const InputDecoration(labelText: 'ID utente (numero)')),
            TextField(controller: b, decoration: const InputDecoration(labelText: 'Chiave API')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Collega')),
          ],
        ),
      );
      if (ok != true) return null;
      id = a.text.trim();
      key = b.text.trim();
      await Storage.instance.saveSettings({'zoteroUser': id, 'zoteroKey': key});
    }
    return (id, key);
  }

  static Future<void> screen(BuildContext context) async {
    final c = await creds(context);
    if (c == null || !context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _ZoteroScreen(user: c.$1, apiKey: c.$2)));
  }

  static String ris(List<Map<String, dynamic>> src) {
    final b = StringBuffer();
    for (final s in src) {
      b.writeln('TY  - JOUR');
      b.writeln('TI  - ${s['title'] ?? ''}');
      for (final a in (s['authors'] as List?) ?? []) {
        b.writeln('AU  - $a');
      }
      if ('${s['journal'] ?? ''}'.isNotEmpty) b.writeln('JO  - ${s['journal']}');
      if ('${s['year'] ?? ''}'.isNotEmpty) b.writeln('PY  - ${s['year']}');
      if ('${s['doi'] ?? ''}'.isNotEmpty) b.writeln('DO  - ${s['doi']}');
      b.writeln('ER  - ');
      b.writeln();
    }
    return b.toString();
  }

  static String bibtex(List<Map<String, dynamic>> src) {
    final b = StringBuffer();
    var i = 0;
    for (final s in src) {
      i++;
      final first = (((s['authors'] as List?) ?? []).firstOrNull ?? 'anon').toString().split(' ').first.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
      b.writeln('@article{$first${s['year'] ?? ''}_$i,');
      b.writeln('  title = {${s['title'] ?? ''}},');
      b.writeln('  author = {${((s['authors'] as List?) ?? []).join(' and ')}},');
      if ('${s['journal'] ?? ''}'.isNotEmpty) b.writeln('  journal = {${s['journal']}},');
      if ('${s['year'] ?? ''}'.isNotEmpty) b.writeln('  year = {${s['year']}},');
      if ('${s['doi'] ?? ''}'.isNotEmpty) b.writeln('  doi = {${s['doi']}},');
      b.writeln('}');
      b.writeln();
    }
    return b.toString();
  }

  static Future<void> exportSources(BuildContext context) async {
    final src = [for (final m in await Storage.instance.list()) if (m.source != null) {...m.source!, 'title': m.source!['title'] ?? m.title}];
    if (!context.mounted) return;
    if (src.isEmpty) {
      _snack(context, 'Nessuna fonte da esportare');
      return;
    }
    final fmt = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(title: const Text('Formato'), children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'ris'), child: const Text('RIS (Zotero, Mendeley, EndNote)')),
        SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'bib'), child: const Text('BibTeX (LaTeX)')),
      ]),
    );
    if (fmt == null) return;
    final f = File('${(await getTemporaryDirectory()).path}/Fonti Folio.${fmt == 'ris' ? 'ris' : 'bib'}');
    await f.writeAsString(fmt == 'ris' ? ris(src) : bibtex(src));
    await Share.shareXFiles([xFile(f.path)]);
  }
}

class _ZoteroScreen extends StatefulWidget {
  const _ZoteroScreen({required this.user, required this.apiKey});
  final String user, apiKey;
  @override
  State<_ZoteroScreen> createState() => _ZoteroScreenState();
}

class _ZoteroScreenState extends State<_ZoteroScreen> {
  List<Map<String, dynamic>> _items = [];
  bool _busy = true;
  String? _err;
  String _q = '';

  Map<String, String> get _h => {'Zotero-API-Key': widget.apiKey, 'Zotero-API-Version': '3'};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final out = <Map<String, dynamic>>[];
      for (var start = 0; start < 1000; start += 100) {
        final r = await http.get(
            Uri.parse('https://api.zotero.org/users/${widget.user}/items/top?format=json&limit=100&start=$start&sort=dateModified'),
            headers: _h);
        if (r.statusCode != 200) throw 'Zotero risponde ${r.statusCode}: controlla ID e chiave';
        final l = (jsonDecode(r.body) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        out.addAll(l);
        if (l.length < 100) break;
      }
      setState(() {
        _items = out;
        _busy = false;
      });
    } catch (e) {
      setState(() {
        _err = '$e';
        _busy = false;
      });
    }
  }

  Map<String, dynamic> _meta(Map<String, dynamic> it) {
    final d = Map<String, dynamic>.from(it['data'] as Map);
    final authors = [
      for (final c in (d['creators'] as List?) ?? [])
        '${(c as Map)['lastName'] ?? c['name'] ?? ''} ${('${c['firstName'] ?? ''}').split(' ').where((x) => x.isNotEmpty).map((x) => x[0]).join()}'.trim()
    ];
    final year = RegExp(r'\d{4}').firstMatch('${d['date'] ?? ''}')?.group(0) ?? '';
    final a = authors.length > 6 ? '${authors.take(6).join(', ')}, et al' : authors.join(', ');
    return {
      'title': '${d['title'] ?? ''}',
      'authors': authors,
      'journal': '${d['publicationTitle'] ?? ''}',
      'year': year,
      'doi': '${d['DOI'] ?? ''}',
      'citation': [if (a.isNotEmpty) '$a.', '${d['title']}.', if ('${d['publicationTitle'] ?? ''}'.isNotEmpty) '${d['publicationTitle']}. $year.', if ('${d['DOI'] ?? ''}'.isNotEmpty) 'doi:${d['DOI']}'].join(' '),
      'abstract': '${d['abstractNote'] ?? ''}',
    };
  }

  Future<void> _import(Map<String, dynamic> it) async {
    final meta = _meta(it);
    setState(() => _busy = true);
    try {
      final key = '${it['key']}';
      final ch = await http.get(Uri.parse('https://api.zotero.org/users/${widget.user}/items/$key/children?format=json'), headers: _h);
      String? pdf;
      if (ch.statusCode == 200) {
        for (final a in (jsonDecode(ch.body) as List)) {
          final d = (a as Map)['data'] as Map;
          if (d['contentType'] == 'application/pdf' && '${d['linkMode']}'.startsWith('imported')) {
            final f = await http.get(Uri.parse('https://api.zotero.org/users/${widget.user}/items/${a['key']}/file'), headers: _h);
            if (f.statusCode == 200) {
              final p = File('${(await getTemporaryDirectory()).path}/zotero_$key.pdf');
              await p.writeAsBytes(f.bodyBytes);
              pdf = p.path;
            }
            break;
          }
        }
      }
      if (pdf != null) {
        final nb = await Storage.instance.importPdf(pdf, meta['title'] as String);
        nb.source = meta;
        if (!nb.tags.contains('Fonte')) nb.tags.add('Fonte');
        await Storage.instance.save(nb);
      } else {
        final nb = await Storage.instance.createDoc(meta['title'] as String, [
          {'insert': '${meta['title']}\n', 'attributes': {'header': 1}},
          {'insert': '${meta['citation']}\n\n${meta['abstract']}\n'},
        ]);
        nb.source = meta;
        nb.tags.add('Fonte');
        await Storage.instance.save(nb);
      }
      if (mounted) _snack(context, pdf != null ? 'Importato con il PDF tra le Fonti' : 'Importato (senza PDF allegato) tra le Fonti');
    } catch (e) {
      if (mounted) _snack(context, 'Importazione non riuscita: $e');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final list = _items
        .where((it) => (it['data'] as Map)['itemType'] != 'attachment' && (it['data'] as Map)['itemType'] != 'note')
        .where((it) => _q.isEmpty || '${(it['data'] as Map)['title']}'.toLowerCase().contains(_q))
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Zotero'), actions: [
        IconButton(tooltip: 'Cambia chiave', icon: const Icon(Icons.key_outlined), onPressed: () => Zotero.creds(context, ask: true)),
      ]),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Cerca nella libreria', border: OutlineInputBorder()),
              onChanged: (v) => setState(() => _q = v.toLowerCase())),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_err != null) Padding(padding: const EdgeInsets.all(16), child: Text(_err!)),
        Expanded(
          child: ListView(children: [
            for (final it in list)
              ListTile(
                title: Text('${(it['data'] as Map)['title']}', maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${it['meta']?['creatorSummary'] ?? ''} ${it['meta']?['parsedDate'] ?? ''}'),
                trailing: IconButton(icon: const Icon(Icons.download_outlined), tooltip: 'Importa tra le Fonti', onPressed: _busy ? null : () => _import(it)),
              ),
          ]),
        ),
      ]),
    );
  }
}

// =============================================================================
// 36. Lettore di linee guida → tabella delle raccomandazioni

class GuidelineReader {
  static Future<String?> run(BuildContext context, String title, Future<List<(int, String)>> Function() pages) async {
    final out = await showDialog<String>(context: context, barrierDismissible: false, builder: (_) => _GuidelineProgress(title: title, pages: pages));
    return out;
  }
}

class _GuidelineProgress extends StatefulWidget {
  const _GuidelineProgress({required this.title, required this.pages});
  final String title;
  final Future<List<(int, String)>> Function() pages;
  @override
  State<_GuidelineProgress> createState() => _GuidelineProgressState();
}

class _GuidelineProgressState extends State<_GuidelineProgress> {
  String _msg = 'Leggo il documento…';

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    try {
      final pages = await widget.pages();
      final chunks = <String>[];
      var cur = StringBuffer();
      for (final p in pages) {
        final t = '[pagina ${p.$1}]\n${p.$2}\n';
        if (cur.length + t.length > 24000 && cur.isNotEmpty) {
          chunks.add(cur.toString());
          cur = StringBuffer();
        }
        cur.write(t);
      }
      if (cur.isNotEmpty) chunks.add(cur.toString());
      final rows = <Map>[];
      for (var i = 0; i < chunks.length && i < 12; i++) {
        setState(() => _msg = 'Estraggo le raccomandazioni (${i + 1} di ${math.min(12, chunks.length)})…');
        final a = await AiQuick.ask(
            'Estrai fedelmente le raccomandazioni da linee guida mediche. Non inventare: copia il senso della raccomandazione. Rispondi solo in JSON.',
            'Dal testo seguente estrai tutte le raccomandazioni come array JSON: [{"argomento": "...", "raccomandazione": "...", "forza": "es. forte/debole, 1/2, A/B", '
                '"evidenza": "es. alta/moderata/bassa, A/B/C", "pagina": n}]. Se non ce ne sono: [].\n\n${chunks[i]}');
        try {
          rows.addAll((jsonDecode(a.substring(a.indexOf('['), a.lastIndexOf(']') + 1)) as List).map((e) => e as Map));
        } catch (_) {}
      }
      if (rows.isEmpty) throw 'Nessuna raccomandazione trovata';
      final s = SheetData('Raccomandazioni');
      const cols = ['Argomento', 'Raccomandazione', 'Forza', 'Livello di evidenza', 'Pagina'];
      for (var c = 0; c < cols.length; c++) {
        s.cells[cellName(c, 0)] = Cell(raw: cols[c], style: _head(0xFF1D6F42));
      }
      for (var i = 0; i < rows.length; i++) {
        final r = rows[i];
        final v = ['${r['argomento'] ?? ''}', '${r['raccomandazione'] ?? ''}', '${r['forza'] ?? ''}', '${r['evidenza'] ?? ''}', '${r['pagina'] ?? ''}'];
        for (var c = 0; c < v.length; c++) {
          s.cells[cellName(c, i + 1)] = Cell(raw: v[c], style: c == 1 ? CellStyleData(wrap: true) : null);
        }
      }
      s.colW.addAll({0: 180, 1: 560, 2: 120, 3: 150, 4: 70});
      s.freezeR = 1;
      s.tables.add(TableDef('Raccomandazioni', 'A1:E${rows.length + 1}'));
      final nb = await Storage.instance.createOffice('sheet', 'Raccomandazioni · ${widget.title}', Workbook([s]).toJson());
      if (mounted) Navigator.pop(context, nb.id);
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        _snack(context, 'Estrazione non riuscita: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        content: Row(children: [const CircularProgressIndicator(), const SizedBox(width: 16), Expanded(child: Text(_msg))]),
      );
}
