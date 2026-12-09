import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'io.dart';

/// File scelto: come PlatformFile, ma `path` funziona anche sul web (iPhone),
/// dove il file viene copiato nel file system del browser.
class PickedFile {
  final String name;
  final String? path;
  final int size;
  final Uint8List? bytes;
  const PickedFile({required this.name, required this.path, required this.size, this.bytes});
  String? get extension => name.contains('.') ? name.split('.').last : null;
}

class PickResult {
  final List<PickedFile> files;
  const PickResult(this.files);
}

class FolioPicker {
  static Future<PickResult?> pickFiles({
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    bool allowMultiple = false,
    String? dialogTitle,
  }) async {
    if (!kIsWeb) {
      final r = await FilePicker.platform.pickFiles(type: type, allowedExtensions: allowedExtensions, allowMultiple: allowMultiple, dialogTitle: dialogTitle);
      if (r == null) return null;
      return PickResult([for (final f in r.files) PickedFile(name: f.name, path: f.path, size: f.size)]);
    }
    final r = await FilePicker.platform.pickFiles(type: type, allowedExtensions: allowedExtensions, allowMultiple: allowMultiple, withData: true);
    if (r == null) return null;
    final dir = '/tmp/pick/${DateTime.now().microsecondsSinceEpoch}';
    final out = <PickedFile>[];
    for (final f in r.files) {
      final b = f.bytes;
      if (b == null) continue;
      final p = '$dir/${f.name}';
      await File(p).writeAsBytes(b);
      out.add(PickedFile(name: f.name, path: p, size: b.length, bytes: b));
    }
    return out.isEmpty ? null : PickResult(out);
  }
}
