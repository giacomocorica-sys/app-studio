// Folio 2.9: apertura e collegamenti tra file, libreria delle fonti,
// vocabolario tedesco, traduzione affiancata, "Chiedi ai tuoi file",
// riepilogo di oggi.

import 'dart:convert';
import 'cloud_gate.dart';
import 'io.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'paths.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ai.dart';
import 'ai_screen.dart' show Flashcard;
import 'doc_screen.dart';
import 'editor_screen.dart';
import 'extras.dart';
import 'media_cache.dart';
import 'models.dart';
import 'search_index.dart';
import 'sheet_model.dart';
import 'sheet_screen.dart';
import 'slides_model.dart';
import 'slides_screen.dart';
import 'smart_ink.dart';
import 'study_hospital.dart' show Pinned;
import 'storage.dart';
import 'sync.dart';
import 'picker.dart';

void _snack(BuildContext context, String s) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3)));

// =============================================================================
// Apertura di un file in un punto preciso

class FolioOpen {
  static Future<void> open(BuildContext context, String id, {int page = 0, String cell = '', int slide = 0}) async {
    final dir = await Storage.instance.dirOf(id);
    if (!await File('${dir.path}/notebook.json').exists()) {
      if (context.mounted) _snack(context, 'Il file collegato non esiste più');
      return;
    }
    final nb = await Storage.instance.load(id);
    if (!context.mounted) return;
    if (nb.isLocked && !await NotebookLock.unlock(context, nb)) return;
    if (!context.mounted) return;
    await cloudReady(context, id);
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => nb.isDoc
          ? DocScreen(notebookId: id)
          : nb.isSheet
              ? SheetScreen(notebookId: id, initialCell: cell)
              : nb.isSlides
                  ? SlidesScreen(notebookId: id, initialSlide: slide)
                  : EditorScreen(notebookId: id, initialPage: page),
    ));
  }
}

// =============================================================================
// Collegamenti tra file: "folio:<id>|<punto>"

class FolioLink {
  static bool isLink(String s) => s.startsWith('folio:');

  static (String, String) parse(String s) {
    final body = s.substring(6);
    final i = body.indexOf('|');
    return i < 0 ? (body, '') : (body.substring(0, i), body.substring(i + 1));
  }

  static Future<void> open(BuildContext context, String link) async {
    final (id, where) = parse(link);
    if (where.startsWith('p')) return FolioOpen.open(context, id, page: int.tryParse(where.substring(1)) ?? 0);
    if (where.startsWith('s')) return FolioOpen.open(context, id, slide: int.tryParse(where.substring(1)) ?? 0);
    if (where.startsWith('c')) return FolioOpen.open(context, id, cell: where.substring(1));
    return FolioOpen.open(context, id);
  }

  /// Sceglie un file e il punto; restituisce il collegamento e un'etichetta.
  static Future<(String, String)?> pick(BuildContext context, {String exclude = ''}) async {
    final all = (await Storage.instance.list()).where((m) => m.id != exclude).toList();
    if (!context.mounted) return null;
    final m = await showModalBottomSheet<NotebookMeta>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(title: Text('Collega a un altro file', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final x in all)
            ListTile(
              leading: Icon(x.isDoc
                  ? Icons.description_outlined
                  : x.isSheet
                      ? Icons.grid_on_rounded
                      : x.isSlides
                          ? Icons.slideshow_outlined
                          : Icons.menu_book_outlined),
              title: Text(x.title),
              onTap: () => Navigator.pop(ctx, x),
            ),
        ]),
      ),
    );
    if (m == null || !context.mounted) return null;
    if (m.isSheet) {
      final c = await _ask(context, 'Cella da aprire', 'es. B4 oppure Foglio1!B4 (vuoto = inizio)');
      if (c == null) return null;
      return ('folio:${m.id}|c${c.trim().toUpperCase()}', '${m.title}${c.trim().isEmpty ? '' : ' · ${c.trim().toUpperCase()}'}');
    }
    if (m.isSlides) {
      final s = await _ask(context, 'Diapositiva', 'numero (vuoto = 1)');
      if (s == null) return null;
      final n = (int.tryParse(s.trim()) ?? 1).clamp(1, 9999);
      return ('folio:${m.id}|s${n - 1}', '${m.title} · diapositiva $n');
    }
    if (!m.isDoc && m.pageCount > 1) {
      final p = await _ask(context, 'Pagina', 'numero da 1 a ${m.pageCount} (vuoto = 1)');
      if (p == null) return null;
      final n = (int.tryParse(p.trim()) ?? 1).clamp(1, m.pageCount);
      return ('folio:${m.id}|p${n - 1}', '${m.title} · pagina $n');
    }
    return ('folio:${m.id}|', m.title);
  }

  static Future<String?> _ask(BuildContext context, String title, String hint) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
  }
}

