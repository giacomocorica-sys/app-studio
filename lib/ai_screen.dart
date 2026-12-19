import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'ai.dart';
import 'extras.dart';
import 'editor_controller.dart';
import 'media_cache.dart';
import 'storage.dart';

const String _system = '''
Sei l'assistente di studio di Folio. Rispondi sempre in italiano, in modo chiaro e preciso.
Usa solo il materiale del quaderno fornito (testo dei PDF, note e immagini delle pagine con la scrittura a mano).
Quando usi un'informazione indica la pagina tra parentesi, per esempio (p. 3).
Se l'informazione non è nel materiale, dillo chiaramente prima di aggiungere conoscenze generali.
''';

/// AI del quaderno (stile NotebookLM): domande, riassunti, flashcard, quiz.
class AiScreen extends StatefulWidget {
  const AiScreen({
    super.key,
    required this.ctl,
    required this.media,
    required this.currentPage,
    this.initialTab = 0,
    this.wholeNotebook = true,
  });

  /// 0 domande, 1 riassunto, 2 flashcard, 3 quiz
  final int initialTab;
  final bool wholeNotebook;

  final EditorController ctl;
  final MediaCache media;
  final int currentPage;

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  String? _key;
  String _model = '';
  bool _loading = true;
  late bool _wholeNotebook = widget.wholeNotebook;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final s = await Storage.instance.loadSettings();
    setState(() {
      _key = (s['geminiKey'] as String?)?.trim();
      _model = s['geminiModel'] as String? ?? '';
      _loading = false;
    });
  }

  Future<void> _saveSettings() async {
    final s = await Storage.instance.loadSettings();
    s['geminiKey'] = _key;
    s['geminiModel'] = _model;
    await Storage.instance.saveSettings(s);
  }

  List<int> get scope => _wholeNotebook
      ? List<int>.generate(widget.ctl.notebook.pages.length, (i) => i)
      : [widget.currentPage.clamp(0, widget.ctl.notebook.pages.length - 1)];

  GeminiClient get client => GeminiClient(_key!, _model);

  String get _shownModel {
    final a = GeminiClient.activeModel.value;
    return a.isNotEmpty && a != _model ? '$a (al posto di $_model, al limite)' : _model;
  }

  Future<List<Map<String, dynamic>>> material() =>
      NotebookMaterial.parts(widget.ctl.notebook, widget.media, scope);

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_key == null || _key!.isEmpty || _model.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('AI')),
        body: _Setup(
          initialKey: _key ?? '',
          onDone: (k, m) async {
            setState(() {
              _key = k;
              _model = m;
            });
            await _saveSettings();
          },
        ),
      );
    }
    return DefaultTabController(
      length: 4,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('AI del quaderno'),
          actions: [
            PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'key') {
                  setState(() => _key = '');
                } else if (v == 'scope') {
                  setState(() => _wholeNotebook = !_wholeNotebook);
                }
              },
              itemBuilder: (_) => [
                CheckedPopupMenuItem(
                  value: 'scope',
                  checked: _wholeNotebook,
                  child: const Text('Usa tutto il quaderno'),
                ),
                const PopupMenuItem(value: 'key', child: Text('Chiave e modello…')),
              ],
            ),
          ],
          bottom: const TabBar(
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            tabs: [
              Tab(icon: Icon(Icons.chat_outlined), text: 'Domande'),
              Tab(icon: Icon(Icons.subject), text: 'Riassunto'),
              Tab(icon: Icon(Icons.style_outlined), text: 'Flashcard'),
              Tab(icon: Icon(Icons.quiz_outlined), text: 'Quiz'),
            ],
          ),
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: const LinearGradient(colors: [Color(0xFF1B2A4A), Color(0xFF34466E)]),
              ),
              child: Text(
                _wholeNotebook
                    ? 'Materiale: tutto il quaderno · $_shownModel'
                    : 'Materiale: pagina ${widget.currentPage + 1} · $_shownModel',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(color: const Color(0xFFE9DCC0)),
              ),
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _ChatTab(state: this),
                  _SummaryTab(state: this),
                  _FlashcardTab(state: this),
                  _QuizTab(state: this),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------------------------------------------------------
