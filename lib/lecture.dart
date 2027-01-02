import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'ai.dart' show GeminiClient, GeminiError;
import 'io.dart';
import 'paths.dart';
import 'smart_ink.dart' show AiQuick;
import 'storage.dart';

// =============================================================================
// Lezioni online: registrazione dell'audio del PC (qualsiasi app di
// videochiamata), trascrizione lunga (Gemini a pezzi o Whisper offline),
// riassunto strutturato.

String audioMimeOf(String path) {
  final p = path.toLowerCase();
  if (p.endsWith('.wav')) return 'audio/wav';
  if (p.endsWith('.mp3')) return 'audio/mpeg';
  if (p.endsWith('.ogg') || p.endsWith('.oga')) return 'audio/ogg';
  if (p.endsWith('.flac')) return 'audio/flac';
  if (p.endsWith('.webm')) return 'video/webm';
  if (p.endsWith('.mp4') || p.endsWith('.mov') || p.endsWith('.mkv')) return 'video/mp4';
  if (p.endsWith('.aac')) return 'audio/aac';
  return 'audio/mp4'; // m4a
}

/// Audio del computer (Windows): tutto ciò che esce dagli altoparlanti, quindi
/// Zoom, Google Meet, Teams, Webex, Skype, Jitsi, anche nel browser.
class SystemAudio {
  static const _ch = MethodChannel('folio/loopback');
  static bool get available => !kIsWeb && Platform.isWindows;

  static String? _sys, _mic, _out;

  /// Avvia la registrazione; [withMic] aggiunge anche la tua voce.
  static Future<void> start(String outPath, {bool withMic = true}) async {
    final tmp = (await getTemporaryDirectory()).path;
    final id = DateTime.now().millisecondsSinceEpoch;
    _sys = '$tmp/sys_$id.wav';
    _mic = withMic ? '$tmp/mic_$id.wav' : null;
    _out = outPath;
    await _ch.invokeMethod('start', {'sys': _sys, if (_mic != null) 'mic': _mic});
  }

  static Future<void> pause() => _ch.invokeMethod('pause');
  static Future<void> resume() => _ch.invokeMethod('resume');

  /// Ferma e unisce i due flussi in un unico WAV. Ritorna un eventuale avviso.
  static Future<String?> stop() async {
    final r = Map<String, dynamic>.from(await _ch.invokeMethod<Map>('stop') ?? {});
    final sysErr = '${r['sysError'] ?? ''}', micErr = '${r['micError'] ?? ''}';
    final out = _out!;
    final a = File(_sys!), b = _mic == null ? null : File(_mic!);
    Uint8List? sa, sb;
    if (sysErr.isEmpty && await a.exists()) sa = await a.readAsBytes();
    if (b != null && micErr.isEmpty && await b.exists()) sb = await b.readAsBytes();
    if (sa == null && sb == null) throw Exception(sysErr.isNotEmpty ? sysErr : micErr);
    await File(out).writeAsBytes(mixWav(sa, sb));
    for (final f in [a, if (b != null) b]) {
      try {
        await f.delete();
      } catch (_) {}
    }
    if (sysErr.isNotEmpty) return 'Audio del computer non registrato ($sysErr): c\'è solo il microfono';
    if (micErr.isNotEmpty && b != null) return 'Microfono non registrato ($micErr): c\'è solo l\'audio del computer';
    return null;
  }
}

/// Somma due WAV 16 kHz mono 16 bit (uno dei due può mancare).
Uint8List mixWav(Uint8List? a, Uint8List? b) {
  Int16List pcm(Uint8List? w) {
    if (w == null || w.length <= 44) return Int16List(0);
    final bd = ByteData.sublistView(w, 44);
    final n = bd.lengthInBytes ~/ 2;
    final out = Int16List(n);
    for (var i = 0; i < n; i++) {
      out[i] = bd.getInt16(i * 2, Endian.little);
    }
    return out;
  }

  final x = pcm(a), y = pcm(b);
  final n = x.length > y.length ? x.length : y.length;
  final out = Int16List(n);
  for (var i = 0; i < n; i++) {
    // la voce del docente (PC) resta piena, il microfono un po' più basso
    final v = (i < x.length ? x[i] : 0) + (i < y.length ? (y[i] * 0.8).round() : 0);
    out[i] = v.clamp(-32768, 32767);
  }
  return wavFromPcm(out, 16000);
}

