// Folio 3.0 — funzioni generali: aggiornamenti, stato della sincronizzazione,
// impronta digitale, cartelle intelligenti, appunti condivisi, backup sul PC,
// duplicati, calcolatrice, dubbi per il tutor, esportazione Anki,
// link di sola lettura, firma digitale, ricerca di un PDF da una foto.

import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:local_auth/local_auth.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'paths.dart';
import 'package:share_plus/share_plus.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'ai_screen.dart' show Flashcard;
import 'extras.dart';
import 'folio_plus.dart';
import 'formulas.dart';
import 'models.dart';
import 'office_extras.dart' show WinNative, TableFromPhoto;
import 'search_index.dart';
import 'storage.dart';
import 'sync.dart';
import 'io_helpers.dart';
import 'picker.dart';

void _snack(BuildContext context, String s) =>
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 3)));

// =============================================================================
// 1. Aggiornamenti dentro l'app

class AppUpdater {
  /// Repository pubblico con i soli file d'installazione.
  static const repo = 'giacomocorica-sys/folio-releases';
  static const _ch = MethodChannel('folio/install');

  static Future<({int build, String version, String url, String notes})?> latest() async {
    // 1) file "version.json" nel repository pubblico (scaricabile senza accesso)
    try {
      const raw = 'https://raw.githubusercontent.com/$repo/main';
      final r = await http.get(Uri.parse('$raw/version.json?t=${DateTime.now().millisecondsSinceEpoch}'));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map;
        final file = '${j[Platform.isWindows ? 'exe' : 'apk'] ?? ''}';
        if (file.isNotEmpty) {
          return (build: (j['build'] as num).toInt(), version: '${j['version']}', url: '$raw/$file', notes: '${j['notes'] ?? ''}');
        }
      }
    } catch (_) {}
    // 2) in alternativa le "release" di GitHub
    try {
      final r = await http.get(Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json', 'User-Agent': 'Folio'});
      if (r.statusCode != 200) return null;
      final j = jsonDecode(r.body) as Map;
      final tag = '${j['tag_name'] ?? ''}'; // es. v3.0.0+33
      final m = RegExp(r'(\d+\.\d+\.\d+)\+(\d+)').firstMatch(tag);
      if (m == null) return null;
      final want = Platform.isWindows ? '.exe' : '.apk';
      final asset = ((j['assets'] as List?) ?? []).map((e) => e as Map).where((a) => '${a['name']}'.endsWith(want)).firstOrNull;
      if (asset == null) return null;
      return (build: int.parse(m.group(2)!), version: m.group(1)!, url: '${asset['browser_download_url']}', notes: '${j['body'] ?? ''}');
    } catch (_) {
      return null;
    }
  }

  static Future<int> currentBuild() async => int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;

  /// [quiet]: all'avvio, avvisa solo se c'è una versione nuova.
  static Future<void> check(BuildContext context, {bool quiet = false}) async {
    if (!(Platform.isAndroid || Platform.isWindows)) return;
    final l = await latest();
    final cur = await currentBuild();
    if (!context.mounted) return;
    if (l == null || l.build <= cur) {
      if (!quiet) _snack(context, l == null ? 'Non riesco a controllare gli aggiornamenti ora' : 'Folio è aggiornata');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Folio ${l.version} è disponibile'),
        content: SingleChildScrollView(child: Text(l.notes.isEmpty ? 'Vuoi scaricarla e installarla adesso?' : l.notes)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Più tardi')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Aggiorna')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final progress = ValueNotifier<double>(0);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Scarico l\'aggiornamento…'),
        content: ValueListenableBuilder<double>(valueListenable: progress, builder: (_, v, __) => LinearProgressIndicator(value: v == 0 ? null : v)),
      ),
    );
    try {
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/${Platform.isWindows ? 'Folio-Setup.exe' : 'Folio.apk'}';
      final req = await http.Client().send(http.Request('GET', Uri.parse(l.url)));
      final total = req.contentLength ?? 0;
      final sink = File(path).openWrite();
      var got = 0;
      await for (final chunk in req.stream) {
        sink.add(chunk);
        got += chunk.length;
        if (total > 0) progress.value = got / total;
      }
      await sink.close();
      if (context.mounted) Navigator.of(context).pop();
      if (Platform.isWindows) {
        await Process.start(path, ['/SILENT', '/CLOSEAPPLICATIONS', '/RESTARTAPPLICATIONS'], mode: ProcessStartMode.detached);
        exit(0);
      } else {
        await _ch.invokeMethod('install', {'path': path});
      }
    } catch (e) {
      if (context.mounted) {
        Navigator.of(context).pop();
        _snack(context, 'Aggiornamento non riuscito: $e');
      }
    }
  }
}

