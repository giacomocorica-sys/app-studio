import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import 'editor_controller.dart';
import 'ink_renderer.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'palettes.dart';

/// Pannello per modificare una penna o un evidenziatore.
Future<void> showPenSheet(
    BuildContext context, EditorController ctl, PenPreset preset) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _PenSheet(ctl: ctl, preset: preset),
  );
}

class _PenSheet extends StatefulWidget {
  const _PenSheet({required this.ctl, required this.preset});
  final EditorController ctl;
  final PenPreset preset;

  @override
  State<_PenSheet> createState() => _PenSheetState();
}

class _PenSheetState extends State<_PenSheet> {
  PenPreset get p => widget.preset;
  bool get isHl => p.type == PenType.highlighter;

  void _changed() {
    setState(() {});
    widget.ctl.settingsChanged();
  }

  void _setColor(int c) {
    p.color = c;
    widget.ctl.useColor(c);
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final penTypes =
        PenType.values.where((t) => t != PenType.highlighter).toList();
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(isHl ? 'Evidenziatore' : p.type.label,
                  style: theme.textTheme.titleLarge),
              const SizedBox(height: 2),
              Text(p.type.hint, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: StrokePreview(preset: p, height: 64),
              ),
              if (!isHl) ...[
                const SizedBox(height: 16),
                Text('Tipo di penna', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                SizedBox(
                  height: 92,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: penTypes.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final t = penTypes[i];
                      final sel = t == p.type;
                      final sample = PenPreset(
                          type: t,
                          color: p.color,
                          width: t.defaultWidth,
                          opacity: 1);
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          p.type = t;
                          p.width = t.defaultWidth;
                          _changed();
                        },
                        child: Container(
                          width: 112,
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: sel
                                  ? theme.colorScheme.primary
                                  : theme.dividerColor,
                              width: sel ? 2 : 1,
                            ),
                          ),
                          child: Column(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: StrokePreview(preset: sample, height: 48),
                              ),
                              const SizedBox(height: 6),
                              Text(t.label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 12),
              _SliderRow(
                label: 'Spessore',
                value: p.width,
                min: 0.3,
                max: isHl ? 40 : 30,
                display: p.width.toStringAsFixed(1),
                onChanged: (v) {
                  p.width = v;
                  _changed();
                },
              ),
              _SliderRow(
                label: 'Opacità',
                value: p.opacity,
                min: 0.05,
                max: 1,
                display: '${(p.opacity * 100).round()}%',
                onChanged: (v) {
                  p.opacity = v;
                  _changed();
                },
              ),
              if (isHl)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Linea dritta'),
                  subtitle: const Text('Il tratto diventa una linea retta'),
                  value: widget.ctl.highlighterStraight,
                  onChanged: (v) {
                    widget.ctl.highlighterStraight = v;
                    _changed();
                  },
                ),
              const SizedBox(height: 8),
              ColorChooser(
                selected: p.color,
                recent: widget.ctl.recentColors,
                initialCategory: isHl ? 0 : 2,
                onSelected: _setColor,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.display,
    required this.onChanged,
  });

  final String label;
  final double value, min, max;
  final String display;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(width: 72, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
            width: 48,
            child: Text(display, textAlign: TextAlign.right)),
      ],
    );
  }
}

/// Scelta del colore: recenti, categorie (Neon, Pastello, ...) e colore libero.
class ColorChooser extends StatelessWidget {
  const ColorChooser({
    super.key,
    required this.selected,
    required this.recent,
    required this.onSelected,
    this.initialCategory = 0,
  });

  final int selected;
  final List<int> recent;
  final ValueChanged<int> onSelected;
  final int initialCategory;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Text('Colore', style: theme.textTheme.titleSmall),
            const Spacer(),
            TextButton.icon(
              icon: const Icon(Icons.colorize_outlined, size: 18),
              label: const Text('Personalizzato'),
              onPressed: () async {
                final c = await pickCustomColor(context, selected);
                if (c != null) onSelected(c);
              },
            ),
          ],
        ),
        if (recent.isNotEmpty) ...[
          Text('Recenti', style: theme.textTheme.labelMedium),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in recent)
                _Swatch(color: c, selected: c == selected, onTap: () => onSelected(c)),
            ],
          ),
          const SizedBox(height: 10),
        ],
        DefaultTabController(
          length: colorCategories.length,
          initialIndex: initialCategory.clamp(0, colorCategories.length - 1),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                tabs: [for (final c in colorCategories) Tab(text: c.name)],
              ),
              SizedBox(
                height: 120,
                child: TabBarView(
                  children: [
                    for (final cat in colorCategories)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            for (final nc in cat.colors)
                              Tooltip(
                                message: nc.name,
                                child: _Swatch(
                                  color: nc.argb,
                                  selected: nc.argb == selected,
                                  onTap: () => onSelected(nc.argb),
                                  size: 38,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onTap,
    this.size = 32,
  });

  final int color;
  final bool selected;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = Color(color);
    final light = c.computeLuminance() > 0.8;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.primary
                : (light ? Colors.black26 : Colors.transparent),
            width: selected ? 3 : 1,
          ),
        ),
        child: selected
            ? Icon(Icons.check,
                size: size * 0.5, color: light ? Colors.black87 : Colors.white)
            : null,
      ),
    );
  }
}

