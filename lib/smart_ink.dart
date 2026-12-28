import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'paths.dart';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';

import 'ai.dart';
import 'ink_renderer.dart';
import 'media_cache.dart';
import 'models.dart';
import 'page_canvas.dart';
import 'search_index.dart';
import 'office_extras.dart' show WinNative;
import 'more_features.dart' show Biometric;
import 'storage.dart';
import 'web_ink.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// Manca la chiave Gemini gratuita.
class NeedsGeminiKey implements Exception {
  @override
  String toString() =>
      'Per questa funzione serve la chiave Gemini gratuita: aprila dal pulsante AI (✦) in alto.';
}

/// Accesso rapido a Gemini con la chiave salvata nelle impostazioni.
class AiQuick {
  static Future<GeminiClient> client() async {
    final st = await Storage.instance.loadSettings();
    final key = (st['geminiKey'] as String?)?.trim() ?? '';
    final model = (st['geminiModel'] as String?) ?? '';
    if (key.isEmpty || model.isEmpty) throw NeedsGeminiKey();
    return GeminiClient(key, model);
  }

  static Future<String> ask(String system, String prompt,
      {Uint8List? png, Uint8List? audio, String audioMime = 'audio/mp4', bool search = false}) async {
    final g = await client();
    final out = await g.generate(system: system, search: search, history: [
      {
        'role': 'user',
        'parts': [
          {'text': prompt},
          if (png != null)
            {
              'inline_data': {'mime_type': 'image/png', 'data': base64Encode(png)}
            },
          if (audio != null)
            {
              'inline_data': {'mime_type': audioMime, 'data': base64Encode(audio)}
            },
        ]
      }
    ]);
    return out.trim();
  }
}