// =============================================================================
// 2. Stato della sincronizzazione

class SyncStatusSheet {
  static Future<void> show(BuildContext context) async {
    final s = SyncService.instance;
    final last = s.lastBackup;
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Sincronizzazione', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(s.signedIn ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                    color: s.signedIn ? Colors.green : Colors.orange),
                title: Text(s.signedIn ? 'Collegata${s.email == null ? '' : ' come ${s.email}'}' : 'Non collegata'),
                subtitle: Text('Stato: ${s.status}'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.pending_actions_outlined),
                title: Text(s.pendingCount == 0 ? 'Nessuna modifica in attesa' : '${s.pendingCount} file con modifiche da inviare'),
                subtitle: const Text('Senza rete le modifiche restano sul dispositivo e partono appena torna la connessione'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.backup_outlined),
                title: Text(last == 0
                    ? 'Nessun backup su Drive ancora'
                    : 'Ultimo backup: ${DateTime.fromMillisecondsSinceEpoch(last).day}/${DateTime.fromMillisecondsSinceEpoch(last).month}'),
              ),
              const SizedBox(height: 8),
              if (s.signedIn)
                FilledButton.icon(
                  onPressed: () async {
                    await s.syncAll();
                    setS(() {});
                  },
                  icon: const Icon(Icons.sync),
                  label: const Text('Sincronizza ora'),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// 3. Sblocco con impronta digitale / Windows Hello

class Biometric {
  static final LocalAuthentication _auth = LocalAuthentication();

  static Future<bool> enabled() async => (await Storage.instance.loadSettings())['bioUnlock'] != false;

  static Future<bool> available() async {
    try {
      return await _auth.isDeviceSupported() && await _auth.canCheckBiometrics;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> unlock(String reason) async {
    try {
      if (!await enabled() || !await available()) return false;
      return await _auth.authenticate(localizedReason: reason, options: const AuthenticationOptions(biometricOnly: false, stickyAuth: true));
    } catch (_) {
      return false;
    }
  }
}

// =============================================================================
// 6. Cartelle intelligenti

class SmartFolder {
  SmartFolder(this.name, {this.kind = 'all', this.tag = '', this.days = 0, this.sources = false, this.text = ''});
  String name, kind, tag, text;
  int days;
  bool sources;

  Map<String, dynamic> toJson() => {'n': name, 'k': kind, 't': tag, 'd': days, 's': sources, 'q': text};
  factory SmartFolder.fromJson(Map j) => SmartFolder('${j['n']}',
      kind: '${j['k'] ?? 'all'}', tag: '${j['t'] ?? ''}', days: (j['d'] as num?)?.toInt() ?? 0, sources: j['s'] == true, text: '${j['q'] ?? ''}');

  bool matches(NotebookMeta m) {
    if (kind == 'notebook' && m.isOffice) return false;
    if (kind != 'all' && kind != 'notebook' && m.kind != kind) return false;
    if (tag.isNotEmpty && !m.tags.any((t) => t.toLowerCase() == tag.toLowerCase())) return false;
    if (sources && m.source == null) return false;
    if (days > 0 && DateTime.now().millisecondsSinceEpoch - m.updated > days * 86400000) return false;
    if (text.isNotEmpty && !m.title.toLowerCase().contains(text.toLowerCase())) return false;
    return true;
  }

  static Future<List<SmartFolder>> load() async =>
      (((await Storage.instance.loadSettings())['smartFolders'] as List?) ?? []).map((e) => SmartFolder.fromJson(e as Map)).toList();

  static Future<void> save(List<SmartFolder> l) => Storage.instance.saveSettings({'smartFolders': l.map((e) => e.toJson()).toList()});

  static Future<SmartFolder?> edit(BuildContext context, [SmartFolder? f]) async {
    final name = TextEditingController(text: f?.name ?? '');
    final tag = TextEditingController(text: f?.tag ?? '');
    final text = TextEditingController(text: f?.text ?? '');
    var kind = f?.kind ?? 'all';
    var days = f?.days ?? 0;
    var sources = f?.sources ?? false;
    return showDialog<SmartFolder>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text(f == null ? 'Nuova cartella intelligente' : 'Modifica cartella'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Nome')),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: kind,
                decoration: const InputDecoration(labelText: 'Tipo di file'),
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('Tutti')),
                  DropdownMenuItem(value: 'notebook', child: Text('Quaderni e PDF')),
                  DropdownMenuItem(value: 'doc', child: Text('Word')),
                  DropdownMenuItem(value: 'sheet', child: Text('Excel')),
                  DropdownMenuItem(value: 'slides', child: Text('PowerPoint')),
                ],
                onChanged: (v) => setS(() => kind = v ?? 'all'),
              ),
              TextField(controller: tag, decoration: const InputDecoration(labelText: 'Con l\'etichetta (facoltativa)')),
              TextField(controller: text, decoration: const InputDecoration(labelText: 'Il titolo contiene (facoltativo)')),
              DropdownButtonFormField<int>(
                value: days,
                decoration: const InputDecoration(labelText: 'Modificati'),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('In qualsiasi momento')),
                  DropdownMenuItem(value: 1, child: Text('Oggi')),
                  DropdownMenuItem(value: 7, child: Text('Negli ultimi 7 giorni')),
                  DropdownMenuItem(value: 30, child: Text('Negli ultimi 30 giorni')),
                  DropdownMenuItem(value: 365, child: Text('Nell\'ultimo anno')),
                ],
                onChanged: (v) => setS(() => days = v ?? 0),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: sources,
                title: const Text('Solo fonti (articoli)'),
                onChanged: (v) => setS(() => sources = v ?? false),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(
              onPressed: () => Navigator.pop(
                  ctx,
                  SmartFolder(name.text.trim().isEmpty ? 'Cartella intelligente' : name.text.trim(),
                      kind: kind, tag: tag.text.trim(), days: days, sources: sources, text: text.text.trim())),
              child: const Text('Salva'),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// 12. Appunti condivisi tra telefono e PC

class SharedClipboard {
  static Future<void> show(BuildContext context) async {
    final s = SyncService.instance;
    if (!s.signedIn) {
      _snack(context, 'Serve l\'accesso con Google su entrambi i dispositivi');
      return;
    }
    final doc = s.userMeta('clip');
    final snap = await doc.get();
    final remote = '${snap.data()?['t'] ?? ''}';
    final from = '${snap.data()?['by'] ?? ''}';
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Appunti condivisi', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
            const SizedBox(height: 8),
            const Text('Copi su un dispositivo, incolli sull\'altro.'),
            const SizedBox(height: 12),
            FilledButton.icon(
              icon: const Icon(Icons.upload_outlined),
              label: const Text('Invia ciò che ho copiato qui'),
              onPressed: () async {
                final t = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
                if (t.isEmpty) {
                  if (ctx.mounted) _snack(ctx, 'Gli appunti sono vuoti');
                  return;
                }
                await doc.set({'t': t, 'by': s.device, 'ts': DateTime.now().millisecondsSinceEpoch});
                if (ctx.mounted) Navigator.pop(ctx);
                if (context.mounted) _snack(context, 'Inviato: aprilo sull\'altro dispositivo');
              },
            ),
            const SizedBox(height: 12),
            if (remote.isNotEmpty) ...[
              Text(from == s.device ? 'Ultimo invio da questo dispositivo:' : 'Arrivato dall\'altro dispositivo:',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Container(
                constraints: const BoxConstraints(maxHeight: 160),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(border: Border.all(color: Colors.black26), borderRadius: BorderRadius.circular(8)),
                child: SingleChildScrollView(child: SelectableText(remote)),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.content_paste),
                label: const Text('Copia negli appunti di questo dispositivo'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: remote));
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (context.mounted) _snack(context, 'Copiato: ora puoi incollarlo');
                },
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

// =============================================================================
// 13. Backup automatico anche in una cartella del PC

class PcBackup {
  static Future<String?> folder() async => (await Storage.instance.loadSettings())['pcBackupDir'] as String?;

  static Future<void> choose(BuildContext context) async {
    final d = await FilePicker.platform.getDirectoryPath(dialogTitle: 'Cartella per i backup di Folio');
    if (d == null) return;
    await Storage.instance.saveSettings({'pcBackupDir': d});
    if (context.mounted) _snack(context, 'I backup settimanali verranno copiati anche in $d');
    await run(force: true);
  }

  /// Una volta a settimana copia il backup nella cartella scelta (ne tiene 4).
  static Future<void> run({bool force = false}) async {
    try {
      final st = await Storage.instance.loadSettings();
      final d = st['pcBackupDir'] as String?;
      if (d == null || !Directory(d).existsSync()) return;
      final last = (st['pcBackupLast'] as num?)?.toInt() ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - last < 7 * 86400000) return;
      final p = await BackupService.create();
      final name = p.split(Platform.pathSeparator).last.split('/').last;
      await File(p).copy('$d${Platform.pathSeparator}$name');
      await File(p).delete();
      final old = Directory(d).listSync().whereType<File>().where((f) => f.path.contains('Folio-backup-')).toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final f in old.skip(4)) {
        f.deleteSync();
      }
      await Storage.instance.saveSettings({'pcBackupLast': now});
    } catch (_) {}
  }
}

// =============================================================================
// 76. File duplicati

class Duplicates {
  static Future<void> show(BuildContext context, VoidCallback onChanged) async {
    final all = await Storage.instance.list();
    final groups = <String, List<NotebookMeta>>{};
    for (final m in all) {
      String key = 't:${m.title.trim().toLowerCase().replaceAll(RegExp(r'\s*\(\d+\)$'), '')}|${m.kind}';
      if (m.hasPdf) {
        try {
          final f = File(await Storage.instance.pdfPathOf(m.id));
          if (await f.exists()) {
            final len = await f.length();
            final head = await f.openRead(0, math.min(len, 65536)).fold<List<int>>([], (a, b) => a..addAll(b));
            key = 'p:$len:${md5.convert(head)}';
          }
        } catch (_) {}
      }
      (groups[key] ??= []).add(m);
    }
    final dup = groups.values.where((g) => g.length > 1).toList();
    if (!context.mounted) return;
    if (dup.isEmpty) {
      _snack(context, 'Nessun file duplicato');
      return;
    }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          builder: (_, sc) => ListView(controller: sc, children: [
            ListTile(
              title: Text('${dup.length} gruppi di duplicati', style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: const Text('Tieni il più recente: gli altri vanno nel Cestino (30 giorni)'),
            ),
            for (final g in dup)
              Card(
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Column(children: [
                  for (final m in g)
                    ListTile(
                      dense: true,
                      title: Text(m.title),
                      subtitle: Text('Modificato il ${DateTime.fromMillisecondsSinceEpoch(m.updated).day}/${DateTime.fromMillisecondsSinceEpoch(m.updated).month}/${DateTime.fromMillisecondsSinceEpoch(m.updated).year}'),
                    ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () async {
                        final keep = (g.toList()..sort((a, b) => b.updated.compareTo(a.updated))).first;
                        for (final m in g) {
                          if (m.id != keep.id) await Storage.instance.delete(m.id);
                        }
                        dup.remove(g);
                        onChanged();
                        setS(() {});
                      },
                      child: const Text('Tieni il più recente'),
                    ),
                  ),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

// =============================================================================
// 83. Calcolatrice rapida (accetta anche funzioni come in Excel)

class QuickCalc {
  static Future<void> show(BuildContext context) async {
    final c = TextEditingController();
    String result = '';
    final history = <String>[];
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        void calc() {
          final src = c.text.trim();
          if (src.isEmpty) return;
          try {
            final v = Formula.evaluate(normalizeFormula('=${src.replaceAll('×', '*').replaceAll('÷', '/')}'),
                FCtx('', (s, col, row) => null));
            result = v is FErr ? 'Errore' : formatValue(v, '');
            history.insert(0, '$src = $result');
          } catch (_) {
            result = 'Errore';
          }
          setS(() {});
        }

        Widget key(String k) => Padding(
              padding: const EdgeInsets.all(3),
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(52, 44), padding: EdgeInsets.zero),
                onPressed: () {
                  if (k == '=') return calc();
                  if (k == 'C') {
                    c.clear();
                    result = '';
                  } else if (k == '⌫') {
                    if (c.text.isNotEmpty) c.text = c.text.substring(0, c.text.length - 1);
                  } else {
                    c.text += k;
                  }
                  setS(() {});
                },
                child: Text(k, style: const TextStyle(fontSize: 18)),
              ),
            );
        return AlertDialog(
          title: const Text('Calcolatrice'),
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: c,
                autofocus: true,
                style: const TextStyle(fontSize: 20),
                decoration: const InputDecoration(hintText: 'es. 70*0,05*60/1000/0,1  oppure RADQ(2)'),
                onSubmitted: (_) => calc(),
              ),
              const SizedBox(height: 8),
              Text(result, textAlign: TextAlign.right, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              for (final row in const [
                ['7', '8', '9', '/', 'C'],
                ['4', '5', '6', '*', '⌫'],
                ['1', '2', '3', '-', '('],
                ['0', ',', '%', '+', ')'],
              ])
                Row(children: [for (final k in row) Expanded(child: key(k))]),
              Row(children: [Expanded(child: key('^')), Expanded(flex: 4, child: key('='))]),
              if (history.isNotEmpty) ...[
                const Divider(),
                for (final h in history.take(4)) Text(h, style: const TextStyle(color: Colors.grey)),
              ],
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(text: result)),
              child: const Text('Copia risultato'),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
          ],
        );
      }),
    );
  }
}

// =============================================================================
// 84. Dubbi per il tutor

class Doubts {
  static Future<List<Map<String, dynamic>>> load() async {
    final s = SyncService.instance;
    if (s.signedIn) {
      try {
        final d = await s.userMeta('dubbi').get();
        final l = ((d.data()?['l'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        await _local(l);
        return l;
      } catch (_) {}
    }
    try {
      final f = await _file();
      if (await f.exists()) return (jsonDecode(await f.readAsString()) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {}
    return [];
  }

  static Future<File> _file() async => File('${(await getApplicationDocumentsDirectory()).path}/dubbi.json');
  static Future<void> _local(List l) async => (await _file()).writeAsString(jsonEncode(l));

  static Future<void> save(List<Map<String, dynamic>> l) async {
    await _local(l);
    final s = SyncService.instance;
    if (s.signedIn) {
      try {
        await s.userMeta('dubbi').set({'l': l});
      } catch (_) {}
    }
  }

  static Future<void> add(BuildContext context, {String text = '', String where = '', String nbId = '', int page = 0}) async {
    final c = TextEditingController(text: text);
    final t = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Nuovo dubbio per il tutor'),
        content: TextField(controller: c, autofocus: true, minLines: 2, maxLines: 6, decoration: const InputDecoration(border: OutlineInputBorder())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Salva')),
        ],
      ),
    );
    if (t == null || t.trim().isEmpty) return;
    final l = await load();
    l.insert(0, {'t': t.trim(), 'w': where, 'nb': nbId, 'p': page, 'ts': DateTime.now().millisecondsSinceEpoch, 'ok': false});
    await save(l);
    if (context.mounted) _snack(context, 'Aggiunto ai dubbi (menu laterale → Dubbi per il tutor)');
  }

  static Future<void> screen(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const _DoubtsScreen()));
}

class _DoubtsScreen extends StatefulWidget {
  const _DoubtsScreen();
  @override
  State<_DoubtsScreen> createState() => _DoubtsScreenState();
}

class _DoubtsScreenState extends State<_DoubtsScreen> {
  List<Map<String, dynamic>> _l = [];

  @override
  void initState() {
    super.initState();
    Doubts.load().then((l) => mounted ? setState(() => _l = l) : null);
  }

  @override
  Widget build(BuildContext context) {
    final open = _l.where((d) => d['ok'] != true).length;
    return Scaffold(
      appBar: AppBar(
        title: Text('Dubbi per il tutor ($open)'),
        actions: [
          IconButton(
            tooltip: 'Condividi l\'elenco',
            icon: const Icon(Icons.ios_share),
            onPressed: () => Share.share(_l.where((d) => d['ok'] != true).map((d) => '• ${d['t']}${'${d['w']}'.isEmpty ? '' : ' (${d['w']})'}').join('\n')),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await Doubts.add(context);
          final l = await Doubts.load();
          if (mounted) setState(() => _l = l);
        },
        child: const Icon(Icons.add),
      ),
      body: _l.isEmpty
          ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Nessun dubbio. Aggiungili mentre studi dal dizionario o con il tasto +.')))
          : ListView(children: [
              for (final d in _l)
                CheckboxListTile(
                  value: d['ok'] == true,
                  title: Text('${d['t']}', style: TextStyle(decoration: d['ok'] == true ? TextDecoration.lineThrough : null)),
                  subtitle: '${d['w']}'.isEmpty ? null : Text('${d['w']}'),
                  secondary: '${d['nb']}'.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.open_in_new),
                          onPressed: () => FolioOpen.open(context, '${d['nb']}', page: (d['p'] as num?)?.toInt() ?? 0)),
                  onChanged: (v) async {
                    d['ok'] = v == true;
                    await Doubts.save(_l);
                    setState(() {});
                  },
                ),
            ]),
    );
  }
}

// =============================================================================
// 85. Esportazione delle flashcard per Anki (file di testo importabile)

class AnkiExport {
  static Future<void> run(BuildContext context) async {
    final b = StringBuffer('#separator:tab\n#html:false\n#columns:Fronte\tRetro\tTag\n');
    var n = 0;
    String clean(String s) => s.replaceAll('\t', ' ').replaceAll('\n', ' / ');
    for (final m in await Storage.instance.list()) {
      try {
        final f = File('${(await Storage.instance.dirOf(m.id)).path}/flashcards.json');
        if (!await f.exists()) continue;
        for (final c in (jsonDecode(await f.readAsString()) as List).map((e) => Flashcard.fromJson(Map<String, dynamic>.from(e as Map)))) {
          b.writeln('${clean(c.q)}\t${clean(c.a)}\tFolio::${m.title.replaceAll(' ', '_')}');
          n++;
        }
      } catch (_) {}
    }
    for (final v in await VocabStore.load()) {
      b.writeln('${clean(v.word)}\t${clean([v.translation, v.grammar].where((x) => x.isNotEmpty).join(' — '))}\tFolio::Vocabolario');
      n++;
    }
    if (n == 0) {
      if (context.mounted) _snack(context, 'Nessuna flashcard da esportare');
      return;
    }
    final f = File('${(await getTemporaryDirectory()).path}/Folio-flashcard-Anki.txt');
    await f.writeAsString(b.toString());
    await Share.shareXFiles([xFile(f.path)], text: '$n flashcard per Anki (File → Importa)');
  }
}

// =============================================================================
// 55 e 77. Link di sola lettura (anche con password e scadenza)

class ReadOnlyLink {
  /// Carica il PDF su Drive con accesso "chiunque abbia il link" e restituisce il link.
  static Future<String?> create(BuildContext context, String pdfPath, String title) async {
    final api = SyncService.instance.driveApi;
    if (api == null) {
      _snack(context, 'Serve l\'accesso con Google (impostazioni) per creare il link');
      return null;
    }
    final pw = TextEditingController();
    var days = 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Link di sola lettura'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('Chi ha il link può vedere il PDF dal browser, senza Folio.'),
            const SizedBox(height: 10),
            TextField(controller: pw, decoration: const InputDecoration(labelText: 'Password per aprire il PDF (facoltativa)')),
            DropdownButtonFormField<int>(
              value: days,
              decoration: const InputDecoration(labelText: 'Scadenza'),
              items: const [
                DropdownMenuItem(value: 0, child: Text('Nessuna')),
                DropdownMenuItem(value: 1, child: Text('1 giorno')),
                DropdownMenuItem(value: 7, child: Text('7 giorni')),
                DropdownMenuItem(value: 30, child: Text('30 giorni')),
              ],
              onChanged: (v) => setS(() => days = v ?? 0),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Crea link')),
          ],
        ),
      ),
    );
    if (ok != true) return null;
    try {
      var path = pdfPath;
      if (pw.text.isNotEmpty) {
        final doc = sf.PdfDocument(inputBytes: await File(pdfPath).readAsBytes());
        doc.security.userPassword = pw.text;
        doc.security.algorithm = sf.PdfEncryptionAlgorithm.aesx256Bit;
        final out = File('${(await getTemporaryDirectory()).path}/condiviso.pdf');
        await out.writeAsBytes(await doc.save());
        doc.dispose();
        path = out.path;
      }
      final f = File(path);
      final res = await api.files.create(drive.File()..name = '$title.pdf', uploadMedia: drive.Media(f.openRead(), await f.length()));
      await api.permissions.create(drive.Permission()
        ..type = 'anyone'
        ..role = 'reader', res.id!);
      final link = 'https://drive.google.com/file/d/${res.id}/view';
      if (days > 0) {
        final st = await Storage.instance.loadSettings();
        final list = List<Map<String, dynamic>>.from(((st['expiringLinks'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
        list.add({'id': res.id, 'exp': DateTime.now().add(Duration(days: days)).millisecondsSinceEpoch});
        await Storage.instance.saveSettings({'expiringLinks': list});
      }
      await Clipboard.setData(ClipboardData(text: link));
      return link;
    } catch (e) {
      if (context.mounted) _snack(context, 'Link non creato: $e');
      return null;
    }
  }

  /// All'avvio elimina i file condivisi scaduti.
  static Future<void> cleanup() async {
    final api = SyncService.instance.driveApi;
    if (api == null) return;
    final st = await Storage.instance.loadSettings();
    final list = List<Map<String, dynamic>>.from(((st['expiringLinks'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)));
    final now = DateTime.now().millisecondsSinceEpoch;
    final keep = <Map<String, dynamic>>[];
    for (final l in list) {
      if ((l['exp'] as num).toInt() < now) {
        try {
          await api.files.delete('${l['id']}');
        } catch (_) {}
      } else {
        keep.add(l);
      }
    }
    if (keep.length != list.length) await Storage.instance.saveSettings({'expiringLinks': keep});
  }

  static Future<void> share(BuildContext context, String pdfPath, String title) async {
    final link = await create(context, pdfPath, title);
    if (link == null || !context.mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Link pronto (già copiato)'),
        content: SelectableText(link),
        actions: [
          TextButton(onPressed: () => Share.share(link, subject: title), child: const Text('Condividi')),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
        ],
      ),
    );
  }
}

// =============================================================================
// 56. Firma digitale del PDF con un certificato (.pfx / .p12)

class CertSign {
  static Future<String?> sign(BuildContext context, String pdfPath, String title) async {
    final res = await FolioPicker.pickFiles(type: FileType.custom, allowedExtensions: ['pfx', 'p12'], dialogTitle: 'Scegli il certificato');
    final cert = res?.files.single.path;
    if (cert == null || !context.mounted) return null;
    final pw = TextEditingController();
    final reason = TextEditingController(text: 'Approvo il documento');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Firma digitale'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: pw, obscureText: true, decoration: const InputDecoration(labelText: 'Password del certificato')),
          TextField(controller: reason, decoration: const InputDecoration(labelText: 'Motivo')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Firma')),
        ],
      ),
    );
    if (ok != true) return null;
    try {
      final doc = sf.PdfDocument(inputBytes: await File(pdfPath).readAsBytes());
      final page = doc.pages[doc.pages.count - 1];
      final field = sf.PdfSignatureField(page, 'Firma',
          bounds: Rect.fromLTWH(page.getClientSize().width - 230, page.getClientSize().height - 80, 200, 50),
          signature: sf.PdfSignature(
            certificate: sf.PdfCertificate(await File(cert).readAsBytes(), pw.text),
            reason: reason.text,
            digestAlgorithm: sf.DigestAlgorithm.sha256,
            cryptographicStandard: sf.CryptographicStandard.cades,
          ));
      field.appearance.normal.graphics?.drawString('Firmato digitalmente\n${DateTime.now().day}/${DateTime.now().month}/${DateTime.now().year}',
          sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 9), bounds: const Rect.fromLTWH(0, 0, 200, 50));
      doc.form.fields.add(field);
      final out = File('${(await getTemporaryDirectory()).path}/$title (firmato).pdf');
      await out.writeAsBytes(await doc.save());
      doc.dispose();
      return out.path;
    } catch (e) {
      if (context.mounted) _snack(context, 'Firma non riuscita (password o certificato errati?): $e');
      return null;
    }
  }
}

// =============================================================================
// 58. Trova il PDF da una foto della pagina stampata

class FindByPhoto {
  static Future<void> run(BuildContext context) async {
    final x = await ImagePicker().pickImage(source: Platform.isAndroid ? ImageSource.camera : ImageSource.gallery, maxWidth: 2000);
    if (x == null || !context.mounted) return;
    final text = await withProgressSimple(context, 'Leggo la pagina…', () async {
      if (WinNative.available) return (await WinNative.ocr(await File(x.path).readAsBytes())).map((l) => l.$1).join(' ');
      final rows = await TableFromPhotoText.read(x.path);
      return rows;
    });
    if (text == null || text.trim().length < 20 || !context.mounted) {
      if (context.mounted) _snack(context, 'Non riesco a leggere abbastanza testo dalla foto');
      return;
    }
    final words = text.toLowerCase().split(RegExp(r'[^a-zà-ÿ0-9]+')).where((w) => w.length > 4).toSet();
    final scores = <(String, String, int, int)>[];
    for (final m in await Storage.instance.list()) {
      if (m.isOffice || m.locked) continue;
      final texts = await SearchIndex.texts(m.id);
      if (texts.isEmpty) continue;
      final nb = await Storage.instance.load(m.id);
      for (var i = 0; i < nb.pages.length; i++) {
        final t = (texts[nb.pages[i].id] ?? '').toLowerCase();
        if (t.isEmpty) continue;
        var sc = 0;
        for (final w in words) {
          if (t.contains(w)) sc++;
        }
        if (sc > 3) scores.add((m.id, m.title, i, sc));
      }
    }
    scores.sort((a, b) => b.$4.compareTo(a.$4));
    if (!context.mounted) return;
    if (scores.isEmpty) {
      _snack(context, 'Nessun PDF corrispondente tra i tuoi file');
      return;
    }
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Probabilmente è qui', style: TextStyle(fontWeight: FontWeight.w700))),
          for (final s in scores.take(5))
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: Text(s.$2),
              subtitle: Text('Pagina ${s.$3 + 1} · ${s.$4} parole in comune'),
              onTap: () {
                Navigator.pop(ctx);
                FolioOpen.open(context, s.$1, page: s.$3);
              },
            ),
        ]),
      ),
    );
  }
}