// Configurazione della chiave gratuita

class _Setup extends StatefulWidget {
  const _Setup({required this.initialKey, required this.onDone});
  final String initialKey;
  final Future<void> Function(String key, String model) onDone;

  @override
  State<_Setup> createState() => _SetupState();
}

class _SetupState extends State<_Setup> {
  late final TextEditingController _c = TextEditingController(text: widget.initialKey);
  List<String> _models = [];
  String? _sel;
  String? _err;
  bool _busy = false;

  static String _pickDefault(List<String> models) {
    int score(String m) {
      var s = 0;
      if (m.contains('flash')) s += 50;
      if (m.contains('lite')) s -= 30;
      if (m.contains('image') || m.contains('tts') || m.contains('audio') ||
          m.contains('live') || m.contains('embedding') || m.contains('exp')) {
        s -= 100;
      }
      final v = RegExp(r'gemini-(\d+(?:\.\d+)?)').firstMatch(m)?.group(1);
      if (v != null) s += (double.parse(v) * 10).round();
      if (m.contains('preview')) s -= 5;
      return s;
    }

    final sorted = List.of(models)..sort((a, b) => score(b).compareTo(score(a)));
    return sorted.first;
  }

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final m = await GeminiClient.listModels(_c.text.trim());
      if (m.isEmpty) throw GeminiError('Nessun modello disponibile per questa chiave.');
      setState(() {
        _models = m;
        _sel = _pickDefault(m);
      });
    } catch (e) {
      setState(() => _err = '$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Collega Gemini gratuito', style: t.headlineSmall),
        const SizedBox(height: 12),
        const Text(
            '1. Apri Google AI Studio e accedi con il tuo account Google.\n'
            '2. Premi "Get API key" → "Create API key".\n'
            '3. Non attivare la fatturazione: così resta gratuito e non ti verrà mai addebitato nulla.\n'
            '4. Copia la chiave e incollala qui sotto.'),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.open_in_new),
            label: const Text('Apri Google AI Studio'),
            onPressed: () => launchUrl(Uri.parse('https://aistudio.google.com/apikey'),
                mode: LaunchMode.externalApplication),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _c,
          obscureText: true,
          decoration: const InputDecoration(
              labelText: 'Chiave API Gemini', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ? null : _check,
          child: Text(_busy ? 'Verifica…' : 'Verifica chiave'),
        ),
        if (_err != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_err!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        if (_models.isNotEmpty) ...[
          const SizedBox(height: 20),
          const Text('Modello'),
          DropdownButton<String>(
            isExpanded: true,
            value: _sel,
            items: [for (final m in _models) DropdownMenuItem(value: m, child: Text(m))],
            onChanged: (v) => setState(() => _sel = v),
          ),
          const Text(
              'I modelli "flash" sono veloci e hanno limiti gratuiti generosi. I "pro" sono più potenti ma con pochi utilizzi gratuiti al giorno.'),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _sel == null ? null : () => widget.onDone(_c.text.trim(), _sel!),
            child: const Text('Salva e inizia'),
          ),
        ],
        const SizedBox(height: 24),
        const Text(
            'Nota: con il piano gratuito Google può usare i testi inviati per migliorare i suoi servizi. Non inviare dati identificabili di pazienti.',
            style: TextStyle(fontSize: 12)),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Domande

class _ChatTab extends StatefulWidget {
  const _ChatTab({required this.state});
  final _AiScreenState state;

  @override
  State<_ChatTab> createState() => _ChatTabState();
}

class _ChatTabState extends State<_ChatTab> with AutomaticKeepAliveClientMixin {
  final List<(bool, String)> _msgs = [];
  final List<Map<String, dynamic>> _history = [];
  final TextEditingController _c = TextEditingController();
  bool _busy = false;
  bool _primed = false;

  @override
  bool get wantKeepAlive => true;

