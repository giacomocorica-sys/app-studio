// Folio 3.4: domanda del giorno, casi clinici, richiamo della pagina,
// avviso linee guida nuove, parole sentite in reparto.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show DartPluginRegistrant, PictureRecorder, ImageByteFormat;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'ai.dart' show NotebookMaterial;
import 'media_cache.dart';
import 'editor_controller.dart';
import 'extras.dart';
import 'folio_plus.dart' show VocabStore;
import 'io.dart';
import 'lecture.dart' show addFlashcards;
import 'models.dart';
import 'search_index.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'v32_tools.dart' show GuidelinesView, notebookText, PrivacyCheck;

void _snack(BuildContext c, String s) =>
    ScaffoldMessenger.of(c)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(s)));

String _cleanJson(String s) {
  var t = s.trim();
  final a = t.indexOf(RegExp(r'[\[{]'));
  final b = math.max(t.lastIndexOf('}'), t.lastIndexOf(']'));
  if (a >= 0 && b > a) t = t.substring(a, b + 1);
  return t;
}

// =============================================================================
// 135. Domanda del giorno: una flashcard nella notifica, con le risposte da toccare
// (compare anche sul Galaxy Watch, che mostra le notifiche del telefono con i pulsanti).

@pragma('vm:entry-point')
void dailyQuestionBackground(NotificationResponse r) {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  DailyQuestion.handle(r);
}

class DailyQuestion {
  static const _base = 7600; // 7600–7606: i prossimi 7 giorni
  static const _channel = AndroidNotificationDetails('domanda', 'Domanda del giorno',
      channelDescription: 'Una flashcard al giorno, con le risposte da toccare', importance: Importance.defaultImportance);
  static final FlutterLocalNotificationsPlugin _n = FlutterLocalNotificationsPlugin();
  static bool _init = false;

  static bool get available => !kIsWeb && Platform.isAndroid;

  static Future<void> _ensure() async {
    if (_init) return;
    tzdata.initializeTimeZones();
    await _n.initialize(
      const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: handle,
      onDidReceiveBackgroundNotificationResponse: dailyQuestionBackground,
    );
    _init = true;
  }

  /// Le prossime carte da chiedere: prima quelle scadute da più tempo, poi le nuove.
  static Future<List<Map<String, dynamic>>> _pick(int n) async {
    final all = <Map<String, dynamic>>[];
    for (final m in await Storage.instance.list()) {
      if (m.isOffice) continue;
      try {
        final f = File('${(await Storage.instance.dirOf(m.id)).path}/flashcards.json');
        if (!await f.exists()) continue;
        for (final c in jsonDecode(await f.readAsString()) as List) {
          final mm = Map<String, dynamic>.from(c as Map);
          final q = '${mm['q'] ?? ''}'.trim(), a = '${mm['a'] ?? ''}'.trim();
          if (q.isEmpty || a.isEmpty || q.length > 300) continue;
          all.add({'nb': m.id, 'q': q, 'a': a, 'd': (mm['d'] as num?)?.toInt() ?? 0, 't': m.title});
        }
      } catch (_) {}
    }
    all.sort((a, b) => (a['d'] as int).compareTo(b['d'] as int));
    return all.take(n).toList();
  }

  static Future<bool> schedule({bool ask = false}) async {
    if (!available) return false;
    await _ensure();
    if (ask) {
      final ok = await _n.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
      if (ok == false) return false;
    }
    final st = await Storage.instance.loadSettings();
    final hour = (st['dqHour'] as num?)?.toInt() ?? 12, min = (st['dqMin'] as num?)?.toInt() ?? 30;
    for (var k = 0; k < 7; k++) {
      await _n.cancel(_base + k);
    }
    final cards = await _pick(7);
    if (cards.isEmpty) return true;
    final now = DateTime.now();
    var day = DateTime(now.year, now.month, now.day, hour, min);
    if (!day.isAfter(now)) day = day.add(const Duration(days: 1));
    for (var k = 0; k < cards.length; k++) {
      final c = cards[k];
      final at = day.add(Duration(days: k));
      await _n.zonedSchedule(
        _base + k,
        'Domanda del giorno · ${c['t']}',
        c['q'] as String,
        tz.TZDateTime.from(at, tz.UTC),
        _question(c['q'] as String),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
        payload: jsonEncode({'nb': c['nb'], 'q': c['q'], 'a': c['a'], 't': c['t']}),
      );
    }
    return true;
  }