// =============================================================================
// Libreria delle fonti: PDF di articoli con i dati bibliografici

class SourcesLibrary {
  static Future<int> importFiles(BuildContext context, {String folder = ''}) async {
    final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf'], allowMultiple: true);
    final files = res?.files.where((f) => f.path != null).toList() ?? [];
    if (files.isEmpty || !context.mounted) return 0;
    final progress = ValueNotifier<String>('');
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Importo le fonti…'),
        content: ValueListenableBuilder<String>(
          valueListenable: progress,
          builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [const LinearProgressIndicator(), const SizedBox(height: 10), Text(v)]),
        ),
      ),
    );
    var n = 0;
    for (final f in files) {
      progress.value = '${n + 1} di ${files.length}: ${f.name}';
      try {
        final nb = await Storage.instance.importPdf(f.path!, f.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), ''), folder: folder);
        final src = await describe(f.path!);
        if (src != null) {
          nb.source = src;
          if ('${src['title'] ?? ''}'.isNotEmpty) nb.title = '${src['title']}';
        } else {
          nb.source = {'title': nb.title};
        }
        if (!nb.tags.contains('Fonte')) nb.tags.add('Fonte');
        await Storage.instance.save(nb);
        n++;
      } catch (_) {}
    }
    if (context.mounted) Navigator.of(context).pop();
    return n;
  }

  /// Cerca il DOI nelle prime pagine e recupera i dati dell'articolo.
  static Future<Map<String, dynamic>?> describe(String pdf) async {
    String text = '';
    try {
      text = pdfFirstPagesText(await File(pdf).readAsBytes(), 2);
    } catch (_) {}
    final doi = RegExp(r'10\.\d{4,9}/[^\s"<>]+').firstMatch(text)?.group(0)?.replaceAll(RegExp(r'[.,;)\]]+$'), '');
    final pmid = RegExp(r'PMID:?\s*(\d{6,9})').firstMatch(text)?.group(1);
    if (doi == null && pmid == null) return null;
    try {
      final info = await ArticleImport.resolve(doi ?? pmid!);
      if (info.title.isEmpty) return {'doi': doi ?? ''};
      return {
        'doi': info.doi,
        'title': info.title,
        'authors': info.authors,
        'journal': info.journal,
        'year': info.year,
        'citation': info.citation,
      };
    } catch (_) {
      return {'doi': doi ?? ''};
    }
  }

  /// Scelta di una fonte per la bibliografia di Word.
  static Future<Map<String, dynamic>?> pickSource(BuildContext context) async {
    final all = (await Storage.instance.list()).where((m) => m.source != null).toList();
    if (!context.mounted) return null;
    if (all.isEmpty) {
      _snack(context, 'Nessuna fonte: importale da Libreria → Fonti');
      return null;
    }
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(title: Text('Le mie fonti', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final m in all)
            ListTile(
              leading: const Icon(Icons.article_outlined),
              title: Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                  [((m.source!['authors'] as List?) ?? []).take(3).join(', '), '${m.source!['journal'] ?? ''}', '${m.source!['year'] ?? ''}']
                      .where((x) => x.isNotEmpty)
                      .join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.pop(ctx, {...m.source!, 'title': m.source!['title'] ?? m.title}),
            ),
        ]),
      ),
    );
  }
}

// =============================================================================
// Vocabolario tedesco: un unico mazzo sincronizzato tra i dispositivi

class VocabEntry {
  VocabEntry(this.word, this.translation, {this.grammar = '', this.example = '', Flashcard? card, int? ts})
      : card = card ?? Flashcard(word, translation, 0),
        ts = ts ?? DateTime.now().millisecondsSinceEpoch;
  final String word;
  String translation, grammar, example;
  Flashcard card;
  int ts;

  Map<String, dynamic> toJson() => {'w': word, 't': translation, 'g': grammar, 'x': example, 'c': card.toJson(), 'ts': ts};
  factory VocabEntry.fromJson(Map j) => VocabEntry('${j['w']}', '${j['t'] ?? ''}',
      grammar: '${j['g'] ?? ''}',
      example: '${j['x'] ?? ''}',
      card: j['c'] is Map ? Flashcard.fromJson(Map<String, dynamic>.from(j['c'] as Map)) : null,
      ts: (j['ts'] as num?)?.toInt());
}

