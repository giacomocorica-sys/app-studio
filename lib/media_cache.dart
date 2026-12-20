import 'io.dart';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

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

  final Map<String, List<PdfLineInfo>> _lines = {};

  /// Righe di testo di una pagina PDF con posizione e dimensione del carattere.
  Future<List<PdfLineInfo>> pdfLines(String src, int index) async {
    final key = '$src#$index';
    final cached = _lines[key];
    if (cached != null) return cached;
    final out = <PdfLineInfo>[];
    try {
      final doc = sf.PdfDocument(inputBytes: await File('$dirPath/$src').readAsBytes());
      try {
        final lines = sf.PdfTextExtractor(doc)
            .extractTextLines(startPageIndex: index, endPageIndex: index);
        for (final l in lines) {
          if (l.text.trim().isEmpty) continue;
          out.add(PdfLineInfo(l.text, l.bounds, l.fontSize,
              [for (final w in l.wordCollection) PdfLineInfo(w.text, w.bounds, w.fontSize, const [])]));
        }
      } finally {
        doc.dispose();
      }
    } catch (e) {
      debugPrint('Testo PDF non leggibile: $e');
    }
    _lines[key] = out;
    return out;
  }

  /// Dopo aver modificato il file PDF (moduli) lo ricarica.
  void reloadPdf(String src) {
    final c = _pdfs.remove(src);
    if (c != null) {
      c.removeListener(notifyListeners);
      c.dispose();
    }
    _lines.removeWhere((k, _) => k.startsWith('$src#'));
    notifyListeners();
  }

  /// Riprova ad aprire i PDF che non si erano aperti (arrivati dopo con la sincronizzazione).
  void retryMissingPdfs() {
    for (final src in _pdfs.entries.where((e) => !e.value.loaded).map((e) => e.key).toList()) {
      reloadPdf(src);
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

class PdfLineInfo {
  const PdfLineInfo(this.text, this.bounds, this.fontSize, this.words);
  final String text;
  final Rect bounds;
  final double fontSize;
  final List<PdfLineInfo> words;
}
