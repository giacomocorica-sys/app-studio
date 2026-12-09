import 'package:flutter/services.dart';
import 'io.dart';
// Elementi comuni a Word, Excel e PowerPoint.

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'editor_screen.dart' show claudeProjectUrl;
import 'io_helpers.dart';

String safeName(String s) {
  final t = s.replaceAll(RegExp(r'[^\p{L}\p{N} ._-]', unicode: true), '').trim();
  return t.isEmpty ? 'Documento' : t;
}

/// Pulsante "Apri in Claude": invia il file oppure apre il progetto dedicato.
class ClaudeButton extends StatelessWidget {
  const ClaudeButton({super.key, required this.fileFor});

  /// Prepara il file da inviare e ne restituisce il percorso.
  final Future<String> Function() fileFor;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Apri in Claude',
      icon: const Icon(Icons.auto_awesome_outlined),
      onPressed: () async {
        final v = await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const ListTile(
                  title: Text('Apri in Claude'),
                  subtitle: Text('Per modifiche importanti o automatiche'),
                ),
                ListTile(
                  leading: const Icon(Icons.send_outlined),
                  title: const Text('Invia il file a Claude'),
                  subtitle: const Text('Scegli Claude nel menu di condivisione e scrivi cosa cambiare'),
                  onTap: () => Navigator.pop(ctx, 'send'),
                ),
                ListTile(
                  leading: const Icon(Icons.folder_special_outlined),
                  title: const Text('Apri il progetto Folio in Claude'),
                  subtitle: const Text('Per chiedere nuove funzioni o correzioni all\'app'),
                  onTap: () => Navigator.pop(ctx, 'project'),
                ),
              ]),
            ),
          ),
        );
        if (v == 'send') {
          final path = await fileFor();
          await Share.shareXFiles([xFile(path)], text: 'Modifica questo file: ');
        } else if (v == 'project') {
          await launchUrl(Uri.parse(claudeProjectUrl), mode: LaunchMode.externalApplication);
        }
      },
    );
  }
}

Future<String?> askText(BuildContext context, String title, String initial, {String? hint, bool multiline = false}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        minLines: multiline ? 3 : 1,
        maxLines: multiline ? 8 : 1,
        decoration: InputDecoration(hintText: hint, helperText: hint != null && initial.isNotEmpty ? hint : null, helperMaxLines: 2),
        onSubmitted: multiline ? null : (v) => Navigator.pop(ctx, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
      ],
    ),
  );
}

Future<bool> confirmDialog(BuildContext context, String title, String body) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
      ],
    ),
  );
  return ok == true;
}

const List<int> officePalette = [
  0xFF000000, 0xFF434343, 0xFF999999, 0xFFFFFFFF, 0xFFC62828, 0xFFE53935, 0xFFF4511E, 0xFFFB8C00,
  0xFFFDD835, 0xFF7CB342, 0xFF1D6F42, 0xFF00897B, 0xFF039BE5, 0xFF2B579A, 0xFF3949AB, 0xFF8E24AA,
  0xFFD81B60, 0xFF6D4C41, 0xFFF8D7DA, 0xFFFFF3CD, 0xFFD4EDDA, 0xFFD1ECF1, 0xFFE2D9F3, 0xFFFFE0B2,
];

/// Restituisce un colore ARGB, 0 per "nessuno", null se annullato.
Future<int?> pickColor(BuildContext context, String title) {
  return showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 320,
        child: Wrap(spacing: 8, runSpacing: 8, children: [
          for (final c in officePalette)
            InkWell(
              onTap: () => Navigator.pop(ctx, c),
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: Colors.black26)),
              ),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 0), child: const Text('Nessuno / automatico')),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
      ],
    ),
  );
}

Future<String?> pickFrom(BuildContext context, String title, Map<String, String> options) {
  return showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700))),
          for (final e in options.entries) ListTile(title: Text(e.value), onTap: () => Navigator.pop(ctx, e.key)),
        ]),
      ),
    ),
  );
}


/// Stampa un PDF: su Android con la stampa di sistema, su Windows con l'app predefinita dei PDF.
Future<void> printPdf(BuildContext context, String path, String title) async {
  try {
    if (Platform.isAndroid) {
      await const MethodChannel('folio/print').invokeMethod('print', {'path': path, 'name': title});
      return;
    }
    if (Platform.isWindows) {
      final r = await Process.run('powershell', ['-NoProfile', '-Command', "Start-Process -FilePath '${path.replaceAll("'", "''")}' -Verb Print"]);
      if (r.exitCode == 0) return;
      await launchUrl(Uri.file(path));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ho aperto il PDF: premi Ctrl+P per stampare')));
      }
      return;
    }
    await launchUrl(Uri.file(path));
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Stampa non riuscita: $e')));
  }
}