/// Testo di una foto (ML Kit su Android).
class TableFromPhotoText {
  static Future<String> read(String path) async {
    final rows = await TableFromPhoto.deviceRows(path);
    return rows.map((r) => r.join(' ')).join(' ');
  }
}

Future<T?> withProgressSimple<T>(BuildContext context, String label, Future<T> Function() job) async {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(content: Row(children: [const CircularProgressIndicator(), const SizedBox(width: 16), Expanded(child: Text(label))])),
  );
  try {
    return await job();
  } catch (e) {
    debugPrint('$e');
    return null;
  } finally {
    if (context.mounted) Navigator.of(context).pop();
  }
}

// =============================================================================
// 62, 73, 74. Penna: lingua della grafia, sensibilità alla pressione, scorciatoie

class PenSettings {
  static String inkLang = 'it';
  static double gamma = 1.0;
  static Map<String, String> keys = Map.of(defaultKeys);
  static const defaultKeys = {'pen': 'P', 'highlighter': 'H', 'eraser': 'E', 'lasso': 'L', 'text': 'T', 'dict': 'D', 'laser': 'R'};
  static const keyNames = {
    'pen': 'Penna',
    'highlighter': 'Evidenziatore',
    'eraser': 'Gomma',
    'lasso': 'Lazo',
    'text': 'Testo',
    'dict': 'Dizionario',
    'laser': 'Puntatore laser',
  };

