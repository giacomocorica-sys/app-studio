import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:googleapis/drive/v3.dart' as drive;

import 'extras.dart' show Dictation, ReadAloud;
import 'io.dart';
import 'models.dart';
import 'paths.dart';
import 'search_index.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'v34_tools.dart' show GuidelineUpdates;
import 'sync.dart';

// =============================================================================
// Strumenti della versione 3.2: interrogazione a voce, controllo privacy,
// indice per argomento, linee guida datate, verifica del backup, app Anestesia,
// timbri.

void _snack(BuildContext c, String t) => ScaffoldMessenger.maybeOf(c)?.showSnackBar(SnackBar(content: Text(t)));

/// Testo di tutte le pagine (riconoscimento della scrittura e testo dei PDF già indicizzati).
Future<String> notebookText(String id, {int max = 40000}) async {
  try {
    final nb = await Storage.instance.load(id);
    final idx = await SearchIndex.texts(id);
    final b = StringBuffer();
    for (var i = 0; i < nb.pages.length && b.length < max; i++) {
      final t = idx[nb.pages[i].id]?.trim() ?? '';
      if (t.isNotEmpty) b.writeln('[Pagina ${i + 1}] $t');
    }
    return b.toString();
  } catch (_) {
    return '';
  }
}

// -----------------------------------------------------------------------------
// 22. Interrogazione a voce: l'AI chiede, tu rispondi a voce, lei valuta.

class VoiceQuiz extends StatefulWidget {
  const VoiceQuiz({super.key, required this.title, required this.material});
  final String title;
  final String material;

  static Future<void> open(BuildContext context, String notebookId, String title) async {
    final text = await withProgress(context, 'Leggo gli appunti…', () => notebookText(notebookId));
    if (!context.mounted) return;
    if (text == null || text.trim().length < 80) {
      _snack(context, 'Servono appunti con un po\' di testo (scrittura riconosciuta o PDF): apri il quaderno e riprova');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => VoiceQuiz(title: title, material: text)));
  }

  @override
  State<VoiceQuiz> createState() => _VoiceQuizState();
}

class _VoiceQuizState extends State<VoiceQuiz> {
  final List<(String, String, String)> _done = []; // domanda, risposta, giudizio
  String? _q;
  String _answer = '';
  bool _busy = false, _listening = false, _speakQ = true;
  int _score = 0;

  @override
  void initState() {
    super.initState();
    _next();
  }

  @override
  void dispose() {
    Dictation.stop();
    ReadAloud.stop();
    super.dispose();
  }