Future<int?> pickCustomColor(BuildContext context, int initial) async {
  Color current = Color(initial);
  return showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Colore personalizzato'),
      content: SingleChildScrollView(
        child: ColorPicker(
          pickerColor: current,
          onColorChanged: (c) => current = c,
          enableAlpha: false,
          hexInputBar: true,
          labelTypes: const [],
          pickerAreaHeightPercent: 0.7,
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, current.value | 0xFF000000),
            child: const Text('Usa')),
      ],
    ),
  );
}

/// Pannello della gomma.
Future<void> showEraserSheet(
    BuildContext context, EditorController ctl, VoidCallback onClearPage) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        void changed() {
          setS(() {});
          ctl.settingsChanged();
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Gomma', style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 12),
                SegmentedButton<EraserMode>(
                  segments: const [
                    ButtonSegment(
                        value: EraserMode.stroke,
                        label: Text('Tratto intero'),
                        icon: Icon(Icons.gesture)),
                    ButtonSegment(
                        value: EraserMode.partial,
                        label: Text('Parziale'),
                        icon: Icon(Icons.auto_fix_normal)),
                  ],
                  selected: {ctl.eraserMode},
                  onSelectionChanged: (s) {
                    ctl.eraserMode = s.first;
                    changed();
                  },
                ),
                const SizedBox(height: 8),
                _SliderRow(
                  label: 'Misura',
                  value: ctl.eraserSize,
                  min: 6,
                  max: 80,
                  display: ctl.eraserSize.round().toString(),
                  onChanged: (v) {
                    ctl.eraserSize = v;
                    changed();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Solo evidenziatore'),
                  subtitle: const Text('Cancella l\'evidenziatore senza toccare l\'inchiostro'),
                  value: ctl.eraserHighlighterOnly,
                  onChanged: (v) {
                    ctl.eraserHighlighterOnly = v;
                    changed();
                  },
                ),
                const SizedBox(height: 4),
                const Text(
                    'Suggerimento: tieni premuto il tasto della S Pen per cancellare al volo.'),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: const Text('Cancella tutto su questa pagina'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    onClearPage();
                  },
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Scelta del modello di pagina e del colore della carta.
Future<(PageTemplate, int)?> showTemplateSheet(
    BuildContext context, PageTemplate initial, int initialPaper,
    {String title = 'Modello di pagina', String action = 'Applica'}) {
  var t = initial;
  var paper = initialPaper;
  return showModalBottomSheet<(PageTemplate, int)>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(ctx).textTheme.titleLarge),
              const SizedBox(height: 12),
              TemplateGrid(
                selected: t,
                paper: paper,
                onSelected: (v) => setS(() => t = v),
              ),
              const SizedBox(height: 12),
              const Text('Carta'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (var i = 0; i < PaperColors.values.length; i++)
                    ChoiceChip(
                      label: Text(PaperColors.labels[i]),
                      selected: paper == PaperColors.values[i],
                      avatar: CircleAvatar(
                          backgroundColor: Color(PaperColors.values[i])),
                      onSelected: (_) =>
                          setS(() => paper = PaperColors.values[i]),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.pop(ctx, (t, paper)),
                  child: Text(action),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class TemplateGrid extends StatelessWidget {
  const TemplateGrid({
    super.key,
    required this.selected,
    required this.paper,
    required this.onSelected,
  });

  final PageTemplate selected;
  final int paper;
  final ValueChanged<PageTemplate> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final t in PageTemplate.values)
          GestureDetector(
            onTap: () => onSelected(t),
            child: Column(
              children: [
                Container(
                  width: 70,
                  height: 99,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: t == selected
                          ? theme.colorScheme.primary
                          : theme.dividerColor,
                      width: t == selected ? 3 : 1,
                    ),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: CustomPaint(
                      painter: TemplateThumbPainter(t, paper),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                SizedBox(
                  width: 76,
                  child: Text(t.label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      style: theme.textTheme.labelSmall),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class TemplateThumbPainter extends CustomPainter {
  TemplateThumbPainter(this.t, this.paper);
  final PageTemplate t;
  final int paper;

  @override
  void paint(Canvas canvas, Size size) {
    const w = 595.0, h = 842.0;
    canvas.scale(size.width / w, size.height / h);
    canvas.drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = Color(paper));
    TemplatePainter.paint(canvas, t, paper, w, h);
  }

  @override
  bool shouldRepaint(covariant TemplateThumbPainter old) =>
      old.t != t || old.paper != paper;
}