  static NotificationDetails _question(String q) => NotificationDetails(
        android: AndroidNotificationDetails(_channel.channelId, _channel.channelName,
            channelDescription: _channel.channelDescription,
            styleInformation: BigTextStyleInformation(q),
            actions: const [
              AndroidNotificationAction('dq_show', 'Mostra risposta', cancelNotification: false),
              AndroidNotificationAction('dq_yes', 'Lo sapevo'),
              AndroidNotificationAction('dq_no', 'Non lo sapevo'),
            ]),
      );

  static Future<void> cancelAll() async {
    if (!available) return;
    await _ensure();
    for (var k = 0; k < 7; k++) {
      await _n.cancel(_base + k);
    }
  }

  /// Pulsanti della notifica (anche ad app chiusa).
  static Future<void> handle(NotificationResponse r) async {
    final p = r.payload;
    if (p == null || !p.contains('"q"')) return;
    final c = Map<String, dynamic>.from(jsonDecode(p) as Map);
    await _ensure();
    final id = r.id ?? _base;
    switch (r.actionId) {
      case 'dq_show':
        await _n.show(
          id,
          'Risposta · ${c['t'] ?? ''}',
          '${c['q']}\n\n→ ${c['a']}',
          NotificationDetails(
            android: AndroidNotificationDetails(_channel.channelId, _channel.channelName,
                channelDescription: _channel.channelDescription,
                styleInformation: BigTextStyleInformation('${c['q']}\n\n→ ${c['a']}'),
                actions: const [
                  AndroidNotificationAction('dq_yes', 'Lo sapevo'),
                  AndroidNotificationAction('dq_no', 'Non lo sapevo'),
                ]),
          ),
          payload: p,
        );
        break;
      case 'dq_yes':
      case 'dq_no':
        await grade('${c['nb']}', '${c['q']}', r.actionId == 'dq_yes');
        await _n.cancel(id);
        break;
    }
  }

  /// Aggiorna il ripasso della carta (stesso calcolo della scheda Flashcard).
  static Future<void> grade(String nbId, String q, bool knew) async {
    try {
      final f = File('${(await Storage.instance.dirOf(nbId)).path}/flashcards.json');
      if (!await f.exists()) return;
      final l = jsonDecode(await f.readAsString()) as List;
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final c in l) {
        final m = c as Map;
        if ('${m['q']}'.trim() != q.trim()) continue;
        var ease = (m['e'] as num?)?.toDouble() ?? 2.5;
        var iv = (m['i'] as num?)?.toInt() ?? 0;
        var reps = (m['r'] as num?)?.toInt() ?? 0;
        if (!knew) {
          reps = 0;
          iv = 0;
          ease = math.max(1.3, ease - 0.2);
          m['d'] = now + 10 * 60 * 1000;
        } else {
          ease = math.max(1.3, ease + 0.1 - 1 * (0.08 + 1 * 0.02));
          reps++;
          iv = reps == 1 ? 1 : reps == 2 ? 4 : (iv * ease).round();
          m['d'] = now + iv * 86400000;
        }
        m['e'] = ease;
        m['i'] = iv;
        m['r'] = reps;
        break;
      }
      await f.writeAsString(jsonEncode(l));
    } catch (_) {}
  }

  /// Impostazione (Strumenti): accesa/spenta e ora.
  static Future<void> settings(BuildContext context) async {
    if (!available) {
      _snack(context, 'La domanda del giorno con i pulsanti funziona su Android (e sul Galaxy Watch collegato)');
      return;
    }
    final st = await Storage.instance.loadSettings();
    var on = st['dq'] == true;
    var t = TimeOfDay(hour: (st['dqHour'] as num?)?.toInt() ?? 12, minute: (st['dqMin'] as num?)?.toInt() ?? 30);
    if (!context.mounted) return;
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const ListTile(
              title: Text('Domanda del giorno', style: TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('Ogni giorno una delle tue flashcard nella notifica: "Mostra risposta", "Lo sapevo", '
                  '"Non lo sapevo". Rispondi anche dal Galaxy Watch, e il ripasso si aggiorna.'),
            ),
            SwitchListTile(
              title: const Text('Attiva'),
              value: on,
              onChanged: (v) async {
                on = v;
                await Storage.instance.saveSettings({'dq': v});
                if (v) {
                  final ok = await schedule(ask: true);
                  if (!ok && ctx.mounted) _snack(ctx, 'Servono le notifiche: attivale nelle impostazioni di Android');
                } else {
                  await cancelAll();
                }
                setS(() {});
              },
            ),
            ListTile(
              enabled: on,
              leading: const Icon(Icons.schedule),
              title: Text('Alle ${t.format(ctx)}'),
              onTap: () async {
                final p = await showTimePicker(context: ctx, initialTime: t);
                if (p == null) return;
                t = p;
                await Storage.instance.saveSettings({'dqHour': p.hour, 'dqMin': p.minute});
                await schedule();
                setS(() {});
              },
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ),
    );
  }
}

