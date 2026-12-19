import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai.dart' show NotebookMaterial;
import 'editor_controller.dart';
import 'extras.dart' show ReadAloud, StudyReminder, Dictation;
import 'folio_plus.dart' show VocabStore, VocabEntry;
import 'german_tools.dart';
import 'io.dart';
import 'media_cache.dart';
import 'models.dart';
import 'more_features.dart' show Doubts;
import 'search_index.dart';
import 'formulas.dart' show cellName;
import 'sheet_model.dart';
import 'slides_model.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'v32_tools.dart' show notebookText;

// =============================================================================
// Strumenti della versione 3.3 (idee 62–100)

void _snack(BuildContext c, String t) => ScaffoldMessenger.maybeOf(c)?.showSnackBar(SnackBar(content: Text(t)));

// -----------------------------------------------------------------------------
// 65. "?" a margine → lista di domande per il tutor

class MarginQuestions {
  static Future<void> run(BuildContext context, EditorController ctl, MediaCache media) async {
    final found = await withProgress(context, 'Cerco le domande con "?"…', () async {
      await ctl.saveNow();
      await SearchIndex.update(ctl.notebook, media);
      final texts = await SearchIndex.texts(ctl.notebook.id);
      final out = <(String, int)>[];
      for (var i = 0; i < ctl.notebook.pages.length; i++) {
        final t = texts[ctl.notebook.pages[i].id] ?? '';
        for (final l in t.split('\n')) {
          final s = l.trim();
          if (s.contains('?') && s.replaceAll(RegExp(r'[?\s]'), '').length >= 3) out.add((s, i));
        }
      }
      return out;
    });
    if (found == null || !context.mounted) return;
    if (found.isEmpty) {
      _snack(context, 'Nessuna riga con "?" negli appunti di questo quaderno');
      return;
    }
    final sel = List<bool>.filled(found.length, true);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          title: Text('${found.length} domande trovate'),
          content: SizedBox(
            width: 460,
            height: 420,
            child: ListView(children: [
              for (var i = 0; i < found.length; i++)
                CheckboxListTile(
                  value: sel[i],
                  onChanged: (v) => setS(() => sel[i] = v ?? false),
                  title: Text(found[i].$1),
                  subtitle: Text('pagina ${found[i].$2 + 1}'),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Aggiungi ai dubbi per il tutor')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final l = await Doubts.load();
    final have = l.map((e) => '${e['t']}').toSet();
    var n = 0;
    for (var i = 0; i < found.length; i++) {
      if (!sel[i] || have.contains(found[i].$1)) continue;
      l.insert(0, {
        't': found[i].$1,
        'w': '${ctl.notebook.title} · pagina ${found[i].$2 + 1}',
        'nb': ctl.notebook.id,
        'p': found[i].$2,
        'ts': DateTime.now().millisecondsSinceEpoch,
        'ok': false
      });
      n++;
    }
    await Doubts.save(l);
    if (context.mounted) _snack(context, '$n domande aggiunte ai Dubbi per il tutor');
  }
}

// -----------------------------------------------------------------------------
// 67. Lettura guidata riga per riga (a velocità regolabile)

class GuidedReading extends StatefulWidget {
  const GuidedReading({super.key, required this.title, required this.lines});
  final String title;
  final List<String> lines;

  static Future<void> open(BuildContext context, EditorController ctl, MediaCache media, int fromPage) async {
    await ctl.saveNow();
    if (!context.mounted) return;
    final lines = await withProgress(context, 'Preparo il testo…', () async {
      await SearchIndex.update(ctl.notebook, media);
      final texts = await SearchIndex.texts(ctl.notebook.id);
      final out = <String>[];
      for (var i = fromPage; i < ctl.notebook.pages.length && out.length < 4000; i++) {
        final t = texts[ctl.notebook.pages[i].id] ?? '';
        for (final l in t.split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty)) {
          // paragrafi lunghi (testo digitato, PDF): una frase alla volta
          if (l.length <= 140) {
            out.add(l);
          } else {
            out.addAll(l.split(RegExp(r'(?<=[.!?;:])\s+')).map((e) => e.trim()).where((e) => e.isNotEmpty));
          }
        }
      }
      return out;
    });
    if (!context.mounted) return;
    if (lines == null || lines.isEmpty) {
      _snack(context, 'Non trovo testo da leggere da questa pagina in poi');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => GuidedReading(title: ctl.notebook.title, lines: lines)));
  }

  @override
  State<GuidedReading> createState() => _GuidedReadingState();
}

class _GuidedReadingState extends State<GuidedReading> {
  int _i = 0;
  double _wpm = 220;
  Timer? _t;
  final _sc = ScrollController();

  void _play() {
    _t?.cancel();
    void step() {
      if (!mounted || _i >= widget.lines.length - 1) {
        setState(() => _t = null);
        return;
      }
      final words = widget.lines[_i].split(RegExp(r'\s+')).length;
      _t = Timer(Duration(milliseconds: (words * 60000 / _wpm).round().clamp(350, 12000)), () {
        setState(() => _i++);
        _scrollTo();
        step();
      });
    }

    setState(() {});
    step();
  }

  void _scrollTo() {
    if (_sc.hasClients) {
      _sc.animateTo(math.max(0, _i * 46.0 - 160), duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playing = _t != null;
    return Scaffold(
      appBar: AppBar(title: Text('Lettura guidata · ${widget.title}')),
      body: Column(children: [
        Expanded(
          child: ListView.builder(
            controller: _sc,
            itemCount: widget.lines.length,
            itemBuilder: (_, i) => InkWell(
              onTap: () => setState(() => _i = i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                color: i == _i ? Theme.of(context).colorScheme.primaryContainer : Colors.transparent,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                child: Text(widget.lines[i],
                    style: TextStyle(
                        fontSize: 17,
                        height: 1.4,
                        color: i == _i ? null : (i < _i ? Theme.of(context).disabledColor : Theme.of(context).textTheme.bodyMedium?.color?.withOpacity(0.55)))),
              ),
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(children: [
              IconButton(onPressed: () => setState(() => _i = math.max(0, _i - 1)), icon: const Icon(Icons.skip_previous_rounded)),
              FilledButton(
                  onPressed: () {
                    if (playing) {
                      _t?.cancel();
                      setState(() => _t = null);
                    } else {
                      _play();
                    }
                  },
                  child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded)),
              IconButton(
                  onPressed: () => setState(() => _i = math.min(widget.lines.length - 1, _i + 1)), icon: const Icon(Icons.skip_next_rounded)),
              Expanded(
                child: Slider(
                    value: _wpm,
                    min: 120,
                    max: 500,
                    divisions: 19,
                    label: '${_wpm.round()} parole/min',
                    onChanged: (v) => setState(() => _wpm = v)),
              ),
              Text('${_wpm.round()}/min'),
            ]),
          ),
        ),
      ]),
    );
  }
}

// -----------------------------------------------------------------------------
// 70 + 83. Scadenze: specializzazione (corsi, ACLS/ATLS, esami) e documenti

class Scadenze extends StatefulWidget {
  const Scadenze({super.key});
  static const cats = {
    'spec': ('Specializzazione', Icons.school_outlined),
    'cert': ('Certificazioni (ACLS, ATLS, PALS…)', Icons.workspace_premium_outlined),
    'doc': ('Documenti (permesso, passaporto, assicurazione…)', Icons.badge_outlined),
    'altro': ('Altro', Icons.event_outlined),
  };
  /// Promemoria a 30, 7 e 1 giorno prima (Android; sugli altri il calendario).
  static Future<void> schedule(List<Map<String, dynamic>> l) async {
    for (final e in l) {
      final d = DateTime.fromMillisecondsSinceEpoch(e['d'] as int);
      final base = 8000 + ('${e['t']}${e['d']}'.hashCode.abs() % 5000) * 3;
      var k = 0;
      for (final before in const [30, 7, 1]) {
        final at = DateTime(d.year, d.month, d.day, 9).subtract(Duration(days: before));
        if (at.isAfter(DateTime.now())) {
          try {
            await StudyReminder.once(base + k, 'Scadenza tra $before ${before == 1 ? 'giorno' : 'giorni'}', '${e['t']}', at);
          } catch (_) {}
        }
        k++;
      }
    }
  }

  /// Aggiunge una scadenza da un altro punto dell'app (es. documento scansionato).
  static Future<void> add(String title, DateTime d, String cat) async {
    final st = await Storage.instance.loadSettings();
    final l = [for (final e in (st['scadenze'] as List? ?? [])) Map<String, dynamic>.from(e as Map)];
    l.add({'t': title, 'd': d.millisecondsSinceEpoch, 'c': cat});
    l.sort((a, b) => (a['d'] as int).compareTo(b['d'] as int));
    await Storage.instance.saveSettings({'scadenze': l});
    await schedule(l);
  }

  @override
  State<Scadenze> createState() => _ScadenzeState();
}

class _ScadenzeState extends State<Scadenze> {
  List<Map<String, dynamic>> _l = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final st = await Storage.instance.loadSettings();
    setState(() => _l = [for (final e in (st['scadenze'] as List? ?? [])) Map<String, dynamic>.from(e as Map)]);
  }

  Future<void> _save() async {
    _l.sort((a, b) => (a['d'] as int).compareTo(b['d'] as int));
    await Storage.instance.saveSettings({'scadenze': _l});
    await Scadenze.schedule(_l);
    if (mounted) setState(() {});
  }

  Future<void> _edit([Map<String, dynamic>? e]) async {
    final t = TextEditingController(text: '${e?['t'] ?? ''}');
    var d = e == null ? DateTime.now().add(const Duration(days: 30)) : DateTime.fromMillisecondsSinceEpoch(e['d'] as int);
    var cat = '${e?['c'] ?? 'spec'}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          title: Text(e == null ? 'Nuova scadenza' : 'Modifica scadenza'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: t, autofocus: true, decoration: const InputDecoration(labelText: 'Cosa scade (es. ACLS, permesso di soggiorno)')),
            DropdownButtonFormField<String>(
              value: cat,
              items: [for (final k in Scadenze.cats.keys) DropdownMenuItem(value: k, child: Text(Scadenze.cats[k]!.$1, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setS(() => cat = v ?? cat),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Data: ${d.day}/${d.month}/${d.year}'),
              trailing: const Icon(Icons.event),
              onTap: () async {
                final x = await showDatePicker(context: c, initialDate: d, firstDate: DateTime(2020), lastDate: DateTime(2045));
                if (x != null) setS(() => d = x);
              },
            ),
          ]),
          actions: [
            if (e != null)
              TextButton(
                  onPressed: () {
                    _l.remove(e);
                    Navigator.pop(c, true);
                  },
                  child: const Text('Elimina')),
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Salva')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    if (t.text.trim().isNotEmpty && (e == null || _l.contains(e))) {
      if (e != null) _l.remove(e);
      _l.add({'t': t.text.trim(), 'd': DateTime(d.year, d.month, d.day).millisecondsSinceEpoch, 'c': cat});
    }
    await _save();
    if (kIsWeb && mounted) {
      // iPhone: aggiunge l'evento al Calendario con avviso
      await StudyReminder.addEvent('Scadenza: ${t.text.trim()}', d, d.add(const Duration(days: 1)), allDay: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(title: const Text('Scadenze')),
      floatingActionButton: FloatingActionButton.extended(onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Scadenza')),
      body: _l.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Aggiungi corsi, certificazioni (ACLS, ATLS…), esami della specializzazione e documenti '
                  '(permesso di soggiorno, passaporto, assicurazione). Ti avviso 30, 7 e 1 giorno prima.'))
          : ListView(children: [
              for (final e in _l)
                () {
                  final d = DateTime.fromMillisecondsSinceEpoch(e['d'] as int);
                  final days = DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
                  final c = Scadenze.cats['${e['c']}'] ?? Scadenze.cats['altro']!;
                  return ListTile(
                    leading: Icon(c.$2, color: days < 0 ? const Color(0xFFD0393B) : (days <= 30 ? const Color(0xFFE0A030) : null)),
                    title: Text('${e['t']}'),
                    subtitle: Text('${d.day}/${d.month}/${d.year} · ${days < 0 ? 'scaduta da ${-days} giorni' : days == 0 ? 'oggi' : 'tra $days giorni'}'),
                    onTap: () => _edit(e),
                  );
                }(),
            ]),
    );
  }
}

// -----------------------------------------------------------------------------
// 72. Foto di un cartello, modulo o lettera → parole nuove in una pagina Vokabeln

class PhotoVocab {
  static Future<void> run(BuildContext context, EditorController ctl, int afterPage) async {
    final src = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Parole da una foto'), subtitle: Text('Cartello, modulo dell\'ospedale, lettera, menù…')),
          if (!kIsWeb) ListTile(leading: const Icon(Icons.photo_camera_outlined), title: const Text('Scatta una foto'), onTap: () => Navigator.pop(ctx, ImageSource.camera)),
          ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('Dalla galleria'), onTap: () => Navigator.pop(ctx, ImageSource.gallery)),
        ]),
      ),
    );
    if (src == null) return;
    final x = await ImagePicker().pickImage(source: src, maxWidth: 2000, imageQuality: 88);
    if (x == null || !context.mounted) return;
    final known = (await VocabStore.load()).map((v) => v.word.toLowerCase()).toSet();
    if (!context.mounted) return;
    final out = await withProgress(context, 'Leggo la foto…', () async {
      final codec = await ui.instantiateImageCodec(await File(x.path).readAsBytes());
      final fr = await codec.getNextFrame();
      final png = (await fr.image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      fr.image.dispose();
      return AiQuick.ask(
        'Aiuti un medico italiano che impara il tedesco (A1–A2) a Vienna.',
        'Dal testo tedesco in questa foto scegli fino a 13 parole o espressioni utili da imparare (nomi con articolo). '
            'Rispondi SOLO con JSON: [{"art":"der|die|das|","wort":"…","plural":"…","it":"…","bsp":"frase d\'esempio presa dalla foto o simile"}]',
        png: png,
      );
    });
    if (out == null || !context.mounted) return;
    final s = out.indexOf('['), e = out.lastIndexOf(']');
    final rows = s < 0 || e <= s
        ? <Map>[]
        : [for (final m in jsonDecode(out.substring(s, e + 1)) as List) if (m is Map && '${m['wort'] ?? ''}'.isNotEmpty) m];
    rows.removeWhere((r) => known.contains('${r['art'] ?? ''} ${r['wort']}'.trim().toLowerCase()));
    if (rows.isEmpty) {
      _snack(context, 'Nessuna parola nuova trovata');
      return;
    }
    ctl.insertBlankPage(afterPage, template: PageTemplate.deVocab);
    final p = ctl.notebook.pages[afterPage + 1];
    p.bookmark = 'Vokabeln da foto ${DateTime.now().day}/${DateTime.now().month}';
    final w = p.w;
    const m = 36.0;
    final cols = [m, m + 38, m + 200, m + 300, w - m - 26, w - m];
    for (var k = 0; k < rows.length && k < 13; k++) {
      final r = rows[k];
      final y = 102.0 + k * 54 + 6;
      final art = '${r['art'] ?? ''}'.trim();
      void put(double x, double yy, double wd, String t, double fs, int col) {
        if (t.trim().isEmpty) return;
        ctl.addItem(p, PageItem(id: newId(), kind: 'text', x: x, y: yy, w: wd, h: fs * 1.6, text: t, fontSize: fs, color: col));
      }

      put(cols[0] + 3, y, 34, art, 10, GermanTools.articleColor('$art x'));
      put(cols[1] + 3, y, cols[2] - cols[1] - 6, '${r['wort']}', 10, 0xFF1B2A4A);
      put(cols[2] + 3, y, cols[3] - cols[2] - 6, '${r['plural'] ?? ''}', 9, 0xFF4A5568);
      put(cols[3] + 3, y, cols[4] - cols[3] - 6, '${r['it'] ?? ''}', 9.5, 0xFF4A5568);
      put(m + 32, y + 30, w - 2 * m - 34, '${r['bsp'] ?? ''}', 8.5, 0xFF4A5568);
    }
    ctl.pagesChanged();
    _snack(context, '${rows.length} parole nuove nella pagina dopo questa');
  }
}