  Future<void> _send() async {
    final q = _c.text.trim();
    if (q.isEmpty || _busy) return;
    _c.clear();
    setState(() {
      _msgs.add((true, q));
      _busy = true;
    });
    try {
      if (!_primed) {
        final mat = await widget.state.material();
        _history.add({
          'role': 'user',
          'parts': [
            {'text': 'Ecco il materiale del quaderno:'},
            ...mat,
            {'text': 'Domanda: $q'},
          ],
        });
        _primed = true;
      } else {
        _history.add({
          'role': 'user',
          'parts': [
            {'text': q}
          ]
        });
      }
      final a = await widget.state.client.generate(system: _system, history: _history);
      _history.add({
        'role': 'model',
        'parts': [
          {'text': a}
        ]
      });
      setState(() => _msgs.add((false, a)));
    } catch (e) {
      if (_history.isNotEmpty && _history.last['role'] == 'user') _history.removeLast();
      if (_history.isEmpty) _primed = false;
      setState(() => _msgs.add((false, '⚠️ $e')));
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final cs = Theme.of(context).colorScheme;
    return Column(
      children: [
        Expanded(
          child: _msgs.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Fai una domanda sul quaderno: l\'AI legge il testo dei PDF e la tua scrittura a mano, e indica le pagine.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(12),
                  itemCount: _msgs.length,
                  itemBuilder: (_, i) {
                    final (me, text) = _msgs[i];
                    return Align(
                      alignment: me ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.all(12),
                        constraints: const BoxConstraints(maxWidth: 640),
                        decoration: BoxDecoration(
                          color: me ? cs.primary : cs.surfaceContainerLowest,
                          borderRadius: BorderRadius.only(
                            topLeft: const Radius.circular(20),
                            topRight: const Radius.circular(20),
                            bottomLeft: Radius.circular(me ? 20 : 6),
                            bottomRight: Radius.circular(me ? 6 : 20),
                          ),
                          border: me ? null : Border.all(color: cs.outlineVariant),
                        ),
                        child: SelectableText(text,
                            style: TextStyle(color: me ? cs.onPrimary : cs.onSurface, height: 1.45)),
                      ),
                    );
                  },
                ),
        ),
        if (_busy) const LinearProgressIndicator(),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _c,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    decoration: const InputDecoration(
                      hintText: 'Chiedi qualcosa…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                IconButton.filled(
                    onPressed: _busy ? null : _send, icon: const Icon(Icons.send)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Riassunto

class _SummaryTab extends StatefulWidget {
  const _SummaryTab({required this.state});
  final _AiScreenState state;

  @override
  State<_SummaryTab> createState() => _SummaryTabState();
}

class _SummaryTabState extends State<_SummaryTab> with AutomaticKeepAliveClientMixin {
  String? _text;
  String? _err;
  bool _busy = false;
  String _kind = 'completo';

  @override
  bool get wantKeepAlive => true;

  Future<void> _run() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    final how = {
      'breve': 'un riassunto breve (massimo 10 righe)',
      'completo': 'un riassunto completo e strutturato con titoli e punti elenco',
      'schema': 'uno schema gerarchico dei concetti (mappa concettuale testuale con livelli)',
    }[_kind]!;
    try {
      final mat = await widget.state.material();
      final a = await widget.state.client.generate(system: _system, history: [
        {
          'role': 'user',
          'parts': [
            ...mat,
            {'text': 'Scrivi $how del materiale, citando le pagine.'}
          ]
        }
      ]);
      setState(() => _text = a);
    } catch (e) {
      setState(() => _err = '$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'breve', label: Text('Breve')),
            ButtonSegment(value: 'completo', label: Text('Completo')),
            ButtonSegment(value: 'schema', label: Text('Schema')),
          ],
          selected: {_kind},
          onSelectionChanged: (s) => setState(() => _kind = s.first),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy ? null : _run,
          icon: const Icon(Icons.auto_awesome),
          label: Text(_busy ? 'Sto leggendo il quaderno…' : 'Crea riassunto'),
        ),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
        if (_err != null)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text('⚠️ $_err')),
        if (_text != null)
          Padding(padding: const EdgeInsets.only(top: 16), child: SelectableText(_text!)),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Flashcard con ripetizione spaziata (SM-2)

class Flashcard {
  Flashcard(this.q, this.a, this.page,
      {this.ease = 2.5, this.interval = 0, this.reps = 0, int? due})
      : due = due ?? 0;
  final String q, a;
  final int page;
  double ease;
  int interval; // giorni
  int reps;
  int due; // ms

  Map<String, dynamic> toJson() =>
      {'q': q, 'a': a, 'p': page, 'e': ease, 'i': interval, 'r': reps, 'd': due};
  factory Flashcard.fromJson(Map<String, dynamic> j) => Flashcard(
        j['q'] as String,
        j['a'] as String,
        (j['p'] as num?)?.toInt() ?? 0,
        ease: (j['e'] as num?)?.toDouble() ?? 2.5,
        interval: (j['i'] as num?)?.toInt() ?? 0,
        reps: (j['r'] as num?)?.toInt() ?? 0,
        due: (j['d'] as num?)?.toInt() ?? 0,
      );

  /// grade: 0 = di nuovo, 1 = difficile, 2 = bene, 3 = facile
  void review(int grade) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (grade == 0) {
      reps = 0;
      interval = 0;
      ease = math.max(1.3, ease - 0.2);
      due = now + 60 * 1000;
      return;
    }
    final q = [0, 3, 4, 5][grade];
    ease = math.max(1.3, ease + 0.1 - (5 - q) * (0.08 + (5 - q) * 0.02));
    reps++;
    if (reps == 1) {
      interval = grade == 3 ? 3 : 1;
    } else if (reps == 2) {
      interval = grade == 3 ? 8 : 4;
    } else {
      interval = (interval * ease * (grade == 1 ? 0.7 : grade == 3 ? 1.3 : 1)).round();
    }
    due = now + interval * 86400000;
  }
}

class _FlashcardTab extends StatefulWidget {
  const _FlashcardTab({required this.state});
  final _AiScreenState state;

  @override
  State<_FlashcardTab> createState() => _FlashcardTabState();
}

class _FlashcardTabState extends State<_FlashcardTab> with AutomaticKeepAliveClientMixin {
  List<Flashcard> _cards = [];
  bool _busy = false;
  String? _err;
  Flashcard? _current;
  bool _revealed = false;
  int _count = 15;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<File> _file() async =>
      File('${(await Storage.instance.dirOf(widget.state.widget.ctl.notebook.id)).path}/flashcards.json');

  Future<void> _load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final l = jsonDecode(await f.readAsString()) as List;
        _cards = l.map((e) => Flashcard.fromJson(Map<String, dynamic>.from(e as Map))).toList();
      }
    } catch (_) {}
    _next();
  }