class VocabStore {
  static List<VocabEntry>? _cache;

  static Future<File> _file() async => File('${(await getApplicationDocumentsDirectory()).path}/vocabolario.json');

  static Future<List<VocabEntry>> load() async {
    if (_cache != null) return _cache!;
    final out = <VocabEntry>[];
    try {
      final f = await _file();
      if (await f.exists()) {
        out.addAll((jsonDecode(await f.readAsString()) as List).map((e) => VocabEntry.fromJson(e as Map)));
      }
    } catch (_) {}
    _cache = out;
    return out;
  }

  static Future<void> _write(List<VocabEntry> l) async {
    _cache = l;
    await (await _file()).writeAsString(jsonEncode(l.map((e) => e.toJson()).toList()));
  }

  static DocumentReference<Map<String, dynamic>>? get _remote =>
      SyncService.instance.signedIn ? SyncService.instance.userMeta('vocab') : null;

  /// Unisce con la copia in rete (vince la modifica più recente di ogni parola).
  static Future<void> sync() async {
    final r = _remote;
    if (r == null) return;
    try {
      final local = await load();
      final snap = await r.get();
      final byWord = {for (final e in local) e.word.toLowerCase(): e};
      for (final e in ((snap.data()?['l'] as List?) ?? []).map((x) => VocabEntry.fromJson(x as Map))) {
        final k = e.word.toLowerCase();
        if (!byWord.containsKey(k) || byWord[k]!.ts < e.ts) byWord[k] = e;
      }
      final merged = byWord.values.toList()..sort((a, b) => b.ts.compareTo(a.ts));
      await _write(merged);
      await r.set({'l': merged.map((e) => e.toJson()).toList()});
    } catch (_) {}
  }

  static Future<void> save(List<VocabEntry> l) async {
    await _write(l);
    final r = _remote;
    if (r != null) {
      try {
        await r.set({'l': l.map((e) => e.toJson()).toList()});
      } catch (_) {}
    }
  }

  static Future<bool> add(String word, String translation, {String grammar = '', String example = ''}) async {
    final l = await load();
    if (l.any((e) => e.word.toLowerCase() == word.toLowerCase())) return false;
    l.insert(0, VocabEntry(word, translation, grammar: grammar, example: example));
    await save(l);
    return true;
  }

  static Future<int> dueCount() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    return (await load()).where((e) => e.card.due <= now).length;
  }
}

class VocabScreen extends StatefulWidget {
  const VocabScreen({super.key});
  @override
  State<VocabScreen> createState() => _VocabScreenState();
}

