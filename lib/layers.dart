// Livelli delle pagine: penna, evidenziatore, testi e immagini, e — nei
// quaderni condivisi — le annotazioni di ogni persona, anche con un colore
// diverso per ciascuno.

import 'package:flutter/material.dart';

import 'models.dart';

class Layers {
  static final ValueNotifier<int> version = ValueNotifier(0);

  /// Il mio identificativo (per firmare i tratti nei quaderni condivisi).
  static String me = '';

  static bool pen = true, highlighter = true, items = true;
  static bool colorByPerson = false;
  static final Set<String> hiddenPeople = {};
  static Map<String, String> names = {};

  static const palette = [0xFF2B579A, 0xFFC43E1C, 0xFF1D6F42, 0xFF6B4FA0, 0xFF0F8B8D, 0xFFB08D57, 0xFFD81B60, 0xFF5D4037];

  static void changed() => version.value++;

  static void reset() {
    pen = highlighter = items = true;
    colorByPerson = false;
    hiddenPeople.clear();
    changed();
  }

  static int colorFor(String uid, List<String> order) {
    final i = order.indexOf(uid);
    return palette[(i < 0 ? uid.hashCode.abs() : i) % palette.length];
  }

  static List<String> order = [];

  static bool showStroke(Stroke s) {
    if (s.type == PenType.highlighter) {
      if (!highlighter) return false;
    } else if (!pen) {
      return false;
    }
    if (hiddenPeople.isNotEmpty && hiddenPeople.contains(s.by.isEmpty ? '?' : s.by)) return false;
    return true;
  }

  static bool showItem(PageItem it) {
    if (items) return true;
    // senza testi e immagini restano le parti funzionali
    return it.kind == 'redact' || it.kind == 'link' || it.kind == 'check' || it.kind == 'textedit';
  }

  static Stroke recolor(Stroke s) {
    if (!colorByPerson) return s;
    final c = s.by.isEmpty ? 0xFF6B6F78 : colorFor(s.by, order);
    final keepAlpha = s.color & 0xFF000000;
    return Stroke(id: s.id, type: s.type, color: keepAlpha | (c & 0x00FFFFFF), width: s.width, opacity: s.opacity, pts: s.pts, st: s.st, by: s.by);
  }

  static bool get active => !pen || !highlighter || !items || colorByPerson || hiddenPeople.isNotEmpty;

  /// Pannello dei livelli.
  static Future<void> show(BuildContext context, Notebook nb, {Future<Map<String, String>> Function()? loadNames}) async {
    final authors = <String>{for (final p in nb.pages) for (final s in p.strokes) s.by.isEmpty ? '?' : s.by}.toList();
    if (loadNames != null) {
      try {
        names = await loadNames();
      } catch (_) {}
    }
    order = [me, ...names.keys.where((k) => k != me), ...authors.where((a) => a != me && !names.containsKey(a))];
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        void set(void Function() f) {
          f();
          changed();
          setS(() {});
        }

        String label(String uid) => uid == '?'
            ? 'Senza autore (prima della condivisione)'
            : uid == me
                ? 'Io'
                : (names[uid] ?? 'Collaboratore');
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(child: Text('Livelli', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18))),
                if (active) TextButton(onPressed: () => set(reset), child: const Text('Mostra tutto')),
              ]),
              SwitchListTile(contentPadding: EdgeInsets.zero, secondary: const Icon(Icons.edit), title: const Text('Scrittura a mano'), value: pen, onChanged: (v) => set(() => pen = v)),
              SwitchListTile(
                  contentPadding: EdgeInsets.zero, secondary: const Icon(Icons.border_color), title: const Text('Evidenziatore'), value: highlighter, onChanged: (v) => set(() => highlighter = v)),
              SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.image_outlined),
                  title: const Text('Testi, immagini, note vocali'),
                  value: items,
                  onChanged: (v) => set(() => items = v)),
              if (nb.isShared || authors.length > 1) ...[
                const Divider(),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.palette_outlined),
                  title: const Text('Un colore per ogni persona'),
                  subtitle: const Text('Solo per vedere chi ha scritto cosa: i colori veri non cambiano'),
                  value: colorByPerson,
                  onChanged: (v) => set(() => colorByPerson = v),
                ),
                const Padding(padding: EdgeInsets.only(top: 6, bottom: 2), child: Text('Annotazioni di', style: TextStyle(fontWeight: FontWeight.w600))),
                for (final a in {...order.where((x) => x.isNotEmpty && (authors.contains(x) || names.containsKey(x))), ...authors})
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: !hiddenPeople.contains(a),
                    secondary: CircleAvatar(radius: 10, backgroundColor: Color(a == '?' ? 0xFF6B6F78 : colorFor(a, order))),
                    title: Text(label(a)),
                    subtitle: Text('${nb.pages.fold<int>(0, (n, p) => n + p.strokes.where((s) => (s.by.isEmpty ? '?' : s.by) == a).length)} tratti'),
                    onChanged: (v) => set(() => v == true ? hiddenPeople.remove(a) : hiddenPeople.add(a)),
                  ),
              ],
              const SizedBox(height: 4),
              const Text('I livelli cambiano solo la vista: niente viene cancellato.', style: TextStyle(fontSize: 12)),
            ]),
          ),
        );
      }),
    );
  }
}

/// Selezione trascinata da un quaderno all'altro nello schermo diviso.
class InkPayload {
  InkPayload(this.srcNb, this.strokes, this.items, this.bounds);
  final String srcNb;
  final List<Stroke> strokes;
  final List<PageItem> items;
  final Rect bounds;
}
