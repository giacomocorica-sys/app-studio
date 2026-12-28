import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

/// Tipi di penna disponibili. L'ordine è quello mostrato nel menu.
enum PenType {
  fountain,
  ballpoint,
  gel,
  pencil,
  calligraphy,
  brush,
  marker,
  technical,
  highlighter,
}

extension PenTypeInfo on PenType {
  String get label {
    switch (this) {
      case PenType.fountain:
        return 'Stilografica';
      case PenType.ballpoint:
        return 'Biro';
      case PenType.gel:
        return 'Gel / fineliner';
      case PenType.pencil:
        return 'Matita';
      case PenType.calligraphy:
        return 'Calligrafica';
      case PenType.brush:
        return 'Pennello';
      case PenType.marker:
        return 'Pennarello';
      case PenType.technical:
        return 'Penna tecnica';
      case PenType.highlighter:
        return 'Evidenziatore';
    }
  }

  String get hint {
    switch (this) {
      case PenType.fountain:
        return 'Il tratto cambia con pressione e velocità';
      case PenType.ballpoint:
        return 'Tratto sottile e uniforme';
      case PenType.gel:
        return 'Tratto pieno e netto';
      case PenType.pencil:
        return 'Grana della carta, sfuma con l\'inclinazione';
      case PenType.calligraphy:
        return 'Punta piatta: lo spessore segue la direzione';
      case PenType.brush:
        return 'Morbido, molto sensibile alla pressione';
      case PenType.marker:
        return 'Largo e coprente';
      case PenType.technical:
        return 'Spessore costante, ideale per schemi';
      case PenType.highlighter:
        return 'Trasparente, non copre il testo';
    }
  }

  double get defaultWidth {
    switch (this) {
      case PenType.fountain:
        return 2.2;
      case PenType.ballpoint:
        return 1.4;
      case PenType.gel:
        return 1.8;
      case PenType.pencil:
        return 1.6;
      case PenType.calligraphy:
        return 4.5;
      case PenType.brush:
        return 5.0;
      case PenType.marker:
        return 6.0;
      case PenType.technical:
        return 1.0;
      case PenType.highlighter:
        return 14.0;
    }
  }

  static PenType fromName(String? n) => PenType.values
      .firstWhere((e) => e.name == n, orElse: () => PenType.ballpoint);
}

/// Un tratto: punti salvati come lista piatta [x, y, pressione, inclinazione, ms, ...]
/// in coordinate della pagina (punti tipografici, 1/72 di pollice).
class Stroke {
  Stroke({
    required this.id,
    required this.type,
    required this.color,
    required this.width,
    required this.opacity,
    required this.pts,
    this.st = 0,
    this.by = '',
  });

  /// Chi ha scritto il tratto (quaderni condivisi).
  final String by;

  static const int stride = 5;

  /// Momento di inizio del tratto (ms dal 1970), per riascoltare le note vocali.
  final int st;

  final String id;
  final PenType type;
  final int color;
  final double width;
  final double opacity;
  final List<double> pts;

  int get length => pts.length ~/ stride;
  double x(int i) => pts[i * stride];
  double y(int i) => pts[i * stride + 1];
  double p(int i) => pts[i * stride + 2];
  double tilt(int i) => pts[i * stride + 3];
  double t(int i) => pts[i * stride + 4];

  /// Rettangolo che contiene il tratto (con margine dello spessore).
  List<double> bounds() {
    if (length == 0) return [0, 0, 0, 0];
    double minX = double.infinity, minY = double.infinity;
    double maxX = -double.infinity, maxY = -double.infinity;
    for (var i = 0; i < length; i++) {
      minX = math.min(minX, x(i));
      minY = math.min(minY, y(i));
      maxX = math.max(maxX, x(i));
      maxY = math.max(maxY, y(i));
    }
    final m = width * 2 + 2;
    return [minX - m, minY - m, maxX + m, maxY + m];
  }

  Stroke copyWithPoints(List<double> newPts, String newId) => Stroke(
        id: newId,
        type: type,
        color: color,
        width: width,
        opacity: opacity,
        pts: newPts,
        st: st,
        by: by,
      );

  Stroke withAuthor(String uid) => Stroke(id: id, type: type, color: color, width: width, opacity: opacity, pts: pts, st: st, by: uid);

