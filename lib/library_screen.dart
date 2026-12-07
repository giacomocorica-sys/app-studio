import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'extras.dart';
import 'office_common.dart';
import 'office_extras.dart';
import 'folio_plus.dart';
import 'sheet_model.dart';
import 'sheet_screen.dart';
import 'slides_model.dart';
import 'slides_screen.dart';

import 'doc_screen.dart';
import 'word_doc.dart';
import 'editor_screen.dart';
import 'main.dart' show display, startupFiles;
import 'models.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'search_index.dart';
import 'sync.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'tool_sheets.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<NotebookMeta>? _items;
  List<FolderInfo> _folders = [];
  String? _root;
  bool _busy = false;
  String _query = '';
  FolderInfo? _folder; // cartella aperta (null = libreria)

  StreamSubscription<String>? _remote;
  StreamSubscription? _shareSub;
  List<SearchHit> _hits = [];
  Timer? _searchTimer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _remote = SyncService.instance.remoteChanges.stream.listen((_) => _refresh());
    SyncService.instance.addListener(_onSync);
    if (startupFiles.isNotEmpty) {
      final files = List<String>.from(startupFiles);
      startupFiles = [];
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        for (final f in files) {
          await _importPath(f, f.split(RegExp(r'[\\/]')).last);
        }
      });
    }
    if (Platform.isAndroid) {
      ReceiveSharingIntent.instance.getInitialMedia().then(_onShared);
      _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(_onShared, onError: (_) {});
    }
  }

  /// PDF o Word aperti da altre app ("Apri con" / Condividi).
  Future<void> _onShared(List<SharedMediaFile> files) async {
    if (files.isEmpty) return;
    ReceiveSharingIntent.instance.reset();
    for (final f in files) {
      await _importPath(f.path, f.path.split('/').last);
    }
  }

  Future<void> _importPath(String path, String fileName) async {
    setState(() => _busy = true);
    try {
      var name = fileName;
      final low = name.toLowerCase();
      if (low.endsWith('.docx')) {
        // I file Word restano documenti Word modificabili.
        name = name.substring(0, name.length - 5);
        final id = newId();
        final dir = await Storage.instance.dirOf(id);
        await dir.create(recursive: true);
        final (ops, header, footer) = await WordDoc.read(path, dir.path);
        final nb = await Storage.instance.createDoc(name, ops,
            folder: _folderId, id: id, sourceDocx: path, header: header, footer: footer);
        if (!mounted) return;
        setState(() => _busy = false);
        await _open(nb.id);
        return;
      }
      if (low.endsWith('.xlsx') || low.endsWith('.xlsm') || low.endsWith('.csv')) {
        name = name.substring(0, name.lastIndexOf('.'));
        final wb = await File(path).readWorkbook();
        final nb = await Storage.instance.createOffice('sheet', name, wb.toJson(),
            folder: _folderId, source: low.endsWith('.csv') ? null : path);
        if (!mounted) return;
        setState(() => _busy = false);
        await _open(nb.id);
        return;
      }
      if (low.endsWith('.pptx')) {
        name = name.substring(0, name.length - 5);
        final id = newId();
        final dir = await Storage.instance.dirOf(id);
        await dir.create(recursive: true);
        final deck = await PptxImport.read(path, dir.path);
        final nb = await Storage.instance.createOffice('slides', name, deck.toJson(), folder: _folderId, id: id, source: path);
        if (!mounted) return;
        setState(() => _busy = false);
        await _open(nb.id);
        return;
      }
      if (low.endsWith('.pdf')) name = name.substring(0, name.length - 4);
      final nb = await Storage.instance.importPdf(path, name, folder: _folderId);
      if (!mounted) return;
      setState(() => _busy = false);
      await _open(nb.id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('Non riesco ad aprire il file: $e');
    }
  }

  void _onQuery(String v) {
    setState(() => _query = v);
    _searchTimer?.cancel();
    _searchTimer = Timer(const Duration(milliseconds: 350), () async {
      final hits = await searchAll(v);
      if (mounted && v == _query) setState(() => _hits = hits.where((h) => h.pageIndex >= 0).toList());
    });
  }

  void _onSync() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _remote?.cancel();
    _shareSub?.cancel();
    _searchTimer?.cancel();
    SyncService.instance.removeListener(_onSync);
    super.dispose();
  }

  void _syncSheet() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListenableBuilder(
        listenable: SyncService.instance,
        builder: (ctx, _) {
          final s = SyncService.instance;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Sincronizzazione', style: Theme.of(ctx).textTheme.headlineSmall),
                  const SizedBox(height: 8),
                  Text(s.signedIn ? 'Account: ${s.email}' : 'Telefono e tablet sempre allineati, anche offline.'),
                  const SizedBox(height: 4),
                  Text('Stato: ${s.status}', style: Theme.of(ctx).textTheme.bodySmall),
                  const SizedBox(height: 16),
                  if (!s.signedIn)
                    FilledButton.icon(
                      icon: const Icon(Icons.login_rounded),
                      label: const Text('Accedi con Google'),
                      onPressed: s.ready && !s.busy ? s.signIn : null,
                    )
                  else
                    Wrap(
                      spacing: 8,
                      children: [
                        FilledButton.icon(
                          icon: const Icon(Icons.sync_rounded),
                          label: const Text('Sincronizza ora'),
                          onPressed: s.syncAll,
                        ),
                        OutlinedButton(onPressed: s.signOut, child: const Text('Esci')),
                      ],
                    ),
                  const SizedBox(height: 12),
                  const Text(
                      'Le annotazioni viaggiano su Firebase (piano gratuito) e i file sul tuo Google Drive, nella cartella "App Studio". Nessun costo.',
                      style: TextStyle(fontSize: 12)),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _refresh() async {
    final items = await Storage.instance.list();
    final folders = await Storage.instance.folders();
    final root = await Storage.instance.root();
    if (!mounted) return;
    setState(() {
      _items = items;
      _folders = folders;
      _root = root.path;
      if (_folder != null) {
        _folder = folders.where((f) => f.id == _folder!.id).firstOrNull;
      }
    });
  }

  String get _folderId => _folder?.id ?? '';

  static String _today() {
    const g = ['Lunedì', 'Martedì', 'Mercoledì', 'Giovedì', 'Venerdì', 'Sabato', 'Domenica'];
    const m = ['gennaio', 'febbraio', 'marzo', 'aprile', 'maggio', 'giugno', 'luglio', 'agosto',
      'settembre', 'ottobre', 'novembre', 'dicembre'];
    final d = DateTime.now();
    return '${g[d.weekday - 1]} ${d.day} ${m[d.month - 1]}';
  }

  Future<void> _open(String id, [int page = 0]) async {
    final nb = await Storage.instance.load(id);
    final isDoc = nb.isDoc;
    if (!mounted) return;
    if (nb.isLocked && !await NotebookLock.unlock(context, nb)) return;
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
          builder: (_) => isDoc
              ? DocScreen(notebookId: id)
              : nb.isSheet
                  ? SheetScreen(notebookId: id)
                  : nb.isSlides
                      ? SlidesScreen(notebookId: id)
                      : EditorScreen(notebookId: id, initialPage: page)),
    );
    _refresh();
  }

  // ---------------------------------------------------------------------------
  // Creazione

  Future<(String, int)?> _askNameAndCover(String title, String initialName, int initialCover,
      {String action = 'Crea'}) {
    final c = TextEditingController(text: initialName);
    var cover = initialCover;
    return showDialog<(String, int)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Nome')),
              const SizedBox(height: 16),
              const Text('Colore'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final col in coverColors)
                    GestureDetector(
                      onTap: () => setS(() => cover = col),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: Color(col),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: cover == col ? Theme.of(ctx).colorScheme.onSurface : Colors.transparent,
                              width: 2.5),
                        ),
                        child: cover == col ? const Icon(Icons.check, color: Colors.white, size: 18) : null,
                      ),
                    ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, (c.text.trim(), cover)), child: Text(action)),
          ],
        ),
      ),
    );
  }

  Future<void> _newNotebook() async {
    final r = await showTemplateSheet(context, PageTemplate.lines, 0xFFFFFFFF,
        title: 'Nuovo quaderno', action: 'Continua');
    if (r == null || !mounted) return;
    final nc = await _askNameAndCover('Nuovo quaderno', r.$1.dateKind != null ? r.$1.label : 'Nuovo quaderno',
        coverColors[DateTime.now().millisecond % coverColors.length]);
    if (nc == null) return;
    final nb = await Storage.instance.createBlank(
      title: nc.$1.isEmpty ? 'Nuovo quaderno' : nc.$1,
      template: r.$1,
      paper: r.$2,
      date: r.$3,
      pages: r.$1.dateKind == null ? 3 : 1,
      folder: _folderId,
      cover: nc.$2,
    );
    await _open(nb.id);
  }

  Future<void> _newAgenda() async {
    final now = DateTime.now();
    final year = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Agenda dell\'anno'),
        children: [
          for (final y in [now.year, now.year + 1])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, y),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('$y', style: Theme.of(ctx).textTheme.titleLarge),
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 8, 24, 0),
            child: Text('Panoramica dell\'anno, calendario e abitudini di ogni mese, e tutte le settimane.'),
          ),
        ],
      ),
    );
    if (year == null) return;
    setState(() => _busy = true);
    final nb = await Storage.instance.createAgenda(year, folder: _folderId);
    if (!mounted) return;
    setState(() => _busy = false);
    await _open(nb.id);
  }

  Future<void> _importPdf() async {
    final res = await FilePicker.platform
        .pickFiles(type: FileType.custom, allowedExtensions: ['pdf', 'docx', 'xlsx', 'xlsm', 'csv', 'pptx']);
    final f = res?.files.single;
    if (f?.path == null) return;
    await _importPath(f!.path!, f.name);
  }

  Future<void> _newFolder() async {
    final r = await _askNameAndCover('Nuova cartella', 'Nuova cartella', coverColors[1]);
    if (r == null) return;
    _folders.add(FolderInfo(newId(), r.$1.isEmpty ? 'Cartella' : r.$1, r.$2));
    await Storage.instance.saveFolders(_folders);
    _refresh();
  }

  void _newMenu() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.62,
        minChildSize: 0.35,
        maxChildSize: 0.92,
        builder: (ctx, sc) => ListView(
          controller: sc,
          padding: EdgeInsets.fromLTRB(16, 0, 16, 24 + MediaQuery.of(ctx).padding.bottom),
          children: [
              _BigOption(
                icon: Icons.menu_book_rounded,
                color: const Color(0xFF233D9C),
                title: 'Quaderno',
                subtitle: 'Righe, quadretti, agenda, verbali e altri modelli',
                onTap: () {
                  Navigator.pop(ctx);
                  _newNotebook();
                },
              ),
              _BigOption(
                icon: Icons.description_rounded,
                color: const Color(0xFF2B579A),
                title: 'Documento Word',
                subtitle: 'Testo formattato come in Word, esportabile in .docx',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createDoc('Nuovo documento', [
                    {'insert': '\n'}
                  ], folder: _folderId);
                  await _open(nb.id);
                },
              ),
              _BigOption(
                icon: Icons.grid_on_rounded,
                color: const Color(0xFF1D6F42),
                title: 'Foglio di calcolo Excel',
                subtitle: 'Formule, tabelle, grafici · si salva in .xlsx',
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() => _section = 'sheet');
                  _newForSection();
                },
              ),
              _BigOption(
                icon: Icons.slideshow_rounded,
                color: const Color(0xFFC43E1C),
                title: 'Presentazione PowerPoint',
                subtitle: 'Diapositive, temi, presentazione con laser · .pptx',
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() => _section = 'slides');
                  _newForSection();
                },
              ),
              _BigOption(
                icon: Icons.article_rounded,
                color: const Color(0xFF8E3B46),
                title: 'Articolo da link, DOI o PubMed',
                subtitle: 'Scarica il PDF libero con la citazione pronta',
                onTap: () async {
                  Navigator.pop(ctx);
                  await _importArticle();
                },
              ),
              _BigOption(
                icon: Icons.group_add_rounded,
                color: const Color(0xFF2B5FD9),
                title: 'Unisciti con un codice',
                subtitle: 'Scrivi insieme a qualcuno su un quaderno condiviso',
                onTap: () async {
                  Navigator.pop(ctx);
                  await _joinShared();
                },
              ),
              _BigOption(
                icon: Icons.all_out_rounded,
                color: const Color(0xFF1F6F5C),
                title: 'Lavagna infinita',
                subtitle: 'Un foglio enorme che si allarga mentre scrivi',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createBoard(folder: _folderId);
                  await _open(nb.id);
                },
              ),
              if (Platform.isAndroid)
                _BigOption(
                  icon: Icons.document_scanner_rounded,
                  color: const Color(0xFF6F4E9C),
                  title: 'Scansiona documento',
                  subtitle: 'Fotografa fogli: bordi e prospettiva corretti in automatico',
                  onTap: () async {
                    Navigator.pop(ctx);
                    final path = await scanDocumentPdf();
                    if (path == null) return;
                    final d = DateTime.now();
                    await _importPath(path, 'Scansione ${d.day}-${d.month}-${d.year}.pdf');
                  },
                ),
              _BigOption(
                icon: Icons.calendar_month_rounded,
                color: const Color(0xFFB5462F),
                title: 'Agenda dell\'anno',
                subtitle: 'Mesi, settimane e abitudini già pronti',
                onTap: () {
                  Navigator.pop(ctx);
                  _newAgenda();
                },
              ),
              _BigOption(
                icon: Icons.picture_as_pdf_rounded,
                color: const Color(0xFFC4573A),
                title: 'Importa PDF o Word',
                subtitle: 'Annota, evidenzia e modifica PDF e documenti Word',
                onTap: () {
                  Navigator.pop(ctx);
                  _importPdf();
                },
              ),
              if (_folder == null)
                _BigOption(
                  icon: Icons.folder_rounded,
                  color: const Color(0xFF1F6F5C),
                  title: 'Cartella',
                  subtitle: 'Raggruppa i tuoi quaderni',
                  onTap: () {
                    Navigator.pop(ctx);
                    _newFolder();
                  },
                ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Menu di quaderni e cartelle

  Future<void> _itemMenu(NotebookMeta m) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ScrollSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(m.title, style: Theme.of(ctx).textTheme.titleMedium),
              subtitle: Text('${m.pageCount} pagine'),
            ),
            const Divider(),
            ListTile(
                leading: const Icon(Icons.drive_file_rename_outline),
                title: const Text('Rinomina e colore'),
                onTap: () => Navigator.pop(ctx, 'rename')),
            ListTile(
                leading: const Icon(Icons.drive_file_move_outline),
                title: const Text('Sposta in una cartella'),
                onTap: () => Navigator.pop(ctx, 'move')),
            ListTile(
                leading: const Icon(Icons.sell_outlined),
                title: Text(m.tags.isEmpty ? 'Etichette' : 'Etichette: ${m.tags.join(', ')}'),
                onTap: () => Navigator.pop(ctx, 'tags')),
            ListTile(
                leading: Icon(m.locked ? Icons.lock_rounded : Icons.lock_outline_rounded),
                title: Text(m.locked ? 'Cambia o rimuovi il PIN' : 'Proteggi con PIN'),
                onTap: () => Navigator.pop(ctx, 'lock')),
            ListTile(
                leading: Icon(Icons.delete_outline, color: Theme.of(ctx).colorScheme.error),
                title: Text('Elimina', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                onTap: () => Navigator.pop(ctx, 'delete')),
          ],
        ),
      ),
    );
    if (!mounted || v == null) return;
    switch (v) {
      case 'rename':
        final r = await _askNameAndCover('Modifica quaderno', m.title, m.cover, action: 'Salva');
        if (r == null) return;
        final nb = await Storage.instance.load(m.id);
        if (r.$1.isNotEmpty) nb.title = r.$1;
        nb.cover = r.$2;
        await Storage.instance.save(nb);
        break;
      case 'move':
        final dest = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  leading: const Icon(Icons.home_outlined),
                  title: const Text('Libreria (nessuna cartella)'),
                  onTap: () => Navigator.pop(ctx, ''),
                ),
                for (final f in _folders)
                  ListTile(
                    leading: Icon(Icons.folder_rounded, color: Color(f.color)),
                    title: Text(f.name),
                    selected: f.id == m.folder,
                    onTap: () => Navigator.pop(ctx, f.id),
                  ),
              ],
            ),
          ),
        );
        if (dest != null) await Storage.instance.moveToFolder(m.id, dest);
        break;
      case 'tags':
        await _editTags(m);
        break;
      case 'lock':
        if (m.shared) {
          _snack('Un quaderno condiviso non può avere il PIN');
          break;
        }
        final nb = await Storage.instance.load(m.id);
        if (!mounted) return;
        if (await NotebookLock.configure(context, nb)) {
          await Storage.instance.save(nb);
          _snack(nb.isLocked ? 'Protetto: servirà il PIN per aprirlo' : 'Protezione rimossa');
        }
        break;
      case 'delete':
        if (m.locked) {
          final nb = await Storage.instance.load(m.id);
          if (!mounted || !await NotebookLock.unlock(context, nb)) return;
        }
        final ok = await _confirm('Eliminare "${m.title}"?',
            'Finirà nel Cestino (menu laterale): potrai recuperarlo per 30 giorni.');
        if (ok) await Storage.instance.delete(m.id);
        break;
    }
    _refresh();
  }

  Future<void> _folderMenu(FolderInfo f) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ScrollSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(f.name, style: Theme.of(ctx).textTheme.titleMedium)),
            const Divider(),
            ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Rinomina e colore'),
                onTap: () => Navigator.pop(ctx, 'rename')),
            ListTile(
                leading: Icon(Icons.folder_off_outlined, color: Theme.of(ctx).colorScheme.error),
                title: Text('Elimina cartella', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                subtitle: const Text('I quaderni tornano nella libreria'),
                onTap: () => Navigator.pop(ctx, 'delete')),
          ],
        ),
      ),
    );
    if (!mounted || v == null) return;
    if (v == 'rename') {
      final r = await _askNameAndCover('Modifica cartella', f.name, f.color, action: 'Salva');
      if (r == null) return;
      if (r.$1.isNotEmpty) f.name = r.$1;
      f.color = r.$2;
    } else {
      for (final m in (_items ?? []).where((m) => m.folder == f.id)) {
        await Storage.instance.moveToFolder(m.id, '');
      }
      _folders.removeWhere((x) => x.id == f.id);
      if (_folder?.id == f.id) _folder = null;
    }
    await Storage.instance.saveFolders(_folders);
    _refresh();
  }

  Future<bool> _confirm(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Elimina')),
        ],
      ),
    );
    return ok == true;
  }

  String? _tag;

  Future<void> _importArticle() async {
    final clip = (await Clipboard.getData('text/plain'))?.text ?? '';
    final c = TextEditingController(
        text: RegExp(r'10\.\d{4,9}/|pubmed|PMC\d|^https?://', caseSensitive: false).hasMatch(clip.trim()) ? clip.trim() : '');
    if (!mounted) return;
    final input = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Importa un articolo'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(
              labelText: 'Link, DOI o PMID', hintText: 'es. 10.1056/NEJMoa… o pubmed.ncbi.nlm.nih.gov/…'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Importa')),
        ],
      ),
    );
    if (input == null || input.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final a = await ArticleImport.resolve(input);
      final path = await ArticleImport.download(a);
      if (path == null) {
        if (!mounted) return;
        setState(() => _busy = false);
        final open = await _confirm(
            a.title.isEmpty ? 'PDF non disponibile' : a.title,
            'Non ho trovato un PDF ad accesso libero. Aprilo dal sito (anche con l\'accesso dell\'ospedale o '
                'dell\'università), scaricalo e importalo con "Importa PDF o Word".\n\n${a.citation}\n\nVuoi aprire il sito?');
        if (open && a.landing.isNotEmpty) {
          await launchUrl(Uri.parse(a.landing), mode: LaunchMode.externalApplication);
        }
        return;
      }
      final title = a.title.isEmpty ? 'Articolo' : (a.title.length > 90 ? '${a.title.substring(0, 88)}…' : a.title);
      final nb = await Storage.instance.importPdf(path, title, folder: _folderId);
      nb.tags = {...nb.tags, 'articoli'}.toList();
      if (a.citation.isNotEmpty && nb.pages.isNotEmpty) {
        nb.pages.first.bookmark = 'Citazione';
        final p = nb.pages.first;
        p.items = [
          ...p.items,
          PageItem(
              id: newId(), kind: 'text', x: 14, y: 4, w: p.w - 28, h: 22, text: a.citation, fontSize: 6.5,
              color: 0xFF8E3B46),
        ];
      }
      await Storage.instance.save(nb);
      await Clipboard.setData(ClipboardData(text: a.citation));
      _snack('Articolo importato · citazione copiata negli appunti');
      await _refresh();
      if (mounted) await _open(nb.id);
    } catch (e) {
      _snack('Importazione non riuscita: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinShared() async {
    if (!SyncService.instance.signedIn) {
      _snack('Prima accedi con Google: icona della nuvola qui in alto');
      return;
    }
    final c = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unisciti a un quaderno'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(labelText: 'Codice d\'invito'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Unisciti')),
        ],
      ),
    );
    if (code == null || code.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      final id = await SyncService.instance.join(code);
      await _refresh();
      if (mounted) await _open(id);
    } catch (e) {
      _snack('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backupSheet() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ScrollSheet(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Backup completo'),
              subtitle: Text('Un unico file con quaderni, documenti, cartelle e adesivi'),
            ),
            ListTile(
              leading: const Icon(Icons.archive_outlined),
              title: const Text('Crea backup'),
              subtitle: const Text('Poi salvalo su Drive, in una chiavetta o inviatelo'),
              onTap: () => Navigator.pop(ctx, 'make'),
            ),
            FutureBuilder<Map<String, dynamic>>(
              future: Storage.instance.loadSettings(),
              builder: (c, snap) {
                var on = snap.data?['autoBackup'] != false;
                final last = SyncService.instance.lastBackup;
                final d = DateTime.fromMillisecondsSinceEpoch(last);
                return StatefulBuilder(
                  builder: (c, setS) => SwitchListTile(
                    secondary: const Icon(Icons.cloud_sync_outlined),
                    title: const Text('Backup automatico settimanale su Drive'),
                    subtitle: Text(!SyncService.instance.signedIn
                        ? 'Serve l\'accesso con Google'
                        : last == 0
                            ? 'Cartella "Folio Backup", tiene gli ultimi 4'
                            : 'Ultimo: ${d.day}/${d.month}/${d.year} · tiene gli ultimi 4'),
                    value: on,
                    onChanged: (v) async {
                      await Storage.instance.saveSettings({'autoBackup': v});
                      setS(() => on = v);
                    },
                  ),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: const Text('Backup su Drive adesso'),
              onTap: () => Navigator.pop(ctx, 'drive'),
            ),
            ListTile(
              leading: const Icon(Icons.unarchive_outlined),
              title: const Text('Ripristina da un backup'),
              subtitle: const Text('Aggiunge i quaderni mancanti e aggiorna quelli più vecchi'),
              onTap: () => Navigator.pop(ctx, 'restore'),
            ),
          ],
        ),
      ),
    );
    if (v == null || !mounted) return;
    if (v == 'drive') {
      setState(() => _busy = true);
      final r = await SyncService.instance.weeklyBackup(force: true);
      if (mounted) setState(() => _busy = false);
      _snack(r == null ? 'Backup non riuscito: controlla l\'accesso con Google e la connessione' : 'Backup caricato su Drive, cartella "Folio Backup"');
      return;
    }
    setState(() => _busy = true);
    try {
      if (v == 'make') {
        final path = await BackupService.create();
        if (!mounted) return;
        setState(() => _busy = false);
        await Share.shareXFiles([XFile(path)], subject: 'Backup Folio');
      } else {
        setState(() => _busy = false);
        final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
        final f = res?.files.single.path;
        if (f == null) return;
        setState(() => _busy = true);
        final n = await BackupService.restore(f);
        _snack(n == 0 ? 'Era già tutto aggiornato' : '$n quaderni ripristinati');
      }
    } catch (e) {
      _snack('Backup non riuscito: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      _refresh();
    }
  }

  Future<void> _editTags(NotebookMeta m) async {
    final nb = await Storage.instance.load(m.id);
    final c = TextEditingController(text: nb.tags.join(', '));
    if (!mounted) return;
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Etichette'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(
              labelText: 'Separate da virgole', hintText: 'es. anestesia, tedesco, esami'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Salva')),
        ],
      ),
    );
    if (v == null) return;
    nb.tags = v.split(',').map((t) => t.trim()).where((t) => t.isNotEmpty).toSet().toList();
    await Storage.instance.save(nb);
  }

  void _snack(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final all = _items;
    final searching = _query.trim().isNotEmpty;
    final allTags = <String>{for (final m in all ?? <NotebookMeta>[]) ...m.tags}.toList()..sort();
    if (_tag != null && !allTags.contains(_tag)) _tag = null;
    final officeSection = _section == 'doc' || _section == 'sheet' || _section == 'slides' || _section == 'sources';
    final visible = all
        ?.where((m) => _section == 'all' ||
            (_section == 'notebook'
                ? !m.isOffice
                : _section == 'sources'
                    ? m.source != null
                    : m.kind == _section))
        .where((m) => searching || officeSection
            ? (!searching ||
                m.title.toLowerCase().contains(_query.toLowerCase()) ||
                m.tags.any((t) => t.toLowerCase().contains(_query.toLowerCase())))
            : _tag != null
                ? m.tags.contains(_tag)
                : m.folder == _folderId ||
                    (_folder == null && !_folders.any((f) => f.id == m.folder)))
        .toList();
    final width = MediaQuery.of(context).size.width;
    final pad = width > 900 ? 40.0 : 20.0;

    return PopScope(
      canPop: _folder == null,
      onPopInvoked: (didPop) {
        if (!didPop) setState(() => _folder = null);
      },
      child: Scaffold(
        drawer: width >= 1000 ? null : Drawer(child: SafeArea(child: _sectionMenu(theme, inDrawer: true))),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: _busy ? null : _newForSection,
          icon: const Icon(Icons.add_rounded),
          label: Text(switch (_section) {
            'doc' => 'Nuovo Word',
            'sheet' => 'Nuovo Excel',
            'slides' => 'Nuova presentazione',
            'sources' => 'Importa articoli',
            _ => 'Nuovo',
          }),
        ),
        body: Row(children: [
          if (width >= 1000) SizedBox(width: 230, child: _sectionMenu(theme, inDrawer: false)),
          if (width >= 1000) const VerticalDivider(width: 1),
          Expanded(child: Stack(
          children: [
            CustomScrollView(
              slivers: [
                SliverSafeArea(
                  bottom: false,
                  sliver: SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 20, pad, 8),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          if (_folder != null)
                            IconButton(
                              icon: const Icon(Icons.arrow_back_rounded),
                              onPressed: () => setState(() => _folder = null),
                            )
                          else if (width < 1000)
                            Builder(
                              builder: (c) => IconButton(
                                tooltip: 'Sezioni',
                                icon: const Icon(Icons.menu_rounded),
                                onPressed: () => Scaffold.of(c).openDrawer(),
                              ),
                            ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (_folder == null)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Text(_today(),
                                        style: theme.textTheme.labelLarge
                                            ?.copyWith(color: theme.colorScheme.secondary)),
                                  ),
                                Text(_folder?.name ?? (_section == 'all' ? 'Libreria' : _sections.firstWhere((x) => x.$1 == _section).$2),
                                    style: theme.textTheme.displaySmall?.copyWith(fontSize: 40)),
                                Text(
                                  all == null
                                      ? ''
                                      : _folder == null
                                          ? '${all.length} quaderni · ${_folders.length} cartelle'
                                          : '${visible?.length ?? 0} quaderni',
                                  style: theme.textTheme.bodyMedium
                                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          if (_folder != null)
                            IconButton(
                              icon: const Icon(Icons.more_horiz_rounded),
                              onPressed: () => _folderMenu(_folder!),
                            ),
                          IconButton(
                            tooltip: 'Backup completo',
                            icon: const Icon(Icons.inventory_2_outlined),
                            onPressed: _busy ? null : _backupSheet,
                          ),
                          IconButton(
                            tooltip: 'Sincronizzazione',
                            icon: Icon(SyncService.instance.signedIn
                                ? Icons.cloud_done_outlined
                                : Icons.cloud_off_outlined),
                            onPressed: _syncSheet,
                          ),
                          IconButton(
                            tooltip: 'Apri il progetto in Claude',
                            icon: const Icon(Icons.auto_awesome_outlined),
                            onPressed: () => launchUrl(Uri.parse(claudeProjectUrl),
                                mode: LaunchMode.externalApplication),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, 8, pad, 8),
                  sliver: SliverToBoxAdapter(
                    child: SearchBar(
                      hintText: 'Cerca titoli, testo e scrittura a mano',
                      leading: const Padding(
                        padding: EdgeInsets.only(left: 8),
                        child: Icon(Icons.search_rounded),
                      ),
                      elevation: const WidgetStatePropertyAll(0),
                      backgroundColor:
                          WidgetStatePropertyAll(theme.colorScheme.surfaceContainerHigh),
                      onChanged: _onQuery,
                    ),
                  ),
                ),
                if (_section == 'all' && _folder == null && !searching && _tag == null && all != null && all.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 6, pad, 4),
                    sliver: SliverToBoxAdapter(
                      child: TodayCard(key: ValueKey(all.length), items: all, onOpen: (id) => _open(id)),
                    ),
                  ),
                if (allTags.isNotEmpty && !searching)
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 48,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: EdgeInsets.symmetric(horizontal: pad, vertical: 6),
                        children: [
                          for (final t in allTags)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FilterChip(
                                avatar: const Icon(Icons.sell_outlined, size: 16),
                                label: Text(t),
                                selected: _tag == t,
                                onSelected: (v) => setState(() => _tag = v ? t : null),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                if (_folder == null && !searching && _tag == null && _folders.isNotEmpty) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 18, pad, 10),
                    sliver: SliverToBoxAdapter(
                        child: Text('Cartelle', style: theme.textTheme.titleMedium)),
                  ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 104,
                      child: ListView.separated(
                        padding: EdgeInsets.symmetric(horizontal: pad),
                        scrollDirection: Axis.horizontal,
                        itemCount: _folders.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 12),
                        itemBuilder: (_, i) {
                          final f = _folders[i];
                          final n = (all ?? []).where((m) => m.folder == f.id).length;
                          return _FolderTile(
                            folder: f,
                            count: n,
                            onTap: () => setState(() => _folder = f),
                            onLongPress: () => _folderMenu(f),
                          );
                        },
                      ),
                    ),
                  ),
                ],
                if (visible != null && visible.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 22, pad, 10),
                    sliver: SliverToBoxAdapter(
                      child: Text(searching ? 'Risultati' : 'Quaderni',
                          style: theme.textTheme.titleMedium),
                    ),
                  ),
                if (searching && _hits.isNotEmpty) ...[
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 18, pad, 6),
                    sliver: SliverToBoxAdapter(
                        child: Text('Nelle pagine', style: theme.textTheme.titleMedium)),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: pad),
                    sliver: SliverList.separated(
                      itemCount: _hits.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final h = _hits[i];
                        return Material(
                          color: theme.colorScheme.surfaceContainerLowest,
                          borderRadius: BorderRadius.circular(14),
                          child: ListTile(
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                            leading: const Icon(Icons.find_in_page_outlined),
                            title: Text('${h.title} · pagina ${h.pageIndex + 1}'),
                            subtitle: Text('…${h.snippet}…', maxLines: 2, overflow: TextOverflow.ellipsis),
                            onTap: () => _open(h.nbId, h.pageIndex),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                if (visible == null)
                  const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))
                else if (visible.isEmpty && !(searching && _hits.isNotEmpty))
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _EmptyState(searching: searching, inFolder: _folder != null),
                  )
                else
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 0, pad, 110),
                    sliver: SliverGrid(
                      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 180,
                        mainAxisSpacing: 26,
                        crossAxisSpacing: 20,
                        childAspectRatio: 0.58,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (_, i) => Stack(
                          children: [
                            Positioned.fill(
                              child: _NotebookCard(
                                meta: visible[i],
                                root: _root,
                                onTap: () => _open(visible[i].id),
                                onLongPress: () => _itemMenu(visible[i]),
                              ),
                            ),
                            if (visible[i].shared)
                              const Positioned(
                                top: 8,
                                left: 8,
                                child: IgnorePointer(
                                  child: CircleAvatar(
                                    radius: 13,
                                    backgroundColor: Color(0xCC2B5FD9),
                                    child: Icon(Icons.people_alt_rounded, size: 15, color: Colors.white),
                                  ),
                                ),
                              ),
                            if (visible[i].locked)
                              const Positioned(
                                top: 8,
                                right: 8,
                                child: IgnorePointer(
                                  child: CircleAvatar(
                                    radius: 13,
                                    backgroundColor: Color(0xCC1B2A4A),
                                    child: Icon(Icons.lock_rounded, size: 15, color: Color(0xFFD4B47E)),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        childCount: visible.length,
                      ),
                    ),
                  ),
              ],
            ),
            if (_busy)
              const ColoredBox(
                color: Colors.black26,
                child: Center(child: CircularProgressIndicator()),
              ),
          ],
        )),
        ]),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Sezioni: Quaderni, Word, Excel, PowerPoint

  String _section = 'all';

  static const _sections = [
    ('all', 'Tutto', Icons.dashboard_outlined, 0xFFB08D57),
    ('notebook', 'Quaderni e PDF', Icons.menu_book_rounded, 0xFF233D9C),
    ('doc', 'Word', Icons.description_rounded, 0xFF2B579A),
    ('sheet', 'Excel', Icons.grid_on_rounded, 0xFF1D6F42),
    ('slides', 'PowerPoint', Icons.slideshow_rounded, 0xFFC43E1C),
    ('sources', 'Fonti', Icons.article_rounded, 0xFF0F8B8D),
  ];

  Widget _sectionMenu(ThemeData theme, {required bool inDrawer}) {
    final counts = <String, int>{};
    for (final m in _items ?? <NotebookMeta>[]) {
      final k = m.isOffice ? m.kind : 'notebook';
      counts[k] = (counts[k] ?? 0) + 1;
      if (m.source != null) counts['sources'] = (counts['sources'] ?? 0) + 1;
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 18, 12, 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
          child: Text('Folio', style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
        ),
        for (final s in _sections)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: ListTile(
              selected: _section == s.$1,
              selectedTileColor: Color(s.$4).withOpacity(0.12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              leading: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(color: Color(s.$4).withOpacity(0.15), borderRadius: BorderRadius.circular(10)),
                child: Icon(s.$3, color: Color(s.$4), size: 21),
              ),
              title: Text(s.$2, style: const TextStyle(fontWeight: FontWeight.w600)),
              trailing: s.$1 == 'all' ? null : Text('${counts[s.$1] ?? 0}', style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
              onTap: () {
                setState(() {
                  _section = s.$1;
                  _folder = null;
                });
                if (inDrawer) Navigator.pop(context);
              },
            ),
          ),
        const Divider(height: 28),
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: const Icon(Icons.manage_search),
          title: const Text('Chiedi ai tuoi file'),
          subtitle: const Text('L\'AI risponde da quaderni e documenti'),
          onTap: () {
            if (inDrawer) Navigator.pop(context);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AskFolioScreen()));
          },
        ),
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: const Icon(Icons.translate),
          title: const Text('Vocabolario tedesco'),
          subtitle: const Text('Ripasso, pronuncia e quiz'),
          onTap: () {
            if (inDrawer) Navigator.pop(context);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VocabScreen()));
          },
        ),
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: const Icon(Icons.settings_remote_outlined),
          title: const Text('Telecomando'),
          subtitle: const Text('Guida una presentazione dal telefono'),
          onTap: () {
            if (inDrawer) Navigator.pop(context);
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const RemoteScreen()));
          },
        ),
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: const Icon(Icons.delete_outline),
          title: const Text('Cestino'),
          subtitle: const Text('Recupera i file eliminati (30 giorni)'),
          onTap: () async {
            if (inDrawer) Navigator.pop(context);
            if (await Trash.show(context)) _refresh();
          },
        ),
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: const Icon(Icons.file_open_outlined),
          title: const Text('Apri un file'),
          subtitle: const Text('PDF, Word, Excel, PowerPoint, CSV'),
          onTap: () {
            if (inDrawer) Navigator.pop(context);
            _importPdf();
          },
        ),
      ],
    );
  }

  Future<void> _newForSection() async {
    switch (_section) {
      case 'sheet':
        final v = await pickFrom(context, 'Excel', {
          'new': 'Nuovo foglio vuoto',
          for (final e in SheetTemplates.names.entries) 't_${e.key}': 'Modello: ${e.value}',
          'photo': 'Da una foto di una tabella',
          'open': 'Apri un file Excel o CSV',
        });
        if (v == 'open') return _importPdf();
        if (v == null || !mounted) return;
        Workbook wb;
        var title = 'Foglio di calcolo';
        if (v == 'photo') {
          final rows = await TableFromPhoto.run(context);
          if (rows == null || rows.isEmpty || !mounted) return;
          wb = Workbook([rowsToSheet(rows, 'Tabella')]);
          title = 'Tabella da foto';
        } else if (v.startsWith('t_')) {
          wb = SheetTemplates.build(v.substring(2));
          title = SheetTemplates.names[v.substring(2)]!;
        } else {
          wb = Workbook.empty();
        }
        final n = await askText(context, 'Nome del foglio di calcolo', title);
        if (n == null) return;
        final nb = await Storage.instance.createOffice('sheet', n.trim().isEmpty ? title : n.trim(), wb.toJson(), folder: _folderId);
        await _open(nb.id);
        break;
      case 'slides':
        final v = await pickFrom(context, 'PowerPoint', {'new': 'Nuova presentazione', 'open': 'Apri un file PowerPoint'});
        if (v == 'open') return _importPdf();
        if (v != 'new' || !mounted) return;
        final theme = await pickFrom(context, 'Tema', {for (var i = 0; i < slideThemes.length; i++) '$i': slideThemes[i].name});
        if (theme == null || !mounted) return;
        final n = await askText(context, 'Nuova presentazione', 'Presentazione');
        if (n == null) return;
        final deck = Deck(theme: int.parse(theme));
        deck.slides.add(deck.newSlide('title'));
        final nb = await Storage.instance.createOffice('slides', n.trim().isEmpty ? 'Presentazione' : n.trim(), deck.toJson(), folder: _folderId);
        await _open(nb.id);
        break;
      case 'sources':
        final n = await SourcesLibrary.importFiles(context, folder: _folderId);
        if (n > 0) _snack('$n articoli importati: titoli, autori e DOI letti dai PDF');
        _refresh();
        break;
      case 'doc':
        final v = await pickFrom(context, 'Word', {'new': 'Nuovo documento', 'open': 'Apri un file Word'});
        if (v == 'open') return _importPdf();
        if (v != 'new' || !mounted) return;
        final n = await askText(context, 'Nuovo documento', 'Documento');
        if (n == null) return;
        final nb = await Storage.instance.createDoc(n.trim().isEmpty ? 'Documento' : n.trim(), [
          {'insert': '\n'}
        ], folder: _folderId);
        await _open(nb.id);
        break;
      default:
        _newMenu();
    }
  }
}