// =============================================================================
// 136. Caso clinico interattivo costruito dai tuoi appunti

class ClinicalCase {
  static Future<void> start(BuildContext context, Notebook nb, MediaCache media) async {
    await SearchIndex.update(nb, media);
    final text = await notebookText(nb.id, max: 18000);
    if (!context.mounted) return;
    if (text.trim().length < 300) {
      _snack(context, 'Scrivi o importa qualche pagina in più: il caso nasce dai tuoi appunti');
      return;
    }
    // niente dati di pazienti a Gemini
    final hits = PrivacyCheck.scan(text).map((h) => h.$1).toSet().toList();
    if (hits.isNotEmpty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Possibili dati di pazienti'),
          content: Text('Nel quaderno ho trovato cose che sembrano dati personali (${hits.take(4).join(', ')}).\n\n'
              'Se sono dati di pazienti non continuare: il testo andrebbe a Gemini. Se sono appunti di studio (dosi, numeri, '
              'indirizzi di corsi…) puoi continuare.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sono appunti di studio')),
          ],
        ),
      );
      if (go != true) return;
    }
    if (!context.mounted) return;
    final topic = await showDialog<String>(
      context: context,
      builder: (c) {
        final t = TextEditingController();
        return AlertDialog(
          title: const Text('Caso clinico dai tuoi appunti'),
          content: TextField(
            controller: t,
            autofocus: true,
            decoration: const InputDecoration(
                labelText: 'Argomento (facoltativo)', hintText: 'es. anafilassi, via aerea difficile, shock settico'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(c, t.text.trim()), child: const Text('Inizia')),
          ],
        );
      },
    );
    if (topic == null || !context.mounted) return;
    final raw = await withProgress(context, 'Preparo il caso…', () async {
      return AiQuick.ask(
        'Sei un istruttore di anestesia e rianimazione che prepara casi clinici di simulazione per uno specializzando. '
            'Usa SOLO le informazioni degli appunti per le risposte giuste; il paziente è inventato. Rispondi in italiano, solo JSON.',
        'Dagli appunti qui sotto crea un caso clinico a tappe${topic.isEmpty ? '' : ' su: $topic'}. '
            'JSON: {"titolo":"…","paziente":"presentazione iniziale (età, contesto, parametri)",'
            '"tappe":[{"situazione":"cosa succede ora","domanda":"cosa fai?","opzioni":[{"testo":"…","giusta":true,"spiegazione":"perché, con il riferimento agli appunti"}]}],'
            '"da_ricordare":["…"]}. 4–6 tappe, 3–4 opzioni per tappa, una sola giusta. Dosi e numeri solo se sono negli appunti.\n\nAPPUNTI:\n$text',
      );
    });
    if (raw == null || !context.mounted) return;
    Map<String, dynamic> c;
    try {
      c = Map<String, dynamic>.from(jsonDecode(_cleanJson(raw)) as Map);
      if ((c['tappe'] as List?)?.isEmpty ?? true) throw 'vuoto';
    } catch (_) {
      _snack(context, 'Gemini non ha preparato un caso valido: riprova');
      return;
    }
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => _CaseScreen(c: c)));
  }
}

class _CaseScreen extends StatefulWidget {
  const _CaseScreen({required this.c});
  final Map<String, dynamic> c;
  @override
  State<_CaseScreen> createState() => _CaseScreenState();
}

class _CaseScreenState extends State<_CaseScreen> {
  int _step = 0;
  int? _picked;
  int _right = 0;
  final _log = <String>[];