class _VocabScreenState extends State<VocabScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  List<VocabEntry> _all = [];
  String _q = '';
  VocabEntry? _cur;
  bool _revealed = false;
  // quiz di scrittura
  VocabEntry? _quiz;
  final TextEditingController _answer = TextEditingController();
  String? _verdict;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _all = await VocabStore.load();
    if (mounted) setState(_next);
    await VocabStore.sync();
    _all = await VocabStore.load();
    if (mounted) setState(() {
      _cur ??= null;
      _next();
      _nextQuiz();
    });
  }

  void _next() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final due = _all.where((e) => e.card.due <= now).toList()..sort((a, b) => a.card.due.compareTo(b.card.due));
    _cur = due.isEmpty ? null : due.first;
    _revealed = false;
  }

  void _nextQuiz() {
    if (_all.isEmpty) return;
    _quiz = _all[math.Random().nextInt(_all.length)];
    _answer.clear();
    _verdict = null;
  }

  String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r'^(der|die|das|ein|eine)\s+'), '')
      .replaceAll('ä', 'ae')
      .replaceAll('ö', 'oe')
      .replaceAll('ü', 'ue')
      .replaceAll('ß', 'ss')
      .replaceAll(RegExp(r'[^a-z]'), '');

  Future<void> _grade(int g) async {
    final e = _cur!;
    e.card.review(g);
    e.ts = DateTime.now().millisecondsSinceEpoch;
    await VocabStore.save(_all);
    setState(_next);
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final now = DateTime.now().millisecondsSinceEpoch;
    final due = _all.where((e) => e.card.due <= now).length;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Vocabolario tedesco'),
        bottom: TabBar(controller: _tabs, tabs: [
          Tab(text: 'Ripasso${due > 0 ? ' ($due)' : ''}'),
          const Tab(text: 'Scrivi'),
          Tab(text: 'Parole (${_all.length})'),
        ]),
      ),
      body: TabBarView(controller: _tabs, children: [
        // --- ripasso
        _cur == null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Text(
                      _all.isEmpty
                          ? 'Il vocabolario è vuoto. Usa il Dizionario (icona traduzione) sui PDF o nei quaderni e tocca "Salva nel vocabolario".'
                          : 'Hai ripassato tutto per oggi.',
                      textAlign: TextAlign.center,
                      style: th.textTheme.titleMedium),
                ),
              )
            : Padding(
                padding: const EdgeInsets.all(20),
                child: Column(children: [
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setState(() => _revealed = true),
                      child: Card(
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(mainAxisSize: MainAxisSize.min, children: [
                              Row(mainAxisSize: MainAxisSize.min, children: [
                                Flexible(child: Text(_cur!.word, textAlign: TextAlign.center, style: th.textTheme.headlineMedium)),
                                IconButton(icon: const Icon(Icons.volume_up_outlined), onPressed: () => ReadAloud.speak(_cur!.word, lang: 'de-DE')),
                              ]),
                              const SizedBox(height: 18),
                              if (_revealed) ...[
                                Text(_cur!.translation, textAlign: TextAlign.center, style: th.textTheme.titleLarge?.copyWith(color: th.colorScheme.primary)),
                                if (_cur!.grammar.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_cur!.grammar, textAlign: TextAlign.center)),
                                if (_cur!.example.isNotEmpty)
                                  Padding(padding: const EdgeInsets.only(top: 12), child: Text(_cur!.example, textAlign: TextAlign.center, style: const TextStyle(fontStyle: FontStyle.italic))),
                              ] else
                                Text('Tocca per vedere la traduzione', style: th.textTheme.bodySmall),
                            ]),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (_revealed)
                    Row(children: [
                      for (final g in const [(0, 'Di nuovo'), (1, 'Difficile'), (2, 'Bene'), (3, 'Facile')])
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: FilledButton.tonal(onPressed: () => _grade(g.$1), child: Text(g.$2, textAlign: TextAlign.center)),
                          ),
                        ),
                    ]),
                ]),
              ),
        // --- quiz di scrittura
        _quiz == null
            ? const Center(child: Text('Aggiungi qualche parola per il quiz'))
            : ListView(padding: const EdgeInsets.all(20), children: [
                Text('Come si dice in tedesco?', style: th.textTheme.labelLarge),
                const SizedBox(height: 8),
                Text(_quiz!.translation, style: th.textTheme.headlineSmall),
                const SizedBox(height: 16),
                TextField(
                  controller: _answer,
                  autofocus: true,
                  decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Scrivi la parola (con l\'articolo se è un nome)'),
                  onSubmitted: (_) => setState(() {
                    final ok = _norm(_answer.text) == _norm(_quiz!.word);
                    _verdict = ok ? '✅ Giusto: ${_quiz!.word}' : '❌ Era: ${_quiz!.word}';
                  }),
                ),
                const SizedBox(height: 12),
                Row(children: [
                  FilledButton(
                    onPressed: () => setState(() {
                      final ok = _norm(_answer.text) == _norm(_quiz!.word);
                      _verdict = ok ? '✅ Giusto: ${_quiz!.word}' : '❌ Era: ${_quiz!.word}';
                    }),
                    child: const Text('Controlla'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(onPressed: () => setState(_nextQuiz), child: const Text('Prossima')),
                  const Spacer(),
                  IconButton(icon: const Icon(Icons.volume_up_outlined), onPressed: () => ReadAloud.speak(_quiz!.word, lang: 'de-DE')),
                ]),
                if (_verdict != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_verdict!, style: th.textTheme.titleMedium)),
              ]),
        // --- elenco
        Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Cerca', border: OutlineInputBorder()),
              onChanged: (v) => setState(() => _q = v.toLowerCase()),
            ),
          ),
          Expanded(
            child: ListView(children: [
              for (final e in _all.where((e) => _q.isEmpty || e.word.toLowerCase().contains(_q) || e.translation.toLowerCase().contains(_q)))
                Dismissible(
                  key: ValueKey(e.word),
                  direction: DismissDirection.endToStart,
                  background: Container(color: th.colorScheme.errorContainer, alignment: Alignment.centerRight, padding: const EdgeInsets.only(right: 20), child: const Icon(Icons.delete_outline)),
                  onDismissed: (_) async {
                    _all.remove(e);
                    await VocabStore.save(_all);
                    setState(() {});
                  },
                  child: ListTile(
                    title: Text(e.word),
                    subtitle: Text([e.translation, e.grammar].where((x) => x.isNotEmpty).join(' · ')),
                    trailing: IconButton(icon: const Icon(Icons.volume_up_outlined), onPressed: () => ReadAloud.speak(e.word, lang: 'de-DE')),
                  ),
                ),
            ]),
          ),
        ]),
      ]),
    );
  }
}

