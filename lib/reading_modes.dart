import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'prefs.dart' show AppPrefs;
import 'smart_ink.dart' show EagerScaleRecognizer;
import 'storage.dart';

// =============================================================================
// Lettura rilassante: colori della carta che stancano meno gli occhi, anche
// sulle pagine dei PDF (filtro applicato a tutto il foglio), con intensità.

class ReadingMode {
  const ReadingMode(this.id, this.name, this.desc, this.matrix, this.swatch, {this.dark = false});
  final String id, name, desc;
  final List<double> matrix;
  final Color swatch;
  final bool dark;

  static const identity = <double>[1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0];

  // Il bianco della carta diventa il colore indicato, il nero resta quasi nero.
  static List<double> _tint(double r, double g, double b) => [
        r / 255, 0, 0, 0, 0, //
        0, g / 255, 0, 0, 0,
        0, 0, b / 255, 0, 0,
        0, 0, 0, 1, 0,
      ];

  // Seppia vera: prima scala di grigi (luminanza), poi tinta calda; così le
  // righe chiare restano visibili e non si "brucia" il bianco.
  static List<double> _sepia() => _lumaTint(240, 224, 190);

  static List<double> _lumaTint(double r, double g, double b) => [
        0.299 * r / 255, 0.587 * r / 255, 0.114 * r / 255, 0, 0, //
        0.299 * g / 255, 0.587 * g / 255, 0.114 * g / 255, 0, 0,
        0.299 * b / 255, 0.587 * b / 255, 0.114 * b / 255, 0, 0,
        0, 0, 0, 1, 0,
      ];

  // Notte: inverte la luminosità (bianco → scuro) mantenendo i colori riconoscibili.
  static List<double> _night(double r, double g, double b, {List<double> base = const [26, 28, 32]}) {
    // inversione + rotazione di 180° della tinta ≈ luminosità invertita
    const inv = <double>[
      0.333, -0.667, -0.667, 0, 255, //
      -0.667, 0.333, -0.667, 0, 255,
      -0.667, -0.667, 0.333, 0, 255,
      0, 0, 0, 1, 0,
    ];
    final tint = [r, g, b, 1.0];
    final out = <double>[];
    for (var row = 0; row < 4; row++) {
      // il fondo non è nero pieno ma un grigio/marrone scuro (più riposante)
      final bs = row < 3 ? base[row] : 0.0;
      final k = row < 3 ? 1 - bs / 255 : 1.0;
      for (var col = 0; col < 5; col++) {
        final v = inv[row * 5 + col] * tint[row] * k;
        out.add(col == 4 && row < 3 ? v + bs : v);
      }
    }
    return out;
  }

  static final all = <ReadingMode>[
    const ReadingMode('none', 'Carta bianca', 'Colori originali', identity, Colors.white),
    ReadingMode('sepia', 'Seppia', 'Toni caldi da libro antico', _sepia(), const Color(0xFFE9D9B8)),
    ReadingMode('cream', 'Crema caldo', 'Bianco attenuato, rilassante', _tint(252, 243, 222), const Color(0xFFFCF3DE)),
    ReadingMode('sage', 'Verde salvia', 'Riposante per le letture lunghe', _tint(226, 237, 222), const Color(0xFFE2EDDE)),
    ReadingMode('grey', 'Grigio carta', 'Meno contrasto, meno abbagliamento', _tint(232, 232, 228), const Color(0xFFE8E8E4)),
    ReadingMode('night', 'Notte scura', 'Fondo scuro, testo chiaro', _night(0.92, 0.92, 0.95), const Color(0xFF26282E), dark: true),
    ReadingMode('amber', 'Notte calda', 'Fondo scuro con filtro ambra: meno luce blu prima di dormire', _night(1.0, 0.8, 0.52, base: const [34, 26, 16]),
        const Color(0xFF2E2418),
        dark: true),
  ];

  static ReadingMode byId(String id) => all.firstWhere((m) => m.id == id, orElse: () => all.first);

  /// Matrice finale, mescolata con l'originale secondo l'intensità (0–1).
  static List<double> blend(ReadingMode m, double k) => [for (var i = 0; i < 20; i++) identity[i] + (m.matrix[i] - identity[i]) * k];