  Future<void> _save() async {
    final f = await _file();
    await f.writeAsString(jsonEncode(_cards.map((c) => c.toJson()).toList()));
    unawaited(StudyReminder.refresh());
  }

  void _next() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final due = _cards.where((c) => c.due <= now).toList()
      ..sort((a, b) => a.due.compareTo(b.due));
    setState(() {
      _current = due.isEmpty ? null : due.first;
      _revealed = false;
    });
  }

  Future<void> _generate({bool fromHighlights = false}) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final List<Map<String, dynamic>> mat;
      if (fromHighlights) {
        final hl = await Highlights.collect(widget.state.widget.ctl.notebook, widget.state.widget.media);
        if (hl.trim().isEmpty) {
          throw 'Non ho trovato testo evidenziato: evidenzia frasi nei PDF o nei testi e riprova.';
        }
        mat = [
          {'text': 'Passaggi che ho evidenziato nel quaderno:\n$hl'}
        ];
      } else {
        mat = (await widget.state.material()).cast<Map<String, dynamic>>();
      }
      final a = await widget.state.client.generate(
        system: _system,
        jsonSchemaHint: 'flashcards',
        history: [
          {
            'role': 'user',
            'parts': [
              ...mat,
              {
                'text':
                    '${fromHighlights ? 'Usa SOLO i passaggi evidenziati. ' : ''}Crea $_count flashcard di studio sui concetti più importanti. Rispondi SOLO con un array JSON di oggetti {"q": domanda, "a": risposta breve, "p": numero di pagina}.'
              }
            ]
          }
        ],
      );
      final l = jsonDecode(_cleanJson(a)) as List;
      final existing = _cards.map((c) => c.q.toLowerCase()).toSet();
      for (final e in l) {
        final m = Map<String, dynamic>.from(e as Map);
        final q = '${m['q'] ?? ''}'.trim();
        if (q.isEmpty || existing.contains(q.toLowerCase())) continue;
        _cards.add(Flashcard(q, '${m['a'] ?? ''}'.trim(), (m['p'] as num?)?.toInt() ?? 0));
      }
      await _save();
      _next();
    } catch (e) {
      setState(() => _err = '$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _grade(int g) async {
    _current?.review(g);
    await _save();
    _next();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final now = DateTime.now().millisecondsSinceEpoch;
    final dueCount = _cards.where((c) => c.due <= now).length;
    final cs = Theme.of(context).colorScheme;
    final c = _current;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('${_cards.length} flashcard · $dueCount da ripassare oggi',
            style: Theme.of(context).textTheme.titleMedium),
        if (Platform.isAndroid) const _ReminderTile(),
        const SizedBox(height: 12),
        if (c != null) ...[
          GestureDetector(
            onTap: () => setState(() => _revealed = true),
            child: Card(
              color: cs.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Text(c.q,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 16),
                    if (_revealed) ...[
                      const Divider(),
                      Text(c.a, textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge),
                      if (c.page > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text('pagina ${c.page}',
                              style: Theme.of(context).textTheme.labelMedium),
                        ),
                    ] else
                      const Text('Tocca per vedere la risposta'),
                  ],
                ),
              ),
            ),
          ),
          if (_revealed)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton(onPressed: () => _grade(0), child: const Text('Di nuovo')),
                  OutlinedButton(onPressed: () => _grade(1), child: const Text('Difficile')),
                  FilledButton.tonal(onPressed: () => _grade(2), child: const Text('Bene')),
                  FilledButton(onPressed: () => _grade(3), child: const Text('Facile')),
                ],
              ),
            ),
        ] else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                _cards.isEmpty
                    ? 'Nessuna flashcard ancora: creale dal quaderno.'
                    : 'Hai finito il ripasso di oggi 🎉',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        const SizedBox(height: 24),
        Row(
          children: [
            const Text('Quante: '),
            Expanded(
              child: Slider(
                value: _count.toDouble(),
                min: 5,
                max: 40,
                divisions: 7,
                label: '$_count',
                onChanged: (v) => setState(() => _count = v.round()),
              ),
            ),
            Text('$_count'),
          ],
        ),
        FilledButton.icon(
          onPressed: _busy ? null : () => _generate(),
          icon: const Icon(Icons.auto_awesome),
          label: Text(_busy ? 'Creo le flashcard…' : 'Crea flashcard dal quaderno'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _generate(fromHighlights: true),
          icon: const Icon(Icons.border_color_rounded),
          label: const Text('Crea flashcard solo dagli evidenziati'),
        ),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
        if (_err != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text('⚠️ $_err')),
        if (_cards.isNotEmpty)
          TextButton(
            onPressed: () async {
              setState(() => _cards.clear());
              await _save();
              _next();
            },
            child: const Text('Elimina tutte le flashcard'),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Quiz

class _QuizQ {
  _QuizQ(this.q, this.options, this.correct, this.explanation, this.page, {this.topic = ''});
  final String q;
  final List<String> options;
  final int correct;
  final String explanation;
  final int page;
  final String topic;
  int? chosen;

  Map<String, dynamic> toJson() => {'q': q, 'o': options, 'c': correct, 'e': explanation, 'p': page, 't': topic};
  factory _QuizQ.fromJson(Map j) => _QuizQ('${j['q']}', ((j['o'] as List?) ?? []).map((x) => '$x').toList(), (j['c'] as num?)?.toInt() ?? 0,
      '${j['e'] ?? ''}', (j['p'] as num?)?.toInt() ?? 0,
      topic: '${j['t'] ?? ''}');
}

class _QuizTab extends StatefulWidget {
  const _QuizTab({required this.state});
  final _AiScreenState state;

  @override
  State<_QuizTab> createState() => _QuizTabState();
}

class _QuizTabState extends State<_QuizTab> with AutomaticKeepAliveClientMixin {
  List<_QuizQ> _qs = [];
  bool _busy = false;
  String? _err;
  int _count = 10;
  String _level = 'intermedio';
  bool _exam = false; // esame: risposte e correzione solo alla consegna
  bool _submitted = false;
  bool _saved = false;
  DateTime? _start;
  Timer? _timer;
  List<Map<String, dynamic>> _history = [];
  List<Map<String, dynamic>> _wrong = [];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<File> _statsFile() async =>
      File('${(await Storage.instance.dirOf(widget.state.widget.ctl.notebook.id)).path}/quiz_stats.json');

  Future<void> _loadStats() async {
    try {
      final f = await _statsFile();
      if (!await f.exists()) return;
      final j = jsonDecode(await f.readAsString()) as Map;
      if (!mounted) return;
      setState(() {
        _history = ((j['h'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _wrong = ((j['w'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      });
    } catch (_) {}
  }

  Future<void> _saveStats() async {
    final f = await _statsFile();
    await f.writeAsString(jsonEncode({'h': _history, 'w': _wrong}));
  }

  void _begin(List<_QuizQ> qs) {
    _timer?.cancel();
    setState(() {
      _qs = qs;
      _submitted = false;
      _saved = false;
      _start = DateTime.now();
    });
    if (_exam) _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_remaining <= Duration.zero && !_submitted) {
        _submit();
      } else {
        setState(() {});
      }
    });
  }

  Duration get _remaining => _start == null ? Duration.zero : Duration(minutes: _qs.length) - DateTime.now().difference(_start!);

  Future<void> _generate() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final mat = await widget.state.material();
      final a = await widget.state.client.generate(
        system: _system,
        jsonSchemaHint: 'quiz',
        history: [
          {
            'role': 'user',
            'parts': [
              ...mat,
              {
                'text': 'Crea un quiz di $_count domande a scelta multipla, livello $_level, sul materiale, coprendo argomenti diversi. '
                    'Rispondi SOLO con un array JSON di oggetti {"q": domanda, "o": [4 opzioni], "c": indice della corretta da 0 a 3, '
                    '"e": spiegazione breve, "p": pagina, "t": argomento in 1-3 parole}.'
              }
            ]
          }
        ],
      );
      final l = jsonDecode(_cleanJson(a)) as List;
      _begin([for (final e in l) _QuizQ.fromJson(e as Map)].where((q) => q.options.length >= 2).toList());
    } catch (e) {
      setState(() => _err = '$e');
    } finally {
      setState(() => _busy = false);
    }
  }

  void _retryWrong() {
    final qs = (_wrong.toList()..shuffle()).take(_count).map((e) => _QuizQ.fromJson(e)).toList();
    if (qs.isEmpty) return;
    _begin(qs);
  }

  void _answer(_QuizQ q, int k) {
    setState(() => q.chosen = k);
    if (!_exam && _qs.every((x) => x.chosen != null)) _submit();
  }

  Future<void> _submit() async {
    _timer?.cancel();
    if (_saved) return;
    setState(() => _submitted = true);
    _saved = true;
    final topics = <String, List<int>>{};
    for (final q in _qs) {
      final t = q.topic.isEmpty ? 'Generale' : q.topic;
      final v = topics[t] ??= [0, 0];
      if (q.chosen == q.correct) v[0]++;
      v[1]++;
      final key = q.q;
      if (q.chosen == q.correct) {
        _wrong.removeWhere((w) => w['q'] == key);
      } else if (!_wrong.any((w) => w['q'] == key)) {
        _wrong.add(q.toJson());
      }
    }
    if (_wrong.length > 300) _wrong = _wrong.sublist(_wrong.length - 300);
    _history.add({
      'ts': DateTime.now().millisecondsSinceEpoch,
      'n': _qs.length,
      'r': _qs.where((q) => q.chosen == q.correct).length,
      'ex': _exam,
      'tp': topics,
    });
    await _saveStats();
    if (mounted) setState(() {});
  }

  Map<String, List<int>> get _topicTotals {
    final out = <String, List<int>>{};
    for (final h in _history) {
      ((h['tp'] as Map?) ?? {}).forEach((k, v) {
        final l = v as List;
        final t = out['$k'] ??= [0, 0];
        t[0] += (l[0] as num).toInt();
        t[1] += (l[1] as num).toInt();
      });
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final th = Theme.of(context);
    final answered = _qs.where((q) => q.chosen != null).length;
    final right = _qs.where((q) => q.chosen == q.correct).length;
    final showResults = _submitted || !_exam;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('Ripasso'), icon: Icon(Icons.school_outlined)),
              ButtonSegment(value: true, label: Text('Esame'), icon: Icon(Icons.timer_outlined)),
            ],
            selected: {_exam},
            onSelectionChanged: (v) => setState(() => _exam = v.first),
          ),
          DropdownButton<int>(
            value: _count,
            items: [for (final n in [5, 10, 20, 30]) DropdownMenuItem(value: n, child: Text('$n domande'))],
            onChanged: (v) => setState(() => _count = v ?? 10),
          ),
          DropdownButton<String>(
            value: _level,
            items: [for (final l in ['base', 'intermedio', 'avanzato']) DropdownMenuItem(value: l, child: Text(l[0].toUpperCase() + l.substring(1)))],
            onChanged: (v) => setState(() => _level = v ?? 'intermedio'),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: _busy ? null : _generate,
              icon: const Icon(Icons.auto_awesome),
              label: Text(_busy ? 'Preparo il quiz…' : (_qs.isEmpty ? 'Crea quiz' : 'Nuovo quiz')),
            ),
          ),
          if (_wrong.isNotEmpty) ...[
            const SizedBox(width: 8),
            OutlinedButton.icon(onPressed: _busy ? null : _retryWrong, icon: const Icon(Icons.replay), label: Text('Errori (${_wrong.length})')),
          ],
        ]),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
        if (_err != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text('⚠️ $_err')),
        if (_qs.isEmpty && _history.isNotEmpty) _stats(th),
        if (_qs.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(children: [
              Expanded(
                child: Text(
                    showResults
                        ? 'Risposte giuste: $right su $answered (${_qs.length} domande)'
                        : 'Risposte date: $answered su ${_qs.length}',
                    style: th.textTheme.titleMedium),
              ),
              if (_exam && !_submitted)
                Text(
                    '${_remaining.inMinutes.clamp(0, 999)}:${(_remaining.inSeconds % 60).clamp(0, 59).toString().padLeft(2, '0')}',
                    style: th.textTheme.titleMedium?.copyWith(color: _remaining.inSeconds < 60 ? th.colorScheme.error : null)),
            ]),
          ),
        if (_submitted)
          Card(
            color: th.colorScheme.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                '${(right * 100 / math.max(1, _qs.length)).round()}% · ${right >= _qs.length * 0.6 ? 'Superato' : 'Da ripassare'}. '
                'Le domande sbagliate finiscono in "Errori" per ripeterle.',
                style: th.textTheme.titleSmall,
              ),
            ),
          ),
        for (var i = 0; i < _qs.length; i++) _question(i, _qs[i], showResults),
        if (_exam && !_submitted && _qs.isNotEmpty)
          FilledButton.icon(onPressed: _submit, icon: const Icon(Icons.task_alt), label: const Text('Consegna')),
        if (_submitted && _history.isNotEmpty) _stats(th),
      ],
    );
  }

  Widget _stats(ThemeData th) {
    final recent = _history.length > 12 ? _history.sublist(_history.length - 12) : _history;
    final topics = _topicTotals.entries.toList()
      ..sort((a, b) => (a.value[0] / a.value[1]).compareTo(b.value[0] / b.value[1]));
    return Card(
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('I tuoi progressi', style: th.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('${_history.length} quiz · ultimi risultati', style: th.textTheme.bodySmall),
          const SizedBox(height: 10),
          SizedBox(
            height: 90,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (final h in recent)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                      Text('${((h['r'] as num) * 100 / math.max(1, (h['n'] as num))).round()}', style: const TextStyle(fontSize: 10)),
                      const SizedBox(height: 2),
                      Container(
                        height: 70 * ((h['r'] as num) / math.max(1, (h['n'] as num))).clamp(0.04, 1.0),
                        decoration: BoxDecoration(
                          color: h['ex'] == true ? th.colorScheme.tertiary : th.colorScheme.primary,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ]),
                  ),
                ),
            ]),
          ),
          if (topics.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text('Argomenti più deboli', style: th.textTheme.titleSmall),
            const SizedBox(height: 6),
            for (final t in topics.take(6))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(children: [
                  Expanded(flex: 3, child: Text(t.key, overflow: TextOverflow.ellipsis)),
                  Expanded(
                    flex: 4,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: t.value[0] / t.value[1],
                        minHeight: 8,
                        color: t.value[0] / t.value[1] < 0.6 ? th.colorScheme.error : th.colorScheme.primary,
                      ),
                    ),
                  ),
                  SizedBox(width: 52, child: Text(' ${(t.value[0] * 100 / t.value[1]).round()}%', textAlign: TextAlign.right)),
                ]),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _question(int i, _QuizQ q, bool showResults) {
    final cs = Theme.of(context).colorScheme;
    final locked = showResults ? q.chosen != null : _submitted;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (q.topic.isNotEmpty) Text(q.topic.toUpperCase(), style: TextStyle(fontSize: 11, color: cs.secondary, letterSpacing: 0.6)),
            Text('${i + 1}. ${q.q}', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            for (var k = 0; k < q.options.length; k++)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    backgroundColor: !showResults || q.chosen == null
                        ? (q.chosen == k ? cs.primaryContainer : null)
                        : k == q.correct
                            ? Colors.green.withOpacity(0.18)
                            : k == q.chosen
                                ? cs.error.withOpacity(0.15)
                                : null,
                  ),
                  onPressed: locked ? null : () => _answer(q, k),
                  child: Text(q.options[k]),
                ),
              ),
            if (showResults && q.chosen != null)
              Text(
                '${q.chosen == q.correct ? '✅ Giusto. ' : '❌ Sbagliato. '}${q.explanation}${q.page > 0 ? ' (p. ${q.page})' : ''}',
              ),
            if (_exam && _submitted && q.chosen == null) Text('Non risposta. ${q.explanation}'),
          ],
        ),
      ),
    );
  }
}

