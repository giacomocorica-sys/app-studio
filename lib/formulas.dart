// Motore delle formule del foglio di calcolo (compatibile con Excel).
//
// Le formule si salvano con i nomi inglesi e la virgola come separatore, come
// nei file .xlsx; si possono scrivere anche in italiano (SOMMA, SE, CERCA.VERT…)
// con il punto e virgola: vengono convertite.

import 'dart:math' as math;

class FErr implements Exception {
  const FErr(this.code);
  final String code;
  @override
  String toString() => code;

  static const div0 = FErr('#DIV/0!');
  static const value = FErr('#VALORE!');
  static const ref = FErr('#RIF!');
  static const name = FErr('#NOME?');
  static const na = FErr('#N/D');
  static const numE = FErr('#NUM!');
  static const cycle = FErr('#CICLO!');
}

/// Valori di un intervallo, riga per riga.
class RangeVal {
  RangeVal(this.rows);
  final List<List<dynamic>> rows;
  Iterable<dynamic> get flat => rows.expand((r) => r);
  int get height => rows.length;
  int get width => rows.isEmpty ? 0 : rows.first.length;
}

typedef CellGetter = dynamic Function(String sheet, int col, int row);

class FCtx {
  FCtx(this.sheet, this.get, {this.sheetExists});
  final String sheet;
  final CellGetter get;
  final bool Function(String)? sheetExists;
}

// -----------------------------------------------------------------------------
// Riferimenti

int colIndex(String letters) {
  var n = 0;
  for (final ch in letters.toUpperCase().codeUnits) {
    n = n * 26 + (ch - 64);
  }
  return n - 1;
}

String colName(int c) {
  var s = '';
  var n = c + 1;
  while (n > 0) {
    final m = (n - 1) % 26;
    s = String.fromCharCode(65 + m) + s;
    n = (n - 1) ~/ 26;
  }
  return s;
}

String cellName(int c, int r) => '${colName(c)}${r + 1}';

(int, int)? parseCell(String ref) {
  final m = RegExp(r'^\$?([A-Za-z]{1,3})\$?(\d+)$').firstMatch(ref.trim());
  if (m == null) return null;
  return (colIndex(m.group(1)!), int.parse(m.group(2)!) - 1);
}

// -----------------------------------------------------------------------------
// Nomi italiani → inglesi

const Map<String, String> itNames = {
  'SOMMA': 'SUM', 'MEDIA': 'AVERAGE', 'MEDIA.VALORI': 'AVERAGEA', 'MIN': 'MIN', 'MAX': 'MAX',
  'CONTA.NUMERI': 'COUNT', 'CONTA.VALORI': 'COUNTA', 'CONTA.VUOTE': 'COUNTBLANK', 'SE': 'IF',
  'PIÙ.SE': 'IFS', 'PIU.SE': 'IFS', 'E': 'AND', 'O': 'OR', 'NON': 'NOT', 'XOR': 'XOR', 'SE.ERRORE': 'IFERROR',
  'SE.NON.DISP.': 'IFNA', 'SE.NON.DISP': 'IFNA', 'SCEGLI': 'CHOOSE', 'SWITCH': 'SWITCH', 'ARROTONDA': 'ROUND',
  'ARROTONDA.PER.ECC': 'ROUNDUP', 'ARROTONDA.PER.DIF': 'ROUNDDOWN', 'INT': 'INT', 'TRONCA': 'TRUNC',
  'RESTO': 'MOD', 'POTENZA': 'POWER', 'RADQ': 'SQRT', 'ASS': 'ABS', 'PRODOTTO': 'PRODUCT',
  'MATR.SOMMA.PRODOTTO': 'SUMPRODUCT', 'SOMMA.PRODOTTO': 'SUMPRODUCT', 'SOMMA.Q': 'SUMSQ', 'EXP': 'EXP', 'LN': 'LN',
  'LOG': 'LOG', 'LOG10': 'LOG10', 'PI.GRECO': 'PI', 'CASUALE': 'RAND', 'CASUALE.TRA': 'RANDBETWEEN',
  'ARROTONDA.ECCESSO': 'CEILING', 'ARROTONDA.DIFETTO': 'FLOOR', 'SEGNO': 'SIGN', 'FATTORIALE': 'FACT',
  'MCD': 'GCD', 'MCM': 'LCM', 'PARI': 'EVEN', 'DISPARI': 'ODD', 'GRADI': 'DEGREES', 'RADIANTI': 'RADIANS',
  'SEN': 'SIN', 'COS': 'COS', 'TAN': 'TAN', 'ARCSEN': 'ASIN', 'ARCCOS': 'ACOS', 'ARCTAN': 'ATAN',
  'ARCTAN.2': 'ATAN2', 'QUOZIENTE': 'QUOTIENT', 'ARROTONDA.MULTIPLO': 'MROUND', 'COMBINAZIONE': 'COMBIN',
  'PERMUTAZIONE': 'PERMUT', 'MEDIANA': 'MEDIAN', 'MODA': 'MODE', 'MODA.SNGL': 'MODE', 'MIN.VALORI': 'MINA',
  'MAX.VALORI': 'MAXA', 'DEV.ST': 'STDEV', 'DEV.ST.C': 'STDEV', 'DEV.ST.P': 'STDEVP', 'DEV.ST.POP': 'STDEVP',
  'VAR': 'VAR', 'VAR.C': 'VAR', 'VAR.P': 'VARP', 'VAR.POP': 'VARP', 'GRANDE': 'LARGE', 'PICCOLO': 'SMALL',
  'RANGO': 'RANK', 'RANGO.UG': 'RANK', 'PERCENTILE': 'PERCENTILE', 'ESC.PERCENTILE': 'PERCENTILE',
  'PERCENTILE.INC': 'PERCENTILE', 'QUARTILE': 'QUARTILE', 'QUARTILE.INC': 'QUARTILE', 'CORRELAZIONE': 'CORREL',
  'MEDIA.GEOMETRICA': 'GEOMEAN', 'MEDIA.ARMONICA': 'HARMEAN', 'CONTA.SE': 'COUNTIF', 'CONTA.PIÙ.SE': 'COUNTIFS',
  'CONTA.PIU.SE': 'COUNTIFS', 'SOMMA.SE': 'SUMIF', 'SOMMA.PIÙ.SE': 'SUMIFS', 'SOMMA.PIU.SE': 'SUMIFS',
  'MEDIA.SE': 'AVERAGEIF', 'MEDIA.PIÙ.SE': 'AVERAGEIFS', 'MEDIA.PIU.SE': 'AVERAGEIFS', 'MAX.PIÙ.SE': 'MAXIFS',
  'MAX.PIU.SE': 'MAXIFS', 'MIN.PIÙ.SE': 'MINIFS', 'MIN.PIU.SE': 'MINIFS', 'PENDENZA': 'SLOPE',
  'INTERCETTA': 'INTERCEPT', 'PREVISIONE': 'FORECAST', 'PREVISIONE.LINEARE': 'FORECAST', 'VAL.VUOTO': 'ISBLANK',
  'VAL.NUMERO': 'ISNUMBER', 'VAL.TESTO': 'ISTEXT', 'VAL.ERRORE': 'ISERROR', 'VAL.PARI': 'ISEVEN',
  'VAL.DISPARI': 'ISODD', 'VAL.LOGICO': 'ISLOGICAL', 'VAL.NON.DISP': 'ISNA', 'CONCATENA': 'CONCATENATE',
  'CONCAT': 'CONCAT', 'TESTO.UNISCI': 'TEXTJOIN', 'SINISTRA': 'LEFT', 'DESTRA': 'RIGHT', 'STRINGA.ESTRAI': 'MID',
  'LUNGHEZZA': 'LEN', 'MAIUSC': 'UPPER', 'MINUSC': 'LOWER', 'MAIUSC.INIZ': 'PROPER', 'ANNULLA.SPAZI': 'TRIM',
  'SOSTITUISCI': 'SUBSTITUTE', 'RIMPIAZZA': 'REPLACE', 'TROVA': 'FIND', 'RICERCA': 'SEARCH', 'RIPETI': 'REPT',
  'TESTO': 'TEXT', 'VALORE': 'VALUE', 'IDENTICO': 'EXACT', 'CODICE.CARATT': 'CHAR', 'CODICE': 'CODE',
  'OGGI': 'TODAY', 'ADESSO': 'NOW', 'DATA': 'DATE', 'ANNO': 'YEAR', 'MESE': 'MONTH', 'GIORNO': 'DAY',
  'ORA': 'HOUR', 'MINUTO': 'MINUTE', 'SECONDO': 'SECOND', 'GIORNO.SETTIMANA': 'WEEKDAY', 'NUM.SETTIMANA': 'WEEKNUM',
  'DATA.DIFF': 'DATEDIF', 'GIORNI': 'DAYS', 'DATA.MESE': 'EDATE', 'FINE.MESE': 'EOMONTH',
  'GIORNI.LAVORATIVI.TOT': 'NETWORKDAYS', 'GIORNO.LAVORATIVO': 'WORKDAY', 'ORARIO': 'TIME', 'CERCA.VERT': 'VLOOKUP',
  'CERCA.ORIZZ': 'HLOOKUP', 'INDICE': 'INDEX', 'CONFRONTA': 'MATCH', 'CERCA.X': 'XLOOKUP', 'RIF.RIGA': 'ROW',
  'RIF.COLONNA': 'COLUMN', 'RIGHE': 'ROWS', 'COLONNE': 'COLUMNS', 'RATA': 'PMT', 'VAL.FUT': 'FV', 'VA': 'PV',
  'VAN': 'NPV', 'TIR.COST': 'IRR', 'TASSO': 'RATE', 'NUM.RATE': 'NPER', 'INTERESSI': 'IPMT', 'P.RATA': 'PPMT',
  'VERO': 'TRUE', 'FALSO': 'FALSE', 'NUMERO.ROMANO': 'ROMAN', 'ARROTONDA.A.CIFRE': 'ROUND', 'DATA.VALORE': 'DATEVALUE',
  'DEV.Q': 'DEVSQ', 'MEDIA.DEV': 'AVEDEV', 'NORMALIZZA': 'STANDARDIZE', 'TENDENZA': 'TREND', 'FREQUENZA': 'FREQUENCY',
  'UNICI': 'UNIQUE', 'ORDINA': 'SORT', 'FILTRO': 'FILTER', 'SEQUENZA': 'SEQUENCE', 'MATR.TRASPOSTA': 'TRANSPOSE',
  'INDIRETTO': 'INDIRECT', 'SCARTO': 'OFFSET', 'EURO': 'DOLLAR', 'TESTO.PRIMA': 'TEXTBEFORE', 'TESTO.DOPO': 'TEXTAFTER',
  'NUMERO.VALORE': 'NUMBERVALUE', 'IMC': 'BMI', 'SUPERFICIE.CORPOREA': 'BSA',
};