  List get _steps => widget.c['tappe'] as List;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final done = _step >= _steps.length;
    return Scaffold(
      appBar: AppBar(title: Text('${widget.c['titolo'] ?? 'Caso clinico'}')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          color: cs.surfaceContainerHigh,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Text('${widget.c['paziente'] ?? ''}', style: Theme.of(context).textTheme.bodyLarge),
          ),
        ),
        const SizedBox(height: 8),
        for (final l in _log)
          Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text(l, style: TextStyle(color: cs.onSurfaceVariant))),
        if (!done) ..._stepView(Map<String, dynamic>.from(_steps[_step] as Map), cs),
        if (done) ...[
          const SizedBox(height: 12),
          Text('Fine del caso: $_right su ${_steps.length} scelte giuste', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text('Da ricordare', style: TextStyle(fontWeight: FontWeight.w700)),
          for (final p in (widget.c['da_ricordare'] as List? ?? const [])) Text('• $p'),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.replay),
            label: const Text('Rifai il caso'),
            onPressed: () => setState(() {
              _step = 0;
              _picked = null;
              _right = 0;
              _log.clear();
            }),
          ),
        ],
      ]),
    );
  }

  List<Widget> _stepView(Map<String, dynamic> s, ColorScheme cs) {
    final opts = [for (final o in (s['opzioni'] as List? ?? const [])) Map<String, dynamic>.from(o as Map)];
    return [
      const SizedBox(height: 8),
      Text('Tappa ${_step + 1} di ${_steps.length}', style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      Text('${s['situazione'] ?? ''}', style: Theme.of(context).textTheme.bodyLarge),
      const SizedBox(height: 8),
      Text('${s['domanda'] ?? 'Cosa fai?'}', style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      for (var i = 0; i < opts.length; i++)
        Card(
          color: _picked == null
              ? null
              : opts[i]['giusta'] == true
                  ? const Color(0xFFDFF3E4)
                  : (i == _picked ? const Color(0xFFFBE0E0) : null),
          child: ListTile(
            title: Text('${opts[i]['testo']}'),
            subtitle: _picked == null || (i != _picked && opts[i]['giusta'] != true) ? null : Text('${opts[i]['spiegazione'] ?? ''}'),
            onTap: _picked != null
                ? null
                : () => setState(() {
                      _picked = i;
                      if (opts[i]['giusta'] == true) _right++;
                    }),
          ),
        ),
      if (_picked != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FilledButton(
            onPressed: () => setState(() {
              final ok = opts[_picked!]['giusta'] == true;
              _log.add('${ok ? '✓' : '✗'} Tappa ${_step + 1}: ${opts[_picked!]['testo']}');
              _step++;
              _picked = null;
            }),
            child: Text(_step + 1 < _steps.length ? 'Avanti' : 'Vedi il riepilogo'),
          ),
        ),
    ];
  }
}

// =============================================================================
// 137. Richiamo attivo: ricostruisci la pagina a memoria e poi confronta

class RecallCompare {
  static Future<void> show(BuildContext context, PageModel original, PageModel recall, MediaCache media) async {
    final imgs = await withProgress(context, 'Preparo il confronto…', () async {
      final a = await NotebookMaterial.renderPagePng(original, media, 1100);
      final b = await NotebookMaterial.renderPagePng(recall, media, 1100);
      return (a, b);
    });
    if (imgs == null || imgs.$1 == null || imgs.$2 == null || !context.mounted) return;
    String? feedback;
    var busy = false;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (c) => StatefulBuilder(builder: (c, setS) {
        final wide = MediaQuery.of(c).size.width > 700;
        final a = Column(children: [const Text('Originale', style: TextStyle(fontWeight: FontWeight.w700)), Image.memory(imgs.$1!)]);
        final b = Column(children: [const Text('A memoria', style: TextStyle(fontWeight: FontWeight.w700)), Image.memory(imgs.$2!)]);
        return Scaffold(
          appBar: AppBar(title: const Text('Confronto')),
          body: ListView(padding: const EdgeInsets.all(12), children: [
            if (feedback != null)
              Card(
                color: Theme.of(c).colorScheme.secondaryContainer,
                child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(feedback!)),
              ),
            if (feedback == null)
              FilledButton.icon(
                icon: busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.auto_awesome),
                label: const Text('Cosa ho dimenticato? (AI)'),
                onPressed: busy
                    ? null
                    : () async {
                        setS(() => busy = true);
                        try {
                          final both = await _sideBySide(imgs.$1!, imgs.$2!);
                          feedback = await AiQuick.ask(
                              'Sei un tutor che aiuta a ripassare. Rispondi in italiano, breve e concreto.',
                              'A sinistra la pagina originale degli appunti, a destra quella che ho riscritto a memoria. '
                              'Dimmi: 1) cosa ho ricordato bene, 2) cosa ho dimenticato (elenco), 3) eventuali errori o numeri sbagliati. '
                              'Non giudicare la calligrafia.',
                              png: both);
                        } catch (e) {
                          feedback = 'Non sono riuscito a confrontare: $e';
                        }
                        setS(() => busy = false);
                      },
              ),
            const SizedBox(height: 8),
            if (wide)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: a), const SizedBox(width: 8), Expanded(child: b)])
            else ...[
              a,
              const SizedBox(height: 12),
              b
            ],
          ]),
        );
      }),
    ));
  }

  static Future<Uint8List> _sideBySide(Uint8List a, Uint8List b) async {
    final ia = await decodeImageFromList(a), ib = await decodeImageFromList(b);
    final h = math.max(ia.height, ib.height).toDouble();
    final rec = PictureRecorder();
    final cv = Canvas(rec);
    cv.drawRect(Rect.fromLTWH(0, 0, (ia.width + ib.width + 20).toDouble(), h), Paint()..color = Colors.white);
    cv.drawImage(ia, Offset.zero, Paint());
    cv.drawImage(ib, Offset(ia.width + 20.0, 0), Paint());
    final img = await rec.endRecording().toImage(ia.width + ib.width + 20, h.toInt());
    final bd = await img.toByteData(format: ImageByteFormat.png);
    return bd!.buffer.asUint8List();
  }
}

