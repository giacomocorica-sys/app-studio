import 'dart:async';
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
    _saveNow();
    _docSub?.cancel();
    _remote?.cancel();
    super.dispose();
  }

  Future<String> _writeDocx() async {
    await _saveNow();
    final safe = _nb!.title.replaceAll(RegExp(r'[^A-Za-z0-9 _\-àèéìòù]'), '').trim();
    final out = '${(await getTemporaryDirectory()).path}/${safe.isEmpty ? 'Documento' : safe}.docx';
    await WordDoc.write(_c!.document.toDelta().toJson(), _dir, out);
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
          IconButton(
            tooltip: 'Inserisci immagine',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: () => showModalBottomSheet(
              context: context,
              builder: (ctx) => SafeArea(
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
                ]),
              ),
            ),
          ),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'docx', child: Text('Esporta / condividi Word (.docx)')),
              PopupMenuItem(value: 'pdf', child: Text('Esporta PDF')),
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
                        child: QuillEditor.basic(
                          controller: c,
                          configurations: QuillEditorConfigurations(
                            placeholder: 'Inizia a scrivere…',
                            scrollable: false,
                            expands: false,
                            embedBuilders: [_ImageEmbed(_dir)],
                          ),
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
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: f.existsSync()
            ? Image.file(f, fit: BoxFit.contain)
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
