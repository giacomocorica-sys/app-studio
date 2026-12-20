import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'ai.dart' show NotebookMaterial;
import 'editor_controller.dart';
import 'extras.dart' show ReadAloud, StudyReminder;
import 'folio_plus.dart' show VocabStore;
import 'german_units.dart';
import 'io.dart';
import 'lecture.dart' show addFlashcards;
import 'media_cache.dart';
import 'models.dart';
import 'smart_ink.dart';

/// Strumenti per il quaderno di tedesco: parole → flashcard (con controllo
/// dell'articolo), scheda verbo compilata dall'AI, correzione dello Schreiben,
/// dialoghi letti ad alta voce, collegamento alle lezioni coLanguage, parola del giorno.
class GermanTools {
  static const _servus = MethodChannel('folio/servus');
  static const der = 0xFF2B5FD9, die = 0xFFD0393B, das = 0xFF1F8A4C;
  static const m = 36.0; // margine dei modelli

  static int articleColor(String w) {
    final l = w.trim().toLowerCase();
    if (l.startsWith('der ')) return der;
    if (l.startsWith('die ')) return die;
    if (l.startsWith('das ')) return das;
    return 0xFF1B2A4A;
  }

  static List<dynamic> _json(String out) {
    final s = out.indexOf('['), e = out.lastIndexOf(']');
    if (s < 0 || e <= s) return const [];
    try {
      return jsonDecode(out.substring(s, e + 1)) as List;
    } catch (_) {
      return const [];
    }
  }

  static Map<String, dynamic> _obj(String out) {
    final s = out.indexOf('{'), e = out.lastIndexOf('}');
    if (s < 0 || e <= s) return const {};
    try {
      return Map<String, dynamic>.from(jsonDecode(out.substring(s, e + 1)) as Map);
    } catch (_) {
      return const {};
    }
  }

  static void _snack(BuildContext c, String t) =>
      ScaffoldMessenger.maybeOf(c)?.showSnackBar(SnackBar(content: Text(t)));

  // ---------------------------------------------------------------------------
  // 1 + 29. Pagine Vokabeln → flashcard, con controllo di articolo e plurale