class SmartInk {
  /// Immagine di una zona della pagina (solo i tratti indicati, se dati).
  static Future<Uint8List?> renderRegion(PageModel p, MediaCache media, Rect r,
      {Set<String>? onlyStrokes, double maxPx = 1100, double pad = 14}) async {
    final rr = r.inflate(pad).intersect(Rect.fromLTWH(0, 0, p.w, p.h));
    if (rr.width < 2 || rr.height < 2) return null;
    final scale = (maxPx / math.max(rr.width, rr.height)).clamp(1.0, 6.0);
    final w = (rr.width * scale).round(), h = (rr.height * scale).round();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = Colors.white);
    c.scale(scale);
    c.translate(-rr.left, -rr.top);
    if (onlyStrokes != null) {
      for (final s in p.strokes) {
        if (onlyStrokes.contains(s.id)) InkRenderer.paintStroke(c, s);
      }
    } else {
      PagePainter.paintPage(c, Size(p.w, p.h), p, media, 1400);
    }
    final img = await rec.endRecording().toImage(w, h);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bytes?.buffer.asUint8List();
  }

  /// Converte la scrittura a mano in testo: sul telefono con il riconoscimento
  /// offline di Google, altrimenti con Gemini gratuito.
  static Future<String> readHandwriting(List<Stroke> strokes, PageModel p, MediaCache media) async {
    if (kIsWeb) {
      final t = await WebInk.handwriting(strokes);
      if (t.trim().isNotEmpty) return t.trim();
    }
    if (Platform.isAndroid) {
      final r = await SearchIndex.recognizer();
      if (r != null) {
        try {
          final t = await SearchIndex.handwriting(strokes, r);
          if (t.trim().isNotEmpty) return t.trim();
        } finally {
          r.close();
        }
      }
    }
    if (WinNative.available) {
      try {
        final t = await WinNative.ink(strokes);
        if (t.trim().isNotEmpty) return t.trim();
      } catch (_) {}
    }
    final b = boundsOf(strokes);
    final png = await renderRegion(p, media, b, onlyStrokes: strokes.map((s) => s.id).toSet());
    if (png == null) return '';
    return AiQuick.ask(
        'Trascrivi fedelmente la scrittura a mano. Rispondi solo con il testo, mantenendo gli a capo.',
        'Trascrivi:',
        png: png);
  }

  static Rect boundsOf(List<Stroke> strokes) {
    Rect? r;
    for (final s in strokes) {
      final b = s.bounds();
      final sr = Rect.fromLTRB(b[0], b[1], b[2], b[3]);
      r = r == null ? sr : r.expandToInclude(sr);
    }
    return r ?? Rect.zero;
  }

  static double pathLength(Stroke s) {
    var len = 0.0;
    for (var i = 1; i < s.length; i++) {
      len += (Offset(s.x(i), s.y(i)) - Offset(s.x(i - 1), s.y(i - 1))).distance;
    }
    return len;
  }

  /// Scarabocchio a zig-zag (gesto "scarabocchia per cancellare").
  static bool isScribble(Stroke s) {
    if (s.length < 12) return false;
    final b = s.bounds();
    final w = b[2] - b[0], h = b[3] - b[1];
    final diag = math.sqrt(w * w + h * h);
    if (diag < 10) return false;
    if (pathLength(s) < diag * 3.2) return false;
    final horizontal = w >= h;
    final extent = horizontal ? w : h;
    final minRun = math.max(3.0, extent * 0.25);
    var reversals = 0;
    var dir = 0;
    var anchor = horizontal ? s.x(0) : s.y(0);
    var extreme = anchor;
    for (var i = 1; i < s.length; i++) {
      final v = horizontal ? s.x(i) : s.y(i);
      if (dir >= 0) {
        if (v > extreme) extreme = v;
        if (extreme - v > minRun) {
          if (dir == 1) reversals++;
          dir = -1;
          extreme = v;
        } else if (dir == 0 && v - anchor > minRun) {
          dir = 1;
          extreme = v;
        }
      }
      if (dir <= 0) {
        if (v < extreme) extreme = v;
        if (v - extreme > minRun) {
          if (dir == -1) reversals++;
          dir = 1;
          extreme = v;
        } else if (dir == 0 && anchor - v > minRun) {
          dir = -1;
          extreme = v;
        }
      }
    }
    return reversals >= 4;
  }

  /// Tratto chiuso (gesto "cerchia per selezionare").
  static bool isClosedLoop(List<Offset> pts) {
    if (pts.length < 10) return false;
    var len = 0.0;
    for (var i = 1; i < pts.length; i++) {
      len += (pts[i] - pts[i - 1]).distance;
    }
    if (len < 60) return false;
    return (pts.first - pts.last).distance < len * 0.18;
  }

  static bool inPoly(Offset p, List<Offset> poly) {
    var inside = false;
    for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      final a = poly[i], b = poly[j];
      if ((a.dy > p.dy) != (b.dy > p.dy) &&
          p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx) {
        inside = !inside;
      }
    }
    return inside;
  }

  /// Markdown semplice (titoli, elenchi, grassetto) → documento Word.
  static List<Map<String, dynamic>> markdownToQuill(String md) {
    final ops = <Map<String, dynamic>>[];
    void inline(String line) {
      final parts = line.split('**');
      for (var i = 0; i < parts.length; i++) {
        if (parts[i].isEmpty) continue;
        ops.add({
          'insert': parts[i],
          if (i.isOdd) 'attributes': {'bold': true}
        });
      }
    }

    for (var raw in md.split('\n')) {
      var line = raw.trimRight();
      Map<String, dynamic>? attrs;
      final h = RegExp(r'^(#{1,3})\s+').firstMatch(line);
      if (h != null) {
        attrs = {'header': h.group(1)!.length};
        line = line.substring(h.end);
      } else if (RegExp(r'^\s*[-*•]\s+').hasMatch(line)) {
        attrs = {'list': 'bullet'};
        line = line.replaceFirst(RegExp(r'^\s*[-*•]\s+'), '');
      } else if (RegExp(r'^\s*\d+[.)]\s+').hasMatch(line)) {
        attrs = {'list': 'ordered'};
        line = line.replaceFirst(RegExp(r'^\s*\d+[.)]\s+'), '');
      }
      inline(line);
      ops.add({'insert': '\n', if (attrs != null) 'attributes': attrs});
    }
    if (ops.isEmpty) ops.add({'insert': '\n'});
    return ops;
  }

  /// Markdown → testo semplice per le pagine a mano.
  static String markdownToPlain(String md) => md
      .split('\n')
      .map((l) {
        final h = RegExp(r'^(#{1,3})\s+').firstMatch(l);
        if (h != null) return l.substring(h.end).toUpperCase();
        return l.replaceFirst(RegExp(r'^\s*[-*]\s+'), '•  ');
      })
      .join('\n')
      .replaceAll('**', '');
}

