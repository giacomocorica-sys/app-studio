import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'docx_import.dart';
import 'editor_screen.dart';
import 'main.dart' show display;
import 'models.dart';
import 'office_common.dart';
import 'office_extras.dart';
import 'equations.dart';
import 'folio_plus.dart' show FolioLink;
import 'more_features.dart' show Doubts;
import 'more_features2.dart' show CompareScreen;
import 'study_hospital.dart' show ExplainSimple, WritingAssist, Deadlines;
import 'forms_screen.dart' show SignaturePad;
import 'extras.dart' show Dictation;
import 'package:url_launcher/url_launcher.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'sync.dart';
import 'word_doc.dart';

/// Documento Word modificabile: si scrive come in Word e si riesporta in .docx.
class DocScreen extends StatefulWidget {
  const DocScreen({super.key, required this.notebookId});
  final String notebookId;

  @override
  State<DocScreen> createState() => _DocScreenState();
}

class _DocScreenState extends State<DocScreen> {
  Notebook? _nb;
  QuillController? _c;
  String _dir = '';
  Timer? _save;
  StreamSubscription? _docSub;
  StreamSubscription<String>? _remote;
  bool _busy = false;
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final nb = await Storage.instance.load(widget.notebookId);
    final ops = await Storage.instance.loadDoc(nb.id);
    _dir = (await Storage.instance.dirOf(nb.id)).path;
    _attach(ops);
    setState(() => _nb = nb);
    _remote = SyncService.instance.remoteChanges.stream.listen((id) async {
      if (id != nb.id || !mounted || _dirty) return;
      final fresh = await Storage.instance.loadDoc(nb.id);
      final meta = await Storage.instance.load(nb.id);
      nb
        ..comments = meta.comments
        ..revBase = meta.revBase
        ..revBy = meta.revBy
        ..docHeader = meta.docHeader
        ..docFooter = meta.docFooter;
      final sel = _c?.selection;
      _attach(fresh);
      if (sel != null && sel.end <= _c!.document.length) _c!.updateSelection(sel, ChangeSource.local);
      setState(() {});
    });
  }

  void _attach(List<dynamic> ops) {
    _docSub?.cancel();
    Document doc;
    try {
      doc = Document.fromJson(ops);
    } catch (_) {
      doc = Document();
    }
    _c = QuillController(document: doc, selection: const TextSelection.collapsed(offset: 0));
    _docSub = _c!.document.changes.listen((_) {
      _dirty = true;
      _save?.cancel();
      _save = Timer(const Duration(milliseconds: 800), _saveNow);
    });
  }

  Future<void> _saveNow() async {
    final nb = _nb, c = _c;
    if (nb == null || c == null) return;
    _save?.cancel();
    await Storage.instance.saveDoc(nb, c.document.toDelta().toJson());
    _dirty = false;
  }

  @override
  void dispose() {
    if (_dictating) Dictation.stop();
    _saveNow();
    _docSub?.cancel();
    _remote?.cancel();
    super.dispose();
  }

  Future<String> _writeDocx() async {
    await _saveNow();
    final safe = _nb!.title.replaceAll(RegExp(r'[^A-Za-z0-9 _\-àèéìòù]'), '').trim();
    final out = '${(await getTemporaryDirectory()).path}/${safe.isEmpty ? 'Documento' : safe}.docx';
    await WordDoc.write(_c!.document.toDelta().toJson(), _dir, out,
        header: _nb!.docHeader, footer: _nb!.docFooter);
    return out;
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Operazione non riuscita: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'docx':
        await _run(() async {
          final p = await _writeDocx();
          await Share.shareXFiles([XFile(p)], subject: _nb!.title);
        });
        break;
      case 'pdf':
        await _run(() async {
          final p = await _writeDocx();
          final pdf = await DocxConverter.toPdf(p, _nb!.title);
          await Share.shareXFiles([XFile(pdf, mimeType: 'application/pdf')], subject: _nb!.title);
        });
        break;
      case 'print':
        await _run(() async {
          final p = await _writeDocx();
          final pdf = await DocxConverter.toPdf(p, _nb!.title);
          if (mounted) await printPdf(context, pdf, _nb!.title);
        });
        break;
      case 'history':
        final content = await OfficeHistory.show(context, _nb!);
        if (content == null || !mounted) return;
        _attach(jsonDecode(content) as List);
        setState(() {});
        await _saveNow();
        break;
      case 'hand':
        await _run(() async {
          final p = await _writeDocx();
          final pdf = await DocxConverter.toPdf(p, _nb!.title);
          final copy = await Storage.instance.importPdf(pdf, '${_nb!.title} (da annotare)', folder: _nb!.folder);
          if (!mounted) return;
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditorScreen(notebookId: copy.id)));
        });
        break;
      case 'rename':
        final c = TextEditingController(text: _nb!.title);
        final t = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Rinomina'),
            content: TextField(controller: c, autofocus: true),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
              FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Salva')),
            ],
          ),
        );
        if (t != null && t.trim().isNotEmpty) {
          setState(() => _nb!.title = t.trim());
          await _saveNow();
        }
        break;
    }
  }

  Future<void> _insertTable() async {
    var rows = 3, cols = 3;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Nuova tabella'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              const Expanded(child: Text('Righe')),
              IconButton(onPressed: () => setS(() => rows = (rows - 1).clamp(1, 50)), icon: const Icon(Icons.remove)),
              Text('$rows'),
              IconButton(onPressed: () => setS(() => rows = (rows + 1).clamp(1, 50)), icon: const Icon(Icons.add)),
            ]),
            Row(children: [
              const Expanded(child: Text('Colonne')),
              IconButton(onPressed: () => setS(() => cols = (cols - 1).clamp(1, 10)), icon: const Icon(Icons.remove)),
              Text('$cols'),
              IconButton(onPressed: () => setS(() => cols = (cols + 1).clamp(1, 10)), icon: const Icon(Icons.add)),
            ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Inserisci')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final data = jsonEncode({
      'rows': List.generate(rows, (_) => List.filled(cols, '')),
      'header': true,
    });
    final c = _c!;
    final i = c.selection.baseOffset < 0 ? c.document.length - 1 : c.selection.baseOffset;
    c.replaceText(i, 0, BlockEmbed.custom(CustomBlockEmbed('table', data)), TextSelection.collapsed(offset: i + 1));
  }

  /// Equazione selezionata (immagine eq_…) vicino al cursore.
  (int, String)? _selectedEquation() {
    final c = _c!;
    final off = c.selection.baseOffset;
    var pos = 0;
    for (final op in c.document.toDelta().toList()) {
      final len = op.length ?? 0;
      final d = op.data;
      if (d is Map && d['image'] is String && '${d['image']}'.startsWith('eq_') && (off == pos || off == pos + 1)) {
        return (pos, '${d['image']}');
      }
      pos += len;
      if (pos > off + 1) break;
    }
    return null;
  }

  Future<void> _equation() async {
    final nb = _nb!, c = _c!;
    final sel = _selectedEquation();
    final r = await EquationEditor.edit(context, initial: sel == null ? '' : nb.equations[sel.$2] ?? '');
    if (r == null) return;
    final tmp = File('${(await getTemporaryDirectory()).path}/equazione.png');
    await tmp.writeAsBytes(r.png);
    final name = await Storage.instance.addMedia(nb.id, tmp.path, 'eq');
    nb.equations[name] = r.latex;
    if (sel != null) {
      nb.equations.remove(sel.$2);
      c.replaceText(sel.$1, 1, BlockEmbed.image(name), TextSelection.collapsed(offset: sel.$1 + 1));
    } else {
      final i = c.selection.baseOffset < 0 ? c.document.length - 1 : c.selection.baseOffset;
      c.replaceText(i, 0, BlockEmbed.image(name), TextSelection.collapsed(offset: i + 1));
    }
    await _saveNow();
  }

  // --- Dettatura continua con la punteggiatura a voce
  bool _dictating = false;
  int _dictStart = -1, _dictLen = 0;

  static String _spoken(String t) {
    var s = ' $t ';
    const map = {
      ' punto interrogativo': '?',
      ' punto esclamativo': '!',
      ' punto e virgola': ';',
      ' due punti': ':',
      ' nuovo paragrafo': '\n\n',
      ' a capo': '\n',
      ' virgola': ',',
      ' punto': '.',
      ' apri parentesi': ' (',
      ' chiudi parentesi': ')',
      ' apri virgolette': ' «',
      ' chiudi virgolette': '»',
      ' trattino': ' –',
    };
    map.forEach((k, v) => s = s.replaceAll(RegExp('${RegExp.escape(k)}(?=\\s)', caseSensitive: false), v));
    s = s.trim();
    // maiuscola dopo punto e a inizio paragrafo
    s = s.replaceAllMapped(RegExp(r'([.?!]\s+|\n)([a-zàèéìòù])'), (m) => '${m[1]}${m[2]!.toUpperCase()}');
    return s;
  }

  Future<void> _toggleDictation() async {
    if (_dictating) {
      _dictating = false;
      await Dictation.stop();
      setState(() {});
      return;
    }
    _dictating = true;
    setState(() {});
    await _listenOnce();
  }

  Future<void> _listenOnce() async {
    final c = _c;
    if (c == null || !_dictating) return;
    _dictStart = c.selection.baseOffset < 0 ? c.document.length - 1 : c.selection.baseOffset;
    _dictLen = 0;
    final ok = await Dictation.start((words, done) {
      final cc = _c;
      if (cc == null || !_dictating) return;
      var t = _spoken(words);
      if (t.isEmpty) return;
      final prev = _dictStart > 0 ? cc.document.toPlainText()[_dictStart - 1] : '\n';
      if (prev != ' ' && prev != '\n' && !t.startsWith(RegExp(r'[.,;:?!)»]'))) t = ' $t';
      if (prev == '\n' || prev == '.' || prev == '?' || prev == '!') t = t.isEmpty ? t : t[0].toUpperCase() + t.substring(1);
      cc.replaceText(_dictStart, _dictLen, t, TextSelection.collapsed(offset: _dictStart + t.length));
      _dictLen = t.length;
      if (done) {
        _dictStart += _dictLen;
        _dictLen = 0;
        Future.delayed(const Duration(milliseconds: 300), _listenOnce);
      }
    });
    if (!ok && mounted) {
      _dictating = false;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Dettatura non disponibile su questo dispositivo')));
    }
  }

  Future<void> _insertSignature() async {
    final saved = await SignaturePad.savedFile();
    String? path;
    if (await saved.exists()) {
      path = saved.path;
    } else {
      if (!mounted) return;
      path = await showDialog<String>(context: context, builder: (_) => const SignaturePad());
    }
    if (path == null) return;
    final name = await Storage.instance.addMedia(_nb!.id, path, 'firma');
    final c = _c!;
    final i = c.selection.baseOffset < 0 ? c.document.length - 1 : c.selection.baseOffset;
    c.replaceText(i, 0, BlockEmbed.image(name), TextSelection.collapsed(offset: i + 1));
  }

  Future<void> _linkToFile() async {
    final c = _c!;
    final l = await FolioLink.pick(context, exclude: _nb!.id);
    if (l == null) return;
    final sel = c.selection;
    if (sel.isCollapsed) {
      final i = sel.baseOffset < 0 ? c.document.length - 1 : sel.baseOffset;
      c.replaceText(i, 0, l.$2, TextSelection(baseOffset: i, extentOffset: i + l.$2.length));
    }
    c.formatSelection(LinkAttribute(l.$1));
  }

  Future<void> _insertImage(ImageSource src) async {
    final x = await ImagePicker().pickImage(source: src, maxWidth: 2000, imageQuality: 88);
    if (x == null) return;
    final name = await Storage.instance.addMedia(_nb!.id, x.path, 'img');
    final c = _c!;
    final i = c.selection.baseOffset < 0 ? c.document.length - 1 : c.selection.baseOffset;
    c.replaceText(i, 0, BlockEmbed.image(name), TextSelection.collapsed(offset: i + 1));
  }

  @override
  Widget build(BuildContext context) {
    final c = _c, nb = _nb;
    final cs = Theme.of(context).colorScheme;
    if (c == null || nb == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final width = MediaQuery.of(context).size.width;
    final pageW = width > 900 ? 820.0 : width - 16;
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF0B0C10)
          : const Color(0xFFE7E2D8),
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            Container(
              width: 26,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: const Color(0xFF2B579A), borderRadius: BorderRadius.circular(6)),
              child: const Text('W', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(nb.title,
                  overflow: TextOverflow.ellipsis, style: display(21, color: cs.onSurface)),
            ),
          ],
        ),
        actions: [
          PresenceBar(nb: nb, where: () {
            final c = _c;
            if (c == null) return 'Documento';
            final t = c.document.toPlainText();
            final off = c.selection.baseOffset.clamp(0, t.length);
            final para = '\n'.allMatches(t.substring(0, off)).length + 1;
            return 'Paragrafo $para';
          }),
          ClaudeButton(fileFor: _writeDocx),
          IconButton(
            tooltip: _dictating ? 'Ferma la dettatura' : 'Dettatura (di\' "virgola", "punto", "a capo")',
            icon: Icon(_dictating ? Icons.mic : Icons.mic_none, color: _dictating ? Colors.red : null),
            onPressed: _toggleDictation,
          ),
          IconButton(
            tooltip: 'Equazione',
            icon: const Icon(Icons.functions),
            onPressed: _equation,
          ),
          IconButton(
            tooltip: 'Inserisci tabella',
            icon: const Icon(Icons.table_chart_outlined),
            onPressed: _insertTable,
          ),
          IconButton(
            tooltip: 'Inserisci immagine',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: () => showModalBottomSheet(
              context: context,
              builder: (ctx) => ScrollSheet(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  ListTile(
                      leading: const Icon(Icons.photo_library_outlined),
                      title: const Text('Dalla galleria'),
                      onTap: () {
                        Navigator.pop(ctx);
                        _insertImage(ImageSource.gallery);
                      }),
                  ListTile(
                      leading: const Icon(Icons.photo_camera_outlined),
                      title: const Text('Scatta una foto'),
                      onTap: () {
                        Navigator.pop(ctx);
                        _insertImage(ImageSource.camera);
                      }),
                  ListTile(
                      leading: const Icon(Icons.draw_outlined),
                      title: const Text('Firma'),
                      onTap: () {
                        Navigator.pop(ctx);
                        _insertSignature();
                      }),
                  ListTile(
                      leading: const Icon(Icons.link_rounded),
                      title: const Text('Collegamento a un altro file'),
                      onTap: () {
                        Navigator.pop(ctx);
                        _linkToFile();
                      }),
                  ListTile(
                      leading: const Icon(Icons.functions),
                      title: Text(_selectedEquation() == null ? 'Equazione' : 'Modifica l\'equazione selezionata'),
                      onTap: () {
                        Navigator.pop(ctx);
                        _equation();
                      }),
                ]),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Revisione',
            icon: const Icon(Icons.rate_review_outlined),
            onSelected: (v) async {
              final nb = _nb, c = _c;
              if (nb == null || c == null) return;
              switch (v) {
                case 'cite':
                  await Bibliography.cite(context, c);
                  break;
                case 'assist':
                case 'explain':
                case 'doubt':
                  final sel = c.selection;
                  final plain = c.document.toPlainText();
                  final a = sel.start.clamp(0, plain.length), b = sel.end.clamp(0, plain.length);
                  final t = sel.isCollapsed ? '' : plain.substring(a, b);
                  if (v == 'doubt') {
                    await Doubts.add(context, text: t, where: nb.title, nbId: nb.id);
                    break;
                  }
                  if (t.trim().isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Seleziona prima il testo')));
                    break;
                  }
                  if (v == 'explain') {
                    await ExplainSimple.show(context, t);
                    break;
                  }
                  final out = await WritingAssist.run(context, t);
                  if (out != null) c.replaceText(a, b - a, out, TextSelection.collapsed(offset: a + out.length));
                  break;
                case 'compare':
                  await CompareScreen.docs(context, nb.id, c.document.toPlainText());
                  break;
                case 'deadlines':
                  await Deadlines.scan(context, c.document.toPlainText());
                  break;
                case 'comment':
                  await DocComments.add(context, nb, c, _saveNow);
                  setState(() {});
                  break;
                case 'comments':
                  await DocComments.panel(context, nb, c, _saveNow);
                  setState(() {});
                  break;
                case 'rev':
                  await Revisions.showPanel(context, nb, c, _saveNow);
                  setState(() {});
                  break;
                case 'word':
                  final sel = c.selection;
                  final t = sel.isCollapsed
                      ? ''
                      : c.document.toPlainText().substring(
                          sel.start.clamp(0, c.document.length - 1), sel.end.clamp(0, c.document.length - 1));
                  if (t.trim().isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Seleziona una parola da tradurre')));
                  } else {
                    await WordHelp.show(context, t.trim());
                  }
                  break;
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'assist', child: ListTile(leading: Icon(Icons.auto_fix_high), title: Text('Assistente di scrittura (sul testo selezionato)'))),
              const PopupMenuItem(value: 'explain', child: ListTile(leading: Icon(Icons.lightbulb_outline), title: Text('Spiegamelo semplice'))),
              const PopupMenuItem(value: 'cite', child: ListTile(leading: Icon(Icons.format_quote_outlined), title: Text('Inserisci citazione (DOI/PMID)'))),
              const PopupMenuItem(value: 'comment', child: ListTile(leading: Icon(Icons.add_comment_outlined), title: Text('Commenta il testo selezionato'))),
              PopupMenuItem(value: 'comments', child: ListTile(leading: const Icon(Icons.forum_outlined), title: Text('Commenti (${_nb?.comments.length ?? 0})'))),
              const PopupMenuItem(value: 'rev', child: ListTile(leading: Icon(Icons.track_changes), title: Text('Revisione: modifiche tracciate'))),
              const PopupMenuItem(value: 'word', child: ListTile(leading: Icon(Icons.translate), title: Text('Traduci la parola selezionata'))),
              const PopupMenuItem(value: 'compare', child: ListTile(leading: Icon(Icons.compare_outlined), title: Text('Confronta con un altro documento'))),
              const PopupMenuItem(value: 'deadlines', child: ListTile(leading: Icon(Icons.alarm_add_outlined), title: Text('Trova scadenze e crea promemoria'))),
              const PopupMenuItem(value: 'doubt', child: ListTile(leading: Icon(Icons.help_outline), title: Text('Aggiungi un dubbio per il tutor'))),
            ],
          ),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'docx', child: Text('Esporta / condividi Word (.docx)')),
              PopupMenuItem(value: 'pdf', child: Text('Esporta PDF')),
              PopupMenuItem(value: 'print', child: Text('Stampa')),
              PopupMenuItem(value: 'history', child: Text('Versioni precedenti')),
              PopupMenuItem(value: 'hand', child: Text('Crea una copia da annotare a mano')),
              PopupMenuItem(value: 'rename', child: Text('Rinomina')),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Material(
                  color: cs.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(22),
                  elevation: 2,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    child: QuillSimpleToolbar(
                      controller: c,
                      configurations: const QuillSimpleToolbarConfigurations(
                        multiRowsDisplay: false,
                        showFontFamily: false,
                        showSearchButton: true,
                        showSubscript: false,
                        showSuperscript: false,
                        showInlineCode: false,
                        showCodeBlock: false,
                        showLink: false,
                        showDirection: false,
                      ),
                    ),
                  ),
                ),
              ),
              if (_nb?.revBase != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: Material(
                    color: const Color(0xFFFFF3D6),
                    borderRadius: BorderRadius.circular(12),
                    child: ListTile(
                      dense: true,
                      leading: const Icon(Icons.track_changes, color: Color(0xFF9A6B00)),
                      title: const Text('Revisione attiva', style: TextStyle(color: Color(0xFF5A4300), fontWeight: FontWeight.w600)),
                      subtitle: Text(_nb!.revBy.isEmpty ? 'Le modifiche vengono registrate' : 'Avviata da ${_nb!.revBy}',
                          style: const TextStyle(color: Color(0xFF5A4300))),
                      trailing: TextButton(
                        onPressed: () async {
                          await Revisions.showPanel(context, _nb!, c, _saveNow);
                          setState(() {});
                        },
                        child: const Text('Rivedi'),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(8, 4, 8, 40),
                  child: Center(
                    child: Container(
                      width: pageW,
                      constraints: BoxConstraints(minHeight: pageW * 1.414),
                      padding: EdgeInsets.symmetric(horizontal: pageW * 0.09, vertical: pageW * 0.08),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(4),
                        boxShadow: const [
                          BoxShadow(color: Color(0x22000000), blurRadius: 16, offset: Offset(0, 6)),
                        ],
                      ),
                      child: Theme(
                        data: Theme.of(context).copyWith(
                          brightness: Brightness.light,
                          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2B579A)),
                          textTheme: Theme.of(context).textTheme.apply(
                              bodyColor: const Color(0xFF1A1F2B), displayColor: const Color(0xFF1A1F2B)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _HeaderFooterField(
                              hint: 'Intestazione (facoltativa)',
                              value: nb.docHeader,
                              onChanged: (v) {
                                nb.docHeader = v;
                                _dirty = true;
                                _save?.cancel();
                                _save = Timer(const Duration(milliseconds: 800), _saveNow);
                              },
                            ),
                            const SizedBox(height: 18),
                            QuillEditor.basic(
                              controller: c,
                              configurations: QuillEditorConfigurations(
                                placeholder: 'Inizia a scrivere…',
                                scrollable: false,
                                expands: false,
                                embedBuilders: [_ImageEmbed(_dir), _TableEmbed()],
                                onLaunchUrl: (url) {
                                  if (FolioLink.isLink(url)) {
                                    FolioLink.open(context, url);
                                  } else {
                                    launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
                                  }
                                },
                              ),
                            ),
                            const SizedBox(height: 24),
                            _HeaderFooterField(
                              hint: 'Piè di pagina (facoltativo)',
                              value: nb.docFooter,
                              onChanged: (v) {
                                nb.docFooter = v;
                                _dirty = true;
                                _save?.cancel();
                                _save = Timer(const Duration(milliseconds: 800), _saveNow);
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (_busy)
            const ColoredBox(color: Colors.black26, child: Center(child: CircularProgressIndicator())),
        ],
      ),
    );
  }
}

class _ImageEmbed extends EmbedBuilder {
  _ImageEmbed(this.dir);
  final String dir;

  @override
  String get key => BlockEmbed.imageType;

  @override
  Widget build(
    BuildContext context,
    QuillController controller,
    Embed node,
    bool readOnly,
    bool inline,
    TextStyle textStyle,
  ) {
    final name = '${node.value.data}';
    final f = File(name.contains('/') ? name : '$dir/$name');
    final ext = name.split('.').last.toLowerCase();
    if (['emf', 'wmf', 'svg', 'tif', 'tiff'].contains(ext)) {
      // Formato non visualizzabile: resta nel documento e torna intatto nell'esportazione Word.
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F1EC),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0xFFDDD6C8)),
        ),
        child: Row(children: [
          const Icon(Icons.image_outlined, color: Color(0xFF6B6F78)),
          const SizedBox(width: 10),
          Expanded(
            child: Text('Immagine ${ext.toUpperCase()} conservata (visibile in Word dopo l\'esportazione)',
                style: const TextStyle(color: Color(0xFF6B6F78))),
          ),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: f.existsSync()
            ? (name.startsWith('eq_') ? Center(child: Image.file(f, scale: 3)) : Image.file(f, fit: BoxFit.contain))
            : Container(
                height: 120,
                color: const Color(0x11000000),
                alignment: Alignment.center,
                child: const Icon(Icons.image_outlined),
              ),
      ),
    );
  }
}


