import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'io.dart';

/// Come FilePicker.platform.pickFiles, ma sul web (iPhone) salva i file scelti
/// nel file system del browser così che `path` funzioni come su Android/Windows.
class FolioPicker {
  static Future<FilePickerResult?> pickFiles({
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    bool allowMultiple = false,
    String? dialogTitle,
  }) async {
    if (!kIsWeb) {
      return FilePicker.platform.pickFiles(type: type, allowedExtensions: allowedExtensions, allowMultiple: allowMultiple, dialogTitle: dialogTitle);
    }
    final r = await FilePicker.platform.pickFiles(type: type, allowedExtensions: allowedExtensions, allowMultiple: allowMultiple, withData: true);
    if (r == null) return null;
    final dir = '/tmp/pick/${DateTime.now().microsecondsSinceEpoch}';
    final out = <PlatformFile>[];
    for (final f in r.files) {
      final b = f.bytes;
      if (b == null) continue;
      final p = '$dir/${f.name}';
      await File(p).writeAsBytes(b);
      out.add(PlatformFile(name: f.name, size: b.length, path: p, bytes: b));
    }
    return out.isEmpty ? null : FilePickerResult(out);
  }
}
