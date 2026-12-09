// Preferenze dell'aspetto: tema (anche automatico la sera), dimensione del
// testo, carattere ad alta leggibilità, modalità turno di notte.

import 'io.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'storage.dart';

class AppPrefs {
  static final ValueNotifier<int> version = ValueNotifier(0);
  static String theme = 'system'; // system, light, dark, evening
  static double textScale = 1.0;
  static bool readableFont = false;
  static bool nightRed = false;
  static bool nightRedAuto = false;
  static bool fullscreen = true;

  /// Schermo intero su Android: le barre di sistema compaiono trascinando dal bordo.
  static void applySystemUi() {
    if (!Platform.isAndroid) return;
    SystemChrome.setEnabledSystemUIMode(fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
  }

  static Future<void> load() async {
    final s = await Storage.instance.loadSettings();
    theme = s['uiTheme'] as String? ?? 'system';
    textScale = (s['uiScale'] as num?)?.toDouble() ?? 1.0;
    readableFont = s['uiReadable'] == true;
    nightRed = s['uiNightRed'] == true;
    nightRedAuto = s['uiNightRedAuto'] == true;
    fullscreen = s['uiFullscreen'] != false;
    applySystemUi();
    version.value++;
  }

  static Future<void> save() async {
    await Storage.instance.saveSettings({
      'uiTheme': theme,
      'uiScale': textScale,
      'uiReadable': readableFont,
      'uiNightRed': nightRed,
      'uiNightRedAuto': nightRedAuto,
      'uiFullscreen': fullscreen,
    });
    applySystemUi();
    version.value++;
  }

  static bool get _evening {
    final h = DateTime.now().hour;
    return h >= 20 || h < 7;
  }

  static ThemeMode get mode => switch (theme) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        'evening' => _evening ? ThemeMode.dark : ThemeMode.light,
        _ => ThemeMode.system,
      };

  static bool get redActive => nightRed || (nightRedAuto && DateTime.now().hour >= 22 || nightRedAuto && DateTime.now().hour < 6);

  /// Filtro rosso e scuro per i turni di notte.
  static const List<double> redMatrix = [
    0.55, 0.25, 0.08, 0, 0, //
    0, 0.06, 0, 0, 0, //
    0, 0, 0.03, 0, 0, //
    0, 0, 0, 1, 0,
  ];

  static Future<void> showSheet(BuildContext context) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        Future<void> set(void Function() f) async {
          f();
          setS(() {});
          await save();
        }

        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Aspetto', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'system', label: Text('Sistema')),
                  ButtonSegment(value: 'light', label: Text('Chiaro')),
                  ButtonSegment(value: 'dark', label: Text('Scuro')),
                  ButtonSegment(value: 'evening', label: Text('Scuro la sera')),
                ],
                selected: {theme},
                onSelectionChanged: (v) => set(() => theme = v.first),
              ),
              const SizedBox(height: 16),
              Text('Dimensione del testo: ${(textScale * 100).round()}%'),
              Slider(value: textScale, min: 0.85, max: 1.6, divisions: 15, onChanged: (v) => set(() => textScale = v)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Carattere ad alta leggibilità'),
                subtitle: const Text('Atkinson Hyperlegible, pensato per chi legge con fatica'),
                value: readableFont,
                onChanged: (v) => set(() => readableFont = v),
              ),
              if (Platform.isAndroid)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Schermo intero'),
                  subtitle: const Text('Nasconde la barra in alto e quella in basso: trascina dal bordo per farle comparire'),
                  value: fullscreen,
                  onChanged: (v) => set(() => fullscreen = v),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Modalità turno di notte'),
                subtitle: const Text('Toni rossi e luminosità bassa, per non abbagliarti'),
                value: nightRed,
                onChanged: (v) => set(() => nightRed = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Turno di notte automatico (22–6)'),
                value: nightRedAuto,
                onChanged: (v) => set(() => nightRedAuto = v),
              ),
            ]),
          ),
        );
      }),
    );
  }
}