  Map<String, dynamic> toJson() => {
        'id': id,
        'st': st,
        if (by.isNotEmpty) 'by': by,
        'ty': type.name,
        'c': color,
        'w': width,
        'o': opacity,
        'p': pts.map((v) => (v * 100).roundToDouble() / 100).toList(),
      };

  factory Stroke.fromJson(Map<String, dynamic> j) => Stroke(
        id: j['id'] as String,
        type: PenTypeInfo.fromName(j['ty'] as String?),
        color: (j['c'] as num).toInt(),
        width: (j['w'] as num).toDouble(),
        opacity: (j['o'] as num?)?.toDouble() ?? 1.0,
        pts: (j['p'] as List).map((e) => (e as num).toDouble()).toList(),
        st: (j['st'] as num?)?.toInt() ?? 0,
        by: j['by'] as String? ?? '',
      );
}

/// Modelli di pagina vuota.
enum PageTemplate {
  plain,
  lines,
  narrowLines,
  grid,
  smallGrid,
  dots,
  isometric,
  music,
  calligraphy,
  cornell,
  daily,
  weekly,
  monthly,
  yearly,
  todo,
  habits,
  project,
  meeting,
  budget,
  storyboard,
  sbar,
  deLesson,
  deVocab,
  deVerb,
  deExamples,
  deCases,
  deWriting,
  deDialog,
  anPreop,
  anMachine,
  anPlan,
  anDrug,
  enVocab,
  enPhrases,
  trItinerary,
  trPacking,
  shopping,
}

extension PageTemplateInfo on PageTemplate {
  String get label {
    switch (this) {
      case PageTemplate.plain:
        return 'Bianca';
      case PageTemplate.lines:
        return 'Righe';
      case PageTemplate.narrowLines:
        return 'Righe strette';
      case PageTemplate.grid:
        return 'Quadretti';
      case PageTemplate.smallGrid:
        return 'Quadretti piccoli';
      case PageTemplate.dots:
        return 'Puntini';
      case PageTemplate.isometric:
        return 'Isometrica';
      case PageTemplate.music:
        return 'Pentagramma';
      case PageTemplate.calligraphy:
        return 'Calligrafia';
      case PageTemplate.cornell:
        return 'Cornell (appunti)';
      case PageTemplate.daily:
        return 'Agenda giornaliera';
      case PageTemplate.weekly:
        return 'Agenda settimanale';
      case PageTemplate.monthly:
        return 'Calendario mensile';
      case PageTemplate.yearly:
        return 'Anno a colpo d\'occhio';
      case PageTemplate.todo:
        return 'Lista cose da fare';
      case PageTemplate.habits:
        return 'Abitudini del mese';
      case PageTemplate.project:
        return 'Pianificatore progetto';
      case PageTemplate.meeting:
        return 'Verbale riunione';
      case PageTemplate.budget:
        return 'Spese e budget';
      case PageTemplate.storyboard:
        return 'Storyboard';
      case PageTemplate.sbar:
        return 'Consegne SBAR';
      case PageTemplate.deLesson:
        return 'Lezione di tedesco';
      case PageTemplate.deVocab:
        return 'Vokabeln (der · die · das)';
      case PageTemplate.deVerb:
        return 'Scheda verbo';
      case PageTemplate.deExamples:
        return 'Esempi (Beispielsätze)';
      case PageTemplate.deCases:
        return 'Casi e declinazioni';
      case PageTemplate.deWriting:
        return 'Schreiben con correzioni';
      case PageTemplate.deDialog:
        return 'Dialogo';
      case PageTemplate.anPreop:
        return 'Valutazione preoperatoria';
      case PageTemplate.anMachine:
        return 'Checklist dell\'apparecchio';
      case PageTemplate.anPlan:
        return 'Piano anestesiologico';
      case PageTemplate.anDrug:
        return 'Scheda farmaco';
      case PageTemplate.enVocab:
        return 'Vocabulary (inglese medico)';
      case PageTemplate.enPhrases:
        return 'Clinical phrases';
      case PageTemplate.trItinerary:
        return 'Itinerario di viaggio';
      case PageTemplate.trPacking:
        return 'Valigia e documenti';
      case PageTemplate.shopping:
        return 'Lista della spesa';
    }
  }

