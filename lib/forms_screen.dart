import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

/// Compilazione dei moduli PDF (campi di testo, caselle, elenchi).
/// I valori vengono scritti direttamente nel PDF del quaderno.
class FormsScreen extends StatefulWidget {
  const FormsScreen({super.key, required this.pdfPath});
  final String pdfPath;

  @override
  State<FormsScreen> createState() => _FormsScreenState();
}

class _Field {
  _Field(this.index, this.name, this.kind, this.value, this.options);
  final int index;
  final String name;
  final String kind; // text, check, combo, radio
  Object? value;
  final List<String> options;
}

class _FormsScreenState extends State<FormsScreen> {
  List<_Field>? _fields;
  String? _err;
  bool _flatten = false;
  bool _saving = false;
  int _fillGen = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final doc = sf.PdfDocument(inputBytes: await File(widget.pdfPath).readAsBytes());
      final out = <_Field>[];
      for (var i = 0; i < doc.form.fields.count; i++) {
        final f = doc.form.fields[i];
        final name = (f.name ?? 'Campo ${i + 1}').trim();
        if (f is sf.PdfTextBoxField) {
          out.add(_Field(i, name, 'text', f.text, const []));
        } else if (f is sf.PdfCheckBoxField) {
          out.add(_Field(i, name, 'check', f.isChecked, const []));
        } else if (f is sf.PdfComboBoxField) {
          final opts = [for (var k = 0; k < f.items.count; k++) f.items[k].text];
          out.add(_Field(i, name, 'combo', f.selectedValue, opts));
        } else if (f is sf.PdfRadioButtonListField) {
          final opts = [for (var k = 0; k < f.items.count; k++) f.items[k].value];
          out.add(_Field(i, name, 'radio', f.selectedIndex, opts));
        }
      }
      doc.dispose();
      setState(() => _fields = out);
    } catch (e) {
      setState(() => _err = '$e');
    }
  }

  // --- Profilo personale per compilare i moduli (resta solo su questo dispositivo)

  static const _profileFields = <String, String>{
    'nome': 'Nome',
    'cognome': 'Cognome',
    'nascita': 'Data di nascita (gg.mm.aaaa)',
    'luogo': 'Luogo di nascita',
    'cittadinanza': 'Cittadinanza',
    'via': 'Via e numero',
    'cap': 'CAP',
    'citta': 'Città',
    'paese': 'Paese',
    'email': 'Email',
    'telefono': 'Telefono',
    'professione': 'Professione',
  };

  static const _patterns = <String, List<String>>{
    'nome': ['vorname', 'first', 'given', 'nome', 'firstname'],
    'cognome': ['nachname', 'familienname', 'surname', 'last', 'cognome', 'lastname', 'family'],
    'nascita': ['geburtsdatum', 'birth', 'nascita', 'dob', 'geb'],
    'luogo': ['geburtsort', 'placeofbirth', 'luogo'],
    'cittadinanza': ['staatsang', 'nationality', 'citizenship', 'cittadinanza', 'nazionalit'],
    'via': ['strasse', 'straße', 'street', 'address', 'adresse', 'indirizzo', 'via'],
    'cap': ['plz', 'postleitzahl', 'zip', 'postal', 'cap'],
    'citta': ['ort', 'city', 'stadt', 'citta', 'città', 'wohnort', 'town'],
    'paese': ['land', 'country', 'paese', 'stato'],
    'email': ['mail'],
    'telefono': ['telefon', 'phone', 'tel', 'mobile', 'handy', 'cellulare'],
    'professione': ['beruf', 'occupation', 'profession', 'professione'],
  };

  Future<File> _profileFile() async => File('${(await getApplicationDocumentsDirectory()).path}/profilo_moduli.json');

  Future<Map<String, String>> _profile() async {
    try {
      final f = await _profileFile();
      if (await f.exists()) return Map<String, String>.from(jsonDecode(await f.readAsString()) as Map);
    } catch (_) {}
    return {};
  }

  Future<Map<String, String>?> _editProfile(Map<String, String> p) async {
    final ctl = {for (final k in _profileFields.keys) k: TextEditingController(text: p[k] ?? '')};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('I miei dati per i moduli'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text('Restano solo su questo dispositivo.', style: TextStyle(fontSize: 12)),
              for (final e in _profileFields.entries)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(controller: ctl[e.key], decoration: InputDecoration(labelText: e.value, isDense: true)),
                ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Salva')),
        ],
      ),
    );
    if (ok != true) return null;
    final out = {for (final e in ctl.entries) e.key: e.value.text.trim()};
    await (await _profileFile()).writeAsString(jsonEncode(out));
    return out;
  }

  Future<void> _autofill() async {
    var p = await _profile();
    if (p.values.every((v) => v.isEmpty)) {
      final e = await _editProfile(p);
      if (e == null) return;
      p = e;
    }
    var n = 0;
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-zäöüßàèéìòù]'), '');
    for (final fl in _fields ?? <_Field>[]) {
      if (fl.kind != 'text' || '${fl.value ?? ''}'.trim().isNotEmpty) continue;
      final name = norm(fl.name);
      String? key;
      for (final e in _patterns.entries) {
        if (e.value.any((w) => name.contains(norm(w)))) {
          key = e.key;
          // "ort" dentro "geburtsort" → luogo di nascita, non città
          if (key == 'citta' && name.contains('geburt')) key = 'luogo';
          break;
        }
      }
      if (key != null && (p[key] ?? '').isNotEmpty) {
        fl.value = p[key];
        n++;
      }
    }
    setState(() => _fillGen++);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(n == 0 ? 'Nessun campo riconosciuto: compila a mano' : '$n campi compilati con i tuoi dati: controllali'),
      action: SnackBarAction(label: 'I miei dati', onPressed: () async {
        await _editProfile(await _profile());
      }),
    ));
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final doc = sf.PdfDocument(inputBytes: await File(widget.pdfPath).readAsBytes());
      for (final fl in _fields!) {
        final f = doc.form.fields[fl.index];
        if (f is sf.PdfTextBoxField && fl.value is String) f.text = fl.value as String;
        if (f is sf.PdfCheckBoxField && fl.value is bool) f.isChecked = fl.value as bool;
        if (f is sf.PdfComboBoxField && fl.value is String) f.selectedValue = fl.value as String;
        if (f is sf.PdfRadioButtonListField && fl.value is int && (fl.value as int) >= 0) {
          f.selectedIndex = fl.value as int;
        }
      }
      doc.form.setDefaultAppearance(false);
      if (_flatten) doc.form.flattenAllFields();
      final bytes = await doc.save();
      doc.dispose();
      final tmp = File('${widget.pdfPath}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(widget.pdfPath);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() {
        _saving = false;
        _err = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = _fields;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Compila modulo'),
        actions: [
          if (f != null && f.isNotEmpty)
            IconButton(tooltip: 'Compila con i miei dati', icon: const Icon(Icons.person_pin_outlined), onPressed: _autofill),
          if (f != null && f.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton(onPressed: _saving ? null : _save, child: const Text('Salva')),
            ),
        ],
      ),
      body: _err != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Errore: $_err')))
          : f == null
              ? const Center(child: CircularProgressIndicator())
              : f.isEmpty
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.all(32),
                        child: Text(
                            'Questo PDF non contiene campi compilabili. Puoi scrivere sopra con la penna o con lo strumento Testo.',
                            textAlign: TextAlign.center),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.all(16),
                      children: [
                        for (final fl in f) ...[
                          _fieldWidget(fl),
                          const SizedBox(height: 12),
                        ],
                        SwitchListTile(
                          title: const Text('Blocca i campi dopo il salvataggio'),
                          subtitle: const Text('I valori diventano parte della pagina e non sono più modificabili'),
                          value: _flatten,
                          onChanged: (v) => setState(() => _flatten = v),
                        ),
                      ],
                    ),
    );
  }

  Widget _fieldWidget(_Field fl) {
    switch (fl.kind) {
      case 'text':
        return TextFormField(
          key: ValueKey('${fl.index}_$_fillGen'),
          initialValue: fl.value as String? ?? '',
          decoration: InputDecoration(labelText: fl.name),
          onChanged: (v) => fl.value = v,
        );
      case 'check':
        return CheckboxListTile(
          title: Text(fl.name),
          value: fl.value as bool? ?? false,
          onChanged: (v) => setState(() => fl.value = v ?? false),
        );
      case 'combo':
        return DropdownButtonFormField<String>(
          value: fl.options.contains(fl.value) ? fl.value as String : null,
          decoration: InputDecoration(labelText: fl.name),
          items: [for (final o in fl.options) DropdownMenuItem(value: o, child: Text(o))],
          onChanged: (v) => setState(() => fl.value = v),
        );
      default:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(fl.name, style: Theme.of(context).textTheme.titleSmall),
            for (var k = 0; k < fl.options.length; k++)
              RadioListTile<int>(
                title: Text(fl.options[k]),
                value: k,
                groupValue: fl.value as int?,
                onChanged: (v) => setState(() => fl.value = v),
              ),
          ],
        );
    }
  }
}