  static Future<void> vocabToCards(BuildContext context, EditorController ctl, MediaCache media, List<PageModel> pages) async {
    final vocabPages = pages.where((p) => p.template == PageTemplate.deVocab && (p.strokes.isNotEmpty || p.items.isNotEmpty)).toList();
    if (vocabPages.isEmpty) {
      _snack(context, 'Nessuna pagina Vokabeln scritta: scrivi qualche parola e riprova');
      return;
    }
    final rows = await withProgress(context, 'Leggo le parole…', () async {
      final out = <Map<String, dynamic>>[];
      for (final p in vocabPages) {
        final png = await NotebookMaterial.renderPagePng(p, media, 1600);
        if (png == null) continue;
        final r = await AiQuick.ask(
          'Leggi pagine di vocabolario tedesco scritte a mano e controlli articolo e plurale.',
          'Questa è una tabella di vocaboli: colonne Art. (der/die/das), Wort, Plural, Italiano, e sotto ogni parola '
              'una riga "Bsp." con un esempio. Trascrivi ogni riga compilata. Per ogni parola controlla se articolo e '
              'plurale scritti sono corretti. Rispondi SOLO con JSON: [{"art":"der|die|das|","wort":"…","plural":"…",'
              '"it":"…","bsp":"…","ok":true|false,"art_giusto":"…","plural_giusto":"…","nota":"spiegazione breve se sbagliato"}]. '
              'Per verbi, aggettivi o espressioni lascia "art" vuoto.',
          png: png,
        );
        for (final m in _json(r)) {
          if (m is Map && '${m['wort'] ?? ''}'.trim().isNotEmpty) {
            out.add({...Map<String, dynamic>.from(m), 'page': ctl.notebook.pages.indexOf(p)});
          }
        }
      }
      return out;
    });
    if (rows == null || !context.mounted) return;
    if (rows.isEmpty) {
      _snack(context, 'Non sono riuscito a leggere parole su queste pagine');
      return;
    }
    final sel = List<bool>.filled(rows.length, true);
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setS) => AlertDialog(
          title: Text('${rows.length} parole trovate'),
          content: SizedBox(
            width: 460,
            height: 460,
            child: ListView(children: [
              for (var i = 0; i < rows.length; i++)
                CheckboxListTile(
                  value: sel[i],
                  onChanged: (v) => setS(() => sel[i] = v ?? false),
                  title: Text.rich(TextSpan(children: [
                    if ('${rows[i]['art']}'.trim().isNotEmpty)
                      TextSpan(
                          text: '${_fixArt(rows[i])} ',
                          style: TextStyle(color: Color(articleColor('${_fixArt(rows[i])} x')), fontWeight: FontWeight.w700)),
                    TextSpan(text: '${rows[i]['wort']}'),
                    if ('${rows[i]['it'] ?? ''}'.isNotEmpty) TextSpan(text: ' — ${rows[i]['it']}'),
                  ])),
                  subtitle: rows[i]['ok'] == false
                      ? Text('Correzione: ${rows[i]['nota'] ?? ''} (scritto: ${rows[i]['art'] ?? ''} ${rows[i]['wort']}, ${rows[i]['plural'] ?? ''})',
                          style: const TextStyle(color: Color(0xFFD0393B)))
                      : ('${rows[i]['bsp'] ?? ''}'.isNotEmpty ? Text('${rows[i]['bsp']}') : null),
                ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Aggiungi al ripasso')),
          ],
        ),
      ),
    );
    if (go != true || !context.mounted) return;
    var added = 0;
    final toSend = <Map<String, String>>[];
    final cards = <(String, String)>[];
    final servusOk = !kIsWeb && Platform.isAndroid && (await _servus.invokeMethod<bool>('installed').catchError((_) => false) ?? false);
    for (var i = 0; i < rows.length; i++) {
      if (!sel[i]) continue;
      final r = rows[i];
      final art = _fixArt(r);
      final word = '${art.isEmpty ? '' : '$art '}${r['wort']}'.trim();
      final plural = '${r['plural_giusto'] ?? ''}'.trim().isNotEmpty ? '${r['plural_giusto']}' : '${r['plural'] ?? ''}';
      final it = '${r['it'] ?? ''}'.trim();
      final ex = '${r['bsp'] ?? ''}'.trim();
      if (await VocabStore.add(word, it, grammar: plural.isEmpty ? '' : 'Plural: $plural', example: ex)) added++;
      cards.add((word, [it, if (plural.isNotEmpty) 'Plural: $plural', if (ex.isNotEmpty) ex].join('\n')));
      if (servusOk) toSend.add({'de': word, 'it': it, 'ex': ex});
    }
    var servusRes = '';
    if (toSend.isNotEmpty) {
      try {
        servusRes = '${await _servus.invokeMethod('addWords', {'list': toSend})}';
      } catch (_) {
        servusRes = 'fail';
      }
    }
    await addFlashcards(ctl.notebook.id, cards);
    if (!context.mounted) return;
    final servusMsg = toSend.isEmpty
        ? ''
        : servusRes == 'ok'
            ? ' · ${toSend.length} aggiunte a Servus Deutsch'
            : servusRes == 'opened'
                ? ' · Servus Deutsch non rispondeva in sottofondo: l\'ho aperto per aggiungerle'
                : ' · non sono riuscito a raggiungere Servus Deutsch';
    _snack(context, '$added parole nel Vocabolario tedesco e ${cards.length} flashcard nel quaderno$servusMsg');
  }