  Future<void> _next() async {
    setState(() {
      _busy = true;
      _answer = '';
      _q = null;
    });
    try {
      final asked = _done.map((d) => d.$1).join(' | ');
      final q = await AiQuick.ask(
        'Sei un professore che interroga oralmente uno specializzando, in italiano, in modo chiaro.',
        'Dagli appunti qui sotto fai UNA domanda d\'esame (aperta, breve, da rispondere a voce in 30–60 secondi). '
            'Non ripetere queste: $asked. Rispondi solo con la domanda.\n\n${widget.material}',
      );
      if (!mounted) return;
      setState(() => _q = q.trim());
      if (_speakQ) await ReadAloud.speak(q, lang: 'it-IT');
    } catch (e) {
      if (mounted) _snack(context, 'Domanda non generata: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _listen() async {
    if (_listening) {
      await Dictation.stop();
      setState(() => _listening = false);
      return;
    }
    await ReadAloud.stop();
    final ok = await Dictation.start((w, done) {
      if (!mounted) return;
      setState(() {
        _answer = w;
        if (done) _listening = false;
      });
    });
    if (!mounted) return;
    if (!ok) {
      _snack(context, 'Microfono non disponibile: puoi scrivere la risposta');
      return;
    }
    setState(() => _listening = true);
  }

  Future<void> _judge() async {
    final q = _q;
    if (q == null || _answer.trim().isEmpty) return;
    await Dictation.stop();
    setState(() {
      _busy = true;
      _listening = false;
    });
    try {
      final r = await AiQuick.ask(
        'Valuti risposte orali di uno specializzando in modo onesto e costruttivo, in italiano, basandoti sugli appunti.',
        'Domanda: $q\nRisposta dello studente: $_answer\n\nValuta da 0 a 10, poi in 3–5 righe: cosa era giusto, cosa mancava, '
            'la risposta ideale in breve. Prima riga solo "Voto: N/10".\n\nAppunti:\n${widget.material}',
      );
      final v = int.tryParse(RegExp(r'Voto:\s*(\d+)').firstMatch(r)?.group(1) ?? '') ?? 0;
      if (!mounted) return;
      setState(() {
        _score += v;
        _done.add((q, _answer, r.trim()));
      });
      if (_speakQ) await ReadAloud.speak(r.split('\n').take(3).join('. '), lang: 'it-IT');
    } catch (e) {
      if (mounted) _snack(context, 'Valutazione non riuscita: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = _done.isNotEmpty && _q == _done.last.$1 ? _done.last : null;
    return Scaffold(
      appBar: AppBar(
        title: Text('Interrogazione · ${widget.title}'),
        actions: [
          IconButton(
              tooltip: _speakQ ? 'Voce attiva' : 'Voce spenta',
              icon: Icon(_speakQ ? Icons.volume_up_outlined : Icons.volume_off_outlined),
              onPressed: () => setState(() => _speakQ = !_speakQ)),
          if (_done.isNotEmpty)
            Center(
                child: Padding(
                    padding: const EdgeInsets.only(right: 16),
                    child: Text('Media ${(_score / _done.length).toStringAsFixed(1)} · ${_done.length} domande'))),
        ],
      ),
      body: ListView(padding: const EdgeInsets.all(18), children: [
        if (_q == null && _busy) const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator())),
        if (_q != null) ...[
          Text('Domanda', style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 6),
          Text(_q!, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 18),
          TextField(
            controller: TextEditingController(text: _answer)..selection = TextSelection.collapsed(offset: _answer.length),
            onChanged: (v) => _answer = v,
            maxLines: 6,
            minLines: 3,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              hintText: _listening ? 'Ti ascolto…' : 'Rispondi a voce (microfono) o scrivi qui',
            ),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 8, children: [
            FilledButton.tonalIcon(
                onPressed: _busy ? null : _listen,
                icon: Icon(_listening ? Icons.stop_rounded : Icons.mic_rounded),
                label: Text(_listening ? 'Ho finito' : 'Rispondi a voce')),
            FilledButton.icon(
                onPressed: _busy || last != null ? null : _judge, icon: const Icon(Icons.grading_rounded), label: const Text('Valuta')),
            OutlinedButton.icon(onPressed: _busy ? null : _next, icon: const Icon(Icons.skip_next_rounded), label: const Text('Altra domanda')),
          ]),
          if (last != null) ...[
            const SizedBox(height: 18),
            Card(child: Padding(padding: const EdgeInsets.all(14), child: SelectableText(last.$3))),
          ],
          if (_busy && _q != null) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
        ],
      ]),
    );
  }
}

// -----------------------------------------------------------------------------
// 27. Controllo privacy: cerca nomi, date di nascita e codici nei testi del
// quaderno prima di usarlo con l'AI o di condividerlo.

class PrivacyCheck {
  static final _patterns = <(String, RegExp)>[
    ('Data (possibile data di nascita)', RegExp(r'\b(0?[1-9]|[12]\d|3[01])[./-](0?[1-9]|1[0-2])[./-](19|20)\d{2}\b')),
    ('Nato/a il, geb., DOB', RegExp(r'\b(nat[oa] il|geb\.|geboren|DOB|data di nascita)\b', caseSensitive: false)),
    ('Titolo + cognome', RegExp(r'\b(Sig\.?|Sig\.ra|Signor[a]?|Herr|Frau|Pz\.?|Paziente)\s+[A-ZÄÖÜ][a-zäöüßàèéìòù]+', caseSensitive: true)),
    ('Codice fiscale', RegExp(r'\b[A-Z]{6}\d{2}[A-Z]\d{2}[A-Z]\d{3}[A-Z]\b')),
    ('Numero di cartella / SVNR', RegExp(r'\b(cartella|SVNR|SV-Nr|Versicherungsnummer|n\.\s*ricovero|Fallnummer)\b[^\n]{0,20}\d{4,}', caseSensitive: false)),
    ('Telefono', RegExp(r'(\+\d{2}\s?)?\b\d{3}[\s/]?\d{6,8}\b')),
    ('Indirizzo', RegExp(r'\b(via|viale|piazza|Straße|Strasse|Gasse|Platz)\s+[A-ZÄÖÜ][^\n,]{2,30}\s\d{1,4}\b', caseSensitive: false)),
  ];