class _BigOption extends StatelessWidget {
  const _BigOption({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: theme.colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, color: color),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium),
                      Text(subtitle,
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: theme.colorScheme.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FolderTile extends StatelessWidget {
  const _FolderTile({
    required this.folder,
    required this.count,
    required this.onTap,
    required this.onLongPress,
  });

  final FolderInfo folder;
  final int count;
  final VoidCallback onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = Color(folder.color);
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        width: 150,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color.lerp(c, Colors.white, 0.12)!, c],
          ),
          boxShadow: [
            BoxShadow(color: c.withOpacity(0.35), blurRadius: 12, offset: const Offset(0, 5)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.folder_rounded, color: Colors.white, size: 26),
            const Spacer(),
            Text(folder.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 15)),
            Text('$count quaderni',
                style: TextStyle(color: Colors.white.withOpacity(0.8), fontSize: 12)),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.searching, required this.inFolder});
  final bool searching, inFolder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withOpacity(0.08),
                shape: BoxShape.circle,
              ),
              child: Icon(searching ? Icons.search_off_rounded : Icons.auto_stories_rounded,
                  size: 44, color: theme.colorScheme.primary),
            ),
            const SizedBox(height: 20),
            Text(
              searching
                  ? 'Nessun risultato'
                  : inFolder
                      ? 'Cartella vuota'
                      : 'Inizia il tuo primo quaderno',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              searching
                  ? 'Prova con un altro nome.'
                  : 'Tocca "Nuovo" per creare un quaderno, un\'agenda o importare un PDF.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// Copertina del quaderno: tela colorata con dorso ed etichetta, oppure
/// l'anteprima della prima pagina per i PDF.
class _NotebookCard extends StatelessWidget {
  const _NotebookCard({
    required this.meta,
    required this.root,
    required this.onTap,
    required this.onLongPress,
  });

  final NotebookMeta meta;
  final String? root;
  final VoidCallback onTap, onLongPress;

  String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    if (d.year == now.year && d.month == now.month && d.day == now.day) {
      return 'Oggi, ${two(d.hour)}:${two(d.minute)}';
    }
    return '${two(d.day)}/${two(d.month)}/${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final thumb = root == null ? null : File('$root/${meta.id}/thumb.png');
    final hasThumb = meta.hasPdf && thumb != null && thumb.existsSync();
    final c = Color(meta.cover);
    final isAgenda = meta.firstDate != 0;

    Widget cover;
    if (meta.isSheet || meta.isSlides) {
      final sheet = meta.isSheet;
      final col = Color(sheet ? 0xFF1D6F42 : 0xFFC43E1C);
      cover = Container(
        color: const Color(0xFFFDFDFC),
        padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(7)),
              child: Text(sheet ? 'X' : 'P', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            const SizedBox(height: 12),
            Text(meta.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: display(14, color: const Color(0xFF22262E), weight: 600)),
            const SizedBox(height: 10),
            Expanded(
              child: sheet
                  ? GridView.count(
                      crossAxisCount: 4,
                      physics: const NeverScrollableScrollPhysics(),
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2,
                      childAspectRatio: 2.2,
                      children: [
                        for (var i = 0; i < 16; i++)
                          Container(color: i < 4 ? col.withOpacity(0.35) : const Color(0xFFECEAE5)),
                      ],
                    )
                  : Container(
                      decoration: BoxDecoration(color: col.withOpacity(0.10), borderRadius: BorderRadius.circular(6), border: Border.all(color: col.withOpacity(0.35))),
                      child: Center(child: Icon(Icons.slideshow_rounded, color: col.withOpacity(0.7))),
                    ),
            ),
          ],
        ),
      );
    } else if (meta.isDoc) {
      cover = Container(
        color: const Color(0xFFFDFDFC),
        padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: const Color(0xFF2B579A), borderRadius: BorderRadius.circular(7)),
              child: const Text('W', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 16)),
            ),
            const SizedBox(height: 12),
            Text(meta.title,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: display(14, color: const Color(0xFF22262E), weight: 600)),
            const SizedBox(height: 10),
            for (var i = 0; i < 6; i++)
              Container(
                height: 3,
                margin: const EdgeInsets.only(bottom: 7),
                width: i == 5 ? 50 : double.infinity,
                color: const Color(0xFFE6E2DA),
              ),
          ],
        ),
      );
    } else if (hasThumb) {
      cover = Stack(
        fit: StackFit.expand,
        children: [
          Image.file(thumb, fit: BoxFit.cover, gaplessPlayback: true),
          Positioned(
            right: 8,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: const Color(0xFFC4573A),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text('PDF',
                  style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w800)),
            ),
          ),
        ],
      );
    } else {
      cover = Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color.lerp(c, Colors.white, 0.10)!, c, Color.lerp(c, Colors.black, 0.15)!],
          ),
        ),
        child: Stack(
          children: [
            // Dorso
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 14,
              child: Container(color: Colors.black.withOpacity(0.16)),
            ),
            Positioned(
              left: 14,
              top: 0,
              bottom: 0,
              width: 1.5,
              child: Container(color: Colors.white.withOpacity(0.18)),
            ),
            // Trama della tela
            const Positioned.fill(child: CustomPaint(painter: _LinenPainter())),
            // Segnalibro in ottone
            Positioned(
              right: 22,
              top: 0,
              child: CustomPaint(size: const Size(12, 34), painter: _RibbonPainter()),
            ),
            // Etichetta con filetto dorato
            Positioned(
              left: 26,
              right: 18,
              bottom: 26,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFBF8F1),
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: const Color(0xFFC9A86A), width: 1),
                  boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 4, offset: Offset(0, 1))],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(isAgenda ? Icons.calendar_month_rounded : Icons.auto_stories_rounded,
                        size: 15, color: c),
                    const SizedBox(height: 6),
                    Text(
                      meta.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: display(14, color: const Color(0xFF22262E), weight: 600),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  bottomLeft: Radius.circular(4),
                  topRight: Radius.circular(12),
                  bottomRight: Radius.circular(12),
                ),
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withOpacity(0.18),
                      blurRadius: 14,
                      offset: const Offset(0, 6)),
                  BoxShadow(
                      color: Colors.black.withOpacity(0.06),
                      blurRadius: 2,
                      offset: const Offset(0, 1)),
                ],
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  bottomLeft: Radius.circular(4),
                  topRight: Radius.circular(12),
                  bottomRight: Radius.circular(12),
                ),
                child: cover,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(meta.title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall),
          const SizedBox(height: 2),
          Text(meta.isDoc ? 'Word · ${_date(meta.updated)}' : meta.isSheet ? 'Excel · ${_date(meta.updated)}' : meta.isSlides ? 'PowerPoint · ${_date(meta.updated)}' : '${meta.pageCount} pag. · ${_date(meta.updated)}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}


/// Trama sottile tipo tela di copertina.
class _LinenPainter extends CustomPainter {
  const _LinenPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final a = Paint()
      ..color = const Color(0x10FFFFFF)
      ..strokeWidth = 0.6;
    final b = Paint()
      ..color = const Color(0x0C000000)
      ..strokeWidth = 0.6;
    for (var y = 0.0; y < size.height; y += 2.2) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), a);
    }
    for (var x = 0.0; x < size.width; x += 2.6) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), b);
    }
    // Riflesso morbido in alto a sinistra
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.center,
          colors: [Color(0x22FFFFFF), Color(0x00FFFFFF)],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}

class _RibbonPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(size.width / 2, size.height - 5)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawShadow(p, Colors.black, 2, false);
    canvas.drawPath(
      p,
      Paint()
        ..shader = const LinearGradient(
          colors: [Color(0xFFE2C48C), Color(0xFFB08D57), Color(0xFF8C6B3C)],
        ).createShader(Offset.zero & size),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}
