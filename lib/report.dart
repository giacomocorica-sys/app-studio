import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';

import 'io.dart';
import 'paths.dart';

/// "Segnala un problema": registro degli ultimi errori + foto dello schermo +
/// versione e dispositivo, da mandare (WhatsApp, mail, Claude…).
class ProblemReport {
  static final GlobalKey shotKey = GlobalKey();
  static final List<String> _log = [];
  static File? _file;

  /// Da chiamare all'avvio: intercetta gli errori dell'app.
  static Future<void> install() async {
    try {
      _file = File('${(await getApplicationSupportDirectory()).path}/errori.log');
      if (await _file!.exists()) {
        final old = await _file!.readAsLines();
        _log.addAll(old.length > 80 ? old.sublist(old.length - 80) : old);
      }
    } catch (_) {}
    final prev = FlutterError.onError;
    FlutterError.onError = (d) {
      add('${d.exceptionAsString()} @ ${d.library ?? ''} ${d.context ?? ''}\n${_short(d.stack)}');
      prev?.call(d);
    };
    final prevP = ui.PlatformDispatcher.instance.onError;
    ui.PlatformDispatcher.instance.onError = (e, st) {
      add('$e\n${_short(st)}');
      return prevP?.call(e, st) ?? false;
    };
  }

  static String _short(StackTrace? st) => (st?.toString() ?? '').split('\n').take(6).join('\n');

  static void add(String msg) {
    final line = '${DateTime.now().toIso8601String().substring(0, 19)} ${msg.replaceAll('\n', ' ⏎ ')}';
    _log.add(line);
    if (_log.length > 120) _log.removeRange(0, _log.length - 120);
    try {
      _file?.writeAsStringSync('${_log.join('\n')}\n');
    } catch (_) {}
  }

  static Future<Uint8List?> _screenshot() async {
    try {
      final b = shotKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (b == null) return null;
      final img = await b.toImage(pixelRatio: 1.5);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return bd?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  static Future<String> info() async {
    var ver = '';
    try {
      final p = await PackageInfo.fromPlatform();
      ver = '${p.version} (${p.buildNumber})';
    } catch (_) {}
    final os = kIsWeb ? 'Web (iPhone/Mac)' : '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
    return 'Folio $ver · $os';
  }

  static Future<void> open(BuildContext context) async {
    final shot = await _screenshot();
    final inf = await info();
    if (!context.mounted) return;
    final c = TextEditingController();
    var withShot = shot != null;
    final send = await showDialog<bool>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setS) => AlertDialog(
          title: const Text('Segnala un problema'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                TextField(
                  controller: c,
                  autofocus: true,
                  maxLines: 4,
                  decoration: const InputDecoration(hintText: 'Cosa stavi facendo e cosa non va?', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                Text(inf, style: Theme.of(d).textTheme.bodySmall),
                Text('${_log.length} righe di registro errori${_log.isEmpty ? '' : ' (le ultime 40 vengono allegate)'}',
                    style: Theme.of(d).textTheme.bodySmall),
                if (shot != null) ...[
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: withShot,
                    onChanged: (v) => setS(() => withShot = v ?? false),
                    title: const Text('Allega la foto dello schermo'),
                    subtitle: const Text('Controlla che non ci siano dati di pazienti'),
                  ),
                  ClipRRect(borderRadius: BorderRadius.circular(8), child: Image.memory(shot, height: 160)),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Prepara e invia')),
          ],
        ),
      ),
    );
    if (send != true) return;
    final last = _log.length > 40 ? _log.sublist(_log.length - 40) : _log;
    final text = 'PROBLEMA FOLIO\n$inf\n\nDescrizione: ${c.text.trim()}\n\nUltimi errori:\n${last.isEmpty ? '(nessuno)' : last.join('\n')}';
    final files = <XFile>[];
    if (!kIsWeb) {
      final dir = (await getTemporaryDirectory()).path;
      final t = File('$dir/folio-problema.txt');
      await t.writeAsString(text);
      files.add(XFile(t.path));
      if (withShot && shot != null) {
        final s = File('$dir/folio-schermo.png');
        await s.writeAsBytes(shot);
        files.add(XFile(s.path));
      }
    } else {
      files.add(XFile.fromData(Uint8List.fromList(utf8.encode(text)), name: 'folio-problema.txt', mimeType: 'text/plain'));
      if (withShot && shot != null) files.add(XFile.fromData(shot, name: 'folio-schermo.png', mimeType: 'image/png'));
    }
    try {
      await Share.shareXFiles(files, text: text.length > 1500 ? text.substring(0, 1500) : text, subject: 'Problema Folio');
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Testo del problema copiato: incollalo nella chat con Claude')));
      }
    }
  }
}
