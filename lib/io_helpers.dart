import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:cross_file/cross_file.dart';
import 'package:pdfrx/pdfrx.dart';

import 'io.dart';

String _base(String p) => p.split(RegExp(r'[\\/]')).last;

/// XFile da un percorso: sul web legge i byte dal file system del browser.
XFile xFile(String path, {String? mimeType, String? name, int? length, DateTime? lastModified}) {
  if (!kIsWeb) return XFile(path, mimeType: mimeType, name: name, length: length, lastModified: lastModified);
  return XFile.fromData(File(path).readAsBytesSync(), name: name ?? _base(path), mimeType: mimeType, path: path);
}

/// Image.file che funziona anche sul web.
Widget imageFile(File file,
    {Key? key,
    double scale = 1.0,
    ImageErrorWidgetBuilder? errorBuilder,
    double? width,
    double? height,
    BoxFit? fit,
    Alignment alignment = Alignment.center,
    bool gaplessPlayback = false,
    FilterQuality filterQuality = FilterQuality.low,
    int? cacheWidth,
    int? cacheHeight}) {
  if (!kIsWeb) {
    return Image.file(file,
        key: key, scale: scale, errorBuilder: errorBuilder, width: width, height: height, fit: fit, alignment: alignment,
        gaplessPlayback: gaplessPlayback, filterQuality: filterQuality, cacheWidth: cacheWidth, cacheHeight: cacheHeight);
  }
  if (!file.existsSync()) {
    return errorBuilder != null ? Builder(builder: (c) => errorBuilder(c, 'missing', null)) : SizedBox(width: width, height: height);
  }
  return Image.memory(file.readAsBytesSync(),
      key: key, scale: scale, errorBuilder: errorBuilder, width: width, height: height, fit: fit, alignment: alignment,
      gaplessPlayback: gaplessPlayback, filterQuality: filterQuality, cacheWidth: cacheWidth, cacheHeight: cacheHeight);
}

/// PdfDocument.openFile che funziona anche sul web.
Future<PdfDocument> openPdfFile(String path) {
  if (!kIsWeb) return PdfDocument.openFile(path);
  return PdfDocument.openData(File(path).readAsBytesSync(), sourceName: path);
}