  // impostazioni salvate
  static final ValueNotifier<(String, double)> current = ValueNotifier(('none', 1.0));
  static Future<void> load() async {
    final st = await Storage.instance.loadSettings();
    current.value = ('${st['readMode'] ?? 'none'}', ((st['readAmount'] as num?) ?? 1.0).toDouble());
    _autoTimer();
  }

  static Future<void> save(String id, double k) async {
    current.value = (id, k);
    await Storage.instance.saveSettings({'readMode': id, 'readAmount': k});
  }

  /// Avvolge le pagine del quaderno col filtro scelto.
  static Widget wrap(Widget child) => ValueListenableBuilder<(String, double)>(
        valueListenable: current,
        child: child,
        builder: (_, v, c) {
          final id = _effective(v.$1);
          if (id == 'none') return c!;
          return ColorFiltered(colorFilter: ColorFilter.matrix(blend(byId(id), v.$2)), child: c);
        },
      );

  // "Automatico": di giorno crema, di sera notte calda (idea 99)
  static String _effective(String id) {
    if (id != 'auto') return id;
    final h = DateTime.now().hour;
    if (h >= 21 || h < 7) return 'amber';
    if (h >= 18) return 'cream';
    return 'none';
  }

  static bool _timer = false;
  static void _autoTimer() {
    if (_timer) return;
    _timer = true;
    // ricalcola ogni 10 minuti per il passaggio giorno/sera
    Stream<void>.periodic(const Duration(minutes: 10)).listen((_) {
      if (current.value.$1 == 'auto') {
        current.value = (current.value.$1, current.value.$2);
        AppPrefs.version.value++;
      }
    });
  }

  static Future<void> sheet(BuildContext context) async {
    var id = current.value.$1, k = current.value.$2;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const ListTile(
                  title: Text('Colori di lettura', style: TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text('Valgono per tutte le pagine, anche dei PDF e dei libri')),
              for (final m in [...all, const ReadingMode('auto', 'Automatico', 'Di giorno normale, la sera crema, di notte notte calda', identity, Color(0xFF8899AA))])
                RadioListTile<String>(
                  value: m.id,
                  groupValue: id,
                  secondary: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: m.swatch,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.black26),
                    ),
                    child: Center(
                        child: Text('Aa',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: m.dark ? const Color(0xFFE8DCC8) : const Color(0xFF2A2A2A)))),
                  ),
                  title: Text(m.name),
                  subtitle: Text(m.desc),
                  onChanged: (v) {
                    setS(() => id = v!);
                    save(id, k);
                  },
                ),
              if (id != 'none')
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Row(children: [
                    const Text('Intensità'),
                    Expanded(
                      child: Slider(
                        value: k,
                        min: 0.3,
                        max: 1,
                        onChanged: (v) {
                          setS(() => k = v);
                          current.value = (id, k);
                        },
                        onChangeEnd: (v) => save(id, v),
                      ),
                    ),
                    Text('${(k * 100).round()}%'),
                  ]),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// Goniometro: si sposta con un dito, si ruota con due; tocchi l'arco per
// misurare un angolo.

class ProtractorPos {
  const ProtractorPos(this.center, this.angle, [this.arm]);
  final Offset center; // globale
  final double angle;
  final double? arm; // gradi misurati (0–180)
  static const double radius = 170;
}

class ProtractorOverlay extends StatefulWidget {
  const ProtractorOverlay({super.key, required this.pos});
  final ValueNotifier<ProtractorPos?> pos;
  @override
  State<ProtractorOverlay> createState() => _ProtractorOverlayState();
}