Uint8List wavFromPcm(Int16List pcm, int rate) {
  final data = pcm.lengthInBytes;
  final bd = ByteData(44 + data);
  void s(int o, String t) {
    for (var i = 0; i < 4; i++) {
      bd.setUint8(o + i, t.codeUnitAt(i));
    }
  }

  s(0, 'RIFF');
  bd.setUint32(4, 36 + data, Endian.little);
  s(8, 'WAVE');
  s(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, 1, Endian.little);
  bd.setUint32(24, rate, Endian.little);
  bd.setUint32(28, rate * 2, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  s(36, 'data');
  bd.setUint32(40, data, Endian.little);
  final out = bd.buffer.asUint8List();
  out.setRange(44, 44 + data, pcm.buffer.asUint8List(pcm.offsetInBytes, data));
  return out;
}

/// Durata (ms) di un WAV PCM, se si può leggere dall'intestazione.
int? wavDurationMs(Uint8List w) {
  if (w.length < 44 || String.fromCharCodes(w.sublist(0, 4)) != 'RIFF') return null;
  final bd = ByteData.sublistView(w);
  final rate = bd.getUint32(24, Endian.little), bps = bd.getUint32(28, Endian.little);
  if (rate == 0 || bps == 0) return null;
  return ((w.length - 44) * 1000 / bps).round();
}

/// Annullamento cooperativo dei lavori lunghi.
class CancelToken {
  bool cancelled = false;
}

// -----------------------------------------------------------------------------
// Trascrizione lunga con Gemini: il file si carica una volta sola (Files API,
// fino a 2 GB) e poi si chiede la trascrizione a pezzi di 20 minuti, così non
// c'è limite di durata e il testo non si tronca.

class LongTranscriber {
  static const segMin = 20;

  static Future<String> _upload(GeminiClient g, Uint8List bytes, String mime, String name) async {
    final start = await http.post(
      Uri.parse('https://generativelanguage.googleapis.com/upload/v1beta/files?key=${g.apiKey}'),
      headers: {
        'X-Goog-Upload-Protocol': 'resumable',
        'X-Goog-Upload-Command': 'start',
        'X-Goog-Upload-Header-Content-Length': '${bytes.length}',
        'X-Goog-Upload-Header-Content-Type': mime,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'file': {'display_name': name}
      }),
    );
    if (start.statusCode != 200) throw GeminiError.from(start);
    final url = start.headers['x-goog-upload-url'];
    if (url == null) throw GeminiError('Caricamento non avviato');
    final up = await http
        .post(Uri.parse(url),
            headers: {
              'Content-Length': '${bytes.length}',
              'X-Goog-Upload-Offset': '0',
              'X-Goog-Upload-Command': 'upload, finalize',
            },
            body: bytes)
        .timeout(const Duration(minutes: 20));
    if (up.statusCode != 200) throw GeminiError.from(up);
    final file = (jsonDecode(up.body) as Map)['file'] as Map;
    var state = '${file['state']}';
    final fname = '${file['name']}';
    // audio e video vengono "preparati" da Google prima dell'uso
    for (var i = 0; i < 120 && state == 'PROCESSING'; i++) {
      await Future<void>.delayed(const Duration(seconds: 3));
      final r = await http.get(Uri.parse('${GeminiClient.base}/$fname?key=${g.apiKey}'));
      if (r.statusCode == 200) state = '${(jsonDecode(r.body) as Map)['state']}';
    }
    if (state == 'FAILED') throw GeminiError('Google non è riuscito a leggere il file audio/video');
    return '${file['uri']}';
  }

  static String _mmss(int min) => '${min.toString().padLeft(2, '0')}:00';

  /// Trascrive tutto il file. [durationMs] se nota (altrimenti va avanti finché
  /// Gemini segnala la fine). [onProgress] riceve un testo da mostrare.
  static Future<String> transcribe(Uint8List bytes, String mime,
      {int? durationMs, void Function(String)? onProgress, CancelToken? cancel, String name = 'lezione'}) async {
    final g = await AiQuick.client();
    // file corti: una sola richiesta, senza caricamento
    if (bytes.length < 14 * 1024 * 1024 && (durationMs == null || durationMs < 18 * 60000)) {
      onProgress?.call('Trascrivo la registrazione…');
      return AiQuick.ask(
        'Trascrivi registrazioni audio di lezioni e riunioni in modo fedele.',
        'Trascrivi questa registrazione nella lingua parlata. Metti un riferimento di tempo [mm:ss] '
            'all\'inizio di ogni paragrafo. Se parlano più persone, indica chi parla come "Relatore 1:", '
            '"Relatore 2:" (o il nome, se viene detto). Rispondi solo con la trascrizione.',
        audio: bytes,
        audioMime: mime,
      );
    }
    onProgress?.call('Carico la registrazione su Gemini…');
    final uri = await _upload(g, bytes, mime, name);
    final parts = <String>[];
    final total = durationMs == null ? null : (durationMs / 60000).ceil();
    for (var from = 0; from < 24 * 60; from += segMin) {
      if (cancel?.cancelled ?? false) break;
      if (total != null && from >= total) break;
      final to = from + segMin;
      onProgress?.call(total == null
          ? 'Trascrivo dal minuto $from…'
          : 'Trascrivo i minuti $from–${to > total ? total : to} di $total…');
      String out = '';
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          out = await g.generate(system: 'Trascrivi registrazioni di lezioni e riunioni in modo fedele e completo.', history: [
            {
              'role': 'user',
              'parts': [
                {
                  'text': 'Trascrivi SOLO la parte della registrazione da ${_mmss(from)} a ${_mmss(to)}, parola per parola, '
                      'nella lingua parlata. Metti [mm:ss] (tempo dall\'inizio del file) all\'inizio di ogni paragrafo. '
                      'Se parlano più persone indica "Relatore 1:", "Relatore 2:" (o il nome se viene detto), in modo '
                      'coerente con le parti precedenti. Se la registrazione finisce prima di ${_mmss(to)}, alla fine '
                      'scrivi su una riga a parte [FINE]. Se in questo intervallo non c\'è più audio, scrivi solo [FINE].'
                },
                {
                  'file_data': {'mime_type': mime, 'file_uri': uri}
                },
              ]
            }
          ]);
          break;
        } on GeminiError catch (e) {
          // limite al minuto del piano gratuito: aspetto e riprovo
          if (attempt == 2 || !'$e'.contains('429')) rethrow;
          onProgress?.call('Pausa di un minuto (limite del piano gratuito)…');
          await Future<void>.delayed(const Duration(seconds: 61));
        }
      }
      final done = out.contains('[FINE]');
      final text = out.replaceAll('[FINE]', '').trim();
      if (text.isNotEmpty) parts.add(text);
      if (done) break;
    }
    return parts.join('\n\n');
  }

  /// Riassunto strutturato della lezione (markdown).
  static Future<String> summarize(String transcript) => AiQuick.ask(
        'Riassumi lezioni universitarie e mediche in italiano, in modo chiaro e fedele. Non inventare nulla.',
        'Dalla trascrizione qui sotto prepara appunti di studio in markdown con queste sezioni:\n'
            '# titolo della lezione\n'
            '## Punti chiave (elenco)\n'
            '## Definizioni (termine: definizione)\n'
            '## Numeri, dosi e valori citati (con unità esatte e il riferimento [mm:ss])\n'
            '## Possibili domande d\'esame (5–10)\n'
            '## Da approfondire o cose da fare\n'
            'Riporta dosi e numeri esattamente come detti; se qualcosa non è chiaro scrivi "(da verificare)".\n\n'
            '$transcript',
      );

  /// Flashcard (domanda, risposta) dalla trascrizione.
  static Future<List<(String, String)>> flashcards(String transcript) async {
    final out = await AiQuick.ask(
      'Crei flashcard di studio fedeli al testo, in italiano.',
      'Crea da 10 a 25 flashcard dai concetti più importanti di questa lezione. Rispondi SOLO con JSON: '
          '[{"q":"domanda","a":"risposta breve"}]\n\n${transcript.length > 60000 ? transcript.substring(0, 60000) : transcript}',
    );
    final s = out.indexOf('['), e = out.lastIndexOf(']');
    if (s < 0 || e <= s) return const [];
    try {
      return [
        for (final m in jsonDecode(out.substring(s, e + 1)) as List)
          if (m is Map && '${m['q'] ?? ''}'.trim().isNotEmpty) ('${m['q']}'.trim(), '${m['a'] ?? ''}'.trim())
      ];
    } catch (_) {
      return const [];
    }
  }
}

