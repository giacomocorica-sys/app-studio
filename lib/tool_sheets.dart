import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import 'editor_controller.dart';
import 'ink_renderer.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'palettes.dart';
import 'templates.dart';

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
                  height: 48 + 6 + 14 + MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25).scale(13) * 1.3 + 4,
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
                                  textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25),
                                  style: theme.textTheme.labelMedium?.copyWith(fontSize: 13, height: 1.2)),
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
                        label: Text('Tutta la linea'),
                        icon: Icon(Icons.gesture)),
                    ButtonSegment(
                        value: EraserMode.partial,
                        label: Text('Solo dove passi'),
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
                const SizedBox(height: 6),
                const Text('Cosa cancella'),
                const SizedBox(height: 6),
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 0, label: Text('Tutto')),
                    ButtonSegment(value: 1, label: Text('Solo penna')),
                    ButtonSegment(value: 2, label: Text('Solo evidenziatore')),
                  ],
                  selected: {ctl.eraserHighlighterOnly ? 2 : ctl.eraserPenOnly ? 1 : 0},
                  onSelectionChanged: (v) {
                    ctl.eraserPenOnly = v.first == 1;
                    ctl.eraserHighlighterOnly = v.first == 2;
                    changed();
                  },
                ),
                const SizedBox(height: 4),
                Text(
                    ctl.eraserHighlighterOnly
                        ? 'Toglie le evidenziazioni senza toccare quello che hai scritto'
                        : ctl.eraserPenOnly
                            ? 'Toglie quello che hai scritto senza toccare le evidenziazioni'
                            : 'Cancella penna ed evidenziatore',
                    style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 4),
                const Text(
                    'Il tasto della S Pen usa queste stesse impostazioni: tienilo premuto mentre tocchi lo schermo per cancellare al volo.'),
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

/// Scelta del modello di pagina, del colore della carta e (per agenda e
/// calendari) della data. Restituisce (modello, carta, data in ms).
Future<(PageTemplate, int, int)?> showTemplateSheet(
    BuildContext context, PageTemplate initial, int initialPaper,
    {String title = 'Modello di pagina', String action = 'Applica', int initialDate = 0}) {
  var t = initial;
  var paper = initialPaper;
  var date = initialDate;
  return showModalBottomSheet<(PageTemplate, int, int)>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final theme = Theme.of(ctx);
        Future<void> pickDate() async {
          final kind = t.dateKind;
          if (kind == null) return;
          final now = DateTime.now();
          final d = await showDatePicker(
            context: ctx,
            initialDate: date == 0 ? now : DateTime.fromMillisecondsSinceEpoch(date),
            firstDate: DateTime(now.year - 5),
            lastDate: DateTime(now.year + 10),
            helpText: kind == 'week'
                ? 'Scegli un giorno della settimana'
                : kind == 'month'
                    ? 'Scegli un giorno del mese'
                    : kind == 'year'
                        ? 'Scegli un giorno dell\'anno'
                        : 'Scegli il giorno',
          );
          if (d != null) setS(() => date = normalizeDate(kind, d).millisecondsSinceEpoch);
        }

        final groups = <String, List<PageTemplate>>{};
        for (final v in PageTemplate.values) {
          groups.putIfAbsent(v.group, () => []).add(v);
        }
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          maxChildSize: 0.95,
          builder: (ctx, scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            children: [
              Text(title, style: theme.textTheme.headlineSmall),
              const SizedBox(height: 16),
              for (final g in groups.entries) ...[
                Text(g.key, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
                const SizedBox(height: 10),
                TemplateGrid(
                  templates: g.value,
                  selected: t,
                  paper: paper,
                  onSelected: (v) {
                    setS(() {
                      t = v;
                      if (v.dateKind == null) {
                        date = 0;
                      } else if (date == 0) {
                        date = normalizeDate(v.dateKind!, DateTime.now()).millisecondsSinceEpoch;
                      } else {
                        date = normalizeDate(v.dateKind!, DateTime.fromMillisecondsSinceEpoch(date))
                            .millisecondsSinceEpoch;
                      }
                    });
                  },
                ),
                const SizedBox(height: 20),
              ],
              if (t.dateKind != null) ...[
                Text('Data', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  icon: const Icon(Icons.event_outlined),
                  label: Text(describeDate(t.dateKind!, date)),
                  onPressed: pickDate,
                ),
                const SizedBox(height: 20),
              ],
              Text('Carta', style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (var i = 0; i < PaperColors.values.length; i++)
                    ChoiceChip(
                      label: Text(PaperColors.labels[i]),
                      selected: paper == PaperColors.values[i],
                      avatar: CircleAvatar(backgroundColor: Color(PaperColors.values[i])),
                      onSelected: (_) => setS(() => paper = PaperColors.values[i]),
                    ),
                ],
              ),
              const SizedBox(height: 24),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => Navigator.pop(ctx, (t, paper, date)),
                child: Text(action),
              ),
            ],
          ),
        );
      },
    ),
  );
}