/// Mostra un risultato modificabile con azioni. Restituisce (azione, testo).
Future<(String, String)?> showTextResult(BuildContext context,
    {required String title, required String text, required Map<String, String> actions, String? note}) {
  final c = TextEditingController(text: text);
  return showDialog<(String, String)>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (note != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(note, style: Theme.of(ctx).textTheme.bodySmall),
              ),
            Flexible(
              child: TextField(
                controller: c,
                maxLines: null,
                minLines: 4,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: c.text));
            ScaffoldMessenger.maybeOf(context)
                ?.showSnackBar(const SnackBar(content: Text('Copiato')));
          },
          child: const Text('Copia'),
        ),
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
        for (final e in actions.entries)
          FilledButton(onPressed: () => Navigator.pop(ctx, (e.key, c.text)), child: Text(e.value)),
      ],
    ),
  );
}

/// Finestrina di attesa per le operazioni con l'AI; gli errori diventano un avviso.
Future<T?> withProgress<T>(BuildContext context, String label, Future<T> Function() job) async {
  final nav = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.maybeOf(context);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      content: Row(children: [
        const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3)),
        const SizedBox(width: 18),
        Expanded(child: Text(label)),
      ]),
    ),
  );
  try {
    final r = await job();
    nav.pop();
    return r;
  } catch (e) {
    nav.pop();
    messenger?.showSnackBar(SnackBar(content: Text('$e')));
    return null;
  }
}

// -----------------------------------------------------------------------------
// PIN dei quaderni

class NotebookLock {
  static String hash(String id, String pin) =>
      sha256.convert(utf8.encode('app-studio:$id:$pin')).toString();

  static Future<String?> askPin(BuildContext context, {required String title, String? hint}) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hint != null) Text(hint, style: Theme.of(ctx).textTheme.bodySmall),
            TextField(
              controller: c,
              autofocus: true,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 8,
              decoration: const InputDecoration(labelText: 'PIN (4–8 cifre)'),
              onSubmitted: (v) => Navigator.pop(ctx, v),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
  }

  /// Chiede il PIN e verifica che sia giusto.
  static Future<bool> unlock(BuildContext context, Notebook nb) async {
    if (!nb.isLocked) return true;
    if (await Biometric.unlock('Sblocca "${nb.title}"')) return true;
    if (!context.mounted) return false;
    for (var i = 0; i < 3; i++) {
      final pin = await askPin(context,
          title: 'Quaderno protetto', hint: i == 0 ? '"${nb.title}"' : 'PIN errato, riprova.');
      if (pin == null) return false;
      if (hash(nb.id, pin) == nb.lock) return true;
    }
    return false;
  }

  /// Imposta, cambia o rimuove il PIN. Restituisce true se è cambiato.
  static Future<bool> configure(BuildContext context, Notebook nb) async {
    if (nb.isLocked) {
      if (!await unlock(context, nb)) return false;
      if (!context.mounted) return false;
      final v = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Protezione con PIN'),
          children: [
            SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, 'change'),
                child: const Padding(padding: EdgeInsets.all(8), child: Text('Cambia PIN'))),
            SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, 'remove'),
                child: const Padding(padding: EdgeInsets.all(8), child: Text('Rimuovi la protezione'))),
          ],
        ),
      );
      if (v == null) return false;
      if (v == 'remove') {
        nb.lock = '';
        return true;
      }
    }
    if (!context.mounted) return false;
    final a = await askPin(context,
        title: 'Nuovo PIN',
        hint: 'Serve per aprire il quaderno. Se lo dimentichi non si può recuperare.');
    if (a == null) return false;
    if (a.length < 4 || int.tryParse(a) == null) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('Il PIN deve avere da 4 a 8 cifre')));
      }
      return false;
    }
    if (!context.mounted) return false;
    final b = await askPin(context, title: 'Ripeti il PIN');
    if (b != a) {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('I due PIN non coincidono')));
      }
      return false;
    }
    nb.lock = hash(nb.id, a);
    return true;
  }
}