// -----------------------------------------------------------------------------
// 73. Ripetizione in cuffia: tedesco → pausa → italiano, a ciclo

class VocabListen extends StatefulWidget {
  const VocabListen({super.key});
  @override
  State<VocabListen> createState() => _VocabListenState();
}

class _VocabListenState extends State<VocabListen> {
  List<VocabEntry> _l = [];
  int _i = 0;
  bool _on = false, _shuffle = true, _examples = true;
  double _pause = 2.5;

  @override
  void initState() {
    super.initState();
    VocabStore.load().then((l) {
      if (mounted) setState(() => _l = [...l]);
    });
  }

  @override
  void dispose() {
    _on = false;
    ReadAloud.stop();
    super.dispose();
  }

  Future<void> _wait(int ms) async {
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (_on && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  Future<void> _loop() async {
    if (_l.isEmpty) return;
    if (_shuffle) _l.shuffle();
    setState(() => _on = true);
    while (_on && mounted) {
      final v = _l[_i % _l.length];
      setState(() {});
      await ReadAloud.speakGerman(v.word);
      await _wait(900 + v.word.length * 70 + (_pause * 1000).round());
      if (!_on) break;
      await ReadAloud.speak(v.translation, lang: 'it-IT');
      await _wait(700 + v.translation.length * 65);
      if (_examples && v.example.isNotEmpty && _on) {
        await ReadAloud.speakGerman(v.example);
        await _wait(1200 + v.example.length * 75);
      }
      if (!_on) break;
      await _wait(800);
      _i++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _l.isEmpty ? null : _l[_i % _l.length];
    return Scaffold(
      appBar: AppBar(title: const Text('Ripasso in cuffia')),
      body: _l.isEmpty
          ? const Padding(padding: EdgeInsets.all(24), child: Text('Il Vocabolario tedesco è vuoto: aggiungi parole dalle pagine Vokabeln o dal dizionario.'))
          : Padding(
              padding: const EdgeInsets.all(24),
              child: Column(children: [
                const Spacer(),
                Text(v!.word, style: Theme.of(context).textTheme.headlineMedium, textAlign: TextAlign.center),
                const SizedBox(height: 10),
                Text(v.translation, style: Theme.of(context).textTheme.titleMedium, textAlign: TextAlign.center),
                if (v.example.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(v.example, textAlign: TextAlign.center)),
                const Spacer(),
                Text('${(_i % _l.length) + 1} di ${_l.length}'),
                SwitchListTile(title: const Text('Ordine casuale'), value: _shuffle, onChanged: (x) => setState(() => _shuffle = x)),
                SwitchListTile(title: const Text('Leggi anche gli esempi'), value: _examples, onChanged: (x) => setState(() => _examples = x)),
                Row(children: [
                  const Text('Pausa per ripetere'),
                  Expanded(child: Slider(value: _pause, min: 1, max: 6, divisions: 10, onChanged: (x) => setState(() => _pause = x))),
                  Text('${_pause.toStringAsFixed(1)} s'),
                ]),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: () {
                    if (_on) {
                      setState(() => _on = false);
                      ReadAloud.stop();
                    } else {
                      _loop();
                    }
                  },
                  icon: Icon(_on ? Icons.stop_rounded : Icons.headphones_rounded),
                  label: Text(_on ? 'Ferma' : 'Ascolta (anche a schermo spento con le cuffie)'),
                ),
              ]),
            ),
    );
  }
}

// -----------------------------------------------------------------------------
// 74. Livello di un testo (A1/A2/B1…) e parole che non conosci ancora

class TextLevel {
  static Future<void> run(BuildContext context) async {
    final c = TextEditingController();
    final how = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Che livello è questo testo?'),
        content: TextField(controller: c, minLines: 5, maxLines: 10, decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Incolla un testo tedesco…')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, 'photo'), child: const Text('Da una foto')),
          FilledButton(onPressed: () => Navigator.pop(d, 'text'), child: const Text('Analizza')),
        ],
      ),
    );
    if (how == null || !context.mounted) return;
    Uint8List? png;
    if (how == 'photo') {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 2000);
      if (x == null || !context.mounted) return;
      final codec = await ui.instantiateImageCodec(await File(x.path).readAsBytes());
      final fr = await codec.getNextFrame();
      png = (await fr.image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      fr.image.dispose();
    } else if (c.text.trim().isEmpty) {
      return;
    }
    final known = (await VocabStore.load()).map((v) => v.word).take(800).join(', ');
    if (!context.mounted) return;
    final out = await withProgress(
        context,
        'Analizzo il testo…',
        () => AiQuick.ask(
              'Sei un insegnante di tedesco che valuta testi secondo il QCER (A1–C2).',
              'Valuta il livello QCER del testo tedesco ${png != null ? 'nella foto' : 'qui sotto'} e spiegalo in 2 righe. '
                  'Poi elenca le parole probabilmente NUOVE per uno studente che conosce queste: [$known]. '
                  'Rispondi SOLO con JSON: {"livello":"A2","perche":"…","parole":[{"de":"der …","it":"…"}]}\n\n${png == null ? c.text : ''}',
              png: png,
            ));
    if (out == null || !context.mounted) return;
    final s = out.indexOf('{'), e = out.lastIndexOf('}');
    if (s < 0 || e <= s) return;
    final j = jsonDecode(out.substring(s, e + 1)) as Map;
    final words = [for (final w in (j['parole'] as List? ?? [])) if (w is Map) ('${w['de']}', '${w['it']}')];
    final sel = List<bool>.filled(words.length, true);
    final add = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setS) => AlertDialog(
          title: Text('Livello ${j['livello'] ?? '?'}'),
          content: SizedBox(
            width: 440,
            height: 420,
            child: ListView(children: [
              Text('${j['perche'] ?? ''}'),
              const SizedBox(height: 10),
              if (words.isNotEmpty) const Text('Parole nuove per te:', style: TextStyle(fontWeight: FontWeight.w700)),
              for (var i = 0; i < words.length; i++)
                CheckboxListTile(value: sel[i], onChanged: (v) => setS(() => sel[i] = v ?? false), title: Text(words[i].$1), subtitle: Text(words[i].$2)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Chiudi')),
            if (words.isNotEmpty) FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Aggiungi al vocabolario')),
          ],
        ),
      ),
    );
    if (add != true) return;
    var n = 0;
    for (var i = 0; i < words.length; i++) {
      if (sel[i] && await VocabStore.add(words[i].$1, words[i].$2)) n++;
    }
    if (context.mounted) _snack(context, '$n parole aggiunte al Vocabolario tedesco');
  }
}

