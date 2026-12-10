import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' show Rect;

@JS('folioOcr')
external JSPromise<JSString> _folioOcr(JSUint8Array png);

/// OCR nel browser con Tesseract (locale, nessun invio a server).
Future<List<(String, Rect)>> webOcr(Uint8List png) async {
  final s = (await _folioOcr(png.toJS).toDart).toDart;
  return [
    for (final l in jsonDecode(s) as List)
      ('${l[0]}', Rect.fromLTWH((l[1] as num).toDouble(), (l[2] as num).toDouble(), (l[3] as num).toDouble(), (l[4] as num).toDouble()))
  ];
}