// -----------------------------------------------------------------------------
// Gesti con un dito che vincono subito (righello, video da spostare)

class EagerScaleRecognizer extends ScaleGestureRecognizer {
  EagerScaleRecognizer({super.supportedDevices});

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

// -----------------------------------------------------------------------------
// Nastro adesivo (washi tape)

const List<int> tapeColors = [
  0xFFF4B6C2, // rosa
  0xFFA8D8EA, // azzurro
  0xFFB5E5B9, // menta
  0xFFFFE08A, // giallo
  0xFFCDB4F0, // lilla
  0xFF9AA5B8, // grigio
];
const List<String> tapePatterns = ['plain', 'stripes', 'dots', 'grid'];
const Map<String, String> tapePatternNames = {
  'plain': 'Tinta unita',
  'stripes': 'Righe',
  'dots': 'Pois',
  'grid': 'Quadretti',
};

void paintTape(Canvas c, PageItem it) {
  final a = Offset(it.x, it.y), b = Offset(it.x + it.w, it.y + it.h);
  final len = (b - a).distance;
  if (len < 1) return;
  final th = it.fontSize;
  final hidden = it.duration == 1;
  c.save();
  c.translate(a.dx, a.dy);
  c.rotate((b - a).direction);
  // bordi frastagliati come il nastro strappato
  final path = Path()..moveTo(0, -th / 2);
  path.lineTo(len, -th / 2);
  const teeth = 5;
  for (var i = 1; i <= teeth; i++) {
    path.lineTo(len + (i.isOdd ? -2.5 : 0), -th / 2 + th * i / teeth);
  }
  path.lineTo(0, th / 2);
  for (var i = 1; i <= teeth; i++) {
    path.lineTo(i.isOdd ? 2.5 : 0, th / 2 - th * i / teeth);
  }
  path.close();
  final col = Color(it.color);
  c.drawPath(path, Paint()..color = col.withOpacity(hidden ? 0.97 : 0.18));
  if (hidden) {
    c.save();
    c.clipPath(path);
    final p = Paint()
      ..color = Colors.white.withOpacity(0.45)
      ..strokeWidth = math.max(1.0, th * 0.08);
    switch (it.text) {
      case 'stripes':
        for (var x = -th; x < len + th; x += th * 0.45) {
          c.drawLine(Offset(x, th / 2), Offset(x + th, -th / 2), p);
        }
        break;
      case 'dots':
        for (var x = th * 0.3; x < len; x += th * 0.5) {
          for (var y = -th * 0.25; y <= th * 0.26; y += th * 0.5) {
            c.drawCircle(Offset(x + (y > 0 ? th * 0.25 : 0), y), th * 0.08, p);
          }
        }
        break;
      case 'grid':
        for (var x = 0.0; x < len; x += th * 0.33) {
          c.drawLine(Offset(x, -th / 2), Offset(x, th / 2), p);
        }
        for (var y = -th / 2; y <= th / 2; y += th * 0.33) {
          c.drawLine(Offset(0, y), Offset(len, y), p);
        }
        break;
    }
    c.restore();
  } else {
    c.drawPath(
        path,
        Paint()
          ..color = col.withOpacity(0.8)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8);
  }
  c.restore();
}

// -----------------------------------------------------------------------------
// Righello

class RulerPos {
  const RulerPos(this.center, this.angle);

  /// Centro in coordinate dello schermo (globali) e angolo in radianti.
  final Offset center;
  final double angle;

  static const double length = 640;
  static const double thickness = 76;

  Offset get dir => Offset(math.cos(angle), math.sin(angle));
  Offset get normal => Offset(-math.sin(angle), math.cos(angle));