// =============================================================================
// Traduzione affiancata: pagina originale accanto alla traduzione

class ParallelTranslateScreen extends StatefulWidget {
  const ParallelTranslateScreen({super.key, required this.nb, required this.media, this.start = 0});
  final Notebook nb;
  final MediaCache media;
  final int start;
  @override
  State<ParallelTranslateScreen> createState() => _ParallelTranslateScreenState();
}

class _ParallelTranslateScreenState extends State<ParallelTranslateScreen> {
  late final PageController _pc = PageController(initialPage: widget.start);
  String _lang = 'italiano';
  Map<String, String> _done = {};
  final Set<String> _working = {};
  final Map<String, Uint8List?> _png = {};
  int _cur = 0;
  bool _all = false;

  @override
  void initState() {
    super.initState();
    _cur = widget.start;
    _load();
  }

  Future<File> _file() async => File('${(await Storage.instance.dirOf(widget.nb.id)).path}/traduzioni_$_lang.json');

  Future<void> _load() async {
    try {
      final f = await _file();
      _done = await f.exists() ? Map<String, String>.from(jsonDecode(await f.readAsString()) as Map) : {};
    } catch (_) {
      _done = {};
    }
    if (mounted) setState(() {});
    _translate(_cur);
  }

  Future<Uint8List?> _image(PageModel p) async => _png[p.id] ??= await NotebookMaterial.renderPagePng(p, widget.media, 1300);

  Future<void> _translate(int i) async {
    if (i < 0 || i >= widget.nb.pages.length) return;
    final p = widget.nb.pages[i];
    if (_done.containsKey(p.id) || _working.contains(p.id)) return;
    setState(() => _working.add(p.id));
    try {
      await SearchIndex.update(widget.nb, widget.media);
      final text = (await SearchIndex.texts(widget.nb.id))[p.id] ?? '';
      final out = text.trim().length > 40
          ? await AiQuick.ask('Sei un traduttore esperto di testi medici e amministrativi.',
              'Traduci in $_lang il testo seguente, mantenendo titoli, elenchi e numeri. Rispondi solo con la traduzione.\n\n$text')
          : await AiQuick.ask('Sei un traduttore esperto di testi medici e amministrativi.',
              'Leggi tutto il testo della pagina e traducilo in $_lang. Mantieni titoli ed elenchi. Rispondi solo con la traduzione.',
              png: await _image(p));
      _done[p.id] = out;
      await (await _file()).writeAsString(jsonEncode(_done));
    } catch (e) {
      if (mounted) _snack(context, 'Traduzione non riuscita: serve internet e la chiave Gemini');
    } finally {
      if (mounted) setState(() => _working.remove(p.id));
    }
  }

  Future<void> _translateAll() async {
    setState(() => _all = true);
    for (var i = 0; i < widget.nb.pages.length && _all && mounted; i++) {
      await _translate(i);
    }
    if (mounted) setState(() => _all = false);
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width > 800;
    final pages = widget.nb.pages;
    return Scaffold(
      appBar: AppBar(
        title: Text('Traduzione · pagina ${_cur + 1} di ${pages.length}'),
        actions: [
          DropdownButton<String>(
            value: _lang,
            underline: const SizedBox(),
            items: [for (final l in const ['italiano', 'inglese', 'tedesco']) DropdownMenuItem(value: l, child: Text(l))],
            onChanged: (v) {
              if (v == null) return;
              setState(() => _lang = v);
              _load();
            },
          ),
          TextButton(onPressed: _all ? () => setState(() => _all = false) : _translateAll, child: Text(_all ? 'Ferma' : 'Traduci tutto')),
        ],
      ),
      body: PageView.builder(
        controller: _pc,
        itemCount: pages.length,
        onPageChanged: (i) {
          setState(() => _cur = i);
          _translate(i);
        },
        itemBuilder: (_, i) {
          final p = pages[i];
          final original = FutureBuilder<Uint8List?>(
            future: _image(p),
            builder: (_, s) => s.data == null
                ? const Center(child: CircularProgressIndicator())
                : InteractiveViewer(maxScale: 5, child: Image.memory(s.data!, fit: BoxFit.contain)),
          );
          final tr = _done[p.id];
          final translation = Container(
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            child: tr == null
                ? Center(
                    child: _working.contains(p.id)
                        ? const CircularProgressIndicator()
                        : FilledButton.icon(onPressed: () => _translate(i), icon: const Icon(Icons.translate), label: const Text('Traduci questa pagina')))
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: SelectableText(tr, style: const TextStyle(fontSize: 16, height: 1.45)),
                  ),
          );
          return wide
              ? Row(children: [Expanded(child: original), const VerticalDivider(width: 1), Expanded(child: translation)])
              : Column(children: [Expanded(child: original), const Divider(height: 1), Expanded(child: translation)]);
        },
      ),
    );
  }
}

