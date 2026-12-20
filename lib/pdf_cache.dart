import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import 'io_helpers.dart';

/// Apre il PDF del quaderno e tiene in memoria le immagini delle pagine
/// visibili, alla risoluzione adatta allo zoom.
class PdfPageCache extends ChangeNotifier {
  PdfPageCache(this.path);

  final String path;
  PdfDocument? _doc;

  /// false finché il file non si è aperto (es. PDF non ancora scaricato).
  bool get loaded => _doc != null;
  Future<void>? _opening;
  bool _disposed = false;

  final LinkedHashMap<String, ui.Image> _images = LinkedHashMap();
  final Set<String> _pending = {};
  static const int _maxImages = 40;
  static const int _maxPixels = 40000000;

  static const List<int> _buckets = [500, 900, 1400, 2000, 2800, 3600];

  static int bucketFor(double px) {
    for (final b in _buckets) {
      if (px <= b) return b;
    }
    return _buckets.last;
  }

  Future<void> open() {
    return _opening ??= () async {
      _doc = await openPdfFile(path);
    }();
  }

  /// Restituisce l'immagine migliore disponibile per la pagina.
  ui.Image? best(int index, int wantWidth) {
    final exact = _images['$index@$wantWidth'];
    if (exact != null) return exact;
    ui.Image? any;
    for (final e in _images.entries) {
      if (e.key.startsWith('$index@')) {
        if (any == null || e.value.width > any.width) any = e.value;
      }
    }
    return any;
  }

  bool has(int index, int width) => _images.containsKey('$index@$width');

  /// Chiede di preparare la pagina alla larghezza indicata (in pixel).
  void request(int index, int width) {
    final key = '$index@$width';
    if (_images.containsKey(key) || _pending.contains(key)) {
      if (_images.containsKey(key)) {
        // Aggiorna l'ordine LRU.
        final img = _images.remove(key)!;
        _images[key] = img;
      }
      return;
    }
    _pending.add(key);
    // Coda: si disegnano prima le pagine chieste per ultime (quelle che stai
    // guardando) e al massimo 2 alla volta; scorrendo veloce in un libro
    // grande le pagine già superate non vengono più disegnate (meno batteria).
    _queue.add((index, width, key));
    while (_queue.length > 12) {
      final old = _queue.removeAt(0);
      _pending.remove(old.$3);
    }
    _pump();
  }

  final List<(int, int, String)> _queue = [];
  int _running = 0;

  void _pump() {
    while (_running < 2 && _queue.isNotEmpty && !_disposed) {
      final job = _queue.removeLast();
      _running++;
      _render(job.$1, job.$2, job.$3).whenComplete(() {
        _running--;
        _pump();
      });
    }
  }

  Future<void> _render(int index, int width, String key) async {
    try {
      await open();
      final doc = _doc;
      if (doc == null || _disposed) return;
      if (index < 0 || index >= doc.pages.length) return;
      final page = doc.pages[index];
      final height = (width * page.height / page.width).round();
      final pdfImg = await page.render(
        width: width,
        height: height,
        fullWidth: width.toDouble(),
        fullHeight: height.toDouble(),
        backgroundColor: Colors.white,
      );
      if (pdfImg == null) return;
      final img = await pdfImg.createImage();
      pdfImg.dispose();
      if (_disposed) {
        img.dispose();
        return;
      }
      _images[key] = img;
      // Elimina le risoluzioni più basse della stessa pagina se ora c'è quella giusta.
      _evict();
      notifyListeners();
    } catch (e) {
      debugPrint('Errore rendering pagina $index: $e');
    } finally {
      _pending.remove(key);
    }
  }

  void _evict() {
    int total() => _images.values.fold(0, (a, i) => a + i.width * i.height);
    while (_images.length > 1 &&
        (_images.length > _maxImages || total() > _maxPixels)) {
      final k = _images.keys.first;
      _images.remove(k)?.dispose();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
    _doc?.dispose();
    super.dispose();
  }
}