/// Firma disegnata a mano, salvata per riutilizzarla.
class SignaturePad extends StatefulWidget {
  const SignaturePad({super.key});

  static Future<File> savedFile() async {
    final d = await getApplicationDocumentsDirectory();
    return File('${d.path}/firma.png');
  }

  @override
  State<SignaturePad> createState() => _SignaturePadState();
}

class _SignaturePadState extends State<SignaturePad> {
  final List<List<Offset>> _strokes = [];
  final GlobalKey _key = GlobalKey();

  Future<void> _save() async {
    if (_strokes.isEmpty) return;
    final box = _key.currentContext!.findRenderObject() as RenderBox;
    final size = box.size;
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    const scale = 3.0;
    c.scale(scale);
    _SigPainter(_strokes).paint(c, size);
    final img = await rec.endRecording().toImage((size.width * scale).round(), (size.height * scale).round());
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    if (bytes == null) return;
    final f = await SignaturePad.savedFile();
    await f.writeAsBytes(Uint8List.view(bytes.buffer));
    if (mounted) Navigator.pop(context, f.path);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('La tua firma'),
      content: SizedBox(
        width: 480,
        height: 200,
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.black12),
          ),
          child: GestureDetector(
            onPanStart: (d) => setState(() => _strokes.add([d.localPosition])),
            onPanUpdate: (d) => setState(() => _strokes.last.add(d.localPosition)),
            child: CustomPaint(key: _key, painter: _SigPainter(_strokes), size: Size.infinite),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => setState(_strokes.clear), child: const Text('Cancella')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annulla')),
        FilledButton(onPressed: _save, child: const Text('Usa questa firma')),
      ],
    );
  }
}

class _SigPainter extends CustomPainter {
  _SigPainter(this.strokes);
  final List<List<Offset>> strokes;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = const Color(0xFF14213D)
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final s in strokes) {
      if (s.length == 1) {
        canvas.drawCircle(s.first, 1.3, p..style = PaintingStyle.fill);
        p.style = PaintingStyle.stroke;
        continue;
      }
      final path = Path()..moveTo(s.first.dx, s.first.dy);
      for (final o in s.skip(1)) {
        path.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(covariant _SigPainter old) => true;
}