// =============================================================================
// 138. Avviso quando esce una versione nuova delle tue linee guida (ricerca Google di Gemini)

class GuidelineUpdates {
  /// {id quaderno: {c: controllato (ms), n: c'è una versione nuova, i: informazioni}}
  static Future<Map<String, dynamic>> results() async {
    final st = await Storage.instance.loadSettings();
    return Map<String, dynamic>.from((st['glUpd'] as Map?) ?? {});
  }

  /// Controlla i titoli (solo i titoli escono dal telefono). [force]: anche se controllati da poco.
  static Future<int> check({bool force = false, void Function(int, int)? progress}) async {
    final list = await GuidelinesView.list();
    final res = await results();
    final now = DateTime.now().millisecondsSinceEpoch;
    var found = 0, k = 0;
    for (final g in list) {
      k++;
      progress?.call(k, list.length);
      final prev = res[g.$1] as Map?;
      if (!force && prev != null && now - ((prev['c'] as num?) ?? 0) < 7 * 86400000) {
        if (prev['n'] == true) found++;
        continue;
      }
      try {
        final out = await AiQuick.ask(
          'Controlli se una linea guida medica ha una versione più recente. Usa la ricerca. Rispondi in italiano su UNA riga.',
          'Linea guida: "${g.$2}"${g.$3 == null ? '' : ' (anno ${g.$3})'}. Esiste una versione o un aggiornamento più recente pubblicato '
              'dalla stessa società (o che la sostituisce)? Rispondi esattamente in uno di questi formati:\n'
              'NUOVA | anno | titolo breve | società | link\nNESSUNA\nNON SO',
          search: true,
        );
        final line = out.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => 'NON SO').trim();
        final isNew = line.toUpperCase().startsWith('NUOVA');
        int? ny;
        if (isNew) ny = int.tryParse(line.split('|').elementAtOrNull(1)?.trim() ?? '');
        final reallyNew = isNew && (g.$3 == null || ny == null || ny > g.$3!);
        res[g.$1] = {'c': now, 'n': reallyNew, 'i': reallyNew ? line.replaceFirst(RegExp(r'^NUOVA\s*\|\s*', caseSensitive: false), '') : ''};
        if (reallyNew) found++;
      } catch (e) {
        if (e is NeedsGeminiKey) rethrow;
      }
    }
    await Storage.instance.saveSettings({'glUpd': res, 'glUpdAt': now});
    return found;
  }

  /// All'avvio, una volta a settimana e senza disturbare: avvisa solo se trova qualcosa di nuovo.
  static Future<void> autoCheck() async {
    try {
      final st = await Storage.instance.loadSettings();
      if (st['glAuto'] == false || ((st['geminiKey'] as String?) ?? '').isEmpty) return;
      final last = (st['glUpdAt'] as num?)?.toInt() ?? 0;
      if (DateTime.now().millisecondsSinceEpoch - last < 7 * 86400000) return;
      if ((await GuidelinesView.list()).isEmpty) return;
      final before = (await results()).values.where((v) => (v as Map)['n'] == true).length;
      final n = await check();
      if (n > before) {
        await StudyReminder.once(7590, 'Linee guida', n == 1 ? 'C\'è una versione nuova di una tua linea guida' : 'Ci sono versioni nuove di $n tue linee guida',
            DateTime.now().add(const Duration(seconds: 5)));
      }
    } catch (_) {}
  }
}