  static List<(String, String, int)> scan(String text) {
    final out = <(String, String, int)>[];
    final pages = text.split(RegExp(r'(?=\[Pagina \d+\])'));
    for (final p in pages) {
      final pm = RegExp(r'^\[Pagina (\d+)\]').firstMatch(p);
      final n = int.tryParse(pm?.group(1) ?? '') ?? 0;
      for (final pat in _patterns) {
        for (final m in pat.$2.allMatches(p)) {
          out.add((pat.$1, m.group(0)!, n));
          if (out.length > 200) return out;
        }
      }
    }
    return out;
  }

  static Future<void> run(BuildContext context, String notebookId, String title) async {
    final text = await withProgress(context, 'Controllo i testi…', () => notebookText(notebookId, max: 400000));
    if (!context.mounted || text == null) return;
    final hits = scan(text);
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(hits.isEmpty ? 'Nessun dato personale trovato' : '${hits.length} possibili dati personali'),
        content: SizedBox(
          width: 460,
          child: hits.isEmpty
              ? Text('In "$title" non ho trovato nomi con titolo, date di nascita, codici fiscali, numeri di cartella, telefoni o indirizzi.\n\n'
                  'Il controllo legge il testo riconosciuto: la scrittura a mano non ancora indicizzata o le immagini potrebbero sfuggire.')
              : ListView(shrinkWrap: true, children: [
                  const Text('Prima di usare l\'AI gratuita o condividere il quaderno, sostituisci questi dati con sigle.\n'),
                  for (final h in hits)
                    ListTile(dense: true, leading: Text('p. ${h.$3}'), title: Text(h.$2), subtitle: Text(h.$1)),
                ]),
        ),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Ok'))],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 42. Indice generale per argomento di tutti i quaderni

class TopicIndex {
  static Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/indice_argomenti.json');

  static Future<void> open(BuildContext context, void Function(String id) openNb) async {
    Map<String, dynamic>? data;
    try {
      final f = await _file();
      if (await f.exists()) data = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    if (!context.mounted) return;
    if (data == null) {
      data = await _build(context);
      if (data == null || !context.mounted) return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _TopicScreen(data: data!, openNb: openNb, rebuild: () => _build(context))));
  }

  static Future<Map<String, dynamic>?> _build(BuildContext context) => withProgress(context, 'Raggruppo i quaderni per argomento…', () async {
        final all = (await Storage.instance.list()).where((m) => m.kind != 'folder').toList();
        if (all.isEmpty) return <String, dynamic>{'topics': []};
        final b = StringBuffer();
        for (final m in all.take(400)) {
          final t = (await notebookText(m.id, max: 300)).replaceAll('\n', ' ');
          b.writeln('${m.id} | ${m.title} | ${m.tags.join(', ')} | ${t.length > 200 ? t.substring(0, 200) : t}');
        }
        final out = await AiQuick.ask(
          'Organizzi la biblioteca di appunti di uno specializzando in anestesia in argomenti chiari.',
          'Raggruppa questi quaderni (id | titolo | tag | inizio del testo) in 5–20 argomenti (es. Vie aeree, Farmacologia, Tedesco, '
              'Ricerca, Personale). Ogni quaderno in UN argomento. Rispondi SOLO con JSON: '
              '{"topics":[{"name":"…","ids":["id1","id2"]}]}\n\n$b',
        );
        final s = out.indexOf('{'), e = out.lastIndexOf('}');
        final j = jsonDecode(out.substring(s, e + 1)) as Map<String, dynamic>;
        j['titles'] = {for (final m in all) m.id: m.title};
        j['at'] = DateTime.now().millisecondsSinceEpoch;
        await (await _file()).writeAsString(jsonEncode(j));
        return j;
      });
}

class _TopicScreen extends StatefulWidget {
  const _TopicScreen({required this.data, required this.openNb, required this.rebuild});
  final Map<String, dynamic> data;
  final void Function(String id) openNb;
  final Future<Map<String, dynamic>?> Function() rebuild;
  @override
  State<_TopicScreen> createState() => _TopicScreenState();
}

class _TopicScreenState extends State<_TopicScreen> {
  late Map<String, dynamic> _d = widget.data;

  @override
  Widget build(BuildContext context) {
    final titles = Map<String, dynamic>.from(_d['titles'] as Map? ?? {});
    final topics = (_d['topics'] as List? ?? []).whereType<Map>().toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Indice per argomento'), actions: [
        IconButton(
            tooltip: 'Rifai l\'indice',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () async {
              final n = await widget.rebuild();
              if (n != null && mounted) setState(() => _d = n);
            }),
      ]),
      body: ListView(children: [
        for (final t in topics)
          ExpansionTile(
            initiallyExpanded: topics.length < 6,
            title: Text('${t['name']}'),
            subtitle: Text('${(t['ids'] as List? ?? []).length} elementi'),
            children: [
              for (final id in (t['ids'] as List? ?? []))
                if (titles.containsKey('$id'))
                  ListTile(
                      leading: const Icon(Icons.menu_book_outlined),
                      title: Text('${titles['$id']}'),
                      onTap: () {
                        Navigator.pop(context);
                        widget.openNb('$id');
                      }),
            ],
          ),
      ]),
    );
  }
}

