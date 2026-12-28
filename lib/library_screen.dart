import 'dart:async';
import 'v32_tools.dart';
import 'v33_tools.dart';
import 'v34_tools.dart';
import 'reading_modes.dart';
import 'report.dart';
import 'cloud_gate.dart';
import 'io.dart';
import 'media_cache.dart';
import 'export.dart';
import 'docx_import.dart' show DocxConverter;
import 'paths.dart';
import 'package:image_picker/image_picker.dart';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'extras.dart';
import 'office_common.dart';
import 'office_extras.dart';
import 'folio_plus.dart';
import 'more_features.dart';
import 'more_features2.dart';
import 'research.dart';
import 'study_hospital.dart';
import 'prefs.dart';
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
import 'io_helpers.dart';
import 'picker.dart';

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
    SmartFolder.load().then((l) => mounted ? setState(() => _smart = l) : null);
    Pinned.ids().then((l) => mounted ? setState(() => _pinned = l) : null);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await Future.delayed(const Duration(seconds: 8));
      if (!mounted) return;
      final st = await Storage.instance.loadSettings();
      final last = (st['updCheck'] as num?)?.toInt() ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - last > 86400000) {
        await Storage.instance.saveSettings({'updCheck': now});
        if (mounted) AppUpdater.check(context, quiet: true);
      }
      ReadOnlyLink.cleanup();
      PcBackup.run();
    });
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
      if (f.type == SharedMediaType.text || f.type == SharedMediaType.url) {
        final url = RegExp(r'https?://\S+').firstMatch(f.path)?.group(0);
        if (url == null) continue;
        setState(() => _busy = true);
        try {
          final id = await WebClip.save(url);
          if (id == null) {
            _snack('Non riesco a leggere l\'articolo da questa pagina');
          } else {
            _refresh();
            await _open(id);
          }
        } catch (_) {
          _snack('Pagina non raggiungibile');
        } finally {
          if (mounted) setState(() => _busy = false);
        }
        continue;
      }
      await _importPath(f.path, f.path.split('/').last);
    }
  }

  Future<void> _importPath(String path, String fileName, {String? folder}) async {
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
      final nb = await Storage.instance.importPdf(path, name, folder: folder ?? _folderId);
      if (!mounted) return;
      setState(() => _busy = false);
      await _open(nb.id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('Non riesco ad aprire il file: $e');
    }
  }

  final _searchCtl = SearchController();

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
    await cloudReady(context, id);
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
    final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf', 'docx', 'xlsx', 'xlsm', 'csv', 'pptx']);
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
                icon: Icons.school_outlined,
                color: const Color(0xFF6B4FA0),
                title: 'Lezione registrata',
                subtitle: 'Apri le slide in PDF e registra l\'audio mentre scrivi',
                onTap: () async {
                  Navigator.pop(ctx);
                  final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
                  final f = res?.files.single;
                  if (f?.path == null || !mounted) return;
                  final nb = await Storage.instance.importPdf(f!.path!, 'Lezione · ${f.name.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '')}', folder: _folderId);
                  if (!mounted) return;
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => EditorScreen(notebookId: nb.id, autoRecord: true)));
                  _refresh();
                },
              ),
              _BigOption(
                icon: Icons.translate_rounded,
                color: const Color(0xFFC8102E),
                title: 'Quaderno di tedesco',
                subtitle: 'Lezione, Vokabeln der·die·das, verbi, casi, Schreiben, dialoghi',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createGerman(folder: _folderId);
                  await _open(nb.id);
                },
              ),
              _BigOption(
                icon: Icons.language_rounded,
                color: const Color(0xFF1F4E8C),
                title: 'Quaderno di inglese medico',
                subtitle: 'Vocabulary con pronuncia (americano) e frasi cliniche',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createEnglish(folder: _folderId);
                  await _open(nb.id);
                },
              ),
              _BigOption(
                icon: Icons.flight_takeoff_rounded,
                color: const Color(0xFF2A9D8F),
                title: 'Quaderno di viaggio',
                subtitle: 'Itinerario giorno per giorno, valigia e documenti',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createTravel(folder: _folderId);
                  await _open(nb.id);
                },
              ),
              _BigOption(
                icon: Icons.shopping_cart_outlined,
                color: const Color(0xFFE9A23B),
                title: 'Liste di casa e spesa',
                subtitle: 'Da condividere: menu del quaderno → Condividi in tempo reale',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createHouseLists(folder: _folderId);
                  await _open(nb.id);
                },
              ),
              _BigOption(
                icon: Icons.menu_book_outlined,
                color: const Color(0xFF0F8B8D),
                title: 'Diario della specializzazione',
                subtitle: 'Una pagina per ogni giorno dell\'anno',
                onTap: () async {
                  Navigator.pop(ctx);
                  final nb = await Storage.instance.createAgenda(DateTime.now().year, folder: _folderId);
                  final full = await Storage.instance.load(nb.id);
                  full.title = 'Diario della specializzazione ${DateTime.now().year}';
                  await Storage.instance.save(full);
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
                    if (path == null || !mounted) return;
                    final d = DateTime.now();
                    final info = await _askScanInfo('Scansione ${d.day}-${d.month}-${d.year}');
                    if (info == null) return;
                    final folder = await Storage.instance.ensureFolder('Documenti');
                    if (info.$2 != null) await Scadenze.add(info.$1, info.$2!, 'doc');
                    await _importPath(path, '${info.$1}.pdf', folder: folder);
                    _refresh();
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
                leading: const Icon(Icons.checklist),
                title: const Text('Seleziona più file'),
                onTap: () => Navigator.pop(ctx, 'select')),
            ListTile(
                leading: Icon(_pinned.contains(m.id) ? Icons.push_pin : Icons.push_pin_outlined),
                title: Text(_pinned.contains(m.id) ? 'Togli dai protocolli' : 'Fissa tra i protocolli'),
                onTap: () => Navigator.pop(ctx, 'pin')),
            if (!m.isOffice)
              ListTile(
                  leading: const Icon(Icons.add_photo_alternate_outlined),
                  title: const Text('Copertina da una foto'),
                  onTap: () => Navigator.pop(ctx, 'coverimg')),
            ListTile(
                leading: const Icon(Icons.link_rounded),
                title: const Text('Link di sola lettura'),
                subtitle: const Text('Per chi non ha Folio'),
                onTap: () => Navigator.pop(ctx, 'publink')),
            if (m.hasPdf)
              ListTile(
                  leading: const Icon(Icons.verified_outlined),
                  title: const Text('Firma digitale con certificato'),
                  onTap: () => Navigator.pop(ctx, 'certsign')),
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
      case 'select':
        setState(() => _selected.add(m.id));
        return;
      case 'pin':
        final on = await Pinned.toggle(m.id);
        _pinned = await Pinned.ids();
        _snack(on ? 'Fissato tra i protocolli: lo trovi nel menu laterale' : 'Tolto dai protocolli');
        break;
      case 'coverimg':
        final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 900);
        if (x == null) break;
        final dir = await Storage.instance.dirOf(m.id);
        await File(x.path).copy('${dir.path}/copertina.jpg');
        PaintingBinding.instance.imageCache.clear();
        final nb = await Storage.instance.load(m.id);
        await Storage.instance.save(nb);
        break;
      case 'publink':
      case 'certsign':
        final path = await _exportForShare(m);
        if (path == null || !mounted) break;
        if (v == 'publink') {
          await ReadOnlyLink.share(context, path, m.title);
        } else {
          final signed = await CertSign.sign(context, path, m.title);
          if (signed != null) await Share.shareXFiles([xFile(signed)]);
        }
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
        await Share.shareXFiles([xFile(path)], subject: 'Backup Folio');
      } else {
        setState(() => _busy = false);
        final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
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
    final officeSection = _section != 'all' && _section != 'notebook';
    final visible = all
        ?.where((m) => _section == 'all'
            ? (searching || !_isArchived(m))
            : _section == 'notebook'
                ? !m.isOffice
                : _section == 'sources'
                    ? m.source != null
                    : _section == 'pinned'
                        ? _pinned.contains(m.id)
                        : _section == 'archive'
                            ? _isArchived(m)
                            : _section.startsWith('smart:')
                                ? (int.tryParse(_section.substring(6)) ?? -1) < _smart.length && _smart[int.parse(_section.substring(6))].matches(m)
                                : m.kind == _section)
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
        bottomNavigationBar: _selected.isEmpty
            ? null
            : SafeArea(
                child: Material(
                  elevation: 8,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(children: [
                      IconButton(tooltip: 'Annulla selezione', icon: const Icon(Icons.close), onPressed: () => setState(_selected.clear)),
                      Text('${_selected.length} selezionati', style: const TextStyle(fontWeight: FontWeight.w600)),
                      const Spacer(),
                      IconButton(tooltip: 'Seleziona tutti', icon: const Icon(Icons.select_all), onPressed: () => setState(() => _selected.addAll((visible ?? []).map((m) => m.id)))),
                      IconButton(tooltip: 'Sposta in una cartella', icon: const Icon(Icons.drive_file_move_outline), onPressed: () => _bulk('move')),
                      IconButton(tooltip: 'Aggiungi un\'etichetta', icon: const Icon(Icons.sell_outlined), onPressed: () => _bulk('tag')),
                      IconButton(tooltip: 'Fissa tra i protocolli', icon: const Icon(Icons.push_pin_outlined), onPressed: () => _bulk('pin')),
                      IconButton(tooltip: 'Elimina', icon: const Icon(Icons.delete_outline), onPressed: () => _bulk('delete')),
                    ]),
                  ),
                ),
              ),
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
                                Text(_folder?.name ?? (_section == 'all' ? 'Libreria' : _section.startsWith('smart:') ? (_smart.elementAtOrNull(int.tryParse(_section.substring(6)) ?? 99)?.name ?? 'Cartella') : _sections.firstWhere((x) => x.$1 == _section).$2),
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
                      controller: _searchCtl,
                      trailing: [
                        IconButton(
                          tooltip: 'Cerca a voce',
                          icon: const Icon(Icons.mic_none_rounded),
                          onPressed: () async {
                            final q = await voiceQuery(context);
                            if (q == null || q.isEmpty || !mounted) return;
                            _searchCtl.text = q;
                            _onQuery(q);
                          },
                        ),
                      ],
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
                                onTap: () => _selected.isNotEmpty ? _toggleSel(visible[i].id) : _open(visible[i].id),
                                onLongPress: () => _selected.isNotEmpty ? _toggleSel(visible[i].id) : _itemMenu(visible[i]),
                              ),
                            ),
                            if (_selected.contains(visible[i].id))
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: const Color(0x332B5FD9),
                                      border: Border.all(color: const Color(0xFF2B5FD9), width: 3),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    alignment: Alignment.topRight,
                                    padding: const EdgeInsets.all(6),
                                    child: const CircleAvatar(radius: 13, backgroundColor: Color(0xFF2B5FD9), child: Icon(Icons.check, size: 16, color: Colors.white)),
                                  ),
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
    ('pinned', 'Protocolli', Icons.push_pin_outlined, 0xFFB3261E),
    ('archive', 'Archivio', Icons.inventory_2_outlined, 0xFF6B6F78),
  ];

  Widget _sectionMenu(ThemeData theme, {required bool inDrawer}) {
    final counts = <String, int>{};
    for (final m in _items ?? <NotebookMeta>[]) {
      final k = m.isOffice ? m.kind : 'notebook';
      counts[k] = (counts[k] ?? 0) + 1;
      if (m.source != null) counts['sources'] = (counts['sources'] ?? 0) + 1;
      if (_pinned.contains(m.id)) counts['pinned'] = (counts['pinned'] ?? 0) + 1;
      if (_isArchived(m)) counts['archive'] = (counts['archive'] ?? 0) + 1;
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
        for (var i = 0; i < _smart.length; i++)
          ListTile(
            selected: _section == 'smart:$i',
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            leading: const Icon(Icons.auto_awesome_motion_outlined),
            title: Text(_smart[i].name),
            trailing: Text('${(_items ?? []).where(_smart[i].matches).length}', style: TextStyle(color: theme.colorScheme.onSurfaceVariant)),
            onTap: () {
              setState(() {
                _section = 'smart:$i';
                _folder = null;
              });
              if (inDrawer) Navigator.pop(context);
            },
            onLongPress: () async {
              final f = await SmartFolder.edit(context, _smart[i]);
              if (f == null) return;
              _smart[i] = f;
              await SmartFolder.save(_smart);
              setState(() {});
            },
          ),
        ListTile(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          leading: const Icon(Icons.create_new_folder_outlined),
          title: const Text('Nuova cartella intelligente'),
          onTap: () async {
            final f = await SmartFolder.edit(context);
            if (f == null) return;
            _smart.add(f);
            await SmartFolder.save(_smart);
            setState(() {});
          },
        ),
        const Divider(height: 28),
        _tool(Icons.manage_search, 'Chiedi ai tuoi file', 'L\'AI risponde da quaderni e documenti', inDrawer, () => _push(const AskFolioScreen())),
        _tool(Icons.translate, 'Vocabolario tedesco', 'Ripasso, pronuncia e quiz', inDrawer, () => _push(const VocabScreen())),
        _tool(Icons.medical_information_outlined, 'Glossario medico', 'Italiano · tedesco · inglese', inDrawer, () => _push(const GlossaryScreen())),
        _tool(Icons.checklist_rtl, 'Checklist operative', 'WHO, apparecchio, sequenza rapida, trasferimento', inDrawer, () => _push(const ChecklistScreen())),
        _tool(Icons.record_voice_over_outlined, 'Interprete IT ⇄ DE', 'Frasi semplici con i pazienti', inDrawer, () => _push(const InterpreterScreen())),
        _tool(Icons.monitor_heart_outlined, 'Tutor ECG ed EGA', 'Lettura guidata e calibro', inDrawer, () => _push(const TutorScreen())),
        _tool(Icons.help_outline, 'Dubbi per il tutor', null, inDrawer, () => Doubts.screen(context)),
        ExpansionTile(
          leading: const Icon(Icons.handyman_outlined),
          title: const Text('Altri strumenti'),
          shape: const Border(),
          children: [
            _tool(Icons.account_tree_outlined, 'Indice per argomento', 'Tutti i quaderni raggruppati dall\'AI', inDrawer, () => TopicIndex.open(context, _open)),
            _tool(Icons.rule_folder_outlined, 'Le mie linee guida', 'Con l\'anno e l\'avviso se sono vecchie', inDrawer, () => GuidelinesView.open(context, _open)),
            _tool(Icons.palette_outlined, 'Colori di lettura', 'Seppia, crema, salvia, notte calda…', inDrawer, () => ReadingMode.sheet(context)),
            _tool(Icons.verified_user_outlined, 'Verifica il backup', 'Controlla che si possa ripristinare', inDrawer, () => BackupCheck.run(context)),
            if (AnestesiaLink.available) _tool(Icons.medication_outlined, 'App Anestesia', 'Calcolo dosi', inDrawer, () => AnestesiaLink.open(context)),
            _tool(Icons.bug_report_outlined, 'Segnala un problema', 'Versione, errori e foto dello schermo', inDrawer, () => ProblemReport.open(context)),
            _tool(Icons.calendar_month_outlined, 'Ripasso della settimana', 'Riepilogo dall\'AI', inDrawer, () => WeeklyReview.show(context)),
            _tool(Icons.event_available_outlined, 'Scadenze', 'Corsi, ACLS/ATLS, esami, documenti: promemoria 30, 7 e 1 giorno prima', inDrawer, () => _push(const Scadenze())),
            _tool(Icons.cleaning_services_outlined, 'Pulizia dello spazio', 'Quanto occupa ogni quaderno; audio e video eliminabili', inDrawer, () => _push(const StorageCleanup())),
            if (Platform.isAndroid) _tool(Icons.notifications_active_outlined, 'Riepilogo della domenica', 'Notifica alle 18 con il ripasso della settimana', inDrawer, () => _weeklyToggle()),
            _tool(Icons.quiz_outlined, 'Domanda del giorno', 'Una flashcard nella notifica, con le risposte (anche sul Galaxy Watch)', inDrawer,
                () => DailyQuestion.settings(context)),
            _tool(Icons.record_voice_over_outlined, 'Parola sentita in reparto', 'Dettala in tedesco: diventa una carta (anche in Servus)', inDrawer,
                () => WardWords.run(context)),
            _tool(Icons.update_rounded, 'Sposta i giorni saltati del piano', 'Le righe non fatte vanno nei prossimi giorni e nel calendario', inDrawer, () => StudyPlanShift.run(context)),
            _tool(Icons.insights_outlined, 'Statistiche di studio', null, inDrawer, () => StudyStats.screen(context)),
            _tool(Icons.event_note_outlined, 'Piano di studio per un esame', null, inDrawer, () async {
              final id = await StudyPlan.create(context);
              if (id != null) _open(id);
            }),
            _tool(Icons.calculate_outlined, 'Calcolatrice', null, inDrawer, () => QuickCalc.show(context)),
            _tool(Icons.badge_outlined, 'Turni dal piano dell\'ospedale', 'Foto del piano turni', inDrawer, () async {
              final id = await ShiftImport.run(context);
              if (id != null) _open(id);
            }),
            _tool(Icons.receipt_long_outlined, 'Aggiungi uno scontrino', 'Ai rimborsi spese', inDrawer, () async {
              final id = await MoreSheetTemplates.addReceipt(context);
              if (id != null) _refresh();
            }),
            _tool(Icons.image_search_outlined, 'Trova un PDF da una foto', null, inDrawer, () => FindByPhoto.run(context)),
            _tool(Icons.compare_outlined, 'Confronta due PDF', null, inDrawer, () => CompareScreen.pdfs(context)),
            _tool(Icons.library_books_outlined, 'Zotero', 'Importa articoli tra le Fonti', inDrawer, () => Zotero.screen(context)),
            _tool(Icons.ios_share, 'Esporta la bibliografia', 'RIS o BibTeX', inDrawer, () => Zotero.exportSources(context)),
            _tool(Icons.style_outlined, 'Esporta flashcard per Anki', null, inDrawer, () => AnkiExport.run(context)),
            _tool(Icons.content_paste_go, 'Appunti condivisi', 'Tra telefono e PC', inDrawer, () => SharedClipboard.show(context)),
            _tool(Icons.archive_outlined, 'Esporta tutti i file', 'In un unico ZIP', inDrawer, () => ExportAll.run(context)),
            _tool(Icons.content_copy_outlined, 'Trova i duplicati', null, inDrawer, () => Duplicates.show(context, _refresh)),
            _tool(Icons.settings_remote_outlined, 'Telecomando', 'Guida una presentazione dal telefono', inDrawer, () => _push(const RemoteScreen())),
          ],
        ),
        ExpansionTile(
          leading: const Icon(Icons.settings_outlined),
          title: const Text('Impostazioni'),
          shape: const Border(),
          children: [
            _tool(Icons.palette_outlined, 'Aspetto', 'Tema, testo, turno di notte', inDrawer, () => AppPrefs.showSheet(context)),
            _tool(Icons.cloud_sync_outlined, 'Sincronizzazione', null, inDrawer, () => SyncStatusSheet.show(context)),
            _tool(Icons.system_update_outlined, 'Cerca aggiornamenti', null, inDrawer, () => AppUpdater.check(context)),
            if (Platform.isWindows) _tool(Icons.folder_copy_outlined, 'Backup anche sul PC', 'Ogni settimana in una cartella', inDrawer, () => PcBackup.choose(context)),
            _tool(Icons.draw_outlined, 'Penna e scrittura', 'Lingua della grafia, pressione', inDrawer, () => PenSettings.show(context)),
            _tool(Icons.keyboard_outlined, 'Scorciatoie da tastiera', null, inDrawer, () => PenSettings.shortcuts(context)),
          ],
        ),
        _tool(Icons.delete_outline, 'Cestino', 'Recupera i file eliminati (30 giorni)', inDrawer, () async {
          if (await Trash.show(context)) _refresh();
        }),
        _tool(Icons.file_open_outlined, 'Apri un file', 'PDF, Word, Excel, PowerPoint, CSV', inDrawer, _importPdf),
      ],
    );
  }

  Future<String?> _exportForShare(NotebookMeta m) async {
    setState(() => _busy = true);
    try {
      final nb = await Storage.instance.load(m.id);
      final dir = (await Storage.instance.dirOf(m.id)).path;
      final tmp = (await getTemporaryDirectory()).path;
      if (m.isDoc) {
        final docx = '$tmp/${safeName(m.title)}.docx';
        await WordDoc.write(await Storage.instance.loadDoc(m.id), dir, docx, header: nb.docHeader, footer: nb.docFooter);
        return await DocxConverter.toPdf(docx, m.title);
      }
      if (m.isSheet) {
        final wb = Workbook.fromJson(await Storage.instance.loadOffice(m.id));
        final f = File('$tmp/${safeName(m.title)}.pdf');
        await f.writeAsBytes(await wb.toPdf(wb.sheet));
        return f.path;
      }
      if (m.isSlides) {
        final f = File('$tmp/${safeName(m.title)}.pdf');
        await f.writeAsBytes(await deckToPdf(Deck.fromJson(await Storage.instance.loadOffice(m.id)), dir));
        return f.path;
      }
      final media = MediaCache(dir);
      final p = await PdfExporter.export(nb, media: media);
      media.dispose();
      return p;
    } catch (e) {
      _snack('Non riesco a preparare il PDF: $e');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  final Set<String> _selected = {};

  void _toggleSel(String id) => setState(() => _selected.contains(id) ? _selected.remove(id) : _selected.add(id));

  Future<void> _bulk(String op) async {
    final ids = Set<String>.from(_selected);
    if (ids.isEmpty) return;
    switch (op) {
      case 'move':
        final f = await pickFrom(context, 'Sposta in', {'': 'Nessuna cartella', for (final x in _folders) x.id: x.name});
        if (f == null) return;
        for (final id in ids) {
          await Storage.instance.moveToFolder(id, f);
        }
        break;
      case 'tag':
        final t = await askText(context, 'Etichetta da aggiungere', '');
        if (t == null || t.trim().isEmpty) return;
        for (final id in ids) {
          final nb = await Storage.instance.load(id);
          if (!nb.tags.contains(t.trim())) nb.tags.add(t.trim());
          await Storage.instance.save(nb);
        }
        break;
      case 'pin':
        final cur = await Pinned.ids();
        for (final id in ids) {
          if (!cur.contains(id)) await Pinned.toggle(id);
        }
        _pinned = await Pinned.ids();
        break;
      case 'delete':
        final ok = await confirmDialog(context, 'Eliminare ${ids.length} file?', 'Finiranno nel Cestino: potrai recuperarli per 30 giorni.');
        if (!ok) return;
        for (final id in ids) {
          await Storage.instance.delete(id);
        }
        break;
    }
    setState(_selected.clear);
    _refresh();
  }

  bool _isArchived(NotebookMeta m) =>
      !_pinned.contains(m.id) && DateTime.now().millisecondsSinceEpoch - m.updated > 180 * 86400000;

  /// Nome del documento scansionato e, se serve, la sua scadenza.
  Future<(String, DateTime?)?> _askScanInfo(String def) async {
    final t = TextEditingController(text: def);
    DateTime? exp;
    return showDialog<(String, DateTime?)>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          title: const Text('Salva in "Documenti"'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: t, autofocus: true, decoration: const InputDecoration(labelText: 'Nome (es. Meldezettel, carta d\'identità)')),
            const SizedBox(height: 8),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.event_outlined),
              title: Text(exp == null ? 'Scade? (facoltativo)' : 'Scade il ${exp!.day}/${exp!.month}/${exp!.year}'),
              subtitle: exp == null ? null : const Text('Promemoria 30, 7 e 1 giorno prima'),
              trailing: exp == null ? null : IconButton(icon: const Icon(Icons.close), onPressed: () => setS(() => exp = null)),
              onTap: () async {
                final p = await showDatePicker(
                    context: c,
                    initialDate: DateTime.now().add(const Duration(days: 365)),
                    firstDate: DateTime.now(),
                    lastDate: DateTime(DateTime.now().year + 20));
                if (p != null) setS(() => exp = p);
              },
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
            FilledButton(
                onPressed: () => Navigator.pop(c, (t.text.trim().isEmpty ? def : t.text.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), ' '), exp)),
                child: const Text('Salva')),
          ],
        ),
      ),
    );
  }

  Future<void> _weeklyToggle() async {
    final st = await Storage.instance.loadSettings();
    final on = st['weeklyNotice'] != true;
    await Storage.instance.saveSettings({'weeklyNotice': on});
    await WeeklyNotice.schedule(on);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(on ? 'Ogni domenica alle 18 ricevi il riepilogo della settimana' : 'Riepilogo della domenica disattivato')));
  }

  Widget _tool(IconData icon, String title, String? sub, bool inDrawer, VoidCallback f) => ListTile(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        leading: Icon(icon),
        title: Text(title),
        subtitle: sub == null ? null : Text(sub),
        onTap: () {
          if (inDrawer) Navigator.pop(context);
          f();
        },
      );

  Future<void> _push(Widget w) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));

  List<SmartFolder> _smart = [];
  List<String> _pinned = [];

  Future<void> _newForSection() async {
    switch (_section) {
      case 'sheet':
        final v = await pickFrom(context, 'Excel', {
          'new': 'Nuovo foglio vuoto',
          for (final e in SheetTemplates.names.entries) 't_${e.key}': 'Modello: ${e.value}',
          for (final e in MoreSheetTemplates.names.entries) 'm_${e.key}': 'Modello: ${e.value}',
          for (final e in ResearchTemplates.names.entries) 'r_${e.key}': 'Ricerca: ${e.value}',
          'photo': 'Da una foto di una tabella',
          'open': 'Apri un file Excel o CSV',
        });
        if (v == 'open') return _importPdf();
        if (v == null || !mounted) return;
        if (v == 'r_screening') {
          final id = await Screening.create(context);
          if (id == null || !mounted) return;
          _refresh();
          await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ScreeningScreen(notebookId: id)));
          return;
        }
        Workbook wb;
        var title = 'Foglio di calcolo';
        if (v.startsWith('m_')) {
          wb = MoreSheetTemplates.build(v.substring(2));
          title = MoreSheetTemplates.names[v.substring(2)]!;
        } else if (v.startsWith('r_')) {
          wb = ResearchTemplates.build(v.substring(2));
          title = ResearchTemplates.names[v.substring(2)]!;
        } else if (v == 'photo') {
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
        final v = await pickFrom(context, 'PowerPoint', {'new': 'Nuova presentazione', 'pdf': 'Da un PDF (una pagina per diapositiva)', 'open': 'Apri un file PowerPoint'});
        if (v == 'open') return _importPdf();
        if (v == 'pdf') {
          final id = await PdfToSlides.run(context);
          if (id != null) await _open(id);
          return;
        }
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
        final v = await pickFrom(context, 'Word', {
          'new': 'Nuovo documento',
          for (final e in WordTemplates.names.entries) 'w_${e.key}': 'Modello: ${e.value}',
          'open': 'Apri un file Word',
        });
        if (v == 'open') return _importPdf();
        if (v != null && v.startsWith('w_')) {
          final id = await WordTemplates.create(context, v.substring(2));
          if (id != null) await _open(id);
          return;
        }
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
    final rp = Storage.instance.rootPathSync;
    final coverFile = rp == null || meta.isOffice ? null : File('$rp/${meta.id}/copertina.jpg');
    if (coverFile != null && coverFile.existsSync()) {
      cover = Stack(fit: StackFit.expand, children: [
        imageFile(coverFile, fit: BoxFit.cover, key: ValueKey(meta.updated)),
        Align(
          alignment: Alignment.bottomLeft,
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 18, 10, 10),
            decoration: const BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Color(0xCC000000)])),
            child: Text(meta.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          ),
        ),
      ]);
    } else if (meta.isSheet || meta.isSlides) {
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
          imageFile(thumb, fit: BoxFit.cover, gaplessPlayback: true),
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
