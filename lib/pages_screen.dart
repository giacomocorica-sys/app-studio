import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'editor_controller.dart';
import 'export.dart';
import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'storage.dart';
import 'tool_sheets.dart';
import 'io_helpers.dart';
import 'picker.dart';
import 'auto_toc.dart';

/// Gestione pagine: riordina, duplica, elimina, inserisci, unisci PDF,
/// esporta le pagine scelte (dividi).
class PagesScreen extends StatefulWidget {
  const PagesScreen({super.key, required this.ctl, required this.media});
  final EditorController ctl;
  final MediaCache media;

  @override
  State<PagesScreen> createState() => _PagesScreenState();
}

class _PagesScreenState extends State<PagesScreen> {
  final Set<String> _selected = {};
  bool _busy = false;

  EditorController get ctl => widget.ctl;
  List<PageModel> get pages => ctl.notebook.pages;

  Future<void> _mergePdf() async {
    final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pdf']);
    final path = res?.files.single.path;
    if (path == null) return;
    setState(() => _busy = true);
    try {
      final newPages = await Storage.instance.addPdf(ctl.notebook.id, path);
      ctl.insertPages(pages.length - 1, newPages);
      ctl.notebook.toc = null; // rilegge i segnalibri anche del PDF aggiunto
      AutoToc.reset(ctl.notebook.id);
      _snack('Aggiunte ${newPages.length} pagine in fondo');
    } catch (e) {
      _snack('Non riesco ad aggiungere il PDF: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportSelected() async {
    if (_selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      await ctl.saveNow();
      final idx = <int>[
        for (var i = 0; i < pages.length; i++)
          if (_selected.contains(pages[i].id)) i
      ];
      final path = await PdfExporter.export(ctl.notebook,
          pages: idx, name: '${ctl.notebook.title} - pagine scelte');
      await Share.shareXFiles([xFile(path)], subject: ctl.notebook.title);
    } catch (e) {
      _snack('Esportazione non riuscita: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _deleteSelected() {
    if (_selected.length >= pages.length) {
      _snack('Deve restare almeno una pagina');
      return;
    }
    for (var i = pages.length - 1; i >= 0; i--) {
      if (_selected.contains(pages[i].id)) ctl.deletePage(i);
    }
    setState(_selected.clear);
  }

  Future<void> _insertAfter(int i) async {
    final ref = pages[i];
    final r = await showTemplateSheet(
      context,
      ref.isPdf ? PageTemplate.lines : ref.template,
      ref.isPdf ? 0xFFFFFFFF : ref.paper,
      title: 'Nuova pagina',
      action: 'Aggiungi',
    );
    if (r == null) return;
    ctl.insertBlankPage(i, template: r.$1, paper: r.$2, date: r.$3);
    setState(() {});
  }

  void _snack(String s) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: Text(sel ? '${_selected.length} selezionate' : 'Pagine'),
        actions: [
          if (sel) ...[
            IconButton(
              tooltip: 'Esporta le pagine scelte in un nuovo PDF',
              icon: const Icon(Icons.ios_share),
              onPressed: _busy ? null : _exportSelected,
            ),
            IconButton(
              tooltip: 'Elimina le pagine scelte',
              icon: const Icon(Icons.delete_outline),
              onPressed: _deleteSelected,
            ),
            IconButton(
              tooltip: 'Annulla selezione',
              icon: const Icon(Icons.close),
              onPressed: () => setState(_selected.clear),
            ),
          ] else
            TextButton.icon(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('Unisci PDF'),
              onPressed: _busy ? null : _mergePdf,
            ),
        ],
      ),
      body: Stack(
        children: [
          ReorderableListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 40),
            itemCount: pages.length,
            onReorder: (a, b) {
              if (b > a) b -= 1;
              ctl.movePage(a, b);
              setState(() {});
            },
            itemBuilder: (context, i) {
              final p = pages[i];
              final selected = _selected.contains(p.id);
              return Card(
                key: ValueKey(p.id),
                color: selected
                    ? Theme.of(context).colorScheme.primaryContainer
                    : null,
                child: InkWell(
                  onTap: () => setState(() {
                    selected ? _selected.remove(p.id) : _selected.add(p.id);
                  }),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      children: [
                        Checkbox(
                          value: selected,
                          onChanged: (v) => setState(() {
                            v == true
                                ? _selected.add(p.id)
                                : _selected.remove(p.id);
                          }),
                        ),
                        SizedBox(
                          width: 84,
                          height: 84 * p.h / p.w,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              border: Border.all(color: Colors.black12),
                            ),
                            child: CustomPaint(
                              painter: _ThumbPainter(p, widget.media,
                                  ctl.versionOf(p.id)),
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Pagina ${i + 1}',
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                              Text(p.isPdf
                                  ? 'PDF · pag. ${p.pdfIndex + 1} originale'
                                  : p.template.label),
                            ],
                          ),
                        ),
                        PopupMenuButton<String>(
                          onSelected: (v) {
                            switch (v) {
                              case 'dup':
                                ctl.duplicatePage(i);
                                break;
                              case 'ins':
                                _insertAfter(i);
                                return;
                              case 'del':
                                if (pages.length > 1) ctl.deletePage(i);
                                break;
                            }
                            setState(() {});
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'dup', child: Text('Duplica')),
                            PopupMenuItem(
                                value: 'ins',
                                child: Text('Inserisci pagina vuota dopo')),
                            PopupMenuItem(value: 'del', child: Text('Elimina')),
                          ],
                        ),
                        const SizedBox(width: 28),
                      ],
                    ),
                  ),
                ),
              );
            },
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

class _ThumbPainter extends CustomPainter {
  _ThumbPainter(this.page, this.media, this.version) : super(repaint: media);
  final PageModel page;
  final MediaCache media;
  final int version;

  @override
  void paint(Canvas canvas, Size size) {
    if (page.isPdf) media.pdf(page.src).request(page.pdfIndex, 500);
    PagePainter.paintPage(canvas, size, page, media, 500);
  }

  @override
  bool shouldRepaint(covariant _ThumbPainter old) =>
      old.page != page || old.version != version;
}