// =============================================================================
// "Chiedi ai tuoi file": risposte dall'AI sui tuoi quaderni e documenti

class _Chunk {
  _Chunk(this.id, this.title, this.text, {this.page = 0, this.cell = '', this.slide = 0, this.where = ''});
  final String id, title, text, cell, where;
  final int page, slide;
}

class AskFolioScreen extends StatefulWidget {
  const AskFolioScreen({super.key});
  @override
  State<AskFolioScreen> createState() => _AskFolioScreenState();
}

class _AskFolioScreenState extends State<AskFolioScreen> {
  final TextEditingController _q = TextEditingController();
  bool _busy = false;
  String? _answer;
  List<_Chunk> _sources = [];

  static String _fold(String s) => s
      .toLowerCase()
      .replaceAll(RegExp('[àáâ]'), 'a')
      .replaceAll(RegExp('[èéê]'), 'e')
      .replaceAll(RegExp('[ìí]'), 'i')
      .replaceAll(RegExp('[òó]'), 'o')
      .replaceAll(RegExp('[ùú]'), 'u');

  Future<List<_Chunk>> _corpus() async {
    final out = <_Chunk>[];
    void split(String id, String title, String text, {int page = 0, String cell = '', int slide = 0, String where = ''}) {
      final t = text.trim();
      for (var i = 0; i < t.length; i += 900) {
        out.add(_Chunk(id, title, t.substring(i, math.min(t.length, i + 1100)), page: page, cell: cell, slide: slide, where: where));
      }
    }

    for (final m in await Storage.instance.list()) {
      if (m.locked) continue;
      try {
        if (m.isDoc) {
          final t = (await Storage.instance.loadDoc(m.id)).map((op) => (op as Map)['insert']).whereType<String>().join();
          split(m.id, m.title, t);
        } else if (m.isSheet) {
          final wb = Workbook.fromJson(await Storage.instance.loadOffice(m.id));
          for (final s in wb.sheets) {
            final rows = <int, List<String>>{};
            s.cells.forEach((k, _) {
              final p = parseCellRef(k);
              if (p == null) return;
              final v = wb.display(s, p.$1, p.$2);
              if (v.isNotEmpty) (rows[p.$2] ??= []).add('$k=$v');
            });
            final keys = rows.keys.toList()..sort();
            split(m.id, m.title, keys.map((r) => rows[r]!.join('; ')).join('\n'), cell: '${s.name}!A1', where: s.name);
          }
        } else if (m.isSlides) {
          final d = Deck.fromJson(await Storage.instance.loadOffice(m.id));
          for (var i = 0; i < d.slides.length; i++) {
            final s = d.slides[i];
            split(m.id, m.title, [...s.items.map((x) => x.text), s.notes].where((x) => x.isNotEmpty).join('\n'),
                slide: i, where: 'diapositiva ${i + 1}');
          }
        } else {
          final texts = await SearchIndex.texts(m.id);
          if (texts.isEmpty) continue;
          final nb = await Storage.instance.load(m.id);
          for (var i = 0; i < nb.pages.length; i++) {
            final t = texts[nb.pages[i].id] ?? '';
            if (t.trim().isNotEmpty) split(m.id, m.title, t, page: i, where: 'pagina ${i + 1}');
          }
        }
      } catch (_) {}
    }
    return out;
  }

