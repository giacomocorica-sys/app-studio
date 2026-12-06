import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'editor_controller.dart';
import 'export.dart';
import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'pages_screen.dart';
import 'storage.dart';
import 'tool_sheets.dart';

/// Progetto Claude dedicato all'app, per le modifiche più impegnative.
const String claudeProjectUrl =
    'https://claude.ai/project/01a24c12-1175-7187-8d6f-846f5026922f';

class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.notebookId});
  final String notebookId;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  EditorController? _ctl;
  MediaCache? _media;
  bool _busy = false;
  String? _error;

  final TransformationController _tc = TransformationController();
  Set<int> _visible = {0, 1};
  double _zoom = 1;
  int _current = 0;

  // Geometria calcolata nel layout.
  List<double> _tops = [];
  List<double> _heights = [];
  double _vh = 0;

  static const double _gap = 20;
  static const double _topPad = 16;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
    _load();
  }

  Future<void> _load() async {
    try {
      final nb = await Storage.instance.load(widget.notebookId);
      final ctl = EditorController(nb);
      await ctl.loadSettings();
      final media = MediaCache((await Storage.instance.dirOf(nb.id)).path);
      ctl.addListener(_onCtl);
      if (!mounted) return;
      setState(() {
        _ctl = ctl;
        _media = media;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _onTransform());
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  void _onCtl() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _tc.removeListener(_onTransform);
    _tc.dispose();
    final ctl = _ctl;
    if (ctl != null) {
      ctl.removeListener(_onCtl);
      ctl.saveNow().whenComplete(ctl.dispose);
    }
    _media?.dispose();
    super.dispose();
  }

  void _onTransform() {
    if (_tops.isEmpty || _vh == 0) return;
    final scale = _tc.value.getMaxScaleOnAxis();
    final top = _tc.toScene(Offset.zero).dy;
    final bottom = _tc.toScene(Offset(0, _vh)).dy;
    final margin = (bottom - top) * 0.6;
    final vis = <int>{};
    var current = _current;
    final center = (top + bottom) / 2;
    for (var i = 0; i < _tops.length; i++) {
      final a = _tops[i], b = _tops[i] + _heights[i];
      if (b >= top - margin && a <= bottom + margin) vis.add(i);
      if (center >= a - _gap && center <= b) current = i;
    }
    final zq = (scale * 4).round() / 4;
    if (!_setEq(vis, _visible) || zq != _zoom || current != _current) {
      setState(() {
        _visible = vis;
        _zoom = zq;
        _current = current;
      });
    }
  }

  static bool _setEq(Set<int> a, Set<int> b) =>
      a.length == b.length && a.containsAll(b);

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final ctl = _ctl;
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text('Impossibile aprire il quaderno:\n$_error')),
      );
    }
    if (ctl == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final nb = ctl.notebook;
    return Scaffold(
      backgroundColor: Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFF15181C)
          : const Color(0xFFE9ECEF),
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: _rename,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(nb.title, overflow: TextOverflow.ellipsis),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Annulla',
            icon: const Icon(Icons.undo),
            onPressed: ctl.canUndo ? ctl.undo : null,
          ),
          IconButton(
            tooltip: 'Ripeti',
            icon: const Icon(Icons.redo),
            onPressed: ctl.canRedo ? ctl.redo : null,
          ),
          IconButton(
            tooltip: 'Inserisci foto, video…',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: _insertMenu,
          ),
          IconButton(
            tooltip: 'Aggiungi pagina',
            icon: const Icon(Icons.note_add_outlined),
            onPressed: () => _addPage(withTemplate: false),
          ),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'pages', child: Text('Pagine…')),
              const PopupMenuItem(
                  value: 'export', child: Text('Esporta / condividi PDF')),
              const PopupMenuItem(
                  value: 'claude', child: Text('Invia a Claude')),
              const PopupMenuItem(
                  value: 'project', child: Text('Apri il progetto in Claude')),
              const PopupMenuDivider(),
              const PopupMenuItem(
                  value: 'addT', child: Text('Aggiungi pagina con modello…')),
              if (!nb.pages[_current.clamp(0, nb.pages.length - 1)].isPdf)
                const PopupMenuItem(
                    value: 'template', child: Text('Modello di questa pagina…')),
              const PopupMenuItem(
                  value: 'delete', child: Text('Elimina questa pagina')),
              const PopupMenuDivider(),
              CheckedPopupMenuItem(
                value: 'shapes',
                checked: ctl.shapeRecognition,
                child: const Text('Forme automatiche'),
              ),
              CheckedPopupMenuItem(
                value: 'finger',
                checked: ctl.fingerDraw,
                child: const Text('Scrivi anche con il dito'),
              ),
            ],
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              _Toolbar(ctl: ctl, onEraserSheet: _eraserSheet),
              Expanded(child: _viewer(ctl)),
            ],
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

  Widget _viewer(EditorController ctl) {
    final nb = ctl.notebook;
    return LayoutBuilder(builder: (context, cons) {
      final vw = cons.maxWidth;
      _vh = cons.maxHeight;
      final baseW = math.min(vw - 24, 1000.0);
      final left = (vw - baseW) / 2;
      final tops = <double>[];
      final heights = <double>[];
      var y = _topPad;
      for (final p in nb.pages) {
        final h = baseW * p.h / p.w;
        tops.add(y);
        heights.add(h);
        y += h + _gap;
      }
      final total = y + 80;
      _tops = tops;
      _heights = heights;
      return Stack(
        children: [
          InteractiveViewer(
            transformationController: _tc,
            constrained: false,
            minScale: 1,
            maxScale: 6,
            child: SizedBox(
              width: vw,
              height: total,
              child: Stack(
                children: [
                  for (var i = 0; i < nb.pages.length; i++)
                    Positioned(
                      key: ValueKey(nb.pages[i].id),
                      left: left,
                      top: tops[i],
                      child: PageCanvas(
                        page: nb.pages[i],
                        controller: ctl,
                        displayWidth: baseW,
                        visible: _visible.contains(i),
                        zoom: _zoom,
                        media: _media!,
                        onOpenItem: _openItem,
                      ),
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            bottom: 12,
            left: 0,
            right: 0,
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.55),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Pagina ${_current + 1} di ${nb.pages.length}',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
              ),
            ),
          ),
        ],
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Azioni

  Future<void> _rename() async {
    final ctl = _ctl!;
    final c = TextEditingController(text: ctl.notebook.title);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rinomina'),
        content: TextField(
          controller: c,
          autofocus: true,
          onSubmitted: (s) => Navigator.pop(ctx, s),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text),
              child: const Text('Salva')),
        ],
      ),
    );
    if (v != null && v.trim().isNotEmpty) ctl.rename(v.trim());
  }

  Future<void> _addPage({required bool withTemplate}) async {
    final ctl = _ctl!;
    final cur = ctl.notebook.pages[_current.clamp(0, ctl.notebook.pages.length - 1)];
    if (withTemplate) {
      final r = await showTemplateSheet(
        context,
        cur.isPdf ? PageTemplate.lines : cur.template,
        cur.isPdf ? 0xFFFFFFFF : cur.paper,
        title: 'Nuova pagina',
        action: 'Aggiungi',
      );
      if (r == null) return;
      ctl.insertBlankPage(_current, template: r.$1, paper: r.$2);
    } else {
      ctl.insertBlankPage(_current);
    }
    _snack('Pagina aggiunta dopo la pagina ${_current + 1}');
  }

  Future<void> _menu(String v) async {
    final ctl = _ctl!;
    final idx = _current.clamp(0, ctl.notebook.pages.length - 1);
    switch (v) {
      case 'addT':
        await _addPage(withTemplate: true);
        break;
      case 'template':
        final p = ctl.notebook.pages[idx];
        final r = await showTemplateSheet(context, p.template, p.paper);
        if (r != null) ctl.setTemplate(idx, r.$1, r.$2);
        break;
      case 'delete':
        if (ctl.notebook.pages.length <= 1) {
          _snack('Il quaderno deve avere almeno una pagina');
          return;
        }
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Eliminare la pagina ${idx + 1}?'),
            content: const Text(
                'La pagina e le sue annotazioni verranno eliminate. Il PDF originale resta intatto.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Annulla')),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Elimina')),
            ],
          ),
        );
        if (ok == true) ctl.deletePage(idx);
        break;
      case 'pages':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => PagesScreen(ctl: ctl, media: _media!)));
        setState(() {});
        break;
      case 'export':
        await _export(forClaude: false);
        break;
      case 'claude':
        await _export(forClaude: true);
        break;
      case 'project':
        await launchUrl(Uri.parse(claudeProjectUrl),
            mode: LaunchMode.externalApplication);
        break;
      case 'shapes':
        ctl.shapeRecognition = !ctl.shapeRecognition;
        ctl.settingsChanged();
        _snack(ctl.shapeRecognition
            ? 'Forme automatiche attive: tieni ferma la penna a fine tratto'
            : 'Forme automatiche disattivate');
        break;
      case 'finger':
        ctl.fingerDraw = !ctl.fingerDraw;
        ctl.settingsChanged();
        _snack(ctl.fingerDraw
            ? 'Ora scrivi anche con il dito (usa la mano per scorrere)'
            : 'Solo penna: con il dito scorri e ingrandisci');
        break;
    }
  }

  Future<void> _export({required bool forClaude}) async {
    final ctl = _ctl!;
    setState(() => _busy = true);
    try {
      await ctl.saveNow();
      final path = await PdfExporter.export(ctl.notebook);
      if (!mounted) return;
      setState(() => _busy = false);
      await Share.shareXFiles(
        [XFile(path, mimeType: 'application/pdf')],
        subject: ctl.notebook.title,
        text: forClaude
            ? 'Quaderno "${ctl.notebook.title}" da App Studio'
            : null,
      );
      if (forClaude) {
        _snack('Scegli Claude nel menu di condivisione');
      }
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      _snack('Esportazione non riuscita: $e');
    }
  }

  void _insertMenu() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Foto dalla galleria'),
              onTap: () {
                Navigator.pop(ctx);
                _insertImage(ImageSource.gallery);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Scatta una foto'),
              onTap: () {
                Navigator.pop(ctx);
                _insertImage(ImageSource.camera);
              },
            ),
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: const Text('Video'),
              onTap: () {
                Navigator.pop(ctx);
                _insertVideo();
              },
            ),
            ListTile(
              leading: const Icon(Icons.text_fields),
              title: const Text('Casella di testo'),
              subtitle: const Text('Poi tocca la pagina dove vuoi scrivere'),
              onTap: () {
                Navigator.pop(ctx);
                _ctl!.setTool(Tool.text);
              },
            ),
          ],
        ),
      ),
    );
  }

  PageModel get _currentPage {
    final nb = _ctl!.notebook;
    return nb.pages[_current.clamp(0, nb.pages.length - 1)];
  }

  Future<void> _insertImage(ImageSource src) async {
    final ctl = _ctl!;
    final x = await ImagePicker().pickImage(source: src, maxWidth: 2400, imageQuality: 88);
    if (x == null) return;
    final name = await Storage.instance.addMedia(ctl.notebook.id, x.path, 'img');
    final bytes = await File(x.path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final iw = frame.image.width.toDouble(), ih = frame.image.height.toDouble();
    frame.image.dispose();
    final page = _currentPage;
    final w = page.w * 0.6;
    final h = w * ih / iw;
    ctl.addItem(
      page,
      PageItem(
        id: newId(),
        kind: 'image',
        x: (page.w - w) / 2,
        y: math.max(20, (page.h - h) / 3),
        w: w,
        h: h,
        file: name,
      ),
    );
    ctl.setTool(Tool.lasso);
    _snack('Foto inserita: con il lazo puoi spostarla e ridimensionarla');
  }

  Future<void> _insertVideo() async {
    final ctl = _ctl!;
    final x = await ImagePicker().pickVideo(source: ImageSource.gallery);
    if (x == null) return;
    setState(() => _busy = true);
    try {
      final name = await Storage.instance.addMedia(ctl.notebook.id, x.path, 'vid');
      final page = _currentPage;
      final w = page.w * 0.6;
      final h = w * 9 / 16;
      ctl.addItem(
        page,
        PageItem(
          id: newId(),
          kind: 'video',
          x: (page.w - w) / 2,
          y: math.max(20, (page.h - h) / 3),
          w: w,
          h: h,
          file: name,
        ),
      );
      _snack('Video inserito: toccalo con il dito per guardarlo');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openItem(PageModel page, PageItem it) async {
    final dir = (await Storage.instance.dirOf(_ctl!.notebook.id)).path;
    if (!mounted) return;
    if (it.kind == 'video') {
      await showDialog(
        context: context,
        builder: (_) => _VideoDialog(path: '$dir/${it.file}'),
      );
    }
  }

  void _eraserSheet() {
    final ctl = _ctl!;
    showEraserSheet(context, ctl, () {
      final idx = _current.clamp(0, ctl.notebook.pages.length - 1);
      ctl.clearPage(ctl.notebook.pages[idx]);
    });
  }

  void _snack(String s) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(s), duration: const Duration(milliseconds: 1600)));
  }
}