  /// Bordo vicino al punto (-1 sopra, 1 sotto), se la penna parte lì vicino.
  int? edgeNear(Offset g, {double tolerance = 30}) {
    final rel = g - center;
    final along = rel.dx * dir.dx + rel.dy * dir.dy;
    if (along.abs() > length / 2 + 20) return null;
    final across = rel.dx * normal.dx + rel.dy * normal.dy;
    for (final e in [-1, 1]) {
      if ((across - e * thickness / 2).abs() < tolerance) return e;
    }
    return null;
  }

  /// Proietta il punto sul bordo scelto.
  Offset project(Offset g, int edge) {
    final rel = g - center;
    final along = rel.dx * dir.dx + rel.dy * dir.dy;
    return center + dir * along + normal * (edge * thickness / 2);
  }

  int get degrees {
    var d = (angle * 180 / math.pi) % 180;
    if (d < 0) d += 180;
    return d.round() % 180;
  }
}

class RulerPainter extends CustomPainter {
  RulerPainter(this.degrees, this.dark);
  final int degrees;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10));
    canvas.drawRRect(r, Paint()..color = (dark ? const Color(0xFF2A2F39) : const Color(0xFFF7F1E3)).withOpacity(0.9));
    canvas.drawRRect(
        r,
        Paint()
          ..color = const Color(0xFFB08D57)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2);
    final tick = Paint()
      ..color = dark ? Colors.white70 : const Color(0xFF1B2A4A)
      ..strokeWidth = 1;
    for (var i = 0; i * 6.0 < size.width - 8; i++) {
      final x = 8 + i * 6.0;
      final l = i % 10 == 0 ? 16.0 : (i % 5 == 0 ? 11.0 : 6.0);
      canvas.drawLine(Offset(x, 0), Offset(x, l), tick);
      canvas.drawLine(Offset(x, size.height), Offset(x, size.height - l), tick);
    }
    final tp = TextPainter(
      text: TextSpan(
          text: '$degrees°',
          style: TextStyle(
              fontSize: 17, fontWeight: FontWeight.w700, color: dark ? Colors.white : const Color(0xFF1B2A4A))),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2));
  }

  @override
  bool shouldRepaint(covariant RulerPainter old) => old.degrees != degrees || old.dark != dark;
}


/// Scanner di documenti di Google (bordi, raddrizzamento, filtri). Solo Android.
/// Restituisce il percorso del PDF creato.
Future<String?> scanDocumentPdf() async {
  if (!Platform.isAndroid) return null;
  final scanner = DocumentScanner(
    options: DocumentScannerOptions(
      documentFormat: DocumentFormat.pdf,
      mode: ScannerMode.full,
      pageLimit: 60,
      isGalleryImport: true,
    ),
  );
  try {
    final res = await scanner.scanDocument();
    final uri = res.pdf?.uri;
    if (uri == null) return null;
    return uri.startsWith('file:') ? Uri.parse(uri).toFilePath() : uri;
  } catch (_) {
    return null;
  } finally {
    scanner.close();
  }
}

// -----------------------------------------------------------------------------
// Sensazione di carta: grana del foglio, vibrazione leggera e fruscio della penna

class PaperFeel {
  static bool texture = false;
  static bool haptics = false;
  static bool sound = false;

  /// Durante la registrazione di una nota vocale il fruscio resta spento.
  static bool muted = false;

  static ui.Image? _grain;
  static AudioPlayer? _player;
  static bool _soundReady = false;
  static int _lastVol = 0;
  static double _hapticDist = 0;