  /// Gruppo mostrato nella scelta del modello.
  String get group {
    switch (this) {
      case PageTemplate.daily:
      case PageTemplate.weekly:
      case PageTemplate.monthly:
      case PageTemplate.yearly:
      case PageTemplate.todo:
      case PageTemplate.habits:
      case PageTemplate.project:
        return 'Agenda e pianificazione';
      case PageTemplate.cornell:
      case PageTemplate.meeting:
      case PageTemplate.budget:
      case PageTemplate.storyboard:
      case PageTemplate.sbar:
        return 'Lavoro e studio';
      case PageTemplate.deLesson:
      case PageTemplate.deVocab:
      case PageTemplate.deVerb:
      case PageTemplate.deExamples:
      case PageTemplate.deCases:
      case PageTemplate.deWriting:
      case PageTemplate.deDialog:
        return 'Tedesco';
      case PageTemplate.anPreop:
      case PageTemplate.anMachine:
      case PageTemplate.anPlan:
      case PageTemplate.anDrug:
        return 'Anestesia';
      case PageTemplate.enVocab:
      case PageTemplate.enPhrases:
        return 'Inglese';
      case PageTemplate.trItinerary:
      case PageTemplate.trPacking:
      case PageTemplate.shopping:
        return 'Vita';
      default:
        return 'Base';
    }
  }

  /// I modelli con date chiedono il giorno, la settimana, il mese o l'anno.
  String? get dateKind {
    switch (this) {
      case PageTemplate.daily:
        return 'day';
      case PageTemplate.weekly:
        return 'week';
      case PageTemplate.monthly:
      case PageTemplate.habits:
        return 'month';
      case PageTemplate.yearly:
        return 'year';
      default:
        return null;
    }
  }

  static PageTemplate fromName(String? n) => PageTemplate.values
      .firstWhere((e) => e.name == n, orElse: () => PageTemplate.plain);
}

/// Colori delle copertine dei quaderni e delle cartelle.
const List<int> coverColors = [
  0xFF233D9C, 0xFF1F6F5C, 0xFFB5462F, 0xFF7A4E9C,
  0xFFC28A1E, 0xFF2F3A45, 0xFFC4577A, 0xFF3D7FB8,
];

/// Colori della carta.
class PaperColors {
  static const List<int> values = [0xFFFFFFFF, 0xFFFBF6E9, 0xFFF2F2F2, 0xFF22262B];
  static const List<String> labels = ['Bianca', 'Avorio', 'Grigia', 'Scura'];
}

class PageModel {
  PageModel({
    required this.id,
    required this.kind,
    required this.w,
    required this.h,
    this.pdfIndex = 0,
    this.template = PageTemplate.plain,
    this.paper = 0xFFFFFFFF,
    this.src = 'source.pdf',
    this.date = 0,
    this.bookmark = '',
    List<Stroke>? strokes,
    List<PageItem>? items,
  })  : strokes = strokes ?? [],
        items = items ?? [];

  final String id;

  /// 'blank' oppure 'pdf'
  final String kind;
  double w;
  double h;
  final int pdfIndex;
  PageTemplate template;
  int paper;

  /// File PDF da cui viene la pagina (nella cartella del quaderno).
  final String src;

  /// Data del modello (ms dal 1970) per agenda e calendari; 0 = senza data.
  int date;

  /// Titolo del segnalibro ('' = pagina non segnata).
  String bookmark;
  List<Stroke> strokes;
  List<PageItem> items;

  bool get isPdf => kind == 'pdf';

  PageModel duplicate() => PageModel(
        id: newId(),
        kind: kind,
        w: w,
        h: h,
        pdfIndex: pdfIndex,
        template: template,
        paper: paper,
        src: src,
        date: date,
        strokes: strokes.map((s) => s.copyWithPoints(List.of(s.pts), newId())).toList(),
        items: items.map((i) => i.copyWith(id: newId())).toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'k': kind,
        'w': w,
        'h': h,
        'pi': pdfIndex,
        'tp': template.name,
        'pa': paper,
        'src': src,
        'dt': date,
        'bm': bookmark,
        's': strokes.map((s) => s.toJson()).toList(),
        'it': items.map((i) => i.toJson()).toList(),
      };

