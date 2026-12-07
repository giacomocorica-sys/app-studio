// Equazioni nei documenti Word: scritte in LaTeX (o descritte a parole e
// convertite dall'AI), mostrate in anteprima e inserite come immagine nitida.

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import 'smart_ink.dart';

class EquationResult {
  EquationResult(this.latex, this.png);
  final String latex;
  final Uint8List png;
}

class EquationEditor {
  static const _snippets = <String, String>{
    'a/b': r'\frac{a}{b}',
    '√': r'\sqrt{x}',
    'xⁿ': r'x^{n}',
    'xₙ': r'x_{n}',
    'Σ': r'\sum_{i=1}^{n}',
    '∫': r'\int_{a}^{b}',
    '±': r'\pm',
    '×': r'\times',
    '÷': r'\div',
    '≤': r'\leq',
    '≥': r'\geq',
    '≠': r'\neq',
    '≈': r'\approx',
    '→': r'\rightarrow',
    'α': r'\alpha',
    'β': r'\beta',
    'μ': r'\mu',
    'σ': r'\sigma',
    'Δ': r'\Delta',
    'x̄': r'\bar{x}',
    '( )': r'\left( x \right)',
    'log': r'\log',
    'ln': r'\ln',
    '%': r'\%',
  };

  static const _examples = <String, String>{
    'BMI': r'\mathrm{BMI} = \frac{\text{peso (kg)}}{\text{altezza (m)}^2}',
    'BSA (Mosteller)': r'\mathrm{BSA} = \sqrt{\frac{\text{altezza (cm)} \times \text{peso (kg)}}{3600}}',
    'Media': r'\bar{x} = \frac{1}{n}\sum_{i=1}^{n} x_i',
    'Deviazione standard': r's = \sqrt{\frac{1}{n-1}\sum_{i=1}^{n}(x_i - \bar{x})^2}',
    'Odds ratio': r'\mathrm{OR} = \frac{a \cdot d}{b \cdot c}',
    'Intervallo di confidenza': r'\bar{x} \pm 1{,}96 \cdot \frac{s}{\sqrt{n}}',
    'PAM': r'\mathrm{PAM} = \frac{\mathrm{PAS} + 2 \cdot \mathrm{PAD}}{3}',
    'Gradiente A-a': r'\mathrm{P_AO_2} = F_iO_2 (P_{atm} - P_{H_2O}) - \frac{P_aCO_2}{0{,}8}',
  };

  static Future<EquationResult?> edit(BuildContext context, {String initial = ''}) {
    return showDialog<EquationResult>(context: context, builder: (_) => _EquationDialog(initial: initial));
  }
}

class _EquationDialog extends StatefulWidget {
  const _EquationDialog({required this.initial});
  final String initial;
  @override
  State<_EquationDialog> createState() => _EquationDialogState();
}

class _EquationDialogState extends State<_EquationDialog> {
  late final TextEditingController _c = TextEditingController(text: widget.initial);
  final GlobalKey _preview = GlobalKey();
  bool _busy = false;

  void _insert(String s) {
    final sel = _c.selection;
    final t = _c.text;
    final a = sel.isValid ? sel.start : t.length, b = sel.isValid ? sel.end : t.length;
    _c.value = TextEditingValue(text: t.replaceRange(a, b, s), selection: TextSelection.collapsed(offset: a + s.length));
    setState(() {});
  }

  Future<void> _fromWords() async {
    final ctl = TextEditingController();
    final q = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Descrivi l\'equazione'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'es. "radice quadrata di altezza per peso diviso 3600"'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Converti')),
        ],
      ),
    );
    if (q == null || q.trim().isEmpty) return;
    setState(() => _busy = true);
    try {
      var out = await AiQuick.ask('Converti descrizioni di formule in LaTeX valido per KaTeX. Rispondi solo con il codice LaTeX, senza simboli dollaro né spiegazioni.', q);
      out = out.replaceAll('```latex', '').replaceAll('```', '').replaceAll(r'$$', '').trim();
      if (out.startsWith(r'$') && out.endsWith(r'$')) out = out.substring(1, out.length - 1);
      _c.text = out;
    } catch (_) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Conversione non riuscita (serve internet e la chiave Gemini)')));
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _done() async {
    final ro = _preview.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (ro == null || _c.text.trim().isEmpty) return;
    final img = await ro.toImage(pixelRatio: 3);
    final b = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (b == null || !mounted) return;
    Navigator.pop(context, EquationResult(_c.text.trim(), b.buffer.asUint8List()));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Row(children: [
        const Expanded(child: Text('Equazione')),
        PopupMenuButton<String>(
          tooltip: 'Esempi',
          icon: const Icon(Icons.menu_book_outlined),
          onSelected: (v) => setState(() => _c.text = v),
          itemBuilder: (_) => [for (final e in EquationEditor._examples.entries) PopupMenuItem(value: e.value, child: Text(e.key))],
        ),
      ]),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              constraints: const BoxConstraints(minHeight: 80),
              alignment: Alignment.center,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: cs.outlineVariant)),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: RepaintBoundary(
                  key: _preview,
                  child: Container(
                    color: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: _c.text.trim().isEmpty
                        ? const Text('Anteprima', style: TextStyle(color: Colors.grey))
                        : Math.tex(
                            _c.text,
                            textStyle: const TextStyle(fontSize: 22, color: Colors.black),
                            onErrorFallback: (e) => Text('Formula incompleta: ${e.message}', style: const TextStyle(color: Color(0xFFC62828), fontSize: 13)),
                          ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _c,
              minLines: 2,
              maxLines: 5,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: const InputDecoration(labelText: 'LaTeX', border: OutlineInputBorder()),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final e in EquationEditor._snippets.entries)
                ActionChip(visualDensity: VisualDensity.compact, label: Text(e.key), onPressed: () => _insert(e.value)),
            ]),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _fromWords,
                icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.auto_awesome),
                label: const Text('Scrivila a parole, la converte l\'AI'),
              ),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annulla')),
        FilledButton(onPressed: _done, child: const Text('Inserisci')),
      ],
    );
  }
}