  static Future<void> load() async {
    final s = await Storage.instance.loadSettings();
    inkLang = s['inkLang'] as String? ?? 'it';
    gamma = (s['penGamma'] as num?)?.toDouble() ?? 1.0;
    keys = {...defaultKeys, ...Map<String, String>.from((s['toolKeys'] as Map?) ?? {})};
  }

  static String get mlkitLang => switch (inkLang) { 'de' => 'de', 'en' => 'en-US', _ => 'it' };

  static Future<void> show(BuildContext context) async {
    await load();
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Penna e scrittura', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
              const SizedBox(height: 12),
              const Text('Lingua della scrittura a mano (riconoscimento e ricerca)'),
              const SizedBox(height: 6),
              SegmentedButton<String>(
                segments: const [ButtonSegment(value: 'it', label: Text('Italiano')), ButtonSegment(value: 'de', label: Text('Tedesco')), ButtonSegment(value: 'en', label: Text('Inglese'))],
                selected: {inkLang},
                onSelectionChanged: (v) async {
                  inkLang = v.first;
                  await Storage.instance.saveSettings({'inkLang': inkLang});
                  setS(() {});
                },
              ),
              const SizedBox(height: 16),
              Text('Sensibilità alla pressione: ${gamma < 0.95 ? 'più morbida' : gamma > 1.05 ? 'più dura' : 'normale'}'),
              Slider(
                value: gamma,
                min: 0.5,
                max: 1.8,
                divisions: 13,
                onChanged: (v) => setS(() => gamma = v),
                onChangeEnd: (v) => Storage.instance.saveSettings({'penGamma': v}),
              ),
              const Text('Più morbida: tratti spessi anche premendo poco. Più dura: serve premere di più.', style: TextStyle(fontSize: 12)),
            ]),
          ),
        ),
      ),
    );
  }

  static Future<void> shortcuts(BuildContext context) async {
    await load();
    if (!context.mounted) return;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('Scorciatoie da tastiera'),
          content: SizedBox(
            width: 420,
            child: ListView(shrinkWrap: true, children: [
              const Text('Strumenti (tocca la lettera per cambiarla)', style: TextStyle(fontWeight: FontWeight.w600)),
              for (final e in keyNames.entries)
                ListTile(
                  dense: true,
                  title: Text(e.value),
                  trailing: OutlinedButton(
                    onPressed: () async {
                      final c = TextEditingController(text: keys[e.key]);
                      final v = await showDialog<String>(
                        context: ctx,
                        builder: (c2) => AlertDialog(
                          title: Text('Tasto per ${e.value}'),
                          content: TextField(controller: c, maxLength: 1, autofocus: true, textCapitalization: TextCapitalization.characters),
                          actions: [FilledButton(onPressed: () => Navigator.pop(c2, c.text), child: const Text('OK'))],
                        ),
                      );
                      if (v == null || v.trim().isEmpty) return;
                      keys[e.key] = v.trim().toUpperCase();
                      await Storage.instance.saveSettings({'toolKeys': keys});
                      setS(() {});
                    },
                    child: Text(keys[e.key] ?? ''),
                  ),
                ),
              const Divider(),
              const Text('Sempre disponibili', style: TextStyle(fontWeight: FontWeight.w600)),
              for (final r in const [
                ['Spazio (tenuto)', 'Sposta la pagina'],
                ['M', 'Miniature'],
                ['Ctrl+Z / Ctrl+Y', 'Annulla / Ripeti'],
                ['Pag↓ / Pag↑, Alt+→ / Alt+←', 'Pagina successiva / precedente'],
                ['Esc', 'Esci da selezione o presentazione'],
                ['Presentazione: → spazio Invio', 'Avanti'],
                ['Presentazione: B o .', 'Schermo nero'],
                ['Excel: Ctrl+C / Ctrl+X / Ctrl+V', 'Copia, taglia, incolla'],
              ])
                ListTile(dense: true, title: Text(r[0]), trailing: Text(r[1])),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                keys = Map.of(defaultKeys);
                await Storage.instance.saveSettings({'toolKeys': keys});
                setS(() {});
              },
              child: const Text('Ripristina'),
            ),
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
          ],
        ),
      ),
    );
  }
}