// -----------------------------------------------------------------------------
// Barra degli strumenti

class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.ctl, required this.onEraserSheet});
  final EditorController ctl;
  final VoidCallback onEraserSheet;

  static IconData iconFor(PenType t) {
    switch (t) {
      case PenType.fountain:
        return Icons.history_edu;
      case PenType.ballpoint:
        return Icons.edit;
      case PenType.gel:
        return Icons.edit_note;
      case PenType.pencil:
        return Icons.draw;
      case PenType.calligraphy:
        return Icons.gesture;
      case PenType.brush:
        return Icons.brush;
      case PenType.marker:
        return Icons.format_paint;
      case PenType.technical:
        return Icons.architecture;
      case PenType.highlighter:
        return Icons.border_color;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget toolBtn(Tool t, IconData icon, String tip, {VoidCallback? again}) {
      final sel = ctl.tool == t;
      return IconButton(
        tooltip: tip,
        isSelected: sel,
        style: IconButton.styleFrom(
          backgroundColor: sel ? theme.colorScheme.primaryContainer : null,
        ),
        icon: Icon(icon),
        onPressed: () {
          if (sel && again != null) {
            again();
          } else {
            ctl.setTool(t);
          }
        },
      );
    }

    final slots = ctl.tool == Tool.highlighter
        ? ctl.highlighterSlots
        : ctl.tool == Tool.pen
            ? ctl.penSlots
            : <PenPreset>[];
    final selIndex =
        ctl.tool == Tool.highlighter ? ctl.highlighterIndex : ctl.penIndex;

    return Material(
      color: theme.colorScheme.surface,
      elevation: 1,
      child: SizedBox(
        height: 56,
        child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          children: [
            toolBtn(Tool.pen, Icons.edit, 'Penna',
                again: () => showPenSheet(context, ctl, ctl.penSlots[ctl.penIndex])),
            toolBtn(Tool.highlighter, Icons.border_color, 'Evidenziatore',
                again: () => showPenSheet(
                    context, ctl, ctl.highlighterSlots[ctl.highlighterIndex])),
            toolBtn(Tool.eraser, Icons.cleaning_services_outlined, 'Gomma',
                again: onEraserSheet),
            toolBtn(Tool.lasso, Icons.highlight_alt, 'Lazo'),
            toolBtn(Tool.text, Icons.text_fields, 'Testo'),
            toolBtn(Tool.hand, Icons.pan_tool_outlined, 'Sposta'),
            const VerticalDivider(width: 16, indent: 12, endIndent: 12),
            for (var i = 0; i < slots.length; i++)
              _SlotButton(
                preset: slots[i],
                icon: iconFor(slots[i].type),
                selected: i == selIndex,
                onTap: () {
                  if (i == selIndex) {
                    showPenSheet(context, ctl, slots[i]);
                  } else {
                    if (ctl.tool == Tool.highlighter) {
                      ctl.highlighterIndex = i;
                    } else {
                      ctl.penIndex = i;
                    }
                    ctl.settingsChanged();
                  }
                },
                onLongPress: () => showPenSheet(context, ctl, slots[i]),
              ),
            if (slots.isNotEmpty && slots.length < 10)
              IconButton(
                tooltip: 'Aggiungi penna',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: () {
                  final copy = slots[selIndex].copy();
                  slots.add(copy);
                  if (ctl.tool == Tool.highlighter) {
                    ctl.highlighterIndex = slots.length - 1;
                  } else {
                    ctl.penIndex = slots.length - 1;
                  }
                  ctl.settingsChanged();
                  showPenSheet(context, ctl, copy);
                },
              ),
            if (slots.length > 1)
              IconButton(
                tooltip: 'Rimuovi penna selezionata',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () {
                  slots.removeAt(selIndex);
                  if (ctl.tool == Tool.highlighter) {
                    ctl.highlighterIndex = math.max(0, selIndex - 1);
                  } else {
                    ctl.penIndex = math.max(0, selIndex - 1);
                  }
                  ctl.settingsChanged();
                },
              ),
            if (ctl.tool == Tool.eraser)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: ActionChip(
                  avatar: const Icon(Icons.tune, size: 18),
                  label: Text(ctl.eraserMode == EraserMode.stroke
                      ? 'Tratto intero'
                      : 'Parziale'),
                  onPressed: onEraserSheet,
                ),
              ),
            if (ctl.tool == Tool.lasso)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Text('Cerchia per selezionare, poi trascina o usa la maniglia'),
                ),
              ),
            if (ctl.tool == Tool.text)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Text('Tocca la pagina per scrivere, tocca un testo per modificarlo'),
                ),
              ),
            if (ctl.tool == Tool.hand)
              const Center(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Text('Trascina per scorrere, pizzica per lo zoom'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SlotButton extends StatelessWidget {
  const _SlotButton({
    required this.preset,
    required this.icon,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
  });

  final PenPreset preset;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = Color(preset.color);
    final light = c.computeLuminance() > 0.6;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 40,
          margin: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: c,
            border: Border.all(
              color: selected ? theme.colorScheme.primary : Colors.black12,
              width: selected ? 3 : 1,
            ),
          ),
          child: Icon(icon,
              size: 18, color: light ? Colors.black87 : Colors.white),
        ),
      ),
    );
  }
}


class _VideoDialog extends StatefulWidget {
  const _VideoDialog({required this.path});
  final String path;

  @override
  State<_VideoDialog> createState() => _VideoDialogState();
}

class _VideoDialogState extends State<_VideoDialog> {
  late final VideoPlayerController _vc =
      VideoPlayerController.file(File(widget.path));
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _vc.initialize().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
      _vc.play();
    });
    _vc.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _vc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.black,
      insetPadding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_ready)
            AspectRatio(
              aspectRatio: _vc.value.aspectRatio,
              child: VideoPlayer(_vc),
            )
          else
            const SizedBox(
                height: 200,
                child: Center(child: CircularProgressIndicator())),
          if (_ready) VideoProgressIndicator(_vc, allowScrubbing: true),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                color: Colors.white,
                icon: Icon(_vc.value.isPlaying ? Icons.pause : Icons.play_arrow),
                onPressed: () =>
                    _vc.value.isPlaying ? _vc.pause() : _vc.play(),
              ),
              IconButton(
                color: Colors.white,
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
