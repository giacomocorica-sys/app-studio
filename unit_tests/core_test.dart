// Test automatici delle funzioni principali (girano a ogni build web).
import 'dart:typed_data';

import 'package:app_studio/german_units.dart';
import 'package:app_studio/lecture.dart';
import 'package:app_studio/reading_modes.dart';
import 'package:app_studio/v32_tools.dart';
import 'package:app_studio/v33_tools.dart';
import 'package:app_studio/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Audio delle lezioni', () {
    test('WAV: intestazione e durata', () {
      final pcm = Int16List(16000 * 3); // 3 secondi
      final w = wavFromPcm(pcm, 16000);
      expect(String.fromCharCodes(w.sublist(0, 4)), 'RIFF');
      expect(w.length, 44 + pcm.lengthInBytes);
      expect(wavDurationMs(w), 3000);
    });

    test('Mix di computer e microfono', () {
      final a = wavFromPcm(Int16List.fromList([1000, 2000, 30000]), 16000);
      final b = wavFromPcm(Int16List.fromList([1000, 1000, 30000, 500]), 16000);
      final m = mixWav(a, b);
      final bd = ByteData.sublistView(m, 44);
      expect(bd.lengthInBytes ~/ 2, 4); // la più lunga
      expect(bd.getInt16(0, Endian.little), 1800); // 1000 + 0,8 × 1000
      expect(bd.getInt16(4, Endian.little), 32767); // niente overflow
      expect(bd.getInt16(6, Endian.little), 400);
    });

    test('Mix con un solo flusso', () {
      final a = wavFromPcm(Int16List.fromList([5, 6, 7]), 16000);
      expect(mixWav(a, null).length, 44 + 6);
      expect(mixWav(null, a).length, 44 + 6);
    });

    test('Pause lunghe trovate', () {
      final pcm = Int16List(16000 * 6);
      for (var i = 0; i < 16000; i++) {
        pcm[i] = (i % 2 == 0) ? 8000 : -8000; // 1 s di suono
      }
      for (var i = 16000 * 5; i < 16000 * 6; i++) {
        pcm[i] = (i % 2 == 0) ? 8000 : -8000; // suono finale
      }
      final s = findSilences(wavFromPcm(pcm, 16000));
      expect(s.length, 1);
      expect(s.first.$1, closeTo(1000, 60));
      expect(s.first.$2, closeTo(5000, 60));
    });

    test('Tipo di file', () {
      expect(audioMimeOf('a.WAV'), 'audio/wav');
      expect(audioMimeOf('lezione.mp4'), 'video/mp4');
      expect(audioMimeOf('x.m4a'), 'audio/mp4');
      expect(audioMimeOf('meet.webm'), 'video/webm');
    });
  });

  group('Colori di lettura', () {
    test('Intensità 0 = colori originali', () {
      for (final m in ReadingMode.all) {
        expect(ReadingMode.blend(m, 0), ReadingMode.identity);
        expect(ReadingMode.blend(m, 1).length, 20);
      }
    });
    test('Notte: il bianco diventa scuro', () {
      final mtx = ReadingMode.byId('night').matrix;
      final r = mtx[0] * 255 + mtx[1] * 255 + mtx[2] * 255 + mtx[4];
      expect(r, lessThan(40));
    });
    test('Ci sono tutti i colori richiesti', () {
      final ids = ReadingMode.all.map((m) => m.id).toSet();
      expect(ids.containsAll(['sepia', 'cream', 'sage', 'grey', 'night', 'amber']), isTrue);
    });
  });

  group('Privacy e linee guida', () {
    test('Trova date di nascita e nomi con titolo', () {
      final hits = privacyScanForTest('[Pagina 3] Herr Gruber, geb. 12.03.1958, Zimmer 4');
      final kinds = hits.map((h) => h.$1).join(' ');
      expect(kinds, contains('Data'));
      expect(kinds, contains('Titolo'));
      expect(hits.first.$3, 3);
    });
    test('Testo clinico senza dati personali', () {
      expect(privacyScanForTest('[Pagina 1] Propofol 2 mg/kg, rocuronio 0,6 mg/kg').isEmpty, isTrue);
    });
    test('Anno della linea guida', () {
      expect(GuidelinesView.yearOf('ESAIC guideline airway 2019 update 2023'), 2023);
      expect(GuidelinesView.yearOf('Linee guida senza anno'), isNull);
    });
  });

  group('Tedesco', () {
    test('45 lezioni con parole', () {
      expect(germanUnits.length, 45);
      for (final u in germanUnits) {
        expect(u.$3, isNotEmpty);
        for (final w in u.$3) {
          expect(w.contains('|'), isTrue, reason: w);
        }
      }
    });
  });

  group('Versione 3.3', () {
    test('Pulizia spazio: tipi di file', () {
      expect(fileKindOf('a/b/source.PDF'), 'PDF');
      expect(fileKindOf('rec_1.m4a'), 'Audio');
      expect(fileKindOf('lezione.webm'), 'Video');
      expect(fileKindOf('foto.jpeg'), 'Immagini');
      expect(fileKindOf('notebook.json'), 'Altro');
    });

    test('Note a margine: ordine dall\'alto', () {
      final p = PageModel(id: 'p', kind: 'blank', w: 595, h: 842, template: PageTemplate.lines);
      p.items = [
        PageItem(id: 'b', kind: 'mnote', x: 567, y: 300, w: 18, h: 18, text: 'due'),
        PageItem(id: 't', kind: 'text', x: 10, y: 10, w: 50, h: 20, text: 'x'),
        PageItem(id: 'a', kind: 'mnote', x: 567, y: 80, w: 18, h: 18, text: 'uno'),
      ];
      expect(MarginNotes.of(p).map((e) => e.text).toList(), ['uno', 'due']);
    });

    test('Nuovi modelli nei gruppi giusti', () {
      expect(PageTemplate.anDrug.group, 'Anestesia');
      expect(PageTemplate.enVocab.group, 'Inglese');
      expect(PageTemplate.shopping.group, 'Vita');
    });
  });
}