/// Aggiunge flashcard al file del quaderno (stesso formato della scheda AI).
Future<int> addFlashcards(String nbId, List<(String, String)> cards, {int page = 0}) async {
  final f = File('${(await Storage.instance.dirOf(nbId)).path}/flashcards.json');
  final list = <dynamic>[];
  try {
    if (await f.exists()) list.addAll(jsonDecode(await f.readAsString()) as List);
  } catch (_) {}
  final have = {for (final m in list) if (m is Map) '${m['q']}'.toLowerCase()};
  var n = 0;
  for (final c in cards) {
    if (have.contains(c.$1.toLowerCase())) continue;
    list.add({'q': c.$1, 'a': c.$2, 'p': page, 'e': 2.5, 'i': 0, 'r': 0, 'd': 0});
    n++;
  }
  await f.writeAsString(jsonEncode(list));
  return n;
}

// -----------------------------------------------------------------------------
// Whisper offline sul PC (whisper.cpp): niente esce dal computer.

class WhisperLocal {
  static bool get available => !kIsWeb && Platform.isWindows;

  static const models = {
    'base': ('Veloce (142 MB)', 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin'),
    'small': ('Più precisa (466 MB)', 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.bin'),
  };
  static const _binZip = 'https://github.com/ggml-org/whisper.cpp/releases/download/v1.7.6/whisper-bin-x64.zip';
  static const _ffmpegZip = 'https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-lgpl.zip';

  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/whisper');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<File?> _find(Directory d, List<String> names) async {
    if (!await d.exists()) return null;
    await for (final e in d.list(recursive: true)) {
      if (e is File && names.contains(e.uri.pathSegments.last.toLowerCase())) return e;
    }
    return null;
  }

  static Future<bool> ready(String model) async {
    final d = await _dir();
    return await _find(d, const ['whisper-cli.exe', 'main.exe']) != null && await File('${d.path}/ggml-$model.bin').exists();
  }

  static Future<void> _download(String url, File to, void Function(String)? onProgress, String label) async {
    final req = http.Request('GET', Uri.parse(url));
    final res = await http.Client().send(req);
    if (res.statusCode != 200) throw Exception('Download non riuscito ($label): ${res.statusCode}');
    final total = res.contentLength ?? 0;
    final tmp = File('${to.path}.part');
    final sink = tmp.openWrite();
    var got = 0, last = 0;
    await for (final c in res.stream) {
      sink.add(c);
      got += c.length;
      if (total > 0 && got - last > total ~/ 50) {
        last = got;
        onProgress?.call('Scarico $label… ${(got * 100 / total).round()}%');
      }
    }
    await sink.close();
    await tmp.rename(to.path);
  }

  static Future<void> _unzip(File zip, Directory to) async {
    final a = ZipDecoder().decodeBytes(await zip.readAsBytes());
    for (final f in a.files) {
      final out = '${to.path}/${f.name}';
      if (f.isFile) {
        await File(out).create(recursive: true);
        await File(out).writeAsBytes(f.content as List<int>);
      } else {
        await Directory(out).create(recursive: true);
      }
    }
    await zip.delete();
  }

  /// Scarica programma e modello la prima volta (poi resta sul PC).
  static Future<File> _prepare(String model, void Function(String)? onProgress) async {
    final d = await _dir();
    var exe = await _find(d, const ['whisper-cli.exe', 'main.exe']);
    if (exe == null) {
      final z = File('${d.path}/bin.zip');
      await _download(_binZip, z, onProgress, 'Whisper');
      await _unzip(z, Directory('${d.path}/bin'));
      exe = await _find(d, const ['whisper-cli.exe', 'main.exe']);
      if (exe == null) throw Exception('Programma Whisper non trovato dopo il download');
    }
    final m = File('${d.path}/ggml-$model.bin');
    if (!await m.exists()) await _download(models[model]!.$2, m, onProgress, 'il modello ${models[model]!.$1}');
    return exe;
  }

  static Future<File> _ffmpeg(void Function(String)? onProgress) async {
    final d = await _dir();
    var exe = await _find(d, const ['ffmpeg.exe']);
    if (exe != null) return exe;
    final z = File('${d.path}/ffmpeg.zip');
    await _download(_ffmpegZip, z, onProgress, 'il convertitore audio');
    await _unzip(z, Directory('${d.path}/ffmpeg'));
    exe = await _find(d, const ['ffmpeg.exe']);
    if (exe == null) throw Exception('Convertitore audio non trovato');
    return exe;
  }

  /// Trascrive offline. Ritorna il testo con [mm:ss] a ogni frase.
  static Future<String> transcribe(String path,
      {String model = 'small', void Function(String)? onProgress, CancelToken? cancel}) async {
    final exe = await _prepare(model, onProgress);
    final d = await _dir();
    var wav = path;
    File? tmp;
    // whisper.cpp vuole WAV a 16 kHz: converto tutto il resto (m4a, mp4, webm…)
    if (!path.toLowerCase().endsWith('.wav')) {
      final ff = await _ffmpeg(onProgress);
      tmp = File('${(await getTemporaryDirectory()).path}/whisper_${DateTime.now().millisecondsSinceEpoch}.wav');
      onProgress?.call('Preparo l\'audio…');
      final r = await Process.run(ff.path, ['-y', '-i', path, '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le', tmp.path]);
      if (r.exitCode != 0) throw Exception('Conversione audio non riuscita');
      wav = tmp.path;
    }
    onProgress?.call('Trascrivo sul PC (può volerci quanto la durata della lezione)…');
    final threads = (Platform.numberOfProcessors - 1).clamp(1, 8);
    final p = await Process.start(exe.path, ['-m', '${d.path}/ggml-$model.bin', '-f', wav, '-l', 'auto', '-t', '$threads', '-pp'],
        workingDirectory: exe.parent.path);
    final buf = StringBuffer();
    final err = StringBuffer();
    final line = RegExp(r'^\[(\d+):(\d+):(\d+)\.\d+ --> [^\]]+\]\s*(.*)$');
    final done = Completer<void>();
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      final m = line.firstMatch(l.trim());
      if (m == null) return;
      final min = int.parse(m.group(1)!) * 60 + int.parse(m.group(2)!);
      final t = m.group(4)!.trim();
      if (t.isEmpty) return;
      buf.writeln('[${min.toString().padLeft(2, '0')}:${m.group(3)}] $t');
      onProgress?.call('Trascrivo sul PC… arrivato a ${min.toString().padLeft(2, '0')}:${m.group(3)}');
    }, onDone: () => done.complete());
    p.stderr.transform(utf8.decoder).listen((l) {
      err.write(l);
      final pr = RegExp(r'progress\s*=\s*(\d+)%').firstMatch(l);
      if (pr != null) onProgress?.call('Trascrivo sul PC… ${pr.group(1)}%');
    });
    final watcher = Timer.periodic(const Duration(seconds: 1), (_) {
      if (cancel?.cancelled ?? false) p.kill();
    });
    final code = await p.exitCode;
    watcher.cancel();
    await done.future;
    try {
      await tmp?.delete();
    } catch (_) {}
    if (cancel?.cancelled ?? false) throw Exception('Trascrizione annullata');
    if (code != 0 && buf.isEmpty) {
      final e = err.toString();
      throw Exception('Whisper non è riuscito a trascrivere${e.isEmpty ? '' : ': ${e.length > 300 ? e.substring(e.length - 300) : e}'}');
    }
    return buf.toString().trim();
  }
}