// -----------------------------------------------------------------------------
// 87. Pulizia dello spazio: cosa occupa ogni quaderno

/// Tipo di file per la pulizia dello spazio.
String fileKindOf(String n) {
    final l = n.toLowerCase();
    if (l.endsWith('.pdf')) return 'PDF';
    if (RegExp(r'\.(m4a|wav|mp3|aac|ogg|oga|flac)$').hasMatch(l)) return 'Audio';
    if (RegExp(r'\.(mp4|mov|webm|mkv)$').hasMatch(l)) return 'Video';
    if (RegExp(r'\.(png|jpg|jpeg|webp|heic)$').hasMatch(l)) return 'Immagini';
    return 'Altro';
}

class StorageCleanup extends StatefulWidget {
  const StorageCleanup({super.key});
  @override
  State<StorageCleanup> createState() => _StorageCleanupState();
}

class _StorageCleanupState extends State<StorageCleanup> {
  List<(String, String, Map<String, int>)>? _rows;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  static String kindOf(String n) => fileKindOf(n);

  Future<void> _scan() async {
    final out = <(String, String, Map<String, int>)>[];
    for (final m in await Storage.instance.list()) {
      if (m.kind == 'folder') continue;
      final d = await Storage.instance.dirOf(m.id);
      final sizes = <String, int>{};
      if (await d.exists()) {
        await for (final e in d.list(recursive: true)) {
          if (e is! File) continue;
          try {
            final k = kindOf(e.path);
            sizes[k] = (sizes[k] ?? 0) + await e.length();
          } catch (_) {}
        }
      }
      out.add((m.id, m.title, sizes));
    }
    int tot(Map<String, int> s) => s.values.fold(0, (a, b) => a + b);
    out.sort((a, b) => tot(b.$3).compareTo(tot(a.$3)));
    if (mounted) setState(() => _rows = out);
  }

