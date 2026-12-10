import 'package:archive/archive.dart';

import 'cloud_fs.dart';
import 'io.dart';

export 'helpers_native.dart' if (dart.library.html) 'web/helpers_web.dart';

/// Comprime una cartella in un file .zip (funziona anche sul web).
Future<void> zipDirectory(Directory dir, String outPath) async {
  final arc = Archive();
  final base = dir.path.endsWith('/') ? dir.path : '${dir.path}/';
  for (final e in dir.listSync(recursive: true)) {
    if (e is! File) continue;
    if (cloudIsRemote(e.path)) continue; // già al sicuro su Google Drive
    final rel = e.path.replaceAll('\\', '/').substring(base.replaceAll('\\', '/').length);
    final b = await e.readAsBytes();
    arc.addFile(ArchiveFile(rel, b.length, b));
  }
  final out = ZipEncoder().encode(arc);
  if (out != null) await File(outPath).writeAsBytes(out);
}

/// Estrae un .zip in una cartella (funziona anche sul web).
Future<void> unzipToDir(String zipPath, String outDir) async {
  final arc = ZipDecoder().decodeBytes(await File(zipPath).readAsBytes());
  for (final f in arc.files) {
    if (!f.isFile) continue;
    final out = File('$outDir/${f.name}');
    await out.parent.create(recursive: true);
    await out.writeAsBytes(f.content as List<int>);
  }
}