class _HeaderFooterField extends StatelessWidget {
  const _HeaderFooterField({required this.hint, required this.value, required this.onChanged});
  final String hint;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      initialValue: value,
      maxLines: null,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 12, color: Color(0xFF6B6F78)),
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        hintText: hint,
        hintStyle: const TextStyle(fontSize: 12, color: Color(0xFFB9B3A8)),
        border: InputBorder.none,
        enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFFEDE8DF))),
        focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFF2B579A))),
      ),
      onChanged: onChanged,
    );
  }
}

/// Tabella nel documento: si vede come in Word, si tocca per modificarla.
class _TableEmbed extends EmbedBuilder {
  @override
  String get key => 'table';

  @override
  Widget build(
    BuildContext context,
    QuillController controller,
    Embed node,
    bool readOnly,
    bool inline,
    TextStyle textStyle,
  ) {
    Map<String, dynamic> t;
    try {
      t = jsonDecode('${node.value.data}') as Map<String, dynamic>;
    } catch (_) {
      t = {'rows': <dynamic>[]};
    }
    final rows = ((t['rows'] as List?) ?? []).map((r) => (r as List).map((x) => '$x').toList()).toList();
    final hdr = t['header'] == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: GestureDetector(
        onTap: readOnly
            ? null
            : () async {
                final res = await Navigator.of(context).push<Map<String, dynamic>>(
                  MaterialPageRoute(builder: (_) => _TableEditor(rows: rows, header: hdr)),
                );
                if (res == null) return;
                final offset = node.documentOffset;
                if (res['delete'] == true) {
                  controller.replaceText(offset, 1, '', TextSelection.collapsed(offset: offset));
                } else {
                  controller.replaceText(offset, 1, BlockEmbed.custom(CustomBlockEmbed('table', jsonEncode(res))),
                      TextSelection.collapsed(offset: offset + 1));
                }
              },
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            border: TableBorder.all(color: const Color(0xFFB8B2A7), width: 0.8),
            children: [
              for (var r = 0; r < rows.length; r++)
                TableRow(
                  decoration: BoxDecoration(color: r == 0 && hdr ? const Color(0xFFEDEDED) : null),
                  children: [
                    for (final cell in rows[r])
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 70, maxWidth: 260),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                          child: Text(cell,
                              style: TextStyle(
                                fontSize: 13,
                                color: const Color(0xFF1A1F2B),
                                fontWeight: r == 0 && hdr ? FontWeight.w700 : FontWeight.w400,
                              )),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TableEditor extends StatefulWidget {
  const _TableEditor({required this.rows, required this.header});
  final List<List<String>> rows;
  final bool header;

  @override
  State<_TableEditor> createState() => _TableEditorState();
}

class _TableEditorState extends State<_TableEditor> {
  late List<List<String>> rows = widget.rows.map((r) => List<String>.from(r)).toList();
  late bool header = widget.header;
  int _gen = 0;

  int get cols => rows.isEmpty ? 0 : rows.first.length;

  void _addRow() => setState(() {
        rows.add(List.filled(cols == 0 ? 1 : cols, ''));
        _gen++;
      });
  void _addCol() => setState(() {
        if (rows.isEmpty) rows.add(['']);
        for (final r in rows) {
          r.add('');
        }
        _gen++;
      });
  void _delRow(int i) => setState(() {
        if (rows.length > 1) rows.removeAt(i);
        _gen++;
      });
  void _delCol(int i) => setState(() {
        if (cols > 1) {
          for (final r in rows) {
            r.removeAt(i);
          }
        }
        _gen++;
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Modifica tabella'),
        actions: [
          IconButton(
            tooltip: 'Elimina tabella',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => Navigator.pop(context, {'delete': true}),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: () => Navigator.pop(context, {'rows': rows, 'header': header}),
              child: const Text('Fatto'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              OutlinedButton.icon(onPressed: _addRow, icon: const Icon(Icons.add), label: const Text('Riga')),
              OutlinedButton.icon(onPressed: _addCol, icon: const Icon(Icons.add), label: const Text('Colonna')),
              FilterChip(
                label: const Text('Prima riga come intestazione'),
                selected: header,
                onSelected: (v) => setState(() => header = v),
              ),
            ]),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      const SizedBox(width: 40),
                      for (var c = 0; c < cols; c++)
                        SizedBox(
                          width: 160,
                          child: IconButton(
                            tooltip: 'Elimina colonna',
                            icon: const Icon(Icons.remove_circle_outline, size: 18),
                            onPressed: () => _delCol(c),
                          ),
                        ),
                    ]),
                    for (var r = 0; r < rows.length; r++)
                      Row(children: [
                        SizedBox(
                          width: 40,
                          child: IconButton(
                            tooltip: 'Elimina riga',
                            icon: const Icon(Icons.remove_circle_outline, size: 18),
                            onPressed: () => _delRow(r),
                          ),
                        ),
                        for (var c = 0; c < cols; c++)
                          Container(
                            width: 160,
                            margin: const EdgeInsets.all(2),
                            child: TextFormField(
                              key: ValueKey('$_gen-$r-$c'),
                              initialValue: rows[r][c],
                              maxLines: null,
                              style: TextStyle(fontWeight: r == 0 && header ? FontWeight.w700 : FontWeight.w400),
                              decoration: const InputDecoration(isDense: true),
                              onChanged: (v) => rows[r][c] = v,
                            ),
                          ),
                      ]),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