  Future<void> _ask() async {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    setState(() {
      _busy = true;
      _answer = null;
      _sources = [];
    });
    try {
      final all = await _corpus();
      final terms = _fold(q).split(RegExp(r'[^a-z0-9äöüß]+')).where((w) => w.length > 3).toSet();
      final scored = <(_Chunk, double)>[];
      for (final c in all) {
        final t = _fold(c.text);
        final tt = _fold(c.title);
        var sc = 0.0;
        for (final w in terms) {
          final stem = w.length > 6 ? w.substring(0, w.length - 2) : w;
          sc += RegExp(RegExp.escape(stem)).allMatches(t).length.clamp(0, 6);
          if (tt.contains(stem)) sc += 3;
        }
        if (sc > 0) scored.add((c, sc));
      }
      scored.sort((a, b) => b.$2.compareTo(a.$2));
      final top = scored.take(14).map((e) => e.$1).toList();
      if (top.isEmpty) {
        setState(() => _answer = 'Non ho trovato nulla nei tuoi file su questo argomento. Prova con altre parole.');
        return;
      }
      final ctx = StringBuffer();
      for (var i = 0; i < top.length; i++) {
        ctx.writeln('[${i + 1}] ${top[i].title}${top[i].where.isEmpty ? '' : ' (${top[i].where})'}:\n${top[i].text}\n');
      }
      final a = await AiQuick.ask(
          'Rispondi in italiano usando SOLO gli estratti dei file dell\'utente. Cita le fonti con [n]. '
              'Se gli estratti non bastano, dillo chiaramente. Sii conciso.',
          'Domanda: $q\n\nEstratti:\n$ctx');
      setState(() {
        _answer = a;
        _sources = top;
      });
    } catch (e) {
      setState(() => _answer = 'Non riesco a rispondere ora (serve internet e la chiave Gemini).');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final cited = <int>{for (final m in RegExp(r'\[(\d+)\]').allMatches(_answer ?? '')) int.parse(m.group(1)!)};
    return Scaffold(
      appBar: AppBar(title: const Text('Chiedi ai tuoi file')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(
          controller: _q,
          autofocus: true,
          minLines: 1,
          maxLines: 3,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _ask(),
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            hintText: 'es. Dove avevo scritto della via aerea difficile?',
            suffixIcon: IconButton(icon: const Icon(Icons.send), onPressed: _busy ? null : _ask),
          ),
        ),
        const SizedBox(height: 6),
        Text('Gli estratti pertinenti dei tuoi file vengono inviati all\'AI: evita di usarla su file con dati dei pazienti.',
            style: th.textTheme.bodySmall),
        if (_busy) const Padding(padding: EdgeInsets.only(top: 16), child: LinearProgressIndicator()),
        if (_answer != null) ...[
          const SizedBox(height: 16),
          SelectableText(_answer!, style: th.textTheme.bodyLarge?.copyWith(height: 1.45)),
          if (_sources.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('Fonti', style: th.textTheme.titleSmall),
            for (var i = 0; i < _sources.length; i++)
              if (cited.isEmpty || cited.contains(i + 1))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(radius: 14, child: Text('${i + 1}', style: const TextStyle(fontSize: 12))),
                  title: Text(_sources[i].title),
                  subtitle: Text(_sources[i].where.isEmpty ? _sources[i].text.substring(0, math.min(80, _sources[i].text.length)) : _sources[i].where,
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => FolioOpen.open(context, _sources[i].id, page: _sources[i].page, cell: _sources[i].cell, slide: _sources[i].slide),
                ),
          ],
        ],
      ]),
    );
  }
}

(int, int)? parseCellRef(String k) {
  final m = RegExp(r'^([A-Z]{1,3})(\d+)$').firstMatch(k);
  if (m == null) return null;
  var c = 0;
  for (final ch in m.group(1)!.codeUnits) {
    c = c * 26 + (ch - 64);
  }
  return (c - 1, int.parse(m.group(2)!) - 1);
}

// =============================================================================
// Oggi: riepilogo in cima alla libreria

class TodayCard extends StatefulWidget {
  const TodayCard({super.key, required this.items, required this.onOpen});
  final List<NotebookMeta> items;
  final void Function(String id) onOpen;
  @override
  State<TodayCard> createState() => _TodayCardState();
}