class _ProtractorOverlayState extends State<ProtractorOverlay> {
  double _lastRot = 0;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ProtractorPos?>(
        valueListenable: widget.pos,
        builder: (context, p, _) {
          if (p == null) return const SizedBox.shrink();
          final box = context.findRenderObject() as RenderBox?;
          final parent = box?.parent is RenderBox ? box!.parent as RenderBox : null;
          final local = parent != null && parent.attached ? parent.globalToLocal(p.center) : p.center;
          const r = ProtractorPos.radius;
          return Positioned(
            left: local.dx - r,
            top: local.dy - r,
            width: 2 * r,
            height: r + 30,
            child: Transform.rotate(
              angle: p.angle,
              alignment: const Alignment(0, (r - (r + 30) / 2) / ((r + 30) / 2)),
              child: RawGestureDetector(
                behavior: HitTestBehavior.translucent,
                gestures: {
                  EagerScaleRecognizer: GestureRecognizerFactoryWithHandlers<EagerScaleRecognizer>(
                    () => EagerScaleRecognizer(supportedDevices: {PointerDeviceKind.touch}),
                    (g) {
                      g
                        ..onStart = ((_) => _lastRot = 0)
                        ..onUpdate = (d) {
                          final cur = widget.pos.value;
                          if (cur == null) return;
                          final a = cur.angle + (d.pointerCount > 1 ? d.rotation - _lastRot : 0);
                          _lastRot = d.rotation;
                          widget.pos.value = ProtractorPos(cur.center + d.focalPointDelta, a, cur.arm);
                        };
                    },
                  ),
                  TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    () => TapGestureRecognizer(supportedDevices: {PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.mouse}),
                    (g) {
                      g.onTapUp = (d) {
                        final v = d.localPosition - const Offset(r, r);
                        var deg = math.atan2(-v.dy, -v.dx) * 180 / math.pi; // 0° a sinistra, 180° a destra
                        deg = deg.clamp(0, 180);
                        final cur = widget.pos.value;
                        if (cur != null) widget.pos.value = ProtractorPos(cur.center, cur.angle, deg.roundToDouble());
                      };
                    },
                  ),
                },
                child: CustomPaint(painter: _ProtractorPainter(p.arm, Theme.of(context).brightness == Brightness.dark)),
              ),
            ),
          );
        },
      );
}

class _ProtractorPainter extends CustomPainter {
  _ProtractorPainter(this.arm, this.dark);
  final double? arm;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    const r = ProtractorPos.radius;
    const c = Offset(r, r);
    final fill = Paint()..color = (dark ? const Color(0xFF2A3550) : const Color(0xFFE8EEF8)).withOpacity(0.72);
    final edge = Paint()
      ..color = dark ? const Color(0xFF9FB3D9) : const Color(0xFF34466E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final path = Path()
      ..moveTo(0, r)
      ..arcTo(Rect.fromCircle(center: c, radius: r), math.pi, math.pi, false)
      ..lineTo(2 * r, r + 26)
      ..lineTo(0, r + 26)
      ..close();
    canvas.drawPath(path, fill);
    canvas.drawPath(path, edge);
    final tick = Paint()
      ..color = edge.color
      ..strokeWidth = 1;
    for (var d = 0; d <= 180; d++) {
      final a = math.pi + d * math.pi / 180;
      final len = d % 10 == 0 ? 16.0 : (d % 5 == 0 ? 10.0 : 5.0);
      final o = c + Offset(math.cos(a), math.sin(a)) * r;
      final i = c + Offset(math.cos(a), math.sin(a)) * (r - len);
      canvas.drawLine(o, i, tick);
      if (d % 10 == 0) {
        final tp = TextPainter(
          text: TextSpan(text: '$d', style: TextStyle(fontSize: 9, color: edge.color)),
          textDirection: TextDirection.ltr,
        )..layout();
        final p = c + Offset(math.cos(a), math.sin(a)) * (r - 26);
        tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
      }
    }
    canvas.drawLine(Offset(0, r), Offset(2 * r, r), edge);
    canvas.drawCircle(c, 3, Paint()..color = edge.color);
    if (arm != null) {
      final a = math.pi + arm! * math.pi / 180;
      final armP = Paint()
        ..color = const Color(0xFFD0393B)
        ..strokeWidth = 2;
      canvas.drawLine(c, c + Offset(math.cos(a), math.sin(a)) * r, armP);
      final tp = TextPainter(
        text: TextSpan(
            text: '${arm!.round()}°  (${(180 - arm!).round()}°)',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Color(0xFFD0393B))),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c + Offset(-tp.width / 2, 4));
    } else {
      final tp = TextPainter(
        text: TextSpan(text: 'tocca l\'arco per misurare', style: TextStyle(fontSize: 10, color: edge.color)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, c + Offset(-tp.width / 2, 6));
    }
  }

  @override
  bool shouldRepaint(_ProtractorPainter o) => o.arm != arm || o.dark != dark;
}