// =============================================================================
// 139. Parola sentita in reparto: la detti in tedesco e diventa una carta (anche in Servus)

class WardWords {
  static const _servus = MethodChannel('folio/servus');

  static Future<void> run(BuildContext context, {String? notebookId}) async {
    String heard = '';
    final done = Completer<String?>();
    final ok = await Dictation.start((w, fin) {
      heard = w;
      if (fin && !done.isCompleted) done.complete(w);
    }, locale: 'de_AT');
    if (!ok) {
      if (context.mounted) _snack(context, 'Microfono non disponibile');
      return;
    }
    if (!context.mounted) return;
    final said = await showDialog<String>(
      context: context,
      builder: (c) {
        done.future.then((v) {
          if (c.mounted) Navigator.of(c).pop(v);
        });
        return AlertDialog(
          title: const Text('Di\' la parola in tedesco'),
          content: const Row(children: [
            Icon(Icons.mic_rounded, color: Color(0xFFD0393B)),
            SizedBox(width: 12),
            Expanded(child: Text('es. "Nüchternheit", "Narkoseaufklärung"…')),
          ]),
          actions: [
            TextButton(
                onPressed: () {
                  Dictation.stop();
                  Navigator.pop(c, heard);
                },
                child: const Text('Fatto')),
          ],
        );
      },
    );
    Dictation.stop();
    if (said == null || said.trim().isEmpty || !context.mounted) return;
    final word = TextEditingController(text: said.trim());
    // controllo/correggo quello che ha capito il microfono
    final fixed = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Ho capito bene?'),
        content: TextField(controller: word, autofocus: true, decoration: const InputDecoration(helperText: 'Correggi se serve')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, word.text.trim()), child: const Text('Traduci')),
        ],
      ),
    );
    if (fixed == null || fixed.isEmpty || !context.mounted) return;
    final raw = await withProgress(context, 'Traduco…', () async {
      return AiQuick.ask(
        'Sei un insegnante di tedesco medico (Austria). Rispondi solo con JSON.',
        'Parola o espressione sentita in un ospedale di Vienna: "$fixed". JSON: {"de":"forma corretta con articolo se è un nome (es. die Nüchternheit)",'
            '"it":"traduzione italiana","plurale":"plurale o vuoto","esempio":"frase d\'esempio breve in tedesco in contesto ospedaliero",'
            '"esempio_it":"traduzione della frase"}',
      );
    });
    if (raw == null || !context.mounted) return;
    Map<String, dynamic> j;
    try {
      j = Map<String, dynamic>.from(jsonDecode(_cleanJson(raw)) as Map);
    } catch (_) {
      _snack(context, 'Non sono riuscito a tradurla: riprova');
      return;
    }
    final de = '${j['de'] ?? fixed}', it = '${j['it'] ?? ''}', ex = '${j['esempio'] ?? ''}';
    final save = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(de),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(it, style: const TextStyle(fontSize: 18)),
          if ('${j['plurale'] ?? ''}'.isNotEmpty) Text('Plurale: ${j['plurale']}'),
          const SizedBox(height: 8),
          if (ex.isNotEmpty) Text(ex, style: const TextStyle(fontStyle: FontStyle.italic)),
          if ('${j['esempio_it'] ?? ''}'.isNotEmpty) Text('${j['esempio_it']}'),
        ]),
        actions: [
          IconButton(onPressed: () => ReadAloud.speakGerman(de), icon: const Icon(Icons.volume_up)),
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Salva')),
        ],
      ),
    );
    if (save != true || !context.mounted) return;
    await VocabStore.add(de, it, grammar: '${j['plurale'] ?? ''}', example: ex);
    if (notebookId != null) await addFlashcards(notebookId, [(de, '$it${ex.isEmpty ? '' : '\n$ex'}')]);
    var servus = '';
    if (!kIsWeb && Platform.isAndroid) {
      try {
        if (await _servus.invokeMethod<bool>('installed') == true) {
          final r = '${await _servus.invokeMethod('addWord', {'de': de, 'it': it, 'ex': ex})}';
          servus = r == 'ok' ? ' e in Servus Deutsch' : r == 'opened' ? ' (Servus aperto per aggiungerla)' : '';
        }
      } catch (_) {}
    }
    if (context.mounted) _snack(context, '«$de» salvata nel Vocabolario$servus');
  }
}