class _TodayCardState extends State<TodayCard> {
  String _shift = '';
  int _cards = 0, _vocab = 0;
  String _cardsNb = '';
  List<NotebookMeta> _pinned = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final now = DateTime.now();
    final nowMs = now.millisecondsSinceEpoch;
    var cards = 0;
    var best = 0;
    var bestNb = '';
    for (final m in widget.items) {
      if (m.isOffice) continue;
      try {
        final f = File('${(await Storage.instance.dirOf(m.id)).path}/flashcards.json');
        if (!await f.exists()) continue;
        final n = (jsonDecode(await f.readAsString()) as List).where((e) => (((e as Map)['d'] as num?)?.toInt() ?? 0) <= nowMs).length;
        cards += n;
        if (n > best) {
          best = n;
          bestNb = m.id;
        }
      } catch (_) {}
    }
    // turno di oggi dai fogli "Turni"
    var shift = '';
    final serial = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(1899, 12, 30)).inDays;
    for (final m in widget.items.where((m) => m.isSheet)) {
      try {
        final wb = Workbook.fromJson(await Storage.instance.loadOffice(m.id));
        for (final s in wb.sheets.where((s) => s.name.toLowerCase().contains('turni'))) {
          for (var r = 1; r < 40; r++) {
            final v = wb.value(s.name, 0, r);
            if (v is num && v.round() == serial) {
              final t = wb.display(s, 2, r);
              if (t.isNotEmpty) shift = t;
            }
          }
        }
      } catch (_) {}
      if (shift.isNotEmpty) break;
    }
    final vocab = await VocabStore.dueCount();
    final pinIds = await Pinned.ids();
    final pinned = widget.items.where((m) => pinIds.contains(m.id)).toList();
    if (Platform.isAndroid) {
      final due = cards + vocab;
      final txt = [if (shift.isNotEmpty) 'Turno: $shift', if (due > 0) '$due da ripassare'].join('\n');
      const MethodChannel('folio/widget').invokeMethod('update', {'text': txt}).catchError((_) => null);
    }
    if (!mounted) return;
    setState(() {
      _cards = cards;
      _cardsNb = bestNb;
      _shift = shift;
      _vocab = vocab;
      _pinned = pinned;
    });
  }

  @override
  Widget build(BuildContext context) {
    final th = Theme.of(context);
    final recent = widget.items.take(4).toList();
    final d = DateTime.now();
    final todayTag = 'Evento ${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final todayNotes = widget.items.where((m) => m.tags.any((t) => t.startsWith(todayTag))).toList();
    Widget chip(IconData i, String t, VoidCallback? f, {Color? c}) => ActionChip(
          avatar: Icon(i, size: 18, color: c),
          label: Text(t),
          onPressed: f,
        );
    return Card(
      elevation: 0,
      color: th.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Oggi', style: th.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (_shift.isNotEmpty) chip(Icons.badge_outlined, 'Turno: $_shift', null, c: const Color(0xFF1D6F42)),
            chip(Icons.style_outlined, _cards == 0 ? 'Nessuna flashcard da ripassare' : '$_cards flashcard da ripassare',
                _cardsNb.isEmpty ? null : () => widget.onOpen(_cardsNb)),
            chip(Icons.translate, _vocab == 0 ? 'Vocabolario in pari' : '$_vocab parole da ripassare',
                () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VocabScreen())).then((_) => _load())),
            chip(Icons.manage_search, 'Chiedi ai tuoi file', () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AskFolioScreen()))),
          ]),
          if (_pinned.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Protocolli', style: th.textTheme.labelLarge),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final m in _pinned) ActionChip(avatar: const Icon(Icons.push_pin, size: 16, color: Color(0xFFB3261E)), label: Text(m.title), onPressed: () => widget.onOpen(m.id)),
            ]),
          ],
          if (todayNotes.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Note degli eventi di oggi', style: th.textTheme.labelLarge),
            for (final m in todayNotes)
              ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.event_note_outlined), title: Text(m.title), onTap: () => widget.onOpen(m.id)),
          ],
          if (recent.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Recenti', style: th.textTheme.labelLarge),
            const SizedBox(height: 4),
            for (final m in recent)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(m.isDoc
                    ? Icons.description_outlined
                    : m.isSheet
                        ? Icons.grid_on_rounded
                        : m.isSlides
                            ? Icons.slideshow_outlined
                            : Icons.menu_book_outlined),
                title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => widget.onOpen(m.id),
              ),
          ],
        ]),
      ),
    );
  }
}

// =============================================================================
// Lettura veloce del testo delle prime pagine di un PDF

String pdfFirstPagesText(Uint8List bytes, int n) {
  final doc = sf.PdfDocument(inputBytes: bytes);
  try {
    final last = math.min(n, doc.pages.count) - 1;
    if (last < 0) return '';
    return sf.PdfTextExtractor(doc).extractText(startPageIndex: 0, endPageIndex: last);
  } finally {
    doc.dispose();
  }
}
