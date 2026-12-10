import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'cloud_fs.dart';
import 'storage.dart';
import 'sync.dart';

/// iPhone/Mac: prima di aprire un quaderno scarico da Google Drive i file che
/// stanno solo lì (PDF, foto, audio). Su Android e Windows non fa niente.
Future<void> cloudReady(BuildContext context, String id) async {
  if (!kIsWeb || !cloudActive) return;
  final dir = (await Storage.instance.dirOf(id)).path;
  var shown = false;
  final nav = Navigator.of(context, rootNavigator: true);
  var done = false;
  Future<void>.delayed(const Duration(milliseconds: 350), () {
    if (done || !context.mounted) return;
    shown = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(children: [
          SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
          SizedBox(width: 16),
          Expanded(child: Text('Scarico da Google Drive…')),
        ]),
      ),
    );
  });
  var missing = await cloudFetchDir(dir);
  done = true;
  if (shown) nav.pop();
  if (missing == 0 || !context.mounted) return;
  final sync = SyncService.instance;
  final retry = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('File su Google Drive'),
      content: Text(sync.signedIn
          ? 'Alcuni file di questo quaderno sono solo su Google Drive e l\'accesso a Drive è scaduto (dura un\'ora). Ricollegalo per aprirli.'
          : 'Alcuni file di questo quaderno sono solo su Google Drive. Accedi con Google per aprirli.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Apri lo stesso')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(sync.signedIn ? 'Ricollega Drive' : 'Accedi')),
      ],
    ),
  );
  if (retry != true) return;
  final ok = sync.signedIn ? await sync.renewDrive() : (await sync.signIn().then((_) => sync.signedIn));
  if (!ok || !context.mounted) return;
  missing = await cloudFetchDir(dir);
  if (missing > 0 && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$missing file non scaricati: controlla la connessione.')));
  }
}
