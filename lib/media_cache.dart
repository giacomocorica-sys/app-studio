import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'pdf_cache.dart';

/// Immagini inserite nelle pagine (caricate una volta e tenute in memoria)
/// e PDF sorgente del quaderno (uno o più, se sono stati uniti).
class MediaCache extends ChangeNotifier {
  MediaCache(this.dirPath);

  final String dirPath;
  final Map<String, ui.Image> _images = {};
  final Set<String> _loading = {};
  final Map<String, PdfPageCache> _pdfs = {};
  bool _disposed = false;

  ui.Image? image(String file) {
    final img = _images[file];
    if (img != null) return img;
    if (!_loading.contains(file)) {
      _loading.add(file);
      _load(file);
    }
    return null;
  }

  Future<void> _load(String file) async {
    try {
      final bytes = await File('$dirPath/$file').readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 1600);
      final frame = await codec.getNextFrame();
      if (_disposed) {
        frame.image.dispose();
        return;
      }
      _images[file] = frame.image;
      notifyListeners();
    } catch (e) {
      debugPrint('Immagine non caricata $file: $e');
    } finally {
      _loading.remove(file);
    }
  }

  PdfPageCache pdf(String src) {
    return _pdfs.putIfAbsent(src, () {
      final c = PdfPageCache('$dirPath/$src');
      c.addListener(notifyListeners);
      c.open();
      return c;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    for (final i in _images.values) {
      i.dispose();
    }
    for (final c in _pdfs.values) {
      c.removeListener(notifyListeners);
      c.dispose();
    }
    super.dispose();
  }
}