// -----------------------------------------------------------------------------
// 26. Linee guida con la loro data e l'avviso quando sono vecchie

class GuidelinesView {
  static final _isGuideline = RegExp(r'linee? guida|guideline|leitlinie|empfehlung|consensus|raccomandazion|ESAIC|ASA |SIAARTI|ERC|AHA|DGAI|ÖGARI|NICE|ESC ',
      caseSensitive: false);

  static int? yearOf(String s) {
    final ys = RegExp(r'\b(19[89]\d|20[0-4]\d)\b').allMatches(s).map((m) => int.parse(m.group(0)!)).toList();
    if (ys.isEmpty) return null;
    ys.sort();
    return ys.last;
  }

  /// Le linee guida della libreria: (id, titolo, anno).
  static Future<List<(String, String, int?)>> list() async {
    final all = await Storage.instance.list();
    final items = <(String, String, int?)>[];
    for (final m in all) {
      final tagged = m.tags.any((t) => _isGuideline.hasMatch(t) || t.toLowerCase().contains('linee guida'));
      if (!tagged && !_isGuideline.hasMatch(m.title)) continue;
      var y = yearOf(m.title) ?? yearOf(m.tags.join(' '));
      if (y == null) {
        final t = await notebookText(m.id, max: 3000);
        y = yearOf(t);
      }
      items.add((m.id, m.title, y));
    }
    items.sort((a, b) => (a.$3 ?? 0).compareTo(b.$3 ?? 0));
    return items;
  }

  static Future<void> open(BuildContext context, void Function(String id) openNb) async {
    final items = await list();
    var upd = await GuidelineUpdates.results();
    if (!context.mounted) return;
    final now = DateTime.now().year;
    var checking = '';
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (c) => StatefulBuilder(builder: (c, setS) => Scaffold(
        appBar: AppBar(title: const Text('Le mie linee guida'), actions: [
          if (items.isNotEmpty)
            TextButton.icon(
              icon: checking.isEmpty
                  ? const Icon(Icons.travel_explore_rounded)
                  : const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              label: Text(checking.isEmpty ? 'Ci sono versioni nuove?' : checking),
              onPressed: checking.isNotEmpty
                  ? null
                  : () async {
                      setS(() => checking = 'Controllo…');
                      try {
                        final n = await GuidelineUpdates.check(force: true, progress: (a, b) => setS(() => checking = '$a di $b…'));
                        upd = await GuidelineUpdates.results();
                        if (c.mounted) {
                          ScaffoldMessenger.of(c).showSnackBar(SnackBar(
                              content: Text(n == 0 ? 'Nessuna versione nuova trovata' : '$n linee guida hanno una versione nuova')));
                        }
                      } on NeedsGeminiKey {
                        if (c.mounted) {
                          ScaffoldMessenger.of(c).showSnackBar(const SnackBar(content: Text('Serve la chiave Gemini: Impostazioni → AI')));
                        }
                      }
                      setS(() => checking = '');
                    },
            ),
        ]),
        body: items.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text('Nessuna linea guida trovata. Folio le riconosce dal titolo (linee guida, guideline, Leitlinie, ESAIC, SIAARTI, ERC…) '
                    'o dal tag "linee guida".'))
            : ListView(children: [
                const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text('Le linee guida di più di 5 anni potrebbero essere state aggiornate: controlla la versione più recente.')),
                for (final it in items)
                  ListTile(
                    leading: Icon(
                      it.$3 == null ? Icons.help_outline : (now - it.$3! > 5 ? Icons.warning_amber_rounded : (now - it.$3! > 3 ? Icons.schedule : Icons.verified_outlined)),
                      color: it.$3 == null ? null : (now - it.$3! > 5 ? const Color(0xFFD0393B) : (now - it.$3! > 3 ? const Color(0xFFE0A030) : const Color(0xFF1F8A4C))),
                    ),
                    title: Text(it.$2),
                    subtitle: Text((it.$3 == null
                            ? 'Anno non trovato: aggiungilo al titolo'
                            : '${it.$3} · ${now - it.$3! > 5 ? 'più di 5 anni: verifica se c\'è una versione nuova' : (now - it.$3! > 3 ? 'da ricontrollare presto' : 'recente')}') +
                        ((upd[it.$1] as Map?)?['n'] == true ? '\n🆕 Versione nuova: ${(upd[it.$1] as Map)['i']}' : '')),
                    trailing: (upd[it.$1] as Map?)?['n'] == true ? const Icon(Icons.fiber_new_rounded, color: Color(0xFFD0393B)) : null,
                    isThreeLine: (upd[it.$1] as Map?)?['n'] == true,
                    onTap: () {
                      Navigator.pop(c);
                      openNb(it.$1);
                    },
                  ),
              ]),
      )),
    ));
  }
}

