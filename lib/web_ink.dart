import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'more_features.dart' show PenSettings;

/// Riconoscimento della scrittura a mano per la versione web (iPhone), dove il
/// riconoscimento offline di Android non esiste: usa il servizio di scrittura a
/// mano di Google (lo stesso della tastiera Google), serve internet.
class WebInk {
  static String get _lang => switch (PenSettings.inkLang) { 'de' => 'de', 'en' => 'en', _ => 'it' };

  /// Raggruppa i tratti in righe e le riconosce tutte in una richiesta.
  static Future<String> handwriting(List<Stroke> all) async {
    final strokes = all.where((s) => s.type != PenType.highlighter && s.length > 1).toList();
    if (strokes.isEmpty) return '';
    final rows = <List<Stroke>>[];
    final bounds = <List<double>>[];
    for (final s in strokes) {
      final b = s.bounds();
      var placed = false;
      for (var i = 0; i < rows.length; i++) {
        final rb = bounds[i];
        final overlap = (b[3] < rb[3] ? b[3] : rb[3]) - (b[1] > rb[1] ? b[1] : rb[1]);
        final hgt = (b[3] - b[1]) < (rb[3] - rb[1]) ? (b[3] - b[1]) : (rb[3] - rb[1]);
        if (overlap > hgt * 0.4) {
          rows[i].add(s);
          if (b[1] < rb[1]) rb[1] = b[1];
          if (b[3] > rb[3]) rb[3] = b[3];
          if (b[0] < rb[0]) rb[0] = b[0];
          if (b[2] > rb[2]) rb[2] = b[2];
          placed = true;
          break;
        }
      }
      if (!placed) {
        rows.add([s]);
        bounds.add(List.of(b));
      }
    }
    final order = List.generate(rows.length, (i) => i)..sort((a, b) => bounds[a][1].compareTo(bounds[b][1]));
    final requests = <Map<String, dynamic>>[];
    for (final i in order) {
      final row = rows[i]..sort((a, b) => a.bounds()[0].compareTo(b.bounds()[0]));
      final b = bounds[i];
      final ink = <List<List<num>>>[];
      for (final s in row) {
        final xs = <num>[], ys = <num>[], ts = <num>[];
        for (var k = 0; k < s.length; k++) {
          xs.add((s.x(k) - b[0]).round());
          ys.add((s.y(k) - b[1]).round());
          ts.add((s.st + s.t(k)).round());
        }
        ink.add([xs, ys, ts]);
      }
      requests.add({
        'writing_guide': {'writing_area_width': (b[2] - b[0]).round() + 10, 'writing_area_height': (b[3] - b[1]).round() + 10},
        'ink': ink,
        'language': _lang,
      });
    }
    try {
      final r = await http
          .post(Uri.parse('https://inputtools.google.com/request?ime=handwriting&app=mobilesearch&cs=1&oe=UTF-8'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'options': 'enable_pre_space', 'requests': requests}))
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) return '';
      final j = jsonDecode(r.body) as List;
      if (j.isEmpty || j[0] != 'SUCCESS') return '';
      final out = <String>[];
      for (final res in (j[1] as List)) {
        final cands = (res as List).length > 1 ? res[1] as List : const [];
        if (cands.isNotEmpty) out.add('${cands.first}');
      }
      return out.join('\n');
    } catch (_) {
      return '';
    }
  }
}
