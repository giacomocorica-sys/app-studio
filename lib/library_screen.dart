import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'editor_screen.dart';
import 'models.dart';
import 'storage.dart';
import 'tool_sheets.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<NotebookMeta>? _items;
  String? _thumbDir;
  bool _busy = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final items = await Storage.instance.list();
    final root = await Storage.instance.root();
    if (!mounted) return;
    setState(() {
      _items = items;
      _thumbDir = root.path;
    });
  }

  Future<void> _open(String id) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => EditorScreen(notebookId: id)),
    );
    _refresh();
  }

  Future<void> _newBlank() async {
    final title = TextEditingController(text: 'Nuovo quaderno');
    final r = await showTemplateSheet(
      context,
      PageTemplate.lines,
      0xFFFFFFFF,
      title: 'Nuovo quaderno',
      action: 'Crea',
    );
    if (r == null || !mounted) return;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nome del quaderno'),
        content: TextField(
          controller: title,
          autofocus: true,
          onSubmitted: (s) => Navigator.pop(ctx, s),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, title.text),
              child: const Text('Crea')),
        ],
      ),
    );
    if (name == null) return;
    final nb = await Storage.instance.createBlank(
      title: name.trim().isEmpty ? 'Nuovo quaderno' : name.trim(),
      template: r.$1,
      paper: r.$2,
      pages: 3,
    );
    await _open(nb.id);
  }

  Future<void> _importPdf() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    final path = res?.files.single.path;
    if (path == null) return;
    setState(() => _busy = true);
    try {
      var name = res!.files.single.name;
      if (name.toLowerCase().endsWith('.pdf')) {
        name = name.substring(0, name.length - 4);
      }
      final nb = await Storage.instance.importPdf(path, name);
      if (!mounted) return;
      setState(() => _busy = false);
      await _open(nb.id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Non riesco ad aprire il PDF: $e')));
    }
  }

  Future<void> _itemMenu(NotebookMeta m) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(m.title, style: Theme.of(ctx).textTheme.titleMedium),
              subtitle: Text('${m.pageCount} pagine'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: const Text('Rinomina'),
              onTap: () => Navigator.pop(ctx, 'rename'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Elimina'),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (v == 'rename') {
      final c = TextEditingController(text: m.title);
      final name = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Rinomina'),
          content: TextField(controller: c, autofocus: true),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Annulla')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, c.text),
                child: const Text('Salva')),
          ],
        ),
      );
      if (name != null && name.trim().isNotEmpty) {
        await Storage.instance.rename(m.id, name.trim());
        _refresh();
      }
    } else if (v == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Eliminare "${m.title}"?'),
          content: const Text(
              'Il quaderno e tutte le annotazioni verranno eliminati da questo dispositivo. Non si può annullare.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Annulla')),
            FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Elimina')),
          ],
        ),
      );
      if (ok == true) {
        await Storage.instance.delete(m.id);
        _refresh();
      }
    }
  }

  void _newMenu() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: const Text('Quaderno vuoto'),
              subtitle: const Text('Righe, quadretti, puntini, Cornell…'),
              onTap: () {
                Navigator.pop(ctx);
                _newBlank();
              },
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('Importa PDF'),
              subtitle: const Text('Annota e scrivi sopra un PDF'),
              onTap: () {
                Navigator.pop(ctx);
                _importPdf();
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = _items
        ?.where((m) => m.title.toLowerCase().contains(_query.toLowerCase()))
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('App Studio'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: SearchBar(
              hintText: 'Cerca nei quaderni',
              leading: const Icon(Icons.search),
              elevation: const WidgetStatePropertyAll(0),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : _newMenu,
        icon: const Icon(Icons.add),
        label: const Text('Nuovo'),
      ),
      body: Stack(
        children: [
          if (items == null)
            const Center(child: CircularProgressIndicator())
          else if (items.isEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_stories_outlined,
                        size: 72, color: theme.colorScheme.primary),
                    const SizedBox(height: 16),
                    Text(
                        _query.isEmpty
                            ? 'Nessun quaderno ancora'
                            : 'Nessun risultato',
                        style: theme.textTheme.titleLarge),
                    const SizedBox(height: 8),
                    const Text(
                      'Crea un quaderno vuoto o importa un PDF da annotare con la S Pen.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          else
            RefreshIndicator(
              onRefresh: _refresh,
              child: GridView.builder(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 190,
                  mainAxisSpacing: 18,
                  crossAxisSpacing: 16,
                  childAspectRatio: 0.62,
                ),
                itemCount: items.length,
                itemBuilder: (_, i) => _NotebookCard(
                  meta: items[i],
                  thumbDir: _thumbDir,
                  onTap: () => _open(items[i].id),
                  onLongPress: () => _itemMenu(items[i]),
                ),
              ),
            ),
          if (_busy)
            const ColoredBox(
              color: Colors.black26,
              child: Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
    );
  }
}

class _NotebookCard extends StatelessWidget {
  const _NotebookCard({
    required this.meta,
    required this.thumbDir,
    required this.onTap,
    required this.onLongPress,
  });

  final NotebookMeta meta;
  final String? thumbDir;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.day)}/${two(d.month)}/${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget cover;
    final thumb = thumbDir == null ? null : File('$thumbDir/${meta.id}/thumb.png');
    if (meta.hasPdf && thumb != null && thumb.existsSync()) {
      cover = Image.file(thumb,
          fit: BoxFit.cover,
          key: ValueKey('${meta.id}-${meta.updated}'),
          gaplessPlayback: true);
    } else {
      cover = CustomPaint(
          painter: TemplateThumbPainter(meta.firstTemplate, meta.firstPaper));
    }
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: Colors.white,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.15),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    cover,
                    if (meta.hasPdf)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFFD62828),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Text('PDF',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(meta.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall),
          Text('${meta.pageCount} pag. · ${_date(meta.updated)}',
              style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}