// -----------------------------------------------------------------------------
// 45. Verifica del backup: scarica l'ultimo backup da Drive e controlla che si
// possa ripristinare (senza toccare i quaderni).

class BackupCheck {
  static Future<void> run(BuildContext context) async {
    final sync = SyncService.instance;
    final api = sync.driveApi;
    if (!sync.signedIn || api == null) {
      _snack(context, 'Accedi con Google (icona della nuvola) per controllare il backup su Drive');
      return;
    }
    final res = await withProgress(context, 'Scarico l\'ultimo backup da Drive…', () async {
      final q = await api.files.list(
          q: "name = 'Folio Backup' and mimeType = 'application/vnd.google-apps.folder' and trashed = false", spaces: 'drive');
      if (q.files == null || q.files!.isEmpty) return 'none';
      final folder = q.files!.first.id!;
      final l = await api.files.list(
          q: "'$folder' in parents and trashed = false", orderBy: 'createdTime desc', spaces: 'drive', $fields: 'files(id,name,size,createdTime)');
      final f = (l.files == null || l.files!.isEmpty) ? null : l.files!.first;
      if (f == null) return 'none';
      final m = await api.files.get(f.id!, downloadOptions: drive.DownloadOptions.fullMedia) as drive.Media;
      final bb = BytesBuilder(copy: false);
      await for (final c in m.stream) {
        bb.add(c);
      }
      final bytes = bb.takeBytes();
      final a = ZipDecoder().decodeBytes(bytes);
      final metas = a.files.where((x) => x.isFile && x.name.endsWith('meta.json')).toList();
      var ok = 0, bad = 0;
      final titles = <String>[];
      for (final x in metas) {
        try {
          final j = jsonDecode(utf8.decode(x.content as List<int>)) as Map;
          ok++;
          if (titles.length < 8) titles.add('${j['title'] ?? ''}');
        } catch (_) {
          bad++;
        }
      }
      final local = (await Storage.instance.list()).where((m) => m.kind != 'folder').length;
      return jsonEncode({
        'name': f.name,
        'date': f.createdTime?.toLocal().toString().substring(0, 16) ?? '',
        'mb': (bytes.length / 1048576).toStringAsFixed(1),
        'ok': ok,
        'bad': bad,
        'files': a.files.length,
        'local': local,
        'titles': titles,
      });
    });
    if (!context.mounted || res == null) {
      if (context.mounted) _snack(context, 'Controllo non riuscito: verifica la connessione');
      return;
    }
    if (res == 'none') {
      await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
                title: const Text('Nessun backup su Drive'),
                content: const Text('Non c\'è ancora un backup settimanale. Vuoi farlo adesso?'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c), child: const Text('No')),
                  FilledButton(
                      onPressed: () async {
                        Navigator.pop(c);
                        final r = await sync.weeklyBackup(force: true);
                        if (context.mounted) _snack(context, r == null ? 'Backup non riuscito' : 'Backup salvato su Drive');
                      },
                      child: const Text('Fai il backup')),
                ],
              ));
      return;
    }
    final j = jsonDecode(res) as Map;
    final good = (j['bad'] as int) == 0 && (j['ok'] as int) > 0;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Row(children: [
          Icon(good ? Icons.verified_rounded : Icons.error_outline, color: good ? const Color(0xFF1F8A4C) : const Color(0xFFD0393B)),
          const SizedBox(width: 10),
          Expanded(child: Text(good ? 'Il backup si può ripristinare' : 'Il backup ha problemi')),
        ]),
        content: Text('Ultimo backup: ${j['date']} (${j['mb']} MB)\n'
            'Quaderni leggibili: ${j['ok']}${(j['bad'] as int) > 0 ? ' · danneggiati: ${j['bad']}' : ''}\n'
            'Quaderni su questo dispositivo: ${j['local']}\n\n'
            'Esempi: ${(j['titles'] as List).join(', ')}\n\n'
            '${good ? 'Se perdi il dispositivo, da Impostazioni → Ripristina riprendi tutto da questo file.' : 'Fai subito un nuovo backup e scrivimi con "Segnala un problema".'}'),
        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Ok'))],
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// 23. Apri l'app Anestesia (calcolatore di dosi)