  factory PageModel.fromJson(Map<String, dynamic> j) => PageModel(
        id: j['id'] as String,
        kind: j['k'] as String,
        w: (j['w'] as num).toDouble(),
        h: (j['h'] as num).toDouble(),
        pdfIndex: (j['pi'] as num?)?.toInt() ?? 0,
        template: PageTemplateInfo.fromName(j['tp'] as String?),
        paper: (j['pa'] as num?)?.toInt() ?? 0xFFFFFFFF,
        src: j['src'] as String? ?? 'source.pdf',
        date: (j['dt'] as num?)?.toInt() ?? 0,
        bookmark: j['bm'] as String? ?? '',
        strokes: ((j['s'] as List?) ?? [])
            .map((e) => Stroke.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        items: ((j['it'] as List?) ?? [])
            .map((e) => PageItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

/// Elemento posizionato sulla pagina: casella di testo, immagine, video o nota vocale.
class PageItem {
  PageItem({
    required this.id,
    required this.kind,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    this.text = '',
    this.fontSize = 14,
    this.color = 0xFF111111,
    this.file = '',
    this.duration = 0,
    this.st = 0,
    List<Map<String, dynamic>>? marks,
  }) : marks = marks ?? [];

  final String id;

  /// Registrazioni: momenti segnati durante la lezione, {t: ms dall'inizio, k: 'page'|'q', p: id pagina}.
  /// 'page' = da qui si parla di quella pagina (slide), 'q' = "non ho capito".
  List<Map<String, dynamic>> marks;

  /// Inizio della registrazione (ms dal 1970) per le note vocali.
  int st;

  /// 'text', 'image', 'video', 'audio'
  final String kind;
  double x, y, w, h;
  String text;
  double fontSize;
  int color;

  /// Nome del file nella cartella del quaderno (immagini, video, audio).
  String file;

  /// Durata in millisecondi (audio/video).
  int duration;

  PageItem copyWith({String? id}) => PageItem(
        id: id ?? this.id,
        kind: kind,
        x: x,
        y: y,
        w: w,
        h: h,
        text: text,
        fontSize: fontSize,
        color: color,
        file: file,
        duration: duration,
        st: st,
        marks: [for (final m in marks) Map<String, dynamic>.from(m)],
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'st': st,
        'k': kind,
        'x': x,
        'y': y,
        'w': w,
        'h': h,
        't': text,
        'fs': fontSize,
        'c': color,
        'f': file,
        'd': duration,
        if (marks.isNotEmpty) 'mk': marks,
      };

  factory PageItem.fromJson(Map<String, dynamic> j) => PageItem(
        id: j['id'] as String,
        kind: j['k'] as String? ?? 'text',
        x: (j['x'] as num).toDouble(),
        y: (j['y'] as num).toDouble(),
        w: (j['w'] as num).toDouble(),
        h: (j['h'] as num).toDouble(),
        text: j['t'] as String? ?? '',
        fontSize: (j['fs'] as num?)?.toDouble() ?? 14,
        color: (j['c'] as num?)?.toInt() ?? 0xFF111111,
        file: j['f'] as String? ?? '',
        duration: (j['d'] as num?)?.toInt() ?? 0,
        st: (j['st'] as num?)?.toInt() ?? 0,
        marks: [for (final m in (j['mk'] as List? ?? const [])) Map<String, dynamic>.from(m as Map)],
      );
}

class Notebook {
  Notebook({
    required this.id,
    required this.title,
    required this.created,
    required this.updated,
    required this.hasPdf,
    required this.pages,
    this.folder = '',
    this.cover = 0xFF233D9C,
    this.kind = 'notebook',
    this.docHeader = '',
    this.docFooter = '',
    this.lock = '',
    this.share = '',
    List<String>? tags,
    List<Map<String, dynamic>>? comments,
    this.revBase,
    this.revBy = '',
    Map<String, String>? equations,
    this.source,
    this.toc,
  })  : tags = tags ?? [],
        comments = comments ?? [],
        equations = equations ?? {};

  /// Segnalibri (indice) del PDF originale: {t: titolo, p: id pagina, l: livello}. null = non ancora letti.
  List<Map<String, dynamic>>? toc;

  /// Dati bibliografici (doi, title, authors, journal, year, citation) se è una fonte.
  Map<String, dynamic>? source;

  /// Equazioni dei documenti Word: immagine → LaTeX.
  Map<String, String> equations;

  /// Revisione dei documenti Word: testo di partenza (null = revisione spenta) e chi l'ha avviata.
  String? revBase;
  String revBy;

  /// Commenti dei documenti Word.
  List<Map<String, dynamic>> comments;

  /// Codice dello spazio condiviso in tempo reale ('' = solo mio).
  String share;
  bool get isShared => share.isNotEmpty;

  /// Etichette per ritrovare i quaderni.
  List<String> tags;

  /// Impronta del PIN che protegge il quaderno ('' = non protetto).
  String lock;
  bool get isLocked => lock.isNotEmpty;

  /// Intestazione e piè di pagina dei documenti Word.
  String docHeader;
  String docFooter;

  final String id;
  String title;
  String folder;
  int cover;

  /// 'notebook' (pagine da scrivere a mano/PDF) oppure 'doc' (documento Word modificabile).
  final String kind;
  bool get isDoc => kind == 'doc';
  bool get isSheet => kind == 'sheet';
  bool get isSlides => kind == 'slides';
  bool get isOffice => kind == 'doc' || kind == 'sheet' || kind == 'slides';
  final int created;
  int updated;
  final bool hasPdf;
  List<PageModel> pages;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'created': created,
        'updated': updated,
        'hasPdf': hasPdf,
        'folder': folder,
        'cover': cover,
        'kind': kind,
        'dh': docHeader,
        'df': docFooter,
        'lk': lock,
        'tg': tags,
        'sh': share,
        if (comments.isNotEmpty) 'cm': comments,
        if (revBase != null) 'rb': revBase,
        if (revBase != null) 'rbBy': revBy,
        if (equations.isNotEmpty) 'eq': equations,
        if (source != null) 'src': source,
        if (toc != null) 'toc': toc,
        'pages': pages.map((p) => p.toJson()).toList(),
        'v': 1,
      };

  factory Notebook.fromJson(Map<String, dynamic> j) => Notebook(
        id: j['id'] as String,
        title: j['title'] as String? ?? 'Senza titolo',
        created: (j['created'] as num?)?.toInt() ?? 0,
        updated: (j['updated'] as num?)?.toInt() ?? 0,
        hasPdf: j['hasPdf'] as bool? ?? false,
        folder: j['folder'] as String? ?? '',
        cover: (j['cover'] as num?)?.toInt() ?? 0xFF233D9C,
        kind: j['kind'] as String? ?? 'notebook',
        docHeader: j['dh'] as String? ?? '',
        docFooter: j['df'] as String? ?? '',
        lock: j['lk'] as String? ?? '',
        tags: ((j['tg'] as List?) ?? []).map((e) => '$e').toList(),
        share: j['sh'] as String? ?? '',
        revBase: j['rb'] as String?,
        revBy: j['rbBy'] as String? ?? '',
        source: j['src'] == null ? null : Map<String, dynamic>.from(j['src'] as Map),
        toc: (j['toc'] as List?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList(),
        equations: ((j['eq'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v')),
        comments: ((j['cm'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList(),
        pages: ((j['pages'] as List?) ?? [])
            .map((e) => PageModel.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
      );
}

/// Impostazioni di uno strumento di scrittura (una "penna" della barra rapida).
class PenPreset {
  PenPreset({
    required this.type,
    required this.color,
    required this.width,
    required this.opacity,
  });

  PenType type;
  int color;
  double width;
  double opacity;

  PenPreset copy() =>
      PenPreset(type: type, color: color, width: width, opacity: opacity);

  Map<String, dynamic> toJson() =>
      {'ty': type.name, 'c': color, 'w': width, 'o': opacity};

  factory PenPreset.fromJson(Map<String, dynamic> j) => PenPreset(
        type: PenTypeInfo.fromName(j['ty'] as String?),
        color: (j['c'] as num).toInt(),
        width: (j['w'] as num).toDouble(),
        opacity: (j['o'] as num?)?.toDouble() ?? 1.0,
      );
}

int _idCounter = 0;
final math.Random _rnd = math.Random();

String newId() {
  _idCounter = (_idCounter + 1) & 0xFFFF;
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final r = _rnd.nextInt(1 << 30).toRadixString(36);
  return '$t$r${_idCounter.toRadixString(36)}';
}


extension PageItemGeometry on PageItem {
  /// Rettangolo occupato sulla pagina. Il nastro adesivo va da (x,y) a (x+w,y+h).
  Rect get rect => kind == 'tape'
      ? Rect.fromPoints(Offset(x, y), Offset(x + w, y + h)).inflate(fontSize / 2)
      : Rect.fromLTWH(x, y, w, h);

  /// Video ridotto a una piccola icona.
  bool get compact => text.startsWith('icon');
}