/// Pause lunghe (>1,5 s di quasi silenzio) in un WAV 16 bit mono: [inizio, fine) in ms.
List<(int, int)> findSilences(Uint8List w, {int minMs = 1500}) {
  if (w.length <= 44) return const [];
  final bd = ByteData.sublistView(w);
  final rate = bd.getUint32(24, Endian.little);
  if (rate == 0) return const [];
  final win = rate ~/ 20; // 50 ms
  final n = (w.length - 44) ~/ 2;
  final out = <(int, int)>[];
  int? start;
  for (var i = 0; i + win <= n; i += win) {
    var sum = 0.0;
    for (var k = 0; k < win; k += 4) {
      final v = bd.getInt16(44 + (i + k) * 2, Endian.little);
      sum += v * v;
    }
    final rms = math.sqrt(sum / (win / 4));
    final ms = i * 1000 ~/ rate;
    if (rms < 300) {
      start ??= ms;
    } else if (start != null) {
      if (ms - start >= minMs) out.add((start, ms));
      start = null;
    }
  }
  return out;
}


/// Il pezzo di trascrizione intorno al momento [ms] (usa i riferimenti [mm:ss] o [h:mm:ss]).
String transcriptAround(String transcript, int ms, {int before = 30000, int after = 90000}) {
  final re = RegExp(r'\[(?:(\d+):)?(\d+):(\d{2})(?:\.\d+)?\]');
  final lines = transcript.split('\n');
  var cur = -1;
  final out = StringBuffer();
  for (final l in lines) {
    final m = re.firstMatch(l);
    if (m != null) {
      final h = int.tryParse(m.group(1) ?? '0') ?? 0;
      cur = ((h * 60 + int.parse(m.group(2)!)) * 60 + int.parse(m.group(3)!)) * 1000;
    }
    if (cur >= 0 && cur >= ms - before && cur <= ms + after) out.writeln(l);
  }
  return out.toString();
}