DateTime normalizeDate(String kind, DateTime d) {
  switch (kind) {
    case 'week':
      final x = DateTime(d.year, d.month, d.day);
      return x.subtract(Duration(days: x.weekday - 1));
    case 'month':
      return DateTime(d.year, d.month, 1);
    case 'year':
      return DateTime(d.year, 1, 1);
    default:
      return DateTime(d.year, d.month, d.day);
  }
}

String describeDate(String kind, int ms) {
  if (ms == 0) return 'Senza data';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  switch (kind) {
    case 'week':
      return 'Settimana dal ${d.day} ${meseNome(d.month)} ${d.year}';
    case 'month':
      return '${meseNome(d.month)} ${d.year}';
    case 'year':
      return '${d.year}';
    default:
      return '${d.day} ${meseNome(d.month)} ${d.year}';
  }
}

class TemplateGrid extends StatelessWidget {
  const TemplateGrid({
    super.key,
    required this.templates,
    required this.selected,
    required this.paper,
    required this.onSelected,
  });

  final List<PageTemplate> templates;
  final PageTemplate selected;
  final int paper;
  final ValueChanged<PageTemplate> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // le etichette restano leggibili anche con caratteri di sistema grandi
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.25);
    const fs = 12.5;
    final labelH = scaler.scale(fs) * 1.25 * 2 + 4;
    return SizedBox(
      height: 113 + 8 + labelH + 6,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: templates.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, i) {
          final t = templates[i];
          final sel = t == selected;
          return GestureDetector(
            onTap: () => onSelected(t),
            child: Column(
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  width: 80,
                  height: 113,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: sel ? theme.colorScheme.primary : Colors.transparent,
                      width: 2.5,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(sel ? 0.18 : 0.10),
                        blurRadius: sel ? 10 : 5,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: CustomPaint(painter: TemplateThumbPainter(t, paper)),
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: 92,
                  child: Text(t.label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      softWrap: true,
                      overflow: TextOverflow.ellipsis,
                      textScaler: scaler,
                      style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: fs,
                          height: 1.2,
                          fontWeight: sel ? FontWeight.w700 : FontWeight.w500)),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class TemplateThumbPainter extends CustomPainter {
  TemplateThumbPainter(this.t, this.paper, [this.date = -1]);
  final PageTemplate t;
  final int paper;
  final int date;

  @override
  void paint(Canvas canvas, Size size) {
    const w = 595.0, h = 842.0;
    canvas.scale(size.width / w, size.height / h);
    canvas.drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = Color(paper));
    final d = date >= 0
        ? date
        : (t.dateKind == null
            ? 0
            : normalizeDate(t.dateKind!, DateTime.now()).millisecondsSinceEpoch);
    TemplatePainter.paint(canvas, t, paper, w, h, d);
  }

  @override
  bool shouldRepaint(covariant TemplateThumbPainter old) =>
      old.t != t || old.paper != paper || old.date != date;
}