String _cleanJson(String s) {
  var t = s.trim();
  if (t.startsWith('```')) {
    t = t.replaceFirst(RegExp(r'^```[a-zA-Z]*'), '');
    if (t.endsWith('```')) t = t.substring(0, t.length - 3);
  }
  final a = t.indexOf('['), b = t.lastIndexOf(']');
  if (a >= 0 && b > a) t = t.substring(a, b + 1);
  return t.trim();
}


/// Promemoria giornaliero per il ripasso.
class _ReminderTile extends StatefulWidget {
  const _ReminderTile();
  @override
  State<_ReminderTile> createState() => _ReminderTileState();
}

class _ReminderTileState extends State<_ReminderTile> {
  bool _on = false;
  TimeOfDay _t = const TimeOfDay(hour: 19, minute: 0);

  @override
  void initState() {
    super.initState();
    Storage.instance.loadSettings().then((st) {
      if (!mounted) return;
      setState(() {
        _on = st['remind'] == true;
        _t = TimeOfDay(hour: (st['remindHour'] as num?)?.toInt() ?? 19, minute: (st['remindMin'] as num?)?.toInt() ?? 0);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: const Icon(Icons.notifications_active_outlined),
          title: const Text('Promemoria giornaliero'),
          subtitle: Text(_on ? 'Ogni giorno alle ${_t.format(context)}' : 'Ti ricorda le flashcard da ripassare'),
          value: _on,
          onChanged: (v) async {
            final messenger = ScaffoldMessenger.of(context);
            if (v) {
              final ok = await StudyReminder.schedule(_t.hour, _t.minute);
              if (!ok) messenger.showSnackBar(const SnackBar(content: Text('Serve il permesso per le notifiche')));
              if (mounted) setState(() => _on = ok);
            } else {
              await StudyReminder.disable();
              if (mounted) setState(() => _on = false);
            }
          },
        ),
        if (_on)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.schedule_rounded),
              label: const Text('Cambia ora'),
              onPressed: () async {
                final t = await showTimePicker(context: context, initialTime: _t);
                if (t == null) return;
                setState(() => _t = t);
                await StudyReminder.schedule(t.hour, t.minute, ask: false);
              },
            ),
          ),
      ],
    );
  }
}