  static Future<void> ensureGrain() async {
    if (_grain != null) return;
    const n = 256;
    final rnd = math.Random(11);
    final v = List<double>.generate(n * n, (_) => rnd.nextDouble());
    // grana morbida: media con i vicini, più qualche fibra
    final px = Uint8List(n * n * 4);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        double s = 0;
        for (final d in const [(0, 0), (1, 0), (0, 1), (-1, 0), (0, -1)]) {
          s += v[((y + d.$2) % n) * n + (x + d.$1) % n];
        }
        s /= 5;
        var g = 255 - (math.pow(s, 2.2) * 30).round();
        if (rnd.nextDouble() < 0.0015) g -= 18;
        g = g.clamp(205, 255);
        final i = (y * n + x) * 4;
        px[i] = g;
        px[i + 1] = g;
        px[i + 2] = (g - 2).clamp(0, 255);
        px[i + 3] = 255;
      }
    }
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, n, n, ui.PixelFormat.rgba8888, c.complete);
    _grain = await c.future;
  }

  static void paintGrain(Canvas c, Rect r) {
    final g = _grain;
    if (!texture || g == null) return;
    c.drawRect(
        r,
        Paint()
          ..shader = ImageShader(g, TileMode.repeated, TileMode.repeated,
              Matrix4.diagonal3Values(0.55, 0.55, 1).storage)
          ..blendMode = BlendMode.multiply);
  }

  static Future<void> ensureSound() async {
    if (_player != null) return;
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/paper_noise_v1.wav');
      if (!await f.exists()) await f.writeAsBytes(_noiseWav());
      final p = AudioPlayer();
      await p.setAudioContext(AudioContextConfig(
        focus: AudioContextConfigFocus.mixWithOthers,
        respectSilence: true,
      ).build());
      await p.setReleaseMode(ReleaseMode.loop);
      await p.setVolume(0);
      await p.setSource(DeviceFileSource(f.path));
      _player = p;
      _soundReady = true;
    } catch (_) {
      _soundReady = false;
    }
  }

  static void strokeStart() {
    _hapticDist = 0;
    if (!sound || muted || !_soundReady) return;
    _lastVol = 0;
    _player!.setVolume(0);
    _player!.resume();
  }

  /// Distanza (pixel dello schermo) e velocità (pixel/ms) dell'ultimo tratto.
  static void strokeMove(double dist, double speed) {
    if (haptics) {
      _hapticDist += dist;
      if (_hapticDist > 16) {
        _hapticDist = 0;
        HapticFeedback.selectionClick();
      }
    }
    if (!sound || muted || !_soundReady) return;
    final vol = ((speed / 1.6).clamp(0.0, 1.0) * 10).round(); // 0..10
    if (vol != _lastVol) {
      _lastVol = vol;
      _player!.setVolume(vol * 0.055);
    }
  }

  static void strokeEnd() {
    if (_soundReady) _player!.pause();
  }

  /// Fruscio di matita su carta: rumore filtrato, generato al volo.
  static Uint8List _noiseWav() {
    const sr = 22050, n = sr * 2;
    final rnd = math.Random(3);
    final b = ByteData(44 + n * 2);
    void str(int o, String s) {
      for (var i = 0; i < s.length; i++) {
        b.setUint8(o + i, s.codeUnitAt(i));
      }
    }

    str(0, 'RIFF');
    b.setUint32(4, 36 + n * 2, Endian.little);
    str(8, 'WAVE');
    str(12, 'fmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little);
    b.setUint16(22, 1, Endian.little);
    b.setUint32(24, sr, Endian.little);
    b.setUint32(28, sr * 2, Endian.little);
    b.setUint16(32, 2, Endian.little);
    b.setUint16(34, 16, Endian.little);
    str(36, 'data');
    b.setUint32(40, n * 2, Endian.little);
    double lp = 0, hpIn = 0, hpOut = 0, env = 0.7;
    for (var i = 0; i < n; i++) {
      final w = rnd.nextDouble() * 2 - 1;
      lp += 0.45 * (w - lp);
      final hp = 0.9 * (hpOut + lp - hpIn);
      hpIn = lp;
      hpOut = hp;
      if (i % 220 == 0) env = 0.55 + 0.45 * rnd.nextDouble();
      // dissolvenza ai bordi per un giro continuo senza scatti
      final edge = math.min(1.0, math.min(i, n - i) / 600);
      final s = (hp * env * edge * 0.55 * 32767).round().clamp(-32768, 32767);
      b.setInt16(44 + i * 2, s, Endian.little);
    }
    return b.buffer.asUint8List();
  }
}

/// Contenuto dei menu dal basso: rispetta i bordi dello schermo e scorre
/// se le voci non ci stanno.
class ScrollSheet extends StatelessWidget {
  const ScrollSheet({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 8),
          child: child,
        ),
      );
}
