// Folio + videochiamata (Meet, Zoom, Teams…) sul PC Windows: finestre
// affiancate, Folio sempre in primo piano, slide catturate nel quaderno.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import 'io.dart';

class CallWindow {
  final int id;
  final String title;
  final bool minimized;
  const CallWindow(this.id, this.title, this.minimized);

  /// App di videochiamata riconosciuta dal titolo.
  String? get app {
    final t = title.toLowerCase();
    if (t.contains('meet')) return 'Google Meet';
    if (t.contains('zoom')) return 'Zoom';
    if (t.contains('teams')) return 'Microsoft Teams';
    if (t.contains('webex')) return 'Webex';
    if (t.contains('skype')) return 'Skype';
    if (t.contains('jitsi')) return 'Jitsi';
    if (t.contains('discord')) return 'Discord';
    if (t.contains('whereby')) return 'Whereby';
    if (t.contains('gotomeeting') || t.contains('goto meeting')) return 'GoTo Meeting';
    return null;
  }
}

class CallSide {
  static const _ch = MethodChannel('folio/windows');
  static bool get available => !kIsWeb && Platform.isWindows;

  static Future<List<CallWindow>> list() async {
    final r = await _ch.invokeMethod<List<dynamic>>('list') ?? const [];
    final out = [
      for (final m in r.cast<Map<dynamic, dynamic>>())
        CallWindow((m['id'] as num).toInt(), (m['title'] ?? '').toString(), m['min'] == true),
    ];
    // prima le videochiamate
    out.sort((a, b) => (a.app == null ? 1 : 0).compareTo(b.app == null ? 1 : 0));
    return out;
  }

  static Future<bool> tile(int id, {double share = 0.6}) async => await _ch.invokeMethod<bool>('tile', {'id': id, 'share': share}) ?? false;

  /// F11: schermo intero (premi di nuovo per tornare alla finestra).
  static Future<void> fullscreen() => _ch.invokeMethod('fullscreen');

  static Future<void> topmost(bool on) => _ch.invokeMethod('topmost', {'on': on});

  /// Immagine della finestra della chiamata (anche se coperta da Folio).
  static Future<img.Image?> grab(int id) async {
    final b = await _ch.invokeMethod<Uint8List>('capture', {'id': id});
    if (b == null || b.isEmpty) return null;
    return img.decodeBmp(b);
  }

  /// Impronta piccola in grigi per capire se la slide è cambiata.
  static List<int> fingerprint(img.Image im) {
    final s = img.copyResize(im, width: 48, height: 27, interpolation: img.Interpolation.average);
    return [for (final p in s) p.luminance.toInt()];
  }

  /// Differenza media (0–255) tra due impronte.
  static double diff(List<int> a, List<int> b) {
    if (a.length != b.length || a.isEmpty) return 255;
    var s = 0;
    for (var i = 0; i < a.length; i++) {
      s += (a[i] - b[i]).abs();
    }
    return s / a.length;
  }

  /// Chiede quale finestra è la videochiamata.
  static Future<CallWindow?> pick(BuildContext context) async {
    List<CallWindow> wins;
    try {
      wins = await list();
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Non riesco a vedere le finestre: $e')));
      return null;
    }
    if (!context.mounted) return null;
    if (wins.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Apri prima la videochiamata (Meet nel browser, Zoom, Teams…)')));
      return null;
    }
    return showDialog<CallWindow>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Quale finestra è la lezione?'),
        content: SizedBox(
          width: 460,
          child: ListView(shrinkWrap: true, children: [
            for (final w in wins)
              ListTile(
                leading: Icon(w.app != null ? Icons.video_call_rounded : Icons.web_asset_rounded,
                    color: w.app != null ? Colors.green.shade700 : null),
                title: Text(w.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text([if (w.app != null) w.app!, if (w.minimized) 'ridotta a icona'].join(' · ')),
                onTap: () => Navigator.pop(ctx, w),
              ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla'))],
      ),
    );
  }
}

/// Guarda la finestra della chiamata e segnala quando compare una slide nuova
/// (cambia molto e poi resta ferma per un po': il video delle persone no).
class SlideWatcher {
  final int win;
  final Future<void> Function(img.Image) onNewSlide;
  SlideWatcher(this.win, this.onNewSlide);

  Timer? _t;
  List<int>? _last, _pending;
  img.Image? _pendingImg;
  bool _busy = false;

  /// Soglia: differenza media oltre cui è "un'altra slide".
  static const changed = 14.0;
  static const stable = 5.0;

  void start({List<int>? current}) {
    _last = current;
    _t?.cancel();
    _t = Timer.periodic(const Duration(seconds: 3), (_) => _tick());
  }

  void stop() {
    _t?.cancel();
    _t = null;
  }

  bool get running => _t != null;

  /// Aggiorna il riferimento dopo una cattura a mano.
  void seen(List<int> fp) {
    _last = fp;
    _pending = null;
  }

  Future<void> _tick() async {
    if (_busy) return;
    _busy = true;
    try {
      final im = await CallSide.grab(win);
      if (im == null) return;
      final fp = CallSide.fingerprint(im);
      if (_last == null) {
        _last = fp;
        return;
      }
      if (_pending != null) {
        // era cambiata: se adesso è ferma, è una slide nuova
        if (CallSide.diff(fp, _pending!) <= stable) {
          _last = fp;
          _pending = null;
          await onNewSlide(_pendingImg!);
          _pendingImg = null;
        } else {
          _pending = fp;
          _pendingImg = im;
        }
        return;
      }
      if (CallSide.diff(fp, _last!) >= changed) {
        _pending = fp;
        _pendingImg = im;
      }
    } catch (_) {
      // finestra chiusa o ridotta: riprovo al giro dopo
    } finally {
      _busy = false;
    }
  }
}