  static String _fixArt(Map r) {
    final g = '${r['art_giusto'] ?? ''}'.trim().toLowerCase();
    if (r['ok'] == false && ['der', 'die', 'das'].contains(g)) return g;
    final a = '${r['art'] ?? ''}'.trim().toLowerCase();
    return ['der', 'die', 'das'].contains(a) ? a : '';
  }

  // ---------------------------------------------------------------------------
  // 2. Scheda verbo compilata dall'AI

  static Future<void> fillVerb(BuildContext context, EditorController ctl, MediaCache media, PageModel page) async {
    if (page.template != PageTemplate.deVerb) {
      _snack(context, 'Apri una pagina "Scheda verbo" (Aggiungi pagina → Verbo)');
      return;
    }
    // l'infinito scritto a mano nella riga "Infinitiv"
    final w = page.w;
    final zone = Rect.fromLTWH(m + 40, 78, w / 2 - m - 40, 32);
    final inZone = page.strokes.where((s) {
      final b = SmartInk.boundsOf([s]);
      return zone.contains(b.center);
    }).toList();
    var guess = '';
    if (inZone.isNotEmpty) {
      guess = (await withProgress(context, 'Leggo l\'infinito…', () => SmartInk.readHandwriting(inZone, page, media)) ?? '').trim();
    }
    if (!context.mounted) return;
    final c = TextEditingController(text: guess);
    final verb = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Quale verbo?'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(hintText: 'es. anrufen, sich freuen, gehen')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Compila')),
        ],
      ),
    );
    if (verb == null || verb.isEmpty || !context.mounted) return;
    final out = await withProgress(
        context,
        'Coniugo "$verb"…',
        () => AiQuick.ask(
              'Sei un insegnante di tedesco preciso. Usa il tedesco standard (con varianti austriache se comuni).',
              'Coniuga il verbo tedesco "$verb". Rispondi SOLO con JSON: {"infinitiv":"…","italiano":"…",'
                  '"trennbar":bool,"unregelmaessig":bool,"hilfsverb":"haben|sein","akk":bool,"dat":bool,"reflexiv":bool,'
                  '"praesens":["ich …","du …","er/sie/es …","wir …","ihr …","sie/Sie …"],'
                  '"praeteritum":[6 forme come sopra],"perfekt":"ich habe/bin …","imperativ":"du: …! · ihr: …! · Sie: … Sie!",'
                  '"esempi":[{"de":"…","it":"…"},{"de":"…","it":"…"}]}. Negli esempi usa situazioni di vita a Vienna o in ospedale.',
            ));
    if (out == null || !context.mounted) return;
    final j = _obj(out);
    if (j.isEmpty) {
      _snack(context, 'Risposta non valida, riprova');
      return;
    }
    const ink = 0xFF1B2A4A, soft = 0xFF4A5568;
    void put(double x, double y, double wd, String t, {double fs = 10, int color = ink}) {
      if (t.trim().isEmpty) return;
      ctl.addItem(page, PageItem(id: newId(), kind: 'text', x: x, y: y, w: wd, h: fs * 1.6, text: t, fontSize: fs, color: color));
    }

    if (inZone.isEmpty) put(m + 56, 86, w / 2 - m - 70, '${j['infinitiv'] ?? verb}', fs: 12);
    put(w / 2 + 54, 87, w / 2 - m - 56, '${j['italiano'] ?? ''}');
    // caselle
    var fx = m;
    const flags = ['trennbar', 'unregelmäßig', 'haben', 'sein', '+ Akk', '+ Dat', 'riflessivo'];
    final hv = '${j['hilfsverb'] ?? ''}';
    final on = [j['trennbar'] == true, j['unregelmaessig'] == true, hv == 'haben', hv == 'sein', j['akk'] == true, j['dat'] == true, j['reflexiv'] == true];
    for (var i = 0; i < flags.length; i++) {
      if (on[i]) put(fx - 0.5, 113, 12, '✓', fs: 10, color: 0xFFD0393B);
      fx += 22 + flags[i].length * 5.6;
    }
    // tabella Präsens / Präteritum
    const rh = 24.0;
    final c1 = m + 86, c2 = m + 86 + (w - 2 * m - 86) / 2;
    final pr = (j['praesens'] as List?) ?? const [], pt = (j['praeteritum'] as List?) ?? const [];
    String strip(Object? s) => '$s'.replaceFirst(RegExp(r'^(ich|du|er/sie/es|er|wir|ihr|sie/Sie|sie)\s+', caseSensitive: false), '');
    for (var i = 0; i < 6; i++) {
      final y = 160.0 + i * rh + 5;
      if (i < pr.length) put(c1 + 6, y, c2 - c1 - 10, strip(pr[i]));
      if (i < pt.length) put(c2 + 6, y, w - m - c2 - 10, strip(pt[i]));
    }
    final y0 = 160.0 + rh * 6 + 16;
    put(m, y0 + 14, w / 2 - m - 14, '${j['perfekt'] ?? ''}');
    put(w / 2, y0 + 14, w / 2 - m, '${j['imperativ'] ?? ''}', fs: 9);
    final ex = (j['esempi'] as List?) ?? const [];
    final top = y0 + 44 + 44; // prima riga degli esempi
    for (var i = 0; i < ex.length && i < 6; i++) {
      final e = ex[i] is Map ? ex[i] as Map : const {};
      put(m + 2, top + i * 44 - 15, w - 2 * m - 4, '${e['de'] ?? ''}');
      put(m + 18, top + i * 44 + 6, w - 2 * m - 20, '${e['it'] ?? ''}', fs: 9, color: soft);
    }
    _snack(context, 'Scheda di "${j['infinitiv'] ?? verb}" compilata: ricontrolla e ripeti ad alta voce');
  }

  // ---------------------------------------------------------------------------
  // 30. Correzione della pagina Schreiben → tabella "Meine Fehler"

  static Future<void> correctWriting(BuildContext context, EditorController ctl, MediaCache media, PageModel page) async {
    if (page.template != PageTemplate.deWriting) {
      _snack(context, 'Apri una pagina "Schreiben" (Aggiungi pagina → Schreiben)');
      return;
    }
    final out = await withProgress(context, 'Correggo il testo…', () async {
      final png = await NotebookMaterial.renderPagePng(page, media, 1600);
      if (png == null) return '';
      return AiQuick.ask(
        'Sei un insegnante di tedesco paziente: correggi testi di uno studente italiano di livello A1–A2.',
        'Leggi il testo tedesco scritto a mano in questa pagina (ignora la colonna "Korrektur" e la tabella "Meine Fehler"). '
            'Rispondi SOLO con JSON: {"testo":"trascrizione","corretto":"testo corretto",'
            '"errori":[{"falsch":"…","richtig":"…","regel":"regola in italiano, breve"}],"commento":"2 frasi di commento in italiano"}',
        png: png,
      );
    });
    if (out == null || !context.mounted) return;
    final j = _obj(out);
    final errs = (j['errori'] as List?) ?? const [];
    final w = page.w, h = page.h;
    final fehlerTop = h - 190;
    final fc = [m, m + (w - 2 * m) * 0.33, m + (w - 2 * m) * 0.66, w - m];
    var row = 0;
    for (final e in errs) {
      if (e is! Map) continue;
      final y = fehlerTop + 62 + row * 24 - 18;
      if (y + 16 > h - m) break;
      final cells = ['${e['falsch'] ?? ''}', '${e['richtig'] ?? ''}', '${e['regel'] ?? ''}'];
      for (var k = 0; k < 3; k++) {
        ctl.addItem(page, PageItem(id: newId(), kind: 'text', x: fc[k] + 3, y: y, w: fc[k + 1] - fc[k] - 6, h: 16, text: cells[k], fontSize: 8.5, color: k == 0 ? 0xFFD0393B : (k == 1 ? 0xFF1F8A4C : 0xFF4A5568)));
      }
      row++;
    }
    final comment = '${j['commento'] ?? ''}';
    final fixed = '${j['corretto'] ?? ''}';
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(errs.isEmpty ? 'Nessun errore trovato' : '${errs.length} errori segnati in "Meine Fehler"'),
        content: SingleChildScrollView(
          child: SelectableText('${comment.isEmpty ? '' : '$comment\n\n'}Testo corretto:\n$fixed'),
        ),
        actions: [
          TextButton(onPressed: () => ReadAloud.speakGerman(fixed), child: const Text('Ascolta')),
          TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: fixed));
                Navigator.pop(c);
              },
              child: const Text('Copia')),
          FilledButton(onPressed: () => Navigator.pop(c), child: const Text('Ok')),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 31. Dialoghi letti ad alta voce (pagina Dialog o dialoghi d'ospedale pronti)

  static const hospitalDialogs = <String, List<String>>{
    'Accettazione in reparto': [
      'Grüß Gott, ich bin Doktor Corica von der Anästhesie. Wie heißen Sie, bitte?',
      'Grüß Gott, Herr Doktor. Ich heiße Maria Huber.',
      'Frau Huber, haben Sie seit Mitternacht etwas gegessen oder getrunken?',
      'Nein, ich bin seit gestern Abend nüchtern.',
      'Sehr gut. Haben Sie Allergien gegen Medikamente?',
      'Ja, ich vertrage kein Penicillin.',
      'Danke, das schreibe ich mir auf. Gleich kommt die Pflege und legt Ihnen einen Zugang.',
    ],
    'Visita preoperatoria': [
      'Hatten Sie schon einmal eine Narkose?',
      'Ja, vor fünf Jahren, bei einer Blinddarmoperation.',
      'Gab es damals Probleme, zum Beispiel Übelkeit nach der Operation?',
      'Ja, mir war danach sehr schlecht.',
      'Dann geben wir Ihnen vorbeugend ein Medikament gegen Übelkeit.',
      'Haben Sie lose Zähne, Kronen oder eine Zahnprothese?',
      'Ich habe eine Krone oben links.',
      'Danke. Bitte unterschreiben Sie hier die Einverständniserklärung.',
    ],
    'In sala operatoria': [
      'Guten Morgen, ich bin für Ihre Narkose zuständig.',
      'Ich bin ein bisschen nervös.',
      'Das ist ganz normal. Jetzt kommt eine Blutdruckmanschette an den Arm.',
      'Sie bekommen jetzt Sauerstoff über die Maske. Bitte tief ein- und ausatmen.',
      'Jetzt spüren Sie vielleicht ein leichtes Brennen in der Hand. Sie werden gleich müde.',
      'Schlafen Sie gut, wir passen gut auf Sie auf.',
    ],
    'Consegne al collega': [
      'Ich übergebe dir den Patienten in Saal drei.',
      'Was ist geplant?',
      'Eine laparoskopische Cholezystektomie, ASA zwei, keine Allergien.',
      'Wie war die Einleitung?',
      'Unauffällig, problemlose Intubation mit einem Tubus Größe sieben Komma fünf.',
      'Gibt es noch etwas Wichtiges?',
      'Er hat zwei Gramm Cefazolin bekommen, die nächste Gabe ist in vier Stunden.',
    ],
    'In sala risveglio': [
      'Frau Huber, die Operation ist vorbei. Können Sie mich hören?',
      'Ja … mir ist kalt.',
      'Wir geben Ihnen gleich eine warme Decke. Haben Sie Schmerzen?',
      'Ja, ungefähr sechs von zehn.',
      'Sie bekommen jetzt etwas gegen die Schmerzen. Sagen Sie mir bitte, wenn es besser wird.',
    ],
  };

  static Future<void> listenDialog(BuildContext context, EditorController ctl, MediaCache media, PageModel page) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const ListTile(title: Text('Ascolta un dialogo')),
          if (page.template == PageTemplate.deDialog)
            ListTile(
              leading: const Icon(Icons.edit_note_rounded),
              title: const Text('Il dialogo di questa pagina'),
              subtitle: const Text('Leggo le battute che hai scritto, A e B'),
              onTap: () => Navigator.pop(ctx, '__page'),
            ),
          for (final k in hospitalDialogs.keys)
            ListTile(leading: const Icon(Icons.local_hospital_outlined), title: Text(k), onTap: () => Navigator.pop(ctx, k)),
        ]),
      ),
    );
    if (choice == null || !context.mounted) return;
    List<String> lines;
    if (choice == '__page') {
      final out = await withProgress(context, 'Leggo il dialogo…', () async {
        final png = await NotebookMaterial.renderPagePng(page, media, 1600);
        if (png == null) return '';
        return AiQuick.ask('Trascrivi dialoghi tedeschi scritti a mano.',
            'Trascrivi le battute del dialogo (righe A e B) in ordine, correggendo solo errori evidenti. Rispondi SOLO con JSON: ["battuta 1","battuta 2",…]',
            png: png);
      });
      if (out == null) return;
      lines = [for (final l in _json(out)) '$l'];
    } else {
      lines = hospitalDialogs[choice]!;
    }
    if (lines.isEmpty || !context.mounted) {
      if (context.mounted) _snack(context, 'Non trovo battute da leggere');
      return;
    }
    await showDialog<void>(context: context, builder: (_) => _DialogPlayer(title: choice == '__page' ? 'Dialogo' : choice, lines: lines));
  }

  // ---------------------------------------------------------------------------
  // 33. Collegamento alle lezioni coLanguage

  static Future<void> linkUnit(BuildContext context, EditorController ctl, int pageIndex) async {
    final u = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (_, sc) => ListView(controller: sc, children: [
          const ListTile(title: Text('Lezione del libro coLanguage A1'), subtitle: Text('Segno la pagina e, se vuoi, preparo una pagina Vokabeln con le parole della lezione')),
          for (var i = 0; i < germanUnits.length; i++)
            ListTile(leading: CircleAvatar(radius: 14, child: Text('${i + 1}', style: const TextStyle(fontSize: 11))), title: Text(germanUnits[i].$1), subtitle: Text(germanUnits[i].$2, maxLines: 1, overflow: TextOverflow.ellipsis), onTap: () => Navigator.pop(ctx, i)),
        ]),
      ),
    );
    if (u == null || !context.mounted) return;
    final unit = germanUnits[u];
    final label = 'coLanguage L${u + 1} · ${unit.$1}';
    final page = ctl.notebook.pages[pageIndex];
    page.bookmark = label;
    ctl.pagesChanged();
    final add = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Lezione ${u + 1}: ${unit.$1}'),
        content: Text('Pagina segnata nell\'indice come "$label".\n\nGrammatica: ${unit.$2}\n\nVuoi una pagina Vokabeln già compilata con le ${unit.$3.length} parole della lezione?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sì, aggiungila')),
        ],
      ),
    );
    if (add != true) return;
    var at = pageIndex;
    final words = unit.$3;
    const perPage = 13;
    for (var start = 0; start < words.length; start += perPage) {
      ctl.insertBlankPage(at, template: PageTemplate.deVocab);
      at++;
      final p = ctl.notebook.pages[at];
      if (start == 0) p.bookmark = 'Vokabeln · L${u + 1} ${unit.$1}';
      final w = p.w;
      final cols = [m, m + 38, m + 200, m + 300, w - m - 26, w - m];
      for (var k = 0; k < perPage && start + k < words.length; k++) {
        final parts = words[start + k].split('|');
        var de = parts.first.trim();
        final it = parts.length > 1 ? parts[1].trim() : '';
        var art = '';
        final mm = RegExp(r'^(der|die|das)\s+(.*)$').firstMatch(de);
        if (mm != null) {
          art = mm.group(1)!;
          de = mm.group(2)!;
        }
        final y = 102.0 + k * 54 + 6;
        if (art.isNotEmpty) {
          ctl.addItem(p, PageItem(id: newId(), kind: 'text', x: cols[0] + 3, y: y, w: 34, h: 16, text: art, fontSize: 10, color: articleColor('$art x')));
        }
        ctl.addItem(p, PageItem(id: newId(), kind: 'text', x: cols[1] + 3, y: y, w: cols[2] - cols[1] - 6, h: 16, text: de, fontSize: 10, color: 0xFF1B2A4A));
        ctl.addItem(p, PageItem(id: newId(), kind: 'text', x: cols[3] + 3, y: y, w: cols[4] - cols[3] - 6, h: 16, text: it, fontSize: 9.5, color: 0xFF4A5568));
      }
    }
    ctl.pagesChanged();
    if (!context.mounted) return;
    _snack(context, 'Parole della lezione ${u + 1} aggiunte: completa plurale ed esempi a mano');
  }

  // ---------------------------------------------------------------------------
  // 32. Parola del giorno (notifica alle 8:30, dal tuo vocabolario o dalle lezioni)

  static Future<void> scheduleWordOfDay() async {
    if (kIsWeb || !Platform.isAndroid) return;
    final vocab = await VocabStore.load();
    final pool = <(String, String)>[
      for (final v in vocab) (v.word, v.translation),
      if (vocab.length < 30)
        for (final u in germanUnits)
          for (final w in u.$3) (w.split('|').first, w.contains('|') ? w.split('|')[1] : ''),
    ];
    if (pool.isEmpty) return;
    final rnd = math.Random();
    final now = DateTime.now();
    for (var d = 0; d < 7; d++) {
      final when = DateTime(now.year, now.month, now.day, 8, 30).add(Duration(days: d));
      if (!when.isAfter(now)) continue;
      final w = pool[rnd.nextInt(pool.length)];
      try {
        await StudyReminder.once(7700 + d, 'Wort des Tages: ${w.$1}', w.$2.isEmpty ? 'Tocca per ripassare' : w.$2, when);
      } catch (_) {}
    }
  }
}