  static String mb(int b) => b >= 1048576 ? '${(b / 1048576).toStringAsFixed(1)} MB' : '${(b / 1024).round()} KB';

  Future<void> _clean(String id, String title, String kind) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Eliminare ${kind.toLowerCase()} da "$title"?'),
        content: Text(kind == 'Audio'
            ? 'Le registrazioni vengono cancellate da questo dispositivo e dal quaderno (le trascrizioni restano). Non si può annullare.'
            : 'I video vengono tolti dalle pagine e cancellati. Non si può annullare.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Elimina')),
        ],
      ),
    );
    if (ok != true) return;
    final nb = await Storage.instance.load(id);
    final dir = (await Storage.instance.dirOf(id)).path;
    var n = 0;
    for (final p in nb.pages) {
      final keep = <PageItem>[];
      for (final it in p.items) {
        final isKind = (kind == 'Audio' && it.kind == 'audio') || (kind == 'Video' && it.kind == 'video');
        if (isKind) {
          try {
            await File('$dir/${it.file}').delete();
          } catch (_) {}
          n++;
          // la trascrizione di un audio resta come testo
          if (it.kind == 'audio' && it.text.trim().isNotEmpty) {
            keep.add(PageItem(id: newId(), kind: 'text', x: it.x, y: it.y, w: 300, h: 40, text: 'Trascrizione: ${it.text.length > 400 ? '${it.text.substring(0, 400)}…' : it.text}', fontSize: 8));
          }
        } else {
          keep.add(it);
        }
      }
      p.items = keep;
    }
    await Storage.instance.save(nb);
    if (mounted) _snack(context, '$n file eliminati');
    await _scan();
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final total = rows == null ? 0 : rows.fold<int>(0, (a, r) => a + r.$3.values.fold(0, (x, y) => x + y));
    return Scaffold(
      appBar: AppBar(title: Text(rows == null ? 'Spazio occupato' : 'Spazio occupato · ${mb(total)}')),
      body: rows == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              for (final r in rows.take(80))
                ExpansionTile(
                  title: Text(r.$2),
                  subtitle: Text('${mb(r.$3.values.fold(0, (a, b) => a + b))} · ${r.$3.entries.where((e) => e.value > 0).map((e) => '${e.key} ${mb(e.value)}').join(' · ')}'),
                  children: [
                    for (final k in const ['Audio', 'Video'])
                      if ((r.$3[k] ?? 0) > 0)
                        ListTile(
                          leading: Icon(k == 'Audio' ? Icons.graphic_eq_rounded : Icons.movie_outlined),
                          title: Text('Elimina ${k.toLowerCase()} (${mb(r.$3[k]!)})'),
                          onTap: () => _clean(r.$1, r.$2, k),
                        ),
                    if (kIsWeb)
                      const ListTile(dense: true, title: Text('Su iPhone/Mac PDF e foto già su Google Drive non occupano spazio sul dispositivo')),
                  ],
                ),
            ]),
    );
  }
}