/// Converte la formula scritta in italiano nella forma salvata (inglese, virgole).
String normalizeFormula(String f) {
  if (!f.startsWith('=')) return f;
  final out = StringBuffer();
  final semi = _outsideStrings(f).contains(';');
  var i = 0;
  while (i < f.length) {
    final ch = f[i];
    if (ch == '"') {
      final j = f.indexOf('"', i + 1);
      final end = j < 0 ? f.length : j + 1;
      out.write(f.substring(i, end));
      i = end;
      continue;
    }
    if (semi) {
      if (ch == ';') {
        out.write(',');
        i++;
        continue;
      }
      if (ch == ',' && i > 0 && i + 1 < f.length && _isDigit(f[i - 1]) && _isDigit(f[i + 1])) {
        out.write('.');
        i++;
        continue;
      }
    }
    final m = RegExp(r'[A-Za-zÀ-ÿ][A-Za-zÀ-ÿ0-9_.]*(?=\s*\()').matchAsPrefix(f, i);
    if (m != null) {
      final up = m.group(0)!.toUpperCase();
      out.write(itNames[up] ?? up);
      i = m.end;
      continue;
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

String _outsideStrings(String f) => f.replaceAll(RegExp(r'"[^"]*"'), '');
bool _isDigit(String c) => c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;

// -----------------------------------------------------------------------------
// Albero della formula

abstract class _N {}

class _Num extends _N {
  _Num(this.v);
  final double v;
}

class _Str extends _N {
  _Str(this.v);
  final String v;
}

class _Bool extends _N {
  _Bool(this.v);
  final bool v;
}

class _Ref extends _N {
  _Ref(this.sheet, this.c, this.r);
  final String? sheet;
  final int c, r;
}

class _Rng extends _N {
  _Rng(this.sheet, this.c1, this.r1, this.c2, this.r2);
  final String? sheet;
  final int c1, r1, c2, r2;
}

class _Bin extends _N {
  _Bin(this.op, this.a, this.b);
  final String op;
  final _N a, b;
}

class _Un extends _N {
  _Un(this.op, this.a);
  final String op;
  final _N a;
}

class _Call extends _N {
  _Call(this.name, this.args);
  final String name;
  final List<_N> args;
}

class _Tok {
  _Tok(this.t, this.v);
  final String t; // num str name ref op ( ) , bool
  final String v;
}

List<_Tok> _lex(String s) {
  final out = <_Tok>[];
  var i = 0;
  final refRe = RegExp(
      r"(?:(?:'([^']+)'|([A-Za-zÀ-ÿ_][A-Za-zÀ-ÿ0-9_.]*))!)?(?:\$?[A-Za-z]{1,3}\$?\d+(?::\$?[A-Za-z]{1,3}\$?\d+)?|\$?[A-Za-z]{1,3}:\$?[A-Za-z]{1,3}(?![A-Za-z0-9(]))");
  while (i < s.length) {
    final ch = s[i];
    if (ch == ' ' || ch == '\n') {
      i++;
      continue;
    }
    if (ch == '"') {
      final sb = StringBuffer();
      i++;
      while (i < s.length) {
        if (s[i] == '"') {
          if (i + 1 < s.length && s[i + 1] == '"') {
            sb.write('"');
            i += 2;
            continue;
          }
          break;
        }
        sb.write(s[i]);
        i++;
      }
      i++;
      out.add(_Tok('str', sb.toString()));
      continue;
    }
    if (_isDigit(ch) || (ch == '.' && i + 1 < s.length && _isDigit(s[i + 1]))) {
      final num = RegExp(r'\d*\.?\d+([eE][+-]?\d+)?').matchAsPrefix(s, i)!;
      out.add(_Tok('num', num.group(0)!));
      i = num.end;
      continue;
    }
    final rm = refRe.matchAsPrefix(s, i);
    if (rm != null) {
      // non è un riferimento se segue "(" (è una funzione, es. LOG10)
      final after = rm.end < s.length ? s[rm.end] : '';
      if (after != '(') {
        out.add(_Tok('ref', rm.group(0)!));
        i = rm.end;
        continue;
      }
    }
    final nm = RegExp(r'[A-Za-zÀ-ÿ_][A-Za-zÀ-ÿ0-9_.]*').matchAsPrefix(s, i);
    if (nm != null) {
      final w = nm.group(0)!.toUpperCase();
      if ((w == 'TRUE' || w == 'FALSE' || w == 'VERO' || w == 'FALSO') &&
          (nm.end >= s.length || s[nm.end] != '(')) {
        out.add(_Tok('bool', w == 'TRUE' || w == 'VERO' ? '1' : '0'));
      } else {
        out.add(_Tok('name', w));
      }
      i = nm.end;
      continue;
    }
    final two = i + 1 < s.length ? s.substring(i, i + 2) : '';
    if (two == '<=' || two == '>=' || two == '<>') {
      out.add(_Tok('op', two));
      i += 2;
      continue;
    }
    if ('+-*/^&=<>%'.contains(ch)) {
      out.add(_Tok('op', ch));
      i++;
      continue;
    }
    if (ch == '(' || ch == ')') {
      out.add(_Tok(ch, ch));
      i++;
      continue;
    }
    if (ch == ',' || ch == ';') {
      out.add(_Tok(',', ','));
      i++;
      continue;
    }
    throw FErr.name;
  }
  return out;
}

/// Righe considerate per gli intervalli di colonna intera (A:A).
int maxRows = 1000;

class _Parser {
  _Parser(this.t);
  final List<_Tok> t;
  int p = 0;

  _Tok? get cur => p < t.length ? t[p] : null;

  _N parse() {
    final n = _cmp();
    if (p != t.length) throw FErr.value;
    return n;
  }

  _N _cmp() {
    var a = _cat();
    while (cur?.t == 'op' && ['=', '<>', '<', '>', '<=', '>='].contains(cur!.v)) {
      final op = t[p++].v;
      a = _Bin(op, a, _cat());
    }
    return a;
  }

  _N _cat() {
    var a = _add();
    while (cur?.t == 'op' && cur!.v == '&') {
      p++;
      a = _Bin('&', a, _add());
    }
    return a;
  }

  _N _add() {
    var a = _mul();
    while (cur?.t == 'op' && (cur!.v == '+' || cur!.v == '-')) {
      final op = t[p++].v;
      a = _Bin(op, a, _mul());
    }
    return a;
  }

  _N _mul() {
    var a = _pow();
    while (cur?.t == 'op' && (cur!.v == '*' || cur!.v == '/')) {
      final op = t[p++].v;
      a = _Bin(op, a, _pow());
    }
    return a;
  }

  _N _pow() {
    var a = _unary();
    while (cur?.t == 'op' && cur!.v == '^') {
      p++;
      a = _Bin('^', a, _unary());
    }
    return a;
  }

  _N _unary() {
    if (cur?.t == 'op' && (cur!.v == '-' || cur!.v == '+')) {
      final op = t[p++].v;
      return _Un(op, _unary());
    }
    var a = _atom();
    while (cur?.t == 'op' && cur!.v == '%') {
      p++;
      a = _Un('%', a);
    }
    return a;
  }

  _N _atom() {
    final k = cur;
    if (k == null) throw FErr.value;
    p++;
    switch (k.t) {
      case 'num':
        return _Num(double.parse(k.v));
      case 'str':
        return _Str(k.v);
      case 'bool':
        return _Bool(k.v == '1');
      case 'ref':
        return _ref(k.v);
      case '(':
        final n = _cmp();
        if (cur?.t != ')') throw FErr.value;
        p++;
        return n;
      case 'name':
        if (cur?.t != '(') throw FErr.name;
        p++;
        final args = <_N>[];
        if (cur?.t != ')') {
          while (true) {
            if (cur?.t == ',' || cur?.t == ')') {
              args.add(_Str('')); // argomento vuoto
            } else {
              args.add(_cmp());
            }
            if (cur?.t == ',') {
              p++;
              continue;
            }
            break;
          }
        }
        if (cur?.t != ')') throw FErr.value;
        p++;
        return _Call(itNames[k.v] ?? k.v, args);
    }
    throw FErr.value;
  }

  _N _ref(String v) {
    String? sheet;
    var body = v;
    final bang = v.lastIndexOf('!');
    if (bang > 0) {
      sheet = v.substring(0, bang);
      if (sheet.startsWith("'")) sheet = sheet.substring(1, sheet.length - 1);
      body = v.substring(bang + 1);
    }
    final parts = body.split(':');
    final colOnly = RegExp(r'^\$?[A-Za-z]{1,3}$');
    if (parts.length == 2 && colOnly.hasMatch(parts[0]) && colOnly.hasMatch(parts[1])) {
      final c1 = colIndex(parts[0].replaceAll('\$', '')), c2 = colIndex(parts[1].replaceAll('\$', ''));
      return _Rng(sheet, math.min(c1, c2), 0, math.max(c1, c2), maxRows - 1);
    }
    final a = parseCell(parts[0])!;
    if (parts.length == 1) return _Ref(sheet, a.$1, a.$2);
    final b = parseCell(parts[1])!;
    return _Rng(sheet, math.min(a.$1, b.$1), math.min(a.$2, b.$2), math.max(a.$1, b.$1), math.max(a.$2, b.$2));
  }
}

// -----------------------------------------------------------------------------
// Valutazione

class Formula {
  static final Map<String, _N> _cache = {};

  static dynamic evaluate(String src, FCtx ctx) {
    try {
      final body = src.startsWith('=') ? src.substring(1) : src;
      final n = _cache[body] ??= _Parser(_lex(body)).parse();
      final v = _Eval(ctx).ev(n);
      if (v is RangeVal) {
        return v.rows.isEmpty || v.rows.first.isEmpty ? null : v.rows.first.first;
      }
      return v;
    } on FErr catch (e) {
      return e;
    } catch (_) {
      return FErr.value;
    }
  }

  /// Celle a cui la formula fa riferimento (per evidenziarle).
  static List<(String?, int, int, int, int)> refs(String src) {
    try {
      final out = <(String?, int, int, int, int)>[];
      for (final k in _lex(src.startsWith('=') ? src.substring(1) : src)) {
        if (k.t != 'ref') continue;
        final n = _Parser([k])._ref(k.v);
        if (n is _Ref) out.add((n.sheet, n.c, n.r, n.c, n.r));
        if (n is _Rng) out.add((n.sheet, n.c1, n.r1, n.c2, n.r2));
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  /// Sposta i riferimenti relativi (copia/riempimento) o dopo l'inserimento
  /// di righe/colonne.
  static String shift(String f, {int dc = 0, int dr = 0, bool absoluteToo = false, int? fromCol, int? fromRow, String? onlySheet, String? currentSheet}) {
    if (!f.startsWith('=')) return f;
    final re = RegExp(r"((?:'[^']+'|[A-Za-zÀ-ÿ_][A-Za-zÀ-ÿ0-9_.]*)!)?(\$?)([A-Za-z]{1,3})(\$?)(\d+)(?![\d(A-Za-z])");
    final buf = StringBuffer();
    var last = 0;
    final noStr = f;
    for (final m in re.allMatches(noStr)) {
      // salta il contenuto delle stringhe
      final before = noStr.substring(0, m.start);
      if ('"'.allMatches(before).length.isOdd) continue;
      // salta i nomi di funzione (seguiti da parentesi)
      final sheetPart = m.group(1);
      final sheetName = sheetPart == null ? null : sheetPart.substring(0, sheetPart.length - 1).replaceAll("'", '');
      final targetSheet = sheetName ?? currentSheet;
      if (onlySheet != null && targetSheet != onlySheet) continue;
      var c = colIndex(m.group(3)!), r = int.parse(m.group(5)!) - 1;
      final absC = m.group(2) == '\$', absR = m.group(4) == '\$';
      if (fromCol != null) {
        if (c >= fromCol) c += dc;
      } else if (!absC || absoluteToo) {
        c += dc;
      }
      if (fromRow != null) {
        if (r >= fromRow) r += dr;
      } else if (!absR || absoluteToo) {
        r += dr;
      }
      buf.write(noStr.substring(last, m.start));
      if (c < 0 || r < 0) {
        buf.write('#RIF!');
      } else {
        buf.write('${sheetPart ?? ''}${m.group(2)}${colName(c)}${m.group(4)}${r + 1}');
      }
      last = m.end;
    }
    buf.write(noStr.substring(last));
    return buf.toString();
  }
}

class _Eval {
  _Eval(this.ctx);
  final FCtx ctx;

  dynamic cell(String? sheet, int c, int r) {
    final s = sheet ?? ctx.sheet;
    if (sheet != null && ctx.sheetExists != null && !ctx.sheetExists!(s)) throw FErr.ref;
    return ctx.get(s, c, r);
  }

  dynamic ev(_N n) {
    if (n is _Num) return n.v;
    if (n is _Str) return n.v;
    if (n is _Bool) return n.v;
    if (n is _Ref) {
      final v = cell(n.sheet, n.c, n.r);
      if (v is FErr) throw v;
      return v;
    }
    if (n is _Rng) {
      return RangeVal([
        for (var r = n.r1; r <= n.r2; r++) [for (var c = n.c1; c <= n.c2; c++) cell(n.sheet, c, r)]
      ]);
    }
    if (n is _Un) {
      final v = num_(ev(n.a));
      if (n.op == '-') return -v;
      if (n.op == '%') return v / 100;
      return v;
    }
    if (n is _Bin) {
      final a = scalar(ev(n.a)), b = scalar(ev(n.b));
      switch (n.op) {
        case '+':
          return num_(a) + num_(b);
        case '-':
          return num_(a) - num_(b);
        case '*':
          return num_(a) * num_(b);
        case '/':
          final d = num_(b);
          if (d == 0) throw FErr.div0;
          return num_(a) / d;
        case '^':
          return math.pow(num_(a), num_(b)).toDouble();
        case '&':
          return text(a) + text(b);
        default:
          return compare(a, b, n.op);
      }
    }
    if (n is _Call) return call(n.name, n.args);
    throw FErr.value;
  }

  dynamic scalar(dynamic v) {
    if (v is RangeVal) return v.rows.isEmpty || v.rows.first.isEmpty ? null : v.rows.first.first;
    if (v is FErr) throw v;
    return v;
  }

  static bool compare(dynamic a, dynamic b, String op) {
    int c;
    if (a is num && b is num) {
      c = a.compareTo(b);
    } else if (a is bool && b is bool) {
      c = (a ? 1 : 0).compareTo(b ? 1 : 0);
    } else if ((a == null || a == '') && (b == null || b == '')) {
      c = 0;
    } else if (a == null && b is num) {
      c = 0.compareTo(b);
    } else if (b == null && a is num) {
      c = a.compareTo(0);
    } else {
      c = text(a).toLowerCase().compareTo(text(b).toLowerCase());
    }
    switch (op) {
      case '=':
        return c == 0;
      case '<>':
        return c != 0;
      case '<':
        return c < 0;
      case '>':
        return c > 0;
      case '<=':
        return c <= 0;
      default:
        return c >= 0;
    }
  }

  static double num_(dynamic v) {
    if (v == null) return 0;
    if (v is num) return v.toDouble();
    if (v is bool) return v ? 1 : 0;
    if (v is FErr) throw v;
    if (v is RangeVal) return num_(v.rows.isEmpty ? null : v.rows.first.first);
    final s = v.toString().trim();
    if (s.isEmpty) return 0;
    final d = double.tryParse(s.replaceAll(',', '.'));
    if (d == null) {
      final dt = parseDate(s);
      if (dt != null) return toSerial(dt);
      throw FErr.value;
    }
    return d;
  }

  static String text(dynamic v) {
    if (v == null) return '';
    if (v is bool) return v ? 'VERO' : 'FALSO';
    if (v is double) return fmtNum(v);
    if (v is FErr) throw v;
    if (v is RangeVal) return text(v.rows.isEmpty ? null : v.rows.first.first);
    return v.toString();
  }

  static bool truth(dynamic v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v == null || v == '') return false;
    final s = v.toString().toUpperCase();
    if (s == 'TRUE' || s == 'VERO') return true;
    if (s == 'FALSE' || s == 'FALSO') return false;
    throw FErr.value;
  }

  /// Tutti i valori degli argomenti (intervalli espansi).
  List<dynamic> flat(List<_N> args) {
    final out = <dynamic>[];
    for (final a in args) {
      final v = ev(a);
      if (v is RangeVal) {
        out.addAll(v.flat);
      } else {
        out.add(v);
      }
    }
    return out;
  }

  /// Solo numeri: negli intervalli ignora testo e celle vuote.
  List<double> nums(List<_N> args) {
    final out = <double>[];
    for (final a in args) {
      final v = ev(a);
      if (v is RangeVal) {
        for (final x in v.flat) {
          if (x is FErr) throw x;
          if (x is num) out.add(x.toDouble());
        }
      } else {
        out.add(num_(v));
      }
    }
    return out;
  }

  RangeVal range(_N a) {
    final v = ev(a);
    if (v is RangeVal) return v;
    return RangeVal([
      [v]
    ]);
  }

  static bool Function(dynamic) criteria(dynamic c) {
    if (c is num) return (v) => v is num && v == c;
    if (c is bool) return (v) => v == c;
    var s = text(c);
    String op = '=';
    for (final o in ['<=', '>=', '<>', '<', '>', '=']) {
      if (s.startsWith(o)) {
        op = o;
        s = s.substring(o.length);
        break;
      }
    }
    final n = double.tryParse(s.replaceAll(',', '.'));
    if (n != null) {
      return (v) {
        if (v is! num) return op == '<>' && v != null;
        return compare(v, n, op);
      };
    }
    if (s.contains('*') || s.contains('?')) {
      final re = RegExp(
          '^${RegExp.escape(s).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
          caseSensitive: false);
      return (v) => op == '<>' ? !re.hasMatch(text(v)) : re.hasMatch(text(v));
    }
    if (s.isEmpty && op == '=') return (v) => v == null || v == '';
    if (s.isEmpty && op == '<>') return (v) => v != null && v != '';
    return (v) => compare(v is num ? text(v) : v, s, op);
  }

  dynamic arg(List<_N> a, int i, [dynamic def]) {
    if (i >= a.length) return def;
    final n = a[i];
    if (n is _Str && n.v == '' && def != null) return def;
    return scalar(ev(n));
  }

  double argN(List<_N> a, int i, [double? def]) {
    if (i >= a.length) {
      if (def == null) throw FErr.value;
      return def;
    }
    final n = a[i];
    if (n is _Str && n.v == '' && def != null) return def;
    return num_(scalar(ev(n)));
  }

  String argS(List<_N> a, int i, [String def = '']) => i >= a.length ? def : text(scalar(ev(a[i])));

  dynamic call(String name, List<_N> a) {
    final f = functions[name];
    if (f == null) throw FErr.name;
    if (a.length < f.min || (f.max >= 0 && a.length > f.max)) throw FErr.value;
    return f.fn(this, a);
  }
}

// -----------------------------------------------------------------------------
// Date

DateTime fromSerial(double s) => DateTime(1899, 12, 30).add(Duration(milliseconds: (s * 86400000).round()));
double toSerial(DateTime d) => d.difference(DateTime(1899, 12, 30)).inMilliseconds / 86400000;

DateTime? parseDate(String s) {
  final m = RegExp(r'^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2,4})$').firstMatch(s.trim());
  if (m != null) {
    var y = int.parse(m.group(3)!);
    if (y < 100) y += 2000;
    return DateTime(y, int.parse(m.group(2)!), int.parse(m.group(1)!));
  }
  final iso = DateTime.tryParse(s.trim());
  return iso;
}

String fmtNum(double v) {
  if (v.isNaN || v.isInfinite) return '#NUM!';
  if (v == v.roundToDouble() && v.abs() < 1e15) return v.toInt().toString();
  var s = v.toStringAsFixed(10);
  s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  return s;
}

// -----------------------------------------------------------------------------
// Catalogo delle funzioni

class FnSpec {
  const FnSpec(this.name, this.it, this.cat, this.syntax, this.desc, this.example, this.min, this.max, this.fn);
  final String name, it, cat, syntax, desc, example;
  final int min, max;
  final dynamic Function(_Eval e, List<_N> a) fn;
}

double _stdev(List<double> v, bool sample) {
  if (v.length < (sample ? 2 : 1)) throw FErr.div0;
  final m = v.reduce((a, b) => a + b) / v.length;
  final ss = v.fold<double>(0, (s, x) => s + (x - m) * (x - m));
  return math.sqrt(ss / (v.length - (sample ? 1 : 0)));
}

double _percentile(List<double> v, double k) {
  if (v.isEmpty || k < 0 || k > 1) throw FErr.numE;
  final s = [...v]..sort();
  final pos = (s.length - 1) * k;
  final lo = pos.floor(), hi = pos.ceil();
  return s[lo] + (s[hi] - s[lo]) * (pos - lo);
}

double _fact(int n) {
  if (n < 0) throw FErr.numE;
  var r = 1.0;
  for (var i = 2; i <= n; i++) {
    r *= i;
  }
  return r;
}

int _gcd(int a, int b) => b == 0 ? a.abs() : _gcd(b, a % b);

double _round(double v, int d) {
  final f = math.pow(10, d).toDouble();
  return (v * f).roundToDouble() / f;
}

dynamic _ifs(_Eval e, List<_N> a, double Function(List<double>) agg, {bool countOnly = false, int startCrit = 1}) {
  // SUMIFS(somma; intervallo1; criterio1; ...) / COUNTIFS(intervallo1; criterio1; ...)
  final target = countOnly ? null : e.range(a[0]);
  final pairs = <(RangeVal, bool Function(dynamic))>[];
  for (var i = startCrit; i + 1 < a.length; i += 2) {
    pairs.add((e.range(a[i]), _Eval.criteria(e.scalar(e.ev(a[i + 1])))));
  }
  final ref = pairs.first.$1;
  final vals = <double>[];
  var count = 0;
  for (var r = 0; r < ref.height; r++) {
    for (var c = 0; c < ref.width; c++) {
      var ok = true;
      for (final p in pairs) {
        final rv = r < p.$1.height && c < p.$1.width ? p.$1.rows[r][c] : null;
        if (!p.$2(rv)) {
          ok = false;
          break;
        }
      }
      if (!ok) continue;
      count++;
      if (target != null && r < target.height && c < target.width) {
        final x = target.rows[r][c];
        if (x is num) vals.add(x.toDouble());
      }
    }
  }
  if (countOnly) return count.toDouble();
  return agg(vals);
}

double _pmt(double rate, double n, double pv, double fv, int type) {
  if (rate == 0) return -(pv + fv) / n;
  final p = math.pow(1 + rate, n);
  return -(rate * (pv * p + fv)) / ((1 + rate * type) * (p - 1));
}

double _fvCalc(double rate, double n, double pmt, double pv, int type) {
  if (rate == 0) return -(pv + pmt * n);
  final p = math.pow(1 + rate, n);
  return -(pv * p + pmt * (1 + rate * type) * (p - 1) / rate);
}

dynamic _lookupExact(RangeVal r, dynamic key, {bool approx = false}) {
  // restituisce l'indice
  for (var i = 0; i < r.flat.length; i++) {
    final v = r.flat.elementAt(i);
    if (_Eval.compare(v, key, '=')) return i;
  }
  if (approx) {
    var best = -1;
    for (var i = 0; i < r.flat.length; i++) {
      final v = r.flat.elementAt(i);
      if (v is num && key is num && v <= key) best = i;
      if (v is String && key is String && v.toLowerCase().compareTo(key.toLowerCase()) <= 0) best = i;
    }
    if (best >= 0) return best;
  }
  return -1;
}

final Map<String, FnSpec> functions = {
  for (final f in _catalog) f.name: f,
};

const _math = 'Matematica';
const _stat = 'Statistica';
const _log = 'Logica';
const _txt = 'Testo';
const _date = 'Data e ora';
const _look = 'Ricerca';
const _fin = 'Finanza';
const _info = 'Informazioni';
const _med = 'Medicina';

final List<FnSpec> _catalog = [
  // --- Matematica
  FnSpec('SUM', 'SOMMA', _math, 'SOMMA(num1; num2; …)', 'Somma tutti i numeri indicati o contenuti negli intervalli.',
      '=SOMMA(B2:B20)', 1, -1, (e, a) => e.nums(a).fold<double>(0, (s, x) => s + x)),
  FnSpec('PRODUCT', 'PRODOTTO', _math, 'PRODOTTO(num1; num2; …)', 'Moltiplica tra loro tutti i numeri.', '=PRODOTTO(A2:A5)', 1,
      -1, (e, a) => e.nums(a).fold<double>(1, (s, x) => s * x)),
  FnSpec('SUMPRODUCT', 'MATR.SOMMA.PRODOTTO', _math, 'MATR.SOMMA.PRODOTTO(matrice1; matrice2; …)',
      'Moltiplica gli elementi corrispondenti degli intervalli e somma i prodotti (es. quantità × prezzo).',
      '=MATR.SOMMA.PRODOTTO(B2:B10; C2:C10)', 1, -1, (e, a) {
    final rs = a.map(e.range).toList();
    final n = rs.first.flat.length;
    var s = 0.0;
    for (var i = 0; i < n; i++) {
      var p = 1.0;
      for (final r in rs) {
        final v = i < r.flat.length ? r.flat.elementAt(i) : 0;
        p *= v is num ? v.toDouble() : 0;
      }
      s += p;
    }
    return s;
  }),
  FnSpec('SUMSQ', 'SOMMA.Q', _math, 'SOMMA.Q(num1; …)', 'Somma dei quadrati dei numeri.', '=SOMMA.Q(A1:A4)', 1, -1,
      (e, a) => e.nums(a).fold<double>(0, (s, x) => s + x * x)),
  FnSpec('ABS', 'ASS', _math, 'ASS(num)', 'Valore assoluto (senza segno).', '=ASS(-4)', 1, 1, (e, a) => e.argN(a, 0).abs()),
  FnSpec('ROUND', 'ARROTONDA', _math, 'ARROTONDA(num; cifre)', 'Arrotonda al numero di decimali indicato.',
      '=ARROTONDA(3,14159; 2)', 1, 2, (e, a) => _round(e.argN(a, 0), e.argN(a, 1, 0).toInt())),
  FnSpec('ROUNDUP', 'ARROTONDA.PER.ECC', _math, 'ARROTONDA.PER.ECC(num; cifre)', 'Arrotonda sempre per eccesso.',
      '=ARROTONDA.PER.ECC(2,31; 1)', 1, 2, (e, a) {
    final v = e.argN(a, 0), f = math.pow(10, e.argN(a, 1, 0)).toDouble();
    return (v >= 0 ? (v * f).ceilToDouble() : (v * f).floorToDouble()) / f;
  }),
  FnSpec('ROUNDDOWN', 'ARROTONDA.PER.DIF', _math, 'ARROTONDA.PER.DIF(num; cifre)', 'Arrotonda sempre per difetto.',
      '=ARROTONDA.PER.DIF(2,39; 1)', 1, 2, (e, a) {
    final v = e.argN(a, 0), f = math.pow(10, e.argN(a, 1, 0)).toDouble();
    return (v >= 0 ? (v * f).floorToDouble() : (v * f).ceilToDouble()) / f;
  }),
  FnSpec('MROUND', 'ARROTONDA.MULTIPLO', _math, 'ARROTONDA.MULTIPLO(num; multiplo)', 'Arrotonda al multiplo più vicino.',
      '=ARROTONDA.MULTIPLO(17; 5)', 2, 2, (e, a) {
    final m = e.argN(a, 1);
    if (m == 0) return 0.0;
    return (e.argN(a, 0) / m).roundToDouble() * m;
  }),
  FnSpec('CEILING', 'ARROTONDA.ECCESSO', _math, 'ARROTONDA.ECCESSO(num; peso)', 'Arrotonda per eccesso al multiplo indicato.',
      '=ARROTONDA.ECCESSO(4,2; 0,5)', 1, 2, (e, a) {
    final m = e.argN(a, 1, 1);
    return m == 0 ? 0.0 : (e.argN(a, 0) / m).ceilToDouble() * m;
  }),
  FnSpec('FLOOR', 'ARROTONDA.DIFETTO', _math, 'ARROTONDA.DIFETTO(num; peso)', 'Arrotonda per difetto al multiplo indicato.',
      '=ARROTONDA.DIFETTO(4,7; 0,5)', 1, 2, (e, a) {
    final m = e.argN(a, 1, 1);
    return m == 0 ? 0.0 : (e.argN(a, 0) / m).floorToDouble() * m;
  }),
  FnSpec('INT', 'INT', _math, 'INT(num)', 'Parte intera (arrotonda verso il basso).', '=INT(7,8)', 1, 1,
      (e, a) => e.argN(a, 0).floorToDouble()),
  FnSpec('TRUNC', 'TRONCA', _math, 'TRONCA(num; cifre)', 'Tronca i decimali senza arrotondare.', '=TRONCA(5,67; 1)', 1, 2,
      (e, a) {
    final f = math.pow(10, e.argN(a, 1, 0)).toDouble();
    return (e.argN(a, 0) * f).truncateToDouble() / f;
  }),
  FnSpec('MOD', 'RESTO', _math, 'RESTO(dividendo; divisore)', 'Resto della divisione.', '=RESTO(10; 3)', 2, 2, (e, a) {
    final d = e.argN(a, 1);
    if (d == 0) throw FErr.div0;
    final n = e.argN(a, 0);
    return n - d * (n / d).floorToDouble();
  }),
  FnSpec('QUOTIENT', 'QUOZIENTE', _math, 'QUOZIENTE(num; den)', 'Parte intera della divisione.', '=QUOZIENTE(10; 3)', 2, 2,
      (e, a) {
    final d = e.argN(a, 1);
    if (d == 0) throw FErr.div0;
    return (e.argN(a, 0) / d).truncateToDouble();
  }),
  FnSpec('POWER', 'POTENZA', _math, 'POTENZA(base; esponente)', 'Elevamento a potenza.', '=POTENZA(2; 10)', 2, 2,
      (e, a) => math.pow(e.argN(a, 0), e.argN(a, 1)).toDouble()),
  FnSpec('SQRT', 'RADQ', _math, 'RADQ(num)', 'Radice quadrata.', '=RADQ(81)', 1, 1, (e, a) {
    final v = e.argN(a, 0);
    if (v < 0) throw FErr.numE;
    return math.sqrt(v);
  }),
  FnSpec('EXP', 'EXP', _math, 'EXP(num)', 'e elevato al numero.', '=EXP(1)', 1, 1, (e, a) => math.exp(e.argN(a, 0))),
  FnSpec('LN', 'LN', _math, 'LN(num)', 'Logaritmo naturale.', '=LN(10)', 1, 1, (e, a) {
    final v = e.argN(a, 0);
    if (v <= 0) throw FErr.numE;
    return math.log(v);
  }),
  FnSpec('LOG', 'LOG', _math, 'LOG(num; base)', 'Logaritmo nella base indicata (10 se omessa).', '=LOG(8; 2)', 1, 2, (e, a) {
    final v = e.argN(a, 0), b = e.argN(a, 1, 10);
    if (v <= 0 || b <= 0 || b == 1) throw FErr.numE;
    return math.log(v) / math.log(b);
  }),
  FnSpec('LOG10', 'LOG10', _math, 'LOG10(num)', 'Logaritmo in base 10.', '=LOG10(1000)', 1, 1, (e, a) {
    final v = e.argN(a, 0);
    if (v <= 0) throw FErr.numE;
    return math.log(v) / math.ln10;
  }),
  FnSpec('PI', 'PI.GRECO', _math, 'PI.GRECO()', 'Il numero π.', '=PI.GRECO()*RADQ(2)', 0, 0, (e, a) => math.pi),
  FnSpec('RAND', 'CASUALE', _math, 'CASUALE()', 'Numero casuale tra 0 e 1.', '=CASUALE()', 0, 0,
      (e, a) => math.Random().nextDouble()),
  FnSpec('RANDBETWEEN', 'CASUALE.TRA', _math, 'CASUALE.TRA(min; max)', 'Intero casuale tra due valori.',
      '=CASUALE.TRA(1; 6)', 2, 2, (e, a) {
    final lo = e.argN(a, 0).ceil(), hi = e.argN(a, 1).floor();
    return (lo + math.Random().nextInt(hi - lo + 1)).toDouble();
  }),
  FnSpec('SIGN', 'SEGNO', _math, 'SEGNO(num)', '1 se positivo, -1 se negativo, 0 se zero.', '=SEGNO(-3)', 1, 1,
      (e, a) => e.argN(a, 0).sign),
  FnSpec('FACT', 'FATTORIALE', _math, 'FATTORIALE(num)', 'Fattoriale (n!).', '=FATTORIALE(5)', 1, 1,
      (e, a) => _fact(e.argN(a, 0).toInt())),
  FnSpec('COMBIN', 'COMBINAZIONE', _math, 'COMBINAZIONE(n; k)', 'Combinazioni di n elementi presi k alla volta.',
      '=COMBINAZIONE(10; 3)', 2, 2, (e, a) {
    final n = e.argN(a, 0).toInt(), k = e.argN(a, 1).toInt();
    if (k > n || k < 0) throw FErr.numE;
    return _fact(n) / (_fact(k) * _fact(n - k));
  }),
  FnSpec('PERMUT', 'PERMUTAZIONE', _math, 'PERMUTAZIONE(n; k)', 'Disposizioni di n elementi presi k alla volta.',
      '=PERMUTAZIONE(10; 3)', 2, 2, (e, a) {
    final n = e.argN(a, 0).toInt(), k = e.argN(a, 1).toInt();
    if (k > n || k < 0) throw FErr.numE;
    return _fact(n) / _fact(n - k);
  }),
  FnSpec('GCD', 'MCD', _math, 'MCD(num1; num2; …)', 'Massimo comun divisore.', '=MCD(24; 36)', 1, -1,
      (e, a) => e.nums(a).map((x) => x.toInt()).reduce(_gcd).toDouble()),
  FnSpec('LCM', 'MCM', _math, 'MCM(num1; num2; …)', 'Minimo comune multiplo.', '=MCM(4; 6)', 1, -1,
      (e, a) => e.nums(a).map((x) => x.toInt()).reduce((x, y) => x * y ~/ _gcd(x, y)).toDouble()),
  FnSpec('EVEN', 'PARI', _math, 'PARI(num)', 'Arrotonda al numero pari successivo.', '=PARI(3)', 1, 1, (e, a) {
    final v = e.argN(a, 0);
    final c = v.abs().ceil();
    return ((c.isOdd ? c + 1 : c) * v.sign).toDouble();
  }),
  FnSpec('ODD', 'DISPARI', _math, 'DISPARI(num)', 'Arrotonda al numero dispari successivo.', '=DISPARI(2)', 1, 1, (e, a) {
    final v = e.argN(a, 0);
    final c = v.abs().ceil();
    return ((c.isEven ? c + 1 : c) * (v < 0 ? -1 : 1)).toDouble();
  }),
  FnSpec('DEGREES', 'GRADI', _math, 'GRADI(radianti)', 'Converte radianti in gradi.', '=GRADI(PI.GRECO())', 1, 1,
      (e, a) => e.argN(a, 0) * 180 / math.pi),
  FnSpec('RADIANS', 'RADIANTI', _math, 'RADIANTI(gradi)', 'Converte gradi in radianti.', '=RADIANTI(180)', 1, 1,
      (e, a) => e.argN(a, 0) * math.pi / 180),
  FnSpec('SIN', 'SEN', _math, 'SEN(radianti)', 'Seno.', '=SEN(PI.GRECO()/2)', 1, 1, (e, a) => math.sin(e.argN(a, 0))),
  FnSpec('COS', 'COS', _math, 'COS(radianti)', 'Coseno.', '=COS(0)', 1, 1, (e, a) => math.cos(e.argN(a, 0))),
  FnSpec('TAN', 'TAN', _math, 'TAN(radianti)', 'Tangente.', '=TAN(PI.GRECO()/4)', 1, 1, (e, a) => math.tan(e.argN(a, 0))),
  FnSpec('ASIN', 'ARCSEN', _math, 'ARCSEN(num)', 'Arcoseno, in radianti.', '=ARCSEN(1)', 1, 1, (e, a) => math.asin(e.argN(a, 0))),
  FnSpec('ACOS', 'ARCCOS', _math, 'ARCCOS(num)', 'Arcocoseno, in radianti.', '=ARCCOS(0)', 1, 1, (e, a) => math.acos(e.argN(a, 0))),
  FnSpec('ATAN', 'ARCTAN', _math, 'ARCTAN(num)', 'Arcotangente, in radianti.', '=ARCTAN(1)', 1, 1, (e, a) => math.atan(e.argN(a, 0))),
  FnSpec('ATAN2', 'ARCTAN.2', _math, 'ARCTAN.2(x; y)', 'Arcotangente delle coordinate x e y.', '=ARCTAN.2(1; 1)', 2, 2,
      (e, a) => math.atan2(e.argN(a, 1), e.argN(a, 0))),
  FnSpec('SEQUENCE', 'SEQUENZA', _math, 'SEQUENZA(righe)', 'Il primo numero di una sequenza (1, 2, 3…): utile con il riempimento.',
      '=SEQUENZA(10)', 1, 4, (e, a) => e.argN(a, 3, 1)),
  // --- Statistica
  FnSpec('AVERAGE', 'MEDIA', _stat, 'MEDIA(num1; num2; …)', 'Media aritmetica.', '=MEDIA(C2:C30)', 1, -1, (e, a) {
    final v = e.nums(a);
    if (v.isEmpty) throw FErr.div0;
    return v.reduce((x, y) => x + y) / v.length;
  }),
  FnSpec('AVERAGEA', 'MEDIA.VALORI', _stat, 'MEDIA.VALORI(val1; …)', 'Media che conta il testo come 0 e VERO come 1.',
      '=MEDIA.VALORI(A1:A10)', 1, -1, (e, a) {
    final v = e.flat(a).where((x) => x != null && x != '').map((x) => x is num ? x.toDouble() : (x == true ? 1.0 : 0.0)).toList();
    if (v.isEmpty) throw FErr.div0;
    return v.reduce((x, y) => x + y) / v.length;
  }),
  FnSpec('MEDIAN', 'MEDIANA', _stat, 'MEDIANA(num1; …)', 'Valore centrale dei dati ordinati.', '=MEDIANA(B2:B50)', 1, -1,
      (e, a) => _percentile(e.nums(a), 0.5)),
  FnSpec('MODE', 'MODA', _stat, 'MODA(num1; …)', 'Valore più frequente.', '=MODA(A1:A20)', 1, -1, (e, a) {
    final counts = <double, int>{};
    for (final x in e.nums(a)) {
      counts[x] = (counts[x] ?? 0) + 1;
    }
    if (counts.isEmpty) throw FErr.na;
    final best = counts.entries.reduce((x, y) => y.value > x.value ? y : x);
    if (best.value < 2) throw FErr.na;
    return best.key;
  }),
  FnSpec('MIN', 'MIN', _stat, 'MIN(num1; …)', 'Valore minimo.', '=MIN(B2:B20)', 1, -1, (e, a) {
    final v = e.nums(a);
    return v.isEmpty ? 0.0 : v.reduce(math.min);
  }),
  FnSpec('MAX', 'MAX', _stat, 'MAX(num1; …)', 'Valore massimo.', '=MAX(B2:B20)', 1, -1, (e, a) {
    final v = e.nums(a);
    return v.isEmpty ? 0.0 : v.reduce(math.max);
  }),
  FnSpec('MINA', 'MIN.VALORI', _stat, 'MIN.VALORI(val1; …)', 'Minimo contando testo come 0.', '=MIN.VALORI(A1:A9)', 1, -1, (e, a) {
    final v = e.flat(a).where((x) => x != null && x != '').map((x) => x is num ? x.toDouble() : (x == true ? 1.0 : 0.0));
    return v.isEmpty ? 0.0 : v.reduce(math.min);
  }),
  FnSpec('MAXA', 'MAX.VALORI', _stat, 'MAX.VALORI(val1; …)', 'Massimo contando testo come 0.', '=MAX.VALORI(A1:A9)', 1, -1, (e, a) {
    final v = e.flat(a).where((x) => x != null && x != '').map((x) => x is num ? x.toDouble() : (x == true ? 1.0 : 0.0));
    return v.isEmpty ? 0.0 : v.reduce(math.max);
  }),
  FnSpec('COUNT', 'CONTA.NUMERI', _stat, 'CONTA.NUMERI(val1; …)', 'Conta le celle che contengono numeri.',
      '=CONTA.NUMERI(A1:A100)', 1, -1, (e, a) => e.flat(a).whereType<num>().length.toDouble()),
  FnSpec('COUNTA', 'CONTA.VALORI', _stat, 'CONTA.VALORI(val1; …)', 'Conta le celle non vuote.', '=CONTA.VALORI(A1:A100)', 1,
      -1, (e, a) => e.flat(a).where((x) => x != null && x != '').length.toDouble()),
  FnSpec('COUNTBLANK', 'CONTA.VUOTE', _stat, 'CONTA.VUOTE(intervallo)', 'Conta le celle vuote.', '=CONTA.VUOTE(A1:A100)', 1, 1,
      (e, a) => e.flat(a).where((x) => x == null || x == '').length.toDouble()),
  FnSpec('COUNTIF', 'CONTA.SE', _stat, 'CONTA.SE(intervallo; criterio)',
      'Conta le celle che rispettano un criterio (es. ">10", "Sì", "Rossi*").', '=CONTA.SE(C2:C50; "Sì")', 2, 2,
      (e, a) => _ifs(e, a, (v) => 0, countOnly: true, startCrit: 0)),
  FnSpec('COUNTIFS', 'CONTA.PIÙ.SE', _stat, 'CONTA.PIÙ.SE(int1; crit1; int2; crit2; …)', 'Conta le righe che rispettano tutti i criteri.',
      '=CONTA.PIÙ.SE(B2:B50; "Chirurgia"; C2:C50; ">65")', 2, -1, (e, a) => _ifs(e, a, (v) => 0, countOnly: true, startCrit: 0)),
  FnSpec('SUMIF', 'SOMMA.SE', _stat, 'SOMMA.SE(intervallo; criterio; int_somma)',
      'Somma i valori che rispettano un criterio.', '=SOMMA.SE(A2:A50; "Cibo"; C2:C50)', 2, 3, (e, a) {
    final crit = [a[0], a[1]];
    final target = a.length > 2 ? a[2] : a[0];
    return _ifs(e, [target, ...crit], (v) => v.fold<double>(0, (s, x) => s + x));
  }),
  FnSpec('SUMIFS', 'SOMMA.PIÙ.SE', _stat, 'SOMMA.PIÙ.SE(int_somma; int1; crit1; …)', 'Somma con più criteri.',
      '=SOMMA.PIÙ.SE(D2:D50; A2:A50; "Cibo"; B2:B50; ">=1/12/2026")', 3, -1,
      (e, a) => _ifs(e, a, (v) => v.fold<double>(0, (s, x) => s + x))),
  FnSpec('AVERAGEIF', 'MEDIA.SE', _stat, 'MEDIA.SE(intervallo; criterio; int_media)', 'Media dei valori che rispettano un criterio.',
      '=MEDIA.SE(B2:B50; ">0")', 2, 3, (e, a) {
    final target = a.length > 2 ? a[2] : a[0];
    return _ifs(e, [target, a[0], a[1]], (v) {
      if (v.isEmpty) throw FErr.div0;
      return v.reduce((x, y) => x + y) / v.length;
    });
  }),
  FnSpec('AVERAGEIFS', 'MEDIA.PIÙ.SE', _stat, 'MEDIA.PIÙ.SE(int_media; int1; crit1; …)', 'Media con più criteri.',
      '=MEDIA.PIÙ.SE(C2:C50; A2:A50; "M"; B2:B50; ">60")', 3, -1, (e, a) => _ifs(e, a, (v) {
            if (v.isEmpty) throw FErr.div0;
            return v.reduce((x, y) => x + y) / v.length;
          })),
  FnSpec('MAXIFS', 'MAX.PIÙ.SE', _stat, 'MAX.PIÙ.SE(int_max; int1; crit1; …)', 'Massimo tra i valori che rispettano i criteri.',
      '=MAX.PIÙ.SE(C2:C50; A2:A50; "Lunedì")', 3, -1, (e, a) => _ifs(e, a, (v) => v.isEmpty ? 0.0 : v.reduce(math.max))),
  FnSpec('MINIFS', 'MIN.PIÙ.SE', _stat, 'MIN.PIÙ.SE(int_min; int1; crit1; …)', 'Minimo tra i valori che rispettano i criteri.',
      '=MIN.PIÙ.SE(C2:C50; A2:A50; "Lunedì")', 3, -1, (e, a) => _ifs(e, a, (v) => v.isEmpty ? 0.0 : v.reduce(math.min))),
  FnSpec('STDEV', 'DEV.ST', _stat, 'DEV.ST(num1; …)', 'Deviazione standard di un campione.', '=DEV.ST(B2:B40)', 1, -1,
      (e, a) => _stdev(e.nums(a), true)),
  FnSpec('STDEVP', 'DEV.ST.P', _stat, 'DEV.ST.P(num1; …)', 'Deviazione standard dell\'intera popolazione.', '=DEV.ST.P(B2:B40)',
      1, -1, (e, a) => _stdev(e.nums(a), false)),
  FnSpec('VAR', 'VAR', _stat, 'VAR(num1; …)', 'Varianza di un campione.', '=VAR(B2:B40)', 1, -1, (e, a) {
    final s = _stdev(e.nums(a), true);
    return s * s;
  }),
  FnSpec('VARP', 'VAR.P', _stat, 'VAR.P(num1; …)', 'Varianza della popolazione.', '=VAR.P(B2:B40)', 1, -1, (e, a) {
    final s = _stdev(e.nums(a), false);
    return s * s;
  }),
  FnSpec('DEVSQ', 'DEV.Q', _stat, 'DEV.Q(num1; …)', 'Somma dei quadrati degli scarti dalla media.', '=DEV.Q(A1:A9)', 1, -1, (e, a) {
    final v = e.nums(a);
    if (v.isEmpty) return 0.0;
    final m = v.reduce((x, y) => x + y) / v.length;
    return v.fold<double>(0, (s, x) => s + (x - m) * (x - m));
  }),
  FnSpec('AVEDEV', 'MEDIA.DEV', _stat, 'MEDIA.DEV(num1; …)', 'Media degli scarti assoluti dalla media.', '=MEDIA.DEV(A1:A9)', 1, -1,
      (e, a) {
    final v = e.nums(a);
    if (v.isEmpty) throw FErr.div0;
    final m = v.reduce((x, y) => x + y) / v.length;
    return v.fold<double>(0, (s, x) => s + (x - m).abs()) / v.length;
  }),
  FnSpec('STANDARDIZE', 'NORMALIZZA', _stat, 'NORMALIZZA(x; media; dev_st)', 'Punteggio z: quante deviazioni standard dalla media.',
      '=NORMALIZZA(130; 100; 15)', 3, 3, (e, a) {
    final sd = e.argN(a, 2);
    if (sd <= 0) throw FErr.numE;
    return (e.argN(a, 0) - e.argN(a, 1)) / sd;
  }),
  FnSpec('LARGE', 'GRANDE', _stat, 'GRANDE(intervallo; k)', 'Il k-esimo valore più grande.', '=GRANDE(B2:B50; 3)', 2, 2, (e, a) {
    final v = e.nums([a[0]])..sort((x, y) => y.compareTo(x));
    final k = e.argN(a, 1).toInt();
    if (k < 1 || k > v.length) throw FErr.numE;
    return v[k - 1];
  }),
  FnSpec('SMALL', 'PICCOLO', _stat, 'PICCOLO(intervallo; k)', 'Il k-esimo valore più piccolo.', '=PICCOLO(B2:B50; 2)', 2, 2, (e, a) {
    final v = e.nums([a[0]])..sort();
    final k = e.argN(a, 1).toInt();
    if (k < 1 || k > v.length) throw FErr.numE;
    return v[k - 1];
  }),
  FnSpec('RANK', 'RANGO', _stat, 'RANGO(num; intervallo; ordine)', 'Posizione del numero nella classifica (0 = decrescente).',
      r'=RANGO(B2; B$2:B$30)', 2, 3, (e, a) {
    final x = e.argN(a, 0);
    final v = e.nums([a[1]]);
    final asc = e.argN(a, 2, 0) != 0;
    final pos = v.where((y) => asc ? y < x : y > x).length + 1;
    if (!v.contains(x)) throw FErr.na;
    return pos.toDouble();
  }),
  FnSpec('PERCENTILE', 'PERCENTILE', _stat, 'PERCENTILE(intervallo; k)', 'Il k-esimo percentile (k tra 0 e 1).',
      '=PERCENTILE(B2:B100; 0,9)', 2, 2, (e, a) => _percentile(e.nums([a[0]]), e.argN(a, 1))),
  FnSpec('QUARTILE', 'QUARTILE', _stat, 'QUARTILE(intervallo; quarto)', 'Quartile (0 min, 1, 2 mediana, 3, 4 max).',
      '=QUARTILE(B2:B100; 1)', 2, 2, (e, a) => _percentile(e.nums([a[0]]), e.argN(a, 1) / 4)),
  FnSpec('CORREL', 'CORRELAZIONE', _stat, 'CORRELAZIONE(int1; int2)', 'Coefficiente di correlazione di Pearson.',
      '=CORRELAZIONE(B2:B50; C2:C50)', 2, 2, (e, a) {
    final x = e.nums([a[0]]), y = e.nums([a[1]]);
    final n = math.min(x.length, y.length);
    if (n < 2) throw FErr.div0;
    final mx = x.take(n).reduce((p, q) => p + q) / n, my = y.take(n).reduce((p, q) => p + q) / n;
    var sxy = 0.0, sxx = 0.0, syy = 0.0;
    for (var i = 0; i < n; i++) {
      sxy += (x[i] - mx) * (y[i] - my);
      sxx += (x[i] - mx) * (x[i] - mx);
      syy += (y[i] - my) * (y[i] - my);
    }
    if (sxx == 0 || syy == 0) throw FErr.div0;
    return sxy / math.sqrt(sxx * syy);
  }),
  FnSpec('SLOPE', 'PENDENZA', _stat, 'PENDENZA(y_noti; x_noti)', 'Pendenza della retta di regressione.', '=PENDENZA(C2:C20; B2:B20)', 2,
      2, (e, a) {
    final y = e.nums([a[0]]), x = e.nums([a[1]]);
    final n = math.min(x.length, y.length);
    final mx = x.take(n).reduce((p, q) => p + q) / n, my = y.take(n).reduce((p, q) => p + q) / n;
    var sxy = 0.0, sxx = 0.0;
    for (var i = 0; i < n; i++) {
      sxy += (x[i] - mx) * (y[i] - my);
      sxx += (x[i] - mx) * (x[i] - mx);
    }
    if (sxx == 0) throw FErr.div0;
    return sxy / sxx;
  }),
  FnSpec('INTERCEPT', 'INTERCETTA', _stat, 'INTERCETTA(y_noti; x_noti)', 'Intercetta della retta di regressione.',
      '=INTERCETTA(C2:C20; B2:B20)', 2, 2, (e, a) {
    final slope = functions['SLOPE']!.fn(e, a) as double;
    final y = e.nums([a[0]]), x = e.nums([a[1]]);
    final n = math.min(x.length, y.length);
    return y.take(n).reduce((p, q) => p + q) / n - slope * x.take(n).reduce((p, q) => p + q) / n;
  }),
  FnSpec('FORECAST', 'PREVISIONE', _stat, 'PREVISIONE(x; y_noti; x_noti)', 'Previsione lineare del valore y per x.',
      '=PREVISIONE(30; C2:C20; B2:B20)', 3, 3, (e, a) {
    final slope = functions['SLOPE']!.fn(e, [a[1], a[2]]) as double;
    final icpt = functions['INTERCEPT']!.fn(e, [a[1], a[2]]) as double;
    return icpt + slope * e.argN(a, 0);
  }),
  FnSpec('GEOMEAN', 'MEDIA.GEOMETRICA', _stat, 'MEDIA.GEOMETRICA(num1; …)', 'Media geometrica (valori positivi).',
      '=MEDIA.GEOMETRICA(B2:B10)', 1, -1, (e, a) {
    final v = e.nums(a);
    if (v.isEmpty || v.any((x) => x <= 0)) throw FErr.numE;
    return math.exp(v.fold<double>(0, (s, x) => s + math.log(x)) / v.length);
  }),
  FnSpec('HARMEAN', 'MEDIA.ARMONICA', _stat, 'MEDIA.ARMONICA(num1; …)', 'Media armonica (valori positivi).',
      '=MEDIA.ARMONICA(B2:B10)', 1, -1, (e, a) {
    final v = e.nums(a);
    if (v.isEmpty || v.any((x) => x <= 0)) throw FErr.numE;
    return v.length / v.fold<double>(0, (s, x) => s + 1 / x);
  }),
  // --- Logica
  FnSpec('IF', 'SE', _log, 'SE(test; se_vero; se_falso)', 'Restituisce un valore se la condizione è vera, un altro se è falsa.',
      '=SE(B2>=18; "Maggiorenne"; "Minorenne")', 1, 3, (e, a) {
    final t = _Eval.truth(e.scalar(e.ev(a[0])));
    if (t) return a.length > 1 ? e.scalar(e.ev(a[1])) : true;
    return a.length > 2 ? e.scalar(e.ev(a[2])) : false;
  }),
  FnSpec('IFS', 'PIÙ.SE', _log, 'PIÙ.SE(test1; valore1; test2; valore2; …)', 'Controlla più condizioni e restituisce il valore della prima vera.',
      '=PIÙ.SE(B2>=90; "Ottimo"; B2>=60; "Buono"; VERO; "Insufficiente")', 2, -1, (e, a) {
    for (var i = 0; i + 1 < a.length; i += 2) {
      if (_Eval.truth(e.scalar(e.ev(a[i])))) return e.scalar(e.ev(a[i + 1]));
    }
    throw FErr.na;
  }),
  FnSpec('AND', 'E', _log, 'E(cond1; cond2; …)', 'VERO se tutte le condizioni sono vere.', '=E(B2>0; C2<100)', 1, -1,
      (e, a) => e.flat(a).where((x) => x != null && x != '').every(_Eval.truth)),
  FnSpec('OR', 'O', _log, 'O(cond1; cond2; …)', 'VERO se almeno una condizione è vera.', '=O(B2="Sì"; C2="Sì")', 1, -1,
      (e, a) => e.flat(a).where((x) => x != null && x != '').any(_Eval.truth)),
  FnSpec('XOR', 'XOR', _log, 'XOR(cond1; …)', 'VERO se è vero un numero dispari di condizioni.', '=XOR(A1; B1)', 1, -1,
      (e, a) => e.flat(a).where((x) => x != null && x != '').where(_Eval.truth).length.isOdd),
  FnSpec('NOT', 'NON', _log, 'NON(cond)', 'Inverte VERO e FALSO.', '=NON(A1>5)', 1, 1, (e, a) => !_Eval.truth(e.arg(a, 0))),
  FnSpec('TRUE', 'VERO', _log, 'VERO()', 'Il valore logico VERO.', '=VERO()', 0, 0, (e, a) => true),
  FnSpec('FALSE', 'FALSO', _log, 'FALSO()', 'Il valore logico FALSO.', '=FALSO()', 0, 0, (e, a) => false),
  FnSpec('IFERROR', 'SE.ERRORE', _log, 'SE.ERRORE(valore; se_errore)', 'Se il calcolo dà errore restituisce l\'alternativa.',
      '=SE.ERRORE(B2/C2; 0)', 2, 2, (e, a) {
    try {
      return e.scalar(e.ev(a[0]));
    } on FErr {
      return e.scalar(e.ev(a[1]));
    }
  }),
  FnSpec('IFNA', 'SE.NON.DISP.', _log, 'SE.NON.DISP.(valore; alternativa)', 'Se il risultato è #N/D restituisce l\'alternativa.',
      '=SE.NON.DISP.(CERCA.VERT(…); "Non trovato")', 2, 2, (e, a) {
    try {
      return e.scalar(e.ev(a[0]));
    } on FErr catch (x) {
      if (x.code == '#N/D') return e.scalar(e.ev(a[1]));
      rethrow;
    }
  }),
  FnSpec('SWITCH', 'SWITCH', _log, 'SWITCH(espressione; val1; ris1; …; predefinito)', 'Confronta un valore con un elenco e restituisce il risultato corrispondente.',
      '=SWITCH(A2; 1; "Lun"; 2; "Mar"; "Altro")', 3, -1, (e, a) {
    final x = e.arg(a, 0);
    var i = 1;
    for (; i + 1 < a.length; i += 2) {
      if (_Eval.compare(x, e.arg(a, i), '=')) return e.arg(a, i + 1);
    }
    if (i < a.length) return e.arg(a, i);
    throw FErr.na;
  }),
  FnSpec('CHOOSE', 'SCEGLI', _log, 'SCEGLI(indice; val1; val2; …)', 'Sceglie un valore dall\'elenco in base al numero.',
      '=SCEGLI(2; "Rosso"; "Verde"; "Blu")', 2, -1, (e, a) {
    final i = e.argN(a, 0).toInt();
    if (i < 1 || i >= a.length) throw FErr.value;
    return e.arg(a, i);
  }),
  // --- Informazioni
  FnSpec('ISBLANK', 'VAL.VUOTO', _info, 'VAL.VUOTO(valore)', 'VERO se la cella è vuota.', '=VAL.VUOTO(A2)', 1, 1, (e, a) {
    final v = e.arg(a, 0);
    return v == null || v == '';
  }),
  FnSpec('ISNUMBER', 'VAL.NUMERO', _info, 'VAL.NUMERO(valore)', 'VERO se è un numero.', '=VAL.NUMERO(B2)', 1, 1,
      (e, a) => e.arg(a, 0) is num),
  FnSpec('ISTEXT', 'VAL.TESTO', _info, 'VAL.TESTO(valore)', 'VERO se è testo.', '=VAL.TESTO(A2)', 1, 1, (e, a) {
    final v = e.arg(a, 0);
    return v is String && v.isNotEmpty;
  }),
  FnSpec('ISLOGICAL', 'VAL.LOGICO', _info, 'VAL.LOGICO(valore)', 'VERO se è VERO o FALSO.', '=VAL.LOGICO(A2)', 1, 1,
      (e, a) => e.arg(a, 0) is bool),
  FnSpec('ISERROR', 'VAL.ERRORE', _info, 'VAL.ERRORE(valore)', 'VERO se il calcolo dà un errore.', '=VAL.ERRORE(B2/C2)', 1, 1, (e, a) {
    try {
      e.scalar(e.ev(a[0]));
      return false;
    } on FErr {
      return true;
    }
  }),
  FnSpec('ISNA', 'VAL.NON.DISP', _info, 'VAL.NON.DISP(valore)', 'VERO se il risultato è #N/D.', '=VAL.NON.DISP(CONFRONTA(…))', 1, 1,
      (e, a) {
    try {
      e.scalar(e.ev(a[0]));
      return false;
    } on FErr catch (x) {
      return x.code == '#N/D';
    }
  }),
  FnSpec('ISEVEN', 'VAL.PARI', _info, 'VAL.PARI(num)', 'VERO se il numero è pari.', '=VAL.PARI(4)', 1, 1,
      (e, a) => e.argN(a, 0).truncate().isEven),
  FnSpec('ISODD', 'VAL.DISPARI', _info, 'VAL.DISPARI(num)', 'VERO se il numero è dispari.', '=VAL.DISPARI(3)', 1, 1,
      (e, a) => e.argN(a, 0).truncate().isOdd),
  // --- Testo
  FnSpec('CONCATENATE', 'CONCATENA', _txt, 'CONCATENA(testo1; testo2; …)', 'Unisce più testi.', '=CONCATENA(A2; " "; B2)', 1, -1,
      (e, a) => a.map((n) => _Eval.text(e.scalar(e.ev(n)))).join()),
  FnSpec('CONCAT', 'CONCAT', _txt, 'CONCAT(testo1; …)', 'Unisce testi e intervalli.', '=CONCAT(A2:C2)', 1, -1,
      (e, a) => e.flat(a).map(_Eval.text).join()),
  FnSpec('TEXTJOIN', 'TESTO.UNISCI', _txt, 'TESTO.UNISCI(separatore; ignora_vuote; testo1; …)', 'Unisce testi con un separatore.',
      '=TESTO.UNISCI(", "; VERO; A2:A10)', 3, -1, (e, a) {
    final sep = e.argS(a, 0);
    final skip = _Eval.truth(e.arg(a, 1, true));
    return e.flat(a.sublist(2)).map(_Eval.text).where((s) => !skip || s.isNotEmpty).join(sep);
  }),
  FnSpec('LEFT', 'SINISTRA', _txt, 'SINISTRA(testo; num_caratteri)', 'I primi caratteri a sinistra.', '=SINISTRA(A2; 3)', 1, 2, (e, a) {
    final s = e.argS(a, 0);
    return s.substring(0, math.min(s.length, e.argN(a, 1, 1).toInt()));
  }),
  FnSpec('RIGHT', 'DESTRA', _txt, 'DESTRA(testo; num_caratteri)', 'Gli ultimi caratteri a destra.', '=DESTRA(A2; 4)', 1, 2, (e, a) {
    final s = e.argS(a, 0);
    final n = math.min(s.length, e.argN(a, 1, 1).toInt());
    return s.substring(s.length - n);
  }),
  FnSpec('MID', 'STRINGA.ESTRAI', _txt, 'STRINGA.ESTRAI(testo; inizio; num_caratteri)', 'Estrae una parte del testo.',
      '=STRINGA.ESTRAI(A2; 4; 2)', 3, 3, (e, a) {
    final s = e.argS(a, 0);
    final st = (e.argN(a, 1).toInt() - 1).clamp(0, s.length);
    return s.substring(st, math.min(s.length, st + e.argN(a, 2).toInt()));
  }),
  FnSpec('LEN', 'LUNGHEZZA', _txt, 'LUNGHEZZA(testo)', 'Numero di caratteri.', '=LUNGHEZZA(A2)', 1, 1,
      (e, a) => e.argS(a, 0).length.toDouble()),
  FnSpec('UPPER', 'MAIUSC', _txt, 'MAIUSC(testo)', 'Tutto in maiuscolo.', '=MAIUSC(A2)', 1, 1, (e, a) => e.argS(a, 0).toUpperCase()),
  FnSpec('LOWER', 'MINUSC', _txt, 'MINUSC(testo)', 'Tutto in minuscolo.', '=MINUSC(A2)', 1, 1, (e, a) => e.argS(a, 0).toLowerCase()),
  FnSpec('PROPER', 'MAIUSC.INIZ', _txt, 'MAIUSC.INIZ(testo)', 'Iniziali maiuscole.', '=MAIUSC.INIZ("mario rossi")', 1, 1,
      (e, a) => e.argS(a, 0).toLowerCase().replaceAllMapped(RegExp(r"(^|[\s'-])(\S)"), (m) => '${m[1]}${m[2]!.toUpperCase()}')),
  FnSpec('TRIM', 'ANNULLA.SPAZI', _txt, 'ANNULLA.SPAZI(testo)', 'Toglie gli spazi in più.', '=ANNULLA.SPAZI(A2)', 1, 1,
      (e, a) => e.argS(a, 0).trim().replaceAll(RegExp(r'\s+'), ' ')),
  FnSpec('SUBSTITUTE', 'SOSTITUISCI', _txt, 'SOSTITUISCI(testo; vecchio; nuovo)', 'Sostituisce un testo con un altro.',
      '=SOSTITUISCI(A2; "-"; "/")', 3, 4, (e, a) => e.argS(a, 0).replaceAll(e.argS(a, 1), e.argS(a, 2))),
  FnSpec('REPLACE', 'RIMPIAZZA', _txt, 'RIMPIAZZA(testo; inizio; num_car; nuovo)', 'Sostituisce i caratteri in una posizione.',
      '=RIMPIAZZA(A2; 1; 3; "XYZ")', 4, 4, (e, a) {
    final s = e.argS(a, 0);
    final st = (e.argN(a, 1).toInt() - 1).clamp(0, s.length);
    final en = math.min(s.length, st + e.argN(a, 2).toInt());
    return s.replaceRange(st, en, e.argS(a, 3));
  }),
  FnSpec('FIND', 'TROVA', _txt, 'TROVA(cosa; testo; inizio)', 'Posizione di un testo (distingue maiuscole).', '=TROVA("@"; A2)', 2, 3,
      (e, a) {
    final i = e.argS(a, 1).indexOf(e.argS(a, 0), (e.argN(a, 2, 1).toInt() - 1).clamp(0, 1 << 30));
    if (i < 0) throw FErr.value;
    return (i + 1).toDouble();
  }),
  FnSpec('SEARCH', 'RICERCA', _txt, 'RICERCA(cosa; testo; inizio)', 'Posizione di un testo (senza distinguere maiuscole).',
      '=RICERCA("rossi"; A2)', 2, 3, (e, a) {
    final i = e.argS(a, 1).toLowerCase().indexOf(e.argS(a, 0).toLowerCase(), (e.argN(a, 2, 1).toInt() - 1).clamp(0, 1 << 30));
    if (i < 0) throw FErr.value;
    return (i + 1).toDouble();
  }),
  FnSpec('TEXTBEFORE', 'TESTO.PRIMA', _txt, 'TESTO.PRIMA(testo; separatore)', 'Il testo prima del separatore.',
      '=TESTO.PRIMA(A2; "@")', 2, 2, (e, a) {
    final s = e.argS(a, 0), sep = e.argS(a, 1);
    final i = s.indexOf(sep);
    if (i < 0) throw FErr.na;
    return s.substring(0, i);
  }),
  FnSpec('TEXTAFTER', 'TESTO.DOPO', _txt, 'TESTO.DOPO(testo; separatore)', 'Il testo dopo il separatore.', '=TESTO.DOPO(A2; "@")', 2,
      2, (e, a) {
    final s = e.argS(a, 0), sep = e.argS(a, 1);
    final i = s.indexOf(sep);
    if (i < 0) throw FErr.na;
    return s.substring(i + sep.length);
  }),
  FnSpec('REPT', 'RIPETI', _txt, 'RIPETI(testo; volte)', 'Ripete il testo più volte.', '=RIPETI("★"; 4)', 2, 2,
      (e, a) => e.argS(a, 0) * e.argN(a, 1).toInt()),
  FnSpec('TEXT', 'TESTO', _txt, 'TESTO(valore; formato)', 'Numero o data come testo nel formato scelto ("0,00", "0%", "gg/mm/aaaa").',
      '=TESTO(A2; "gg/mm/aaaa")', 2, 2, (e, a) => formatValue(e.arg(a, 0), e.argS(a, 1))),
  FnSpec('DOLLAR', 'EURO', _txt, 'EURO(num; decimali)', 'Numero come importo in euro.', '=EURO(1234,5)', 1, 2,
      (e, a) => formatValue(e.argN(a, 0), 'eur${e.argN(a, 1, 2).toInt()}')),
  FnSpec('VALUE', 'VALORE', _txt, 'VALORE(testo)', 'Converte un testo in numero.', '=VALORE("12,5")', 1, 1,
      (e, a) => _Eval.num_(e.argS(a, 0))),
  FnSpec('NUMBERVALUE', 'NUMERO.VALORE', _txt, 'NUMERO.VALORE(testo)', 'Converte un testo in numero (anche 1.234,56).',
      '=NUMERO.VALORE("1.234,56")', 1, 3, (e, a) {
    final s = e.argS(a, 0).replaceAll('.', '').replaceAll(',', '.').replaceAll(RegExp(r'[^0-9.\-]'), '');
    return double.tryParse(s) ?? (throw FErr.value);
  }),
  FnSpec('EXACT', 'IDENTICO', _txt, 'IDENTICO(testo1; testo2)', 'VERO se i due testi sono identici.', '=IDENTICO(A2; B2)', 2, 2,
      (e, a) => e.argS(a, 0) == e.argS(a, 1)),
  FnSpec('CHAR', 'CODICE.CARATT', _txt, 'CODICE.CARATT(num)', 'Il carattere con quel codice.', '=CODICE.CARATT(65)', 1, 1,
      (e, a) => String.fromCharCode(e.argN(a, 0).toInt())),
  FnSpec('CODE', 'CODICE', _txt, 'CODICE(testo)', 'Codice del primo carattere.', '=CODICE("A")', 1, 1, (e, a) {
    final s = e.argS(a, 0);
    if (s.isEmpty) throw FErr.value;
    return s.codeUnitAt(0).toDouble();
  }),
  FnSpec('ROMAN', 'NUMERO.ROMANO', _txt, 'NUMERO.ROMANO(num)', 'Numero in cifre romane.', '=NUMERO.ROMANO(2026)', 1, 2, (e, a) {
    var n = e.argN(a, 0).toInt();
    if (n <= 0 || n > 3999) throw FErr.value;
    const v = [1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1];
    const s = ['M', 'CM', 'D', 'CD', 'C', 'XC', 'L', 'XL', 'X', 'IX', 'V', 'IV', 'I'];
    final b = StringBuffer();
    for (var i = 0; i < v.length; i++) {
      while (n >= v[i]) {
        b.write(s[i]);
        n -= v[i];
      }
    }
    return b.toString();
  }),
  // --- Data e ora
  FnSpec('TODAY', 'OGGI', _date, 'OGGI()', 'La data di oggi.', '=OGGI()', 0, 0, (e, a) {
    final n = DateTime.now();
    return toSerial(DateTime(n.year, n.month, n.day));
  }),
  FnSpec('NOW', 'ADESSO', _date, 'ADESSO()', 'Data e ora attuali.', '=ADESSO()', 0, 0, (e, a) => toSerial(DateTime.now())),
  FnSpec('DATE', 'DATA', _date, 'DATA(anno; mese; giorno)', 'Crea una data.', '=DATA(2026; 12; 25)', 3, 3,
      (e, a) => toSerial(DateTime(e.argN(a, 0).toInt(), e.argN(a, 1).toInt(), e.argN(a, 2).toInt()))),
  FnSpec('DATEVALUE', 'DATA.VALORE', _date, 'DATA.VALORE(testo)', 'Converte un testo come "25/12/2026" in data.',
      '=DATA.VALORE("25/12/2026")', 1, 1, (e, a) {
    final d = parseDate(e.argS(a, 0));
    if (d == null) throw FErr.value;
    return toSerial(d);
  }),
  FnSpec('TIME', 'ORARIO', _date, 'ORARIO(ora; minuti; secondi)', 'Crea un orario.', '=ORARIO(14; 30; 0)', 3, 3,
      (e, a) => (e.argN(a, 0) * 3600 + e.argN(a, 1) * 60 + e.argN(a, 2)) / 86400),
  FnSpec('YEAR', 'ANNO', _date, 'ANNO(data)', 'L\'anno di una data.', '=ANNO(A2)', 1, 1, (e, a) => fromSerial(e.argN(a, 0)).year.toDouble()),
  FnSpec('MONTH', 'MESE', _date, 'MESE(data)', 'Il mese (1-12).', '=MESE(A2)', 1, 1, (e, a) => fromSerial(e.argN(a, 0)).month.toDouble()),
  FnSpec('DAY', 'GIORNO', _date, 'GIORNO(data)', 'Il giorno del mese.', '=GIORNO(A2)', 1, 1, (e, a) => fromSerial(e.argN(a, 0)).day.toDouble()),
  FnSpec('HOUR', 'ORA', _date, 'ORA(orario)', 'L\'ora (0-23).', '=ORA(B2)', 1, 1, (e, a) => fromSerial(e.argN(a, 0)).hour.toDouble()),
  FnSpec('MINUTE', 'MINUTO', _date, 'MINUTO(orario)', 'I minuti.', '=MINUTO(B2)', 1, 1, (e, a) => fromSerial(e.argN(a, 0)).minute.toDouble()),
  FnSpec('SECOND', 'SECONDO', _date, 'SECONDO(orario)', 'I secondi.', '=SECONDO(B2)', 1, 1, (e, a) => fromSerial(e.argN(a, 0)).second.toDouble()),
  FnSpec('WEEKDAY', 'GIORNO.SETTIMANA', _date, 'GIORNO.SETTIMANA(data; tipo)', 'Giorno della settimana (tipo 2: lunedì = 1).',
      '=GIORNO.SETTIMANA(A2; 2)', 1, 2, (e, a) {
    final wd = fromSerial(e.argN(a, 0)).weekday; // 1 lun … 7 dom
    final t = e.argN(a, 1, 1).toInt();
    if (t == 2) return wd.toDouble();
    if (t == 3) return (wd - 1).toDouble();
    return (wd % 7 + 1).toDouble();
  }),
  FnSpec('WEEKNUM', 'NUM.SETTIMANA', _date, 'NUM.SETTIMANA(data)', 'Numero della settimana nell\'anno (ISO).', '=NUM.SETTIMANA(A2)', 1, 2,
      (e, a) {
    final d = fromSerial(e.argN(a, 0));
    final thursday = d.add(Duration(days: 4 - d.weekday));
    final first = DateTime(thursday.year, 1, 1);
    return (thursday.difference(first).inDays ~/ 7 + 1).toDouble();
  }),
  FnSpec('DAYS', 'GIORNI', _date, 'GIORNI(data_fine; data_inizio)', 'Giorni tra due date.', '=GIORNI(B2; A2)', 2, 2,
      (e, a) => (e.argN(a, 0) - e.argN(a, 1)).roundToDouble()),
  FnSpec('DATEDIF', 'DATA.DIFF', _date, 'DATA.DIFF(inizio; fine; "Y"/"M"/"D")', 'Differenza tra date in anni, mesi o giorni (es. età).',
      '=DATA.DIFF(B2; OGGI(); "Y")', 3, 3, (e, a) {
    final s = fromSerial(e.argN(a, 0)), f = fromSerial(e.argN(a, 1));
    final u = e.argS(a, 2).toUpperCase();
    if (f.isBefore(s)) throw FErr.numE;
    var months = (f.year - s.year) * 12 + f.month - s.month;
    if (f.day < s.day) months--;
    switch (u) {
      case 'Y':
        return (months ~/ 12).toDouble();
      case 'M':
        return months.toDouble();
      case 'D':
        return f.difference(s).inDays.toDouble();
      case 'YM':
        return (months % 12).toDouble();
      case 'MD':
        final anchor = DateTime(f.year, f.month - (f.day < s.day ? 1 : 0), s.day);
        return f.difference(anchor).inDays.toDouble();
    }
    throw FErr.numE;
  }),
  FnSpec('EDATE', 'DATA.MESE', _date, 'DATA.MESE(data; mesi)', 'La data spostata di N mesi.', '=DATA.MESE(A2; 6)', 2, 2, (e, a) {
    final d = fromSerial(e.argN(a, 0));
    final m = e.argN(a, 1).toInt();
    final last = DateTime(d.year, d.month + m + 1, 0).day;
    return toSerial(DateTime(d.year, d.month + m, math.min(d.day, last)));
  }),
  FnSpec('EOMONTH', 'FINE.MESE', _date, 'FINE.MESE(data; mesi)', 'L\'ultimo giorno del mese (spostato di N mesi).',
      '=FINE.MESE(A2; 0)', 2, 2, (e, a) {
    final d = fromSerial(e.argN(a, 0));
    return toSerial(DateTime(d.year, d.month + e.argN(a, 1).toInt() + 1, 0));
  }),
  FnSpec('NETWORKDAYS', 'GIORNI.LAVORATIVI.TOT', _date, 'GIORNI.LAVORATIVI.TOT(inizio; fine)', 'Giorni lavorativi (lun-ven) tra due date.',
      '=GIORNI.LAVORATIVI.TOT(A2; B2)', 2, 3, (e, a) {
    var s = fromSerial(e.argN(a, 0)), f = fromSerial(e.argN(a, 1));
    var sign = 1.0;
    if (f.isBefore(s)) {
      final t = s;
      s = f;
      f = t;
      sign = -1;
    }
    var n = 0;
    for (var d = s; !d.isAfter(f); d = d.add(const Duration(days: 1))) {
      if (d.weekday <= 5) n++;
    }
    return n * sign;
  }),
  FnSpec('WORKDAY', 'GIORNO.LAVORATIVO', _date, 'GIORNO.LAVORATIVO(inizio; giorni)', 'La data dopo N giorni lavorativi.',
      '=GIORNO.LAVORATIVO(A2; 10)', 2, 3, (e, a) {
    var d = fromSerial(e.argN(a, 0));
    var n = e.argN(a, 1).toInt();
    final step = n >= 0 ? 1 : -1;
    while (n != 0) {
      d = d.add(Duration(days: step));
      if (d.weekday <= 5) n -= step;
    }
    return toSerial(d);
  }),
  // --- Ricerca
  FnSpec('VLOOKUP', 'CERCA.VERT', _look, 'CERCA.VERT(valore; tabella; colonna; FALSO)',
      'Cerca un valore nella prima colonna di una tabella e restituisce il dato della colonna indicata.',
      '=CERCA.VERT(A2; Farmaci!A:C; 3; FALSO)', 3, 4, (e, a) {
    final key = e.arg(a, 0);
    final t = e.range(a[1]);
    final col = e.argN(a, 2).toInt() - 1;
    final approx = a.length > 3 ? _Eval.truth(e.arg(a, 3)) : true;
    final first = RangeVal([
      for (final r in t.rows) [r.isEmpty ? null : r.first]
    ]);
    final i = _lookupExact(first, key, approx: approx);
    if (i < 0) throw FErr.na;
    if (col < 0 || col >= t.width) throw FErr.ref;
    return t.rows[i][col];
  }),
  FnSpec('HLOOKUP', 'CERCA.ORIZZ', _look, 'CERCA.ORIZZ(valore; tabella; riga; FALSO)', 'Come CERCA.VERT ma in orizzontale.',
      '=CERCA.ORIZZ("Mar"; A1:M3; 2; FALSO)', 3, 4, (e, a) {
    final key = e.arg(a, 0);
    final t = e.range(a[1]);
    final row = e.argN(a, 2).toInt() - 1;
    final approx = a.length > 3 ? _Eval.truth(e.arg(a, 3)) : true;
    final i = _lookupExact(RangeVal([t.rows.first]), key, approx: approx);
    if (i < 0) throw FErr.na;
    if (row < 0 || row >= t.height) throw FErr.ref;
    return t.rows[row][i];
  }),
  FnSpec('XLOOKUP', 'CERCA.X', _look, 'CERCA.X(valore; dove_cercare; cosa_restituire; se_non_trovato)',
      'Ricerca moderna: cerca in una colonna e restituisce il valore corrispondente di un\'altra.',
      '=CERCA.X(A2; Pazienti!A:A; Pazienti!D:D; "—")', 3, 4, (e, a) {
    final i = _lookupExact(e.range(a[1]), e.arg(a, 0));
    if (i < 0) {
      if (a.length > 3) return e.arg(a, 3);
      throw FErr.na;
    }
    final ret = e.range(a[2]).flat.toList();
    return i < ret.length ? ret[i] : null;
  }),
  FnSpec('INDEX', 'INDICE', _look, 'INDICE(intervallo; riga; colonna)', 'Il valore alla riga e colonna indicate.', '=INDICE(A2:D50; 5; 3)',
      2, 3, (e, a) {
    final t = e.range(a[0]);
    var r = e.argN(a, 1).toInt() - 1, c = e.argN(a, 2, 1).toInt() - 1;
    if (t.height == 1 && a.length == 2) {
      c = r;
      r = 0;
    }
    if (r < 0 || r >= t.height || c < 0 || c >= t.width) throw FErr.ref;
    return t.rows[r][c];
  }),
  FnSpec('MATCH', 'CONFRONTA', _look, 'CONFRONTA(valore; intervallo; 0)', 'Posizione del valore nell\'intervallo (0 = corrispondenza esatta).',
      '=CONFRONTA("Rossi"; A2:A50; 0)', 2, 3, (e, a) {
    final type = e.argN(a, 2, 1).toInt();
    final i = _lookupExact(e.range(a[1]), e.arg(a, 0), approx: type != 0);
    if (i < 0) throw FErr.na;
    return (i + 1).toDouble();
  }),
  FnSpec('ROWS', 'RIGHE', _look, 'RIGHE(intervallo)', 'Numero di righe.', '=RIGHE(A2:A50)', 1, 1, (e, a) => e.range(a[0]).height.toDouble()),
  FnSpec('COLUMNS', 'COLONNE', _look, 'COLONNE(intervallo)', 'Numero di colonne.', '=COLONNE(A1:F1)', 1, 1,
      (e, a) => e.range(a[0]).width.toDouble()),
  FnSpec('ROW', 'RIF.RIGA', _look, 'RIF.RIGA(rif)', 'Numero di riga del riferimento.', '=RIF.RIGA(B7)', 1, 1, (e, a) {
    final n = a[0];
    if (n is _Ref) return (n.r + 1).toDouble();
    if (n is _Rng) return (n.r1 + 1).toDouble();
    throw FErr.value;
  }),
  FnSpec('COLUMN', 'RIF.COLONNA', _look, 'RIF.COLONNA(rif)', 'Numero di colonna del riferimento.', '=RIF.COLONNA(D2)', 1, 1, (e, a) {
    final n = a[0];
    if (n is _Ref) return (n.c + 1).toDouble();
    if (n is _Rng) return (n.c1 + 1).toDouble();
    throw FErr.value;
  }),
  FnSpec('INDIRECT', 'INDIRETTO', _look, 'INDIRETTO(testo_rif)', 'Il valore della cella scritta come testo (es. "Foglio2!B3").',
      '=INDIRETTO("B"&A1)', 1, 2, (e, a) {
    final s = e.argS(a, 0);
    final n = _Parser(_lex(s)).parse();
    return e.scalar(e.ev(n));
  }),
  // --- Finanza
  FnSpec('PMT', 'RATA', _fin, 'RATA(tasso; num_rate; valore_attuale)', 'Rata costante di un prestito.', '=RATA(3%/12; 240; 150000)', 3, 5,
      (e, a) => _pmt(e.argN(a, 0), e.argN(a, 1), e.argN(a, 2), e.argN(a, 3, 0), e.argN(a, 4, 0).toInt())),
  FnSpec('FV', 'VAL.FUT', _fin, 'VAL.FUT(tasso; num_periodi; rata; val_attuale)', 'Valore futuro di un investimento.',
      '=VAL.FUT(2%/12; 120; -200)', 3, 5,
      (e, a) => _fvCalc(e.argN(a, 0), e.argN(a, 1), e.argN(a, 2), e.argN(a, 3, 0), e.argN(a, 4, 0).toInt())),
  FnSpec('PV', 'VA', _fin, 'VA(tasso; num_periodi; rata)', 'Valore attuale di una serie di pagamenti.', '=VA(3%/12; 120; -500)', 3, 5,
      (e, a) {
    final r = e.argN(a, 0), n = e.argN(a, 1), p = e.argN(a, 2), fv = e.argN(a, 3, 0);
    final t = e.argN(a, 4, 0).toInt();
    if (r == 0) return -(fv + p * n);
    final q = math.pow(1 + r, n);
    return -(fv + p * (1 + r * t) * (q - 1) / r) / q;
  }),
  FnSpec('NPER', 'NUM.RATE', _fin, 'NUM.RATE(tasso; rata; val_attuale)', 'Numero di rate per estinguere un prestito.',
      '=NUM.RATE(3%/12; -800; 100000)', 3, 5, (e, a) {
    final r = e.argN(a, 0), p = e.argN(a, 1), pv = e.argN(a, 2), fv = e.argN(a, 3, 0);
    if (r == 0) return -(pv + fv) / p;
    return math.log((p - fv * r) / (p + pv * r)) / math.log(1 + r);
  }),
  FnSpec('IPMT', 'INTERESSI', _fin, 'INTERESSI(tasso; periodo; num_rate; val_attuale)', 'Quota interessi della rata in un periodo.',
      '=INTERESSI(3%/12; 1; 240; 150000)', 4, 6, (e, a) {
    final r = e.argN(a, 0), per = e.argN(a, 1), n = e.argN(a, 2), pv = e.argN(a, 3);
    final pmt = _pmt(r, n, pv, 0, 0);
    final bal = -_fvCalc(r, per - 1, pmt, pv, 0);
    return -bal * r;
  }),
  FnSpec('PPMT', 'P.RATA', _fin, 'P.RATA(tasso; periodo; num_rate; val_attuale)', 'Quota capitale della rata in un periodo.',
      '=P.RATA(3%/12; 1; 240; 150000)', 4, 6, (e, a) {
    final r = e.argN(a, 0), per = e.argN(a, 1), n = e.argN(a, 2), pv = e.argN(a, 3);
    final pmt = _pmt(r, n, pv, 0, 0);
    final bal = -_fvCalc(r, per - 1, pmt, pv, 0);
    return pmt + bal * r;
  }),
  FnSpec('NPV', 'VAN', _fin, 'VAN(tasso; flusso1; flusso2; …)', 'Valore attuale netto di flussi futuri.', '=VAN(5%; B2:B10)', 2, -1, (e, a) {
    final r = e.argN(a, 0);
    final v = e.nums(a.sublist(1));
    var s = 0.0;
    for (var i = 0; i < v.length; i++) {
      s += v[i] / math.pow(1 + r, i + 1);
    }
    return s;
  }),
  FnSpec('IRR', 'TIR.COST', _fin, 'TIR.COST(flussi)', 'Tasso interno di rendimento.', '=TIR.COST(B2:B10)', 1, 2, (e, a) {
    final v = e.nums([a[0]]);
    var r = e.argN(a, 1, 0.1);
    for (var k = 0; k < 100; k++) {
      var f = 0.0, d = 0.0;
      for (var i = 0; i < v.length; i++) {
        f += v[i] / math.pow(1 + r, i);
        d -= i * v[i] / math.pow(1 + r, i + 1);
      }
      if (d == 0) break;
      final nr = r - f / d;
      if ((nr - r).abs() < 1e-10) return nr;
      r = nr;
    }
    return r;
  }),
  FnSpec('RATE', 'TASSO', _fin, 'TASSO(num_rate; rata; val_attuale)', 'Tasso di interesse per periodo.', '=TASSO(240; -830; 150000)*12', 3,
      6, (e, a) {
    final n = e.argN(a, 0), p = e.argN(a, 1), pv = e.argN(a, 2), fv = e.argN(a, 3, 0);
    var r = e.argN(a, 5, 0.01);
    for (var k = 0; k < 200; k++) {
      final f = _fvCalc(r, n, p, pv, 0) - fv;
      final f2 = _fvCalc(r + 1e-6, n, p, pv, 0) - fv;
      final d = (f2 - f) / 1e-6;
      if (d == 0) break;
      final nr = r - f / d;
      if ((nr - r).abs() < 1e-12) return nr;
      r = nr;
    }
    return r;
  }),
  // --- Medicina (utili in reparto)
  FnSpec('BMI', 'IMC', _med, 'IMC(peso_kg; altezza_cm)', 'Indice di massa corporea (kg/m²).', '=IMC(72; 178)', 2, 2, (e, a) {
    final h = e.argN(a, 1) / 100;
    if (h <= 0) throw FErr.div0;
    return e.argN(a, 0) / (h * h);
  }),
  FnSpec('BSA', 'SUPERFICIE.CORPOREA', _med, 'SUPERFICIE.CORPOREA(peso_kg; altezza_cm)', 'Superficie corporea in m² (formula di Mosteller).',
      '=SUPERFICIE.CORPOREA(72; 178)', 2, 2, (e, a) => math.sqrt(e.argN(a, 0) * e.argN(a, 1) / 3600)),
];

/// Formattazione di un valore (anche per TESTO()).
String formatValue(dynamic v, String fmt) {
  if (v is FErr) return v.code;
  if (v == null) return '';
  if (v is bool) return v ? 'VERO' : 'FALSO';
  if (v is! num) return v.toString();
  final d = v.toDouble();
  final f = fmt.toLowerCase();
  String it(double x, int dec, {bool group = true}) {
    var s = x.abs().toStringAsFixed(dec);
    var parts = s.split('.');
    var ip = parts[0];
    if (group) ip = ip.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]}.');
    return '${x < 0 ? '-' : ''}$ip${parts.length > 1 ? ',${parts[1]}' : ''}';
  }

  if (f.startsWith('eur')) return '€ ${it(d, int.tryParse(f.substring(3)) ?? 2)}';
  if (f == 'currency' || f.contains('€')) return '€ ${it(d, 2)}';
  if (f.contains('%')) {
    final dec = f.contains('.') || f.contains(',') ? f.split(RegExp(r'[.,]')).last.replaceAll('%', '').length : 0;
    return '${it(d * 100, dec, group: false)}%';
  }
  if (f.contains('gg') || f.contains('dd') || f == 'date') {
    final dt = fromSerial(d);
    final dd = dt.day.toString().padLeft(2, '0'), mm = dt.month.toString().padLeft(2, '0');
    final yyyy = dt.year.toString();
    if (f.contains('hh') || f.contains('oo')) {
      return '$dd/$mm/$yyyy ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    }
    return '$dd/$mm/$yyyy';
  }
  if (f == 'time' || f.contains('hh:mm') || f.contains('hh.mm')) {
    final dt = fromSerial(d);
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }
  final dm = RegExp(r'0[.,](0+)').firstMatch(f);
  if (dm != null) return it(d, dm.group(1)!.length, group: f.contains('#'));
  if (f == '0') return it(d, 0, group: false);
  if (f == 'number') return it(d, 2);
  return fmtNum(d).replaceAll('.', ',');
}

/// Categorie nel catalogo, nell'ordine in cui mostrarle.
const List<String> functionCategories = [_math, _stat, _log, _txt, _date, _look, _fin, _info, _med];
List<FnSpec> get functionCatalog => _catalog;