class _DialogPlayer extends StatefulWidget {
  const _DialogPlayer({required this.title, required this.lines});
  final String title;
  final List<String> lines;
  @override
  State<_DialogPlayer> createState() => _DialogPlayerState();
}

class _DialogPlayerState extends State<_DialogPlayer> {
  int _i = -1;
  bool _stop = false;

  Future<void> _playAll() async {
    _stop = false;
    for (var i = 0; i < widget.lines.length && !_stop && mounted; i++) {
      setState(() => _i = i);
      await ReadAloud.speakGerman(widget.lines[i]);
      // aspetta che finisca la frase (circa 70 ms a carattere) + una pausa per ripetere
      await Future<void>.delayed(Duration(milliseconds: 900 + widget.lines[i].length * 75));
    }
    if (mounted) setState(() => _i = -1);
  }

  @override
  void dispose() {
    _stop = true;
    ReadAloud.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SizedBox(
          width: 460,
          child: ListView(shrinkWrap: true, children: [
            for (var i = 0; i < widget.lines.length; i++)
              ListTile(
                dense: true,
                selected: i == _i,
                leading: CircleAvatar(radius: 12, child: Text(i.isEven ? 'A' : 'B', style: const TextStyle(fontSize: 11))),
                title: Text(widget.lines[i]),
                onTap: () {
                  setState(() => _i = i);
                  ReadAloud.speakGerman(widget.lines[i]);
                },
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Chiudi')),
          FilledButton.icon(onPressed: _playAll, icon: const Icon(Icons.play_arrow_rounded), label: const Text('Ascolta tutto')),
        ],
      );
}