// -----------------------------------------------------------------------------
// 90. Riepilogo settimanale la domenica (promemoria)

class WeeklyNotice {
  static Future<void> schedule(bool on) async {
    await Storage.instance.saveSettings({'weeklyNotice': on});
    if (kIsWeb || !Platform.isAndroid) return;
    for (var k = 0; k < 6; k++) {
      await StudyReminder.cancel(7900 + k);
    }
    if (!on) return;
    final now = DateTime.now();
    var d = DateTime(now.year, now.month, now.day, 18);
    while (d.weekday != DateTime.sunday || !d.isAfter(now)) {
      d = d.add(const Duration(days: 1));
    }
    for (var k = 0; k < 6; k++) {
      await StudyReminder.once(7900 + k, 'Riepilogo della settimana', 'Cosa hai studiato e cosa ripassare: apri Folio → Ripasso della settimana',
          d.add(Duration(days: 7 * k)));
    }
  }
}

// -----------------------------------------------------------------------------
// 93. Articoli correlati da PubMed (dal DOI o PMID dell'articolo aperto)

class PubMedRelated {
  static const _e = 'https://eutils.ncbi.nlm.nih.gov/entrez/eutils';

  static Future<void> run(BuildContext context, String notebookId, String title) async {
    final text = await notebookText(notebookId, max: 20000);
    final doi = RegExp(r'\b10\.\d{4,9}/[^\s"<>,;]+', caseSensitive: false).firstMatch(text)?.group(0)?.replaceAll(RegExp(r'[.)\]]+$'), '');
    final pmid = RegExp(r'PMID:?\s*(\d{6,9})').firstMatch(text)?.group(1);
    if (!context.mounted) return;
    final c = TextEditingController(text: pmid ?? doi ?? '');
    final q = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Articoli correlati (PubMed)'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'PMID, DOI o titolo dell\'articolo')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Cerca')),
        ],
      ),
    );
    if (q == null || q.isEmpty || !context.mounted) return;
    final res = await withProgress(context, 'Cerco su PubMed…', () async {
      var id = RegExp(r'^\d{6,9}$').hasMatch(q) ? q : null;
      if (id == null) {
        final term = q.startsWith('10.') ? '$q[doi]' : q;
        final r = await http.get(Uri.parse('$_e/esearch.fcgi?db=pubmed&retmode=json&retmax=1&term=${Uri.encodeQueryComponent(term)}'));
        final l = ((jsonDecode(r.body) as Map)['esearchresult'] as Map?)?['idlist'] as List?;
        if (l == null || l.isEmpty) return null;
        id = '${l.first}';
      }
      final lr = await http.get(Uri.parse('$_e/elink.fcgi?dbfrom=pubmed&db=pubmed&linkname=pubmed_pubmed&retmode=json&id=$id'));
      final sets = ((jsonDecode(lr.body) as Map)['linksets'] as List?) ?? [];
      final dbs = sets.isEmpty ? [] : ((sets.first as Map)['linksetdbs'] as List? ?? []);
      final ids = dbs.isEmpty ? [] : (((dbs.first as Map)['links'] as List? ?? []).where((x) => '$x' != id).take(15).toList());
      if (ids.isEmpty) return <(String, String, String)>[];
      final sr = await http.get(Uri.parse('$_e/esummary.fcgi?db=pubmed&retmode=json&id=${ids.join(',')}'));
      final result = (jsonDecode(sr.body) as Map)['result'] as Map;
      return [
        for (final x in ids)
          if (result['$x'] is Map)
            ('$x', '${(result['$x'] as Map)['title']}', '${(result['$x'] as Map)['source']} ${(result['$x'] as Map)['pubdate']}'),
      ];
    });
    if (!context.mounted) return;
    if (res == null) {
      _snack(context, 'Articolo non trovato su PubMed');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Articoli correlati'),
        content: SizedBox(
          width: 480,
          height: 460,
          child: res.isEmpty
              ? const Text('Nessun articolo correlato trovato')
              : ListView(children: [
                  for (final a in res)
                    ListTile(
                      title: Text(a.$2, maxLines: 3, overflow: TextOverflow.ellipsis),
                      subtitle: Text(a.$3),
                      trailing: const Icon(Icons.open_in_new, size: 18),
                      onTap: () => launchUrl(Uri.parse('https://pubmed.ncbi.nlm.nih.gov/${a.$1}/'), mode: LaunchMode.externalApplication),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Chiudi'))],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 97. Quaderno → diapositive (per il journal club)

class NotebookToSlides {
  static Future<String?> run(BuildContext context, EditorController ctl, MediaCache media) async {
    final how = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Diapositive dal quaderno')),
          ListTile(
              leading: const Icon(Icons.auto_awesome_outlined),
              title: const Text('Diapositive di testo dall\'AI'),
              subtitle: const Text('Titolo e punti per ogni argomento, con note per chi presenta'),
              onTap: () => Navigator.pop(ctx, 'ai')),
          ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Ogni pagina come diapositiva'),
              subtitle: const Text('Così come l\'hai scritta'),
              onTap: () => Navigator.pop(ctx, 'pages')),
        ]),
      ),
    );
    if (how == null || !context.mounted) return null;
    final nb = ctl.notebook;
    return withProgress<String?>(context, 'Preparo le diapositive…', () async {
      final deck = Deck(w: 960, h: 540);
      final id = newId();
      final dir = await Storage.instance.dirOf(id);
      await dir.create(recursive: true);
      if (how == 'pages') {
        for (var i = 0; i < nb.pages.length && i < 120; i++) {
          final png = await NotebookMaterial.renderPagePng(nb.pages[i], media, 1400);
          if (png == null) continue;
          final name = 'pagina_${i + 1}_$id.png';
          await File('${dir.path}/$name').writeAsBytes(png);
          final p = nb.pages[i];
          var ih = deck.h - 20, iw = ih * p.w / p.h;
          if (iw > deck.w - 20) {
            iw = deck.w - 20;
            ih = iw * p.h / p.w;
          }
          final s = Slide(id: newId());
          s.items.add(SlideItem(id: newId(), kind: 'image', x: (deck.w - iw) / 2, y: (deck.h - ih) / 2, w: iw, h: ih, file: name));
          deck.slides.add(s);
          deck.media.add(name);
        }
      } else {
        await SearchIndex.update(nb, media);
        final text = await notebookText(nb.id, max: 60000);
        final out = await AiQuick.ask(
          'Prepari presentazioni chiare per un journal club o una lezione di specializzazione in anestesia.',
          'Dagli appunti crea 8–15 diapositive. Rispondi SOLO con JSON: [{"titolo":"…","punti":["…","…"],"note":"cosa dire"}]. '
              'Massimo 5 punti brevi per diapositiva. La prima è il titolo della presentazione, l\'ultima i messaggi chiave.\n\n$text',
        );
        final st = out.indexOf('['), en = out.lastIndexOf(']');
        final list = st < 0 || en <= st ? const [] : jsonDecode(out.substring(st, en + 1)) as List;
        for (var i = 0; i < list.length; i++) {
          final m = list[i] is Map ? list[i] as Map : const {};
          final s = Slide(id: newId(), notes: '${m['note'] ?? ''}');
          final pts = [for (final p in (m['punti'] as List? ?? [])) '$p'];
          if (i == 0) {
            s.items.add(SlideItem(id: newId(), kind: 'text', x: 60, y: 170, w: 840, h: 110, text: '${m['titolo'] ?? nb.title}', size: 40, bold: true, align: 'c'));
            if (pts.isNotEmpty) s.items.add(SlideItem(id: newId(), kind: 'text', x: 60, y: 300, w: 840, h: 80, text: pts.join(' · '), size: 20, align: 'c', color: 0xFF555555));
          } else {
            s.items.add(SlideItem(id: newId(), kind: 'text', x: 50, y: 36, w: 860, h: 70, text: '${m['titolo'] ?? ''}', size: 32, bold: true));
            s.items.add(SlideItem(id: newId(), kind: 'text', x: 60, y: 130, w: 840, h: 370, text: pts.join('\n'), size: 22, bullets: true));
          }
          deck.slides.add(s);
        }
      }
      if (deck.slides.isEmpty) return null;
      final created = await Storage.instance.createOffice('slides', '${nb.title} – diapositive', deck.toJson(), id: id, folder: nb.folder);
      return created.id;
    });
  }
}