class AnestesiaLink {
  static const _ch = MethodChannel('folio/apps');
  static bool get available => !kIsWeb && Platform.isAndroid;

  static Future<void> open(BuildContext context) async {
    bool ok = false;
    try {
      ok = await _ch.invokeMethod<bool>('launchLabel', {'label': 'anestesia'}) ?? false;
    } catch (_) {}
    if (!ok && context.mounted) _snack(context, 'App Anestesia non trovata su questo telefono');
  }
}

// -----------------------------------------------------------------------------
// 6. Timbri di studio

class StudyStamps {
  static const all = <(String, int)>[
    ('DA RIPASSARE', 0xFFD0393B),
    ('CHIEDERE AL TUTOR', 0xFF6A4BC4),
    ('IMPORTANTE PER L\'ESAME', 0xFFE07B00),
    ('CAPITO ✓', 0xFF1F8A4C),
    ('DUBBIO ?', 0xFF2B5FD9),
    ('VERIFICARE LA DOSE', 0xFFB0004E),
  ];

  static Future<(String, int)?> pick(BuildContext context) => showModalBottomSheet<(String, int)>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(title: Text('Timbro'), subtitle: Text('Si trova poi con la ricerca (es. "da ripassare")')),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Wrap(spacing: 10, runSpacing: 10, children: [
                for (final s in all)
                  InkWell(
                    onTap: () => Navigator.pop(ctx, s),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        border: Border.all(color: Color(s.$2), width: 2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(s.$1, style: TextStyle(color: Color(s.$2), fontWeight: FontWeight.w800, letterSpacing: 0.6)),
                    ),
                  ),
              ]),
            ),
          ]),
        ),
      );
}

// -----------------------------------------------------------------------------
// 9. Segnalibri colorati per tipo

class BookmarkKinds {
  static const kinds = <(String, String, Color)>[
    ('', 'Normale', Color(0xFF8A8F99)),
    ('🔴 ', 'Da ripassare', Color(0xFFD0393B)),
    ('🟢 ', 'Capito', Color(0xFF1F8A4C)),
    ('🟡 ', 'Importante', Color(0xFFE0A030)),
    ('🔵 ', 'Domanda / dubbio', Color(0xFF2B5FD9)),
  ];

  static String strip(String b) {
    for (final k in kinds) {
      if (k.$1.isNotEmpty && b.startsWith(k.$1)) return b.substring(k.$1.length);
    }
    return b;
  }
}

/// Usato dai test: nessuna funzione qui sotto dipende dalla piattaforma.
@visibleForTesting
List<(String, String, int)> privacyScanForTest(String t) => PrivacyCheck.scan(t);

/// Per le pagine con un timbro: elemento di testo pronto.
PageItem stampItem(String text, int color, double x, double y) =>
    PageItem(id: newId(), kind: 'text', x: x, y: y, w: 14 + text.length * 7.2, h: 20, text: text, fontSize: 11, color: color);