// -----------------------------------------------------------------------------
// 98. Piano di studio: i giorni saltati si spostano in avanti

class StudyPlanShift {
  static Future<void> run(BuildContext context) async {
    final plans = (await Storage.instance.list()).where((m) => m.isSheet && RegExp('piano|esame', caseSensitive: false).hasMatch(m.title)).toList();
    if (!context.mounted) return;
    if (plans.isEmpty) {
      _snack(context, 'Nessun piano di studio: crealo da Strumenti → Piano di studio per un esame');
      return;
    }
    final pick = plans.length == 1
        ? plans.first.id
        : await showModalBottomSheet<String>(
            context: context,
            builder: (c) => SafeArea(
              child: ListView(shrinkWrap: true, children: [
                const ListTile(title: Text('Quale piano?')),
                for (final p in plans) ListTile(title: Text(p.title), onTap: () => Navigator.pop(c, p.id)),
              ]),
            ),
          );
    if (pick == null || !context.mounted) return;
    final nb = await Storage.instance.load(pick);
    final wb = Workbook.fromJson(await Storage.instance.loadOffice(pick));
    final s = wb.sheets.first;
    final today = DateTime.now();
    final t0 = DateTime(today.year, today.month, today.day);
    final rows = <(int, DateTime, String, bool)>[];
    for (var r = 1; r < 2000; r++) {
      final a = s.cells[cellName(0, r)]?.raw ?? '';
      final b = s.cells[cellName(1, r)]?.raw ?? '';
      if (a.isEmpty && b.isEmpty) break;
      final m = RegExp(r'DATA\((\d+);(\d+);(\d+)\)').firstMatch(a);
      if (m == null) continue;
      final d = DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
      final done = (s.cells[cellName(2, r)]?.raw ?? '') == 'Sì';
      rows.add((r, d, b, done));
    }
    final missed = rows.where((x) => !x.$4 && x.$2.isBefore(t0)).toList();
    if (missed.isEmpty) {
      if (context.mounted) _snack(context, 'Sei in pari: nessuna attività saltata');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${missed.length} attività saltate'),
        content: const Text('Le sposto a partire da oggi (2 al giorno) e faccio scorrere le successive, senza superare il giorno prima dell\'esame. '
            'Le attività già fatte non cambiano.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Recupera')),
        ],
      ),
    );
    if (ok != true) return;
    // ultimo giorno disponibile = giorno prima dell'ultima data del piano
    final last = rows.map((x) => x.$2).reduce((a, b) => a.isAfter(b) ? a : b);
    var day = t0;
    var usedToday = rows.where((x) => x.$2 == t0 && !x.$4).length;
    final moved = <DateTime, List<String>>{};
    for (final x in missed) {
      while (usedToday >= 2 && day.isBefore(last)) {
        day = day.add(const Duration(days: 1));
        usedToday = rows.where((y) => y.$2 == day && !y.$4).length;
      }
      s.cells[cellName(0, x.$1)] = Cell(raw: '=DATA(${day.year};${day.month};${day.day})', style: CellStyleData(fmt: 'date'));
      (moved[day] ??= []).add(x.$3);
      usedToday++;
    }
    await Storage.instance.saveOffice(nb, wb.toJson());
    for (final d in moved.keys) {
      try {
        await StudyReminder.addEvent('Recupero: ${nb.title}', d, d.add(const Duration(days: 1)), allDay: true, notes: moved[d]!.join('\n'));
      } catch (_) {}
    }
    if (context.mounted) _snack(context, '${missed.length} attività spostate${Platform.isAndroid || kIsWeb ? ' e aggiunte al calendario' : ''}');
  }
}

// -----------------------------------------------------------------------------
// 100. Ricerca vocale

Future<String?> voiceQuery(BuildContext context) async {
  String heard = '';
  final done = Completer<String?>();
  final ok = await Dictation.start((w, fin) {
    heard = w;
    if (fin && !done.isCompleted) done.complete(w);
  });
  if (!ok) {
    if (context.mounted) _snack(context, 'Microfono non disponibile');
    return null;
  }
  if (!context.mounted) return null;
  final res = await showDialog<String>(
    context: context,
    builder: (c) {
      done.future.then((v) {
        if (c.mounted) Navigator.of(c).pop(v);
      });
      return AlertDialog(
        title: const Text('Parla: cosa cerchi?'),
        content: const Row(children: [Icon(Icons.mic_rounded, color: Color(0xFFD0393B)), SizedBox(width: 12), Text('Ti ascolto…')]),
        actions: [
          TextButton(
              onPressed: () {
                Dictation.stop();
                Navigator.pop(c, heard);
              },
              child: const Text('Fatto')),
        ],
      );
    },
  );
  await Dictation.stop();
  final q = (res ?? heard).trim();
  // "trova le dosi del propofol" → "dosi propofol"
  return q.replaceFirst(RegExp(r'^(trova|cerca|mostrami|apri)\s+', caseSensitive: false), '').replaceAll(RegExp(r'\b(il|lo|la|i|gli|le|del|della|dei|delle|di)\b\s*', caseSensitive: false), '').trim();
}

// -----------------------------------------------------------------------------
// 80. Colonna di note a margine: etichetta sulla pagina, testo nella colonna

class MarginNotes {
  static const colors = [0xFFFFD54F, 0xFF81D4FA, 0xFFA5D6A7, 0xFFF48FB1];

  static List<PageItem> of(PageModel p) =>
      p.items.where((i) => i.kind == 'mnote').toList()..sort((a, b) => a.y.compareTo(b.y));

  static Future<void> open(BuildContext context, EditorController ctl, PageModel page,
      {String? focus, void Function(int pageIndex)? goTo}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _MarginNotesSheet(ctl: ctl, page: page, focus: focus, goTo: goTo),
    );
  }

  static Future<(String, int)?> edit(BuildContext context, {String text = '', int color = 0xFFFFD54F}) async {
    final t = TextEditingController(text: text);
    var c = color;
    return showDialog<(String, int)>(
      context: context,
      builder: (dc) => StatefulBuilder(
        builder: (dc, setS) => AlertDialog(
          title: Text(text.isEmpty ? 'Nuova nota a margine' : 'Nota a margine'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: t, autofocus: true, minLines: 3, maxLines: 8, decoration: const InputDecoration(border: OutlineInputBorder())),
            const SizedBox(height: 10),
            Row(children: [
              for (final k in colors)
                GestureDetector(
                  onTap: () => setS(() => c = k),
                  child: Container(
                    width: 28,
                    height: 28,
                    margin: const EdgeInsets.only(right: 10),
                    decoration: BoxDecoration(
                        color: Color(k), shape: BoxShape.circle, border: Border.all(width: c == k ? 3 : 1, color: Colors.black54)),
                  ),
                ),
            ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dc), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(dc, (t.text.trim(), c)), child: const Text('Salva')),
          ],
        ),
      ),
    );
  }
}

class _MarginNotesSheet extends StatefulWidget {
  const _MarginNotesSheet({required this.ctl, required this.page, this.focus, this.goTo});
  final EditorController ctl;
  final PageModel page;
  final String? focus;
  final void Function(int)? goTo;
  @override
  State<_MarginNotesSheet> createState() => _MarginNotesSheetState();
}

class _MarginNotesSheetState extends State<_MarginNotesSheet> {
  bool _all = false;

  Future<void> _add() async {
    final r = await MarginNotes.edit(context);
    if (r == null || r.$1.isEmpty) return;
    final p = widget.page;
    final ex = MarginNotes.of(p);
    final y = ex.isEmpty ? 70.0 : math.min(p.h - 40, ex.last.y + 34);
    widget.ctl.addItem(p, PageItem(id: newId(), kind: 'mnote', x: p.w - 28, y: y, w: 18, h: 18, text: r.$1, color: r.$2));
    setState(() {});
  }

  Future<void> _editNote(PageModel p, PageItem it) async {
    final r = await MarginNotes.edit(context, text: it.text, color: it.color);
    if (r == null) return;
    if (r.$1.isEmpty) {
      widget.ctl.removeItem(p, it.id);
    } else {
      widget.ctl.updateItem(p, it.copyWith()..text = r.$1..color = r.$2);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.ctl.notebook.pages;
    final rows = <(int, PageModel, PageItem)>[
      for (var i = 0; i < pages.length; i++)
        if (_all || pages[i].id == widget.page.id)
          for (final it in MarginNotes.of(pages[i])) (i, pages[i], it),
    ];
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(children: [
          ListTile(
            title: const Text('Note a margine', style: TextStyle(fontWeight: FontWeight.w700)),
            subtitle: const Text('Sulla pagina resta solo un\'etichetta: col lazo la sposti accanto alla riga'),
            trailing: FilledButton.tonalIcon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Nota')),
          ),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Questa pagina')),
              ButtonSegment(value: true, label: Text('Tutto il quaderno')),
            ],
            selected: {_all},
            onSelectionChanged: (v) => setState(() => _all = v.first),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: rows.isEmpty
                ? const Center(child: Text('Nessuna nota a margine'))
                : ListView(children: [
                    for (final r in rows)
                      ListTile(
                        tileColor: r.$3.id == widget.focus ? Color(r.$3.color).withOpacity(0.25) : null,
                        leading: CircleAvatar(radius: 10, backgroundColor: Color(r.$3.color)),
                        title: Text(r.$3.text),
                        subtitle: _all ? Text('Pagina ${r.$1 + 1}') : null,
                        onTap: () => _editNote(r.$2, r.$3),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          if (_all && widget.goTo != null)
                            IconButton(
                                tooltip: 'Vai alla pagina',
                                icon: const Icon(Icons.open_in_new_rounded),
                                onPressed: () {
                                  Navigator.pop(context);
                                  widget.goTo!(r.$1);
                                }),
                          IconButton(
                              tooltip: 'Elimina',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () {
                                widget.ctl.removeItem(r.$2, r.$3.id);
                                setState(() {});
                              }),
                        ]),
                      ),
                  ]),
          ),
        ]),
      ),
    );
  }
}
