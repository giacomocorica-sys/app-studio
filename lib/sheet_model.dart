// Modello del foglio di calcolo: celle, stili, tabelle, regole, grafici,
// calcolo delle formule e conversione da/verso .xlsx e .csv.

import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;

import 'package:excel/excel.dart' as xl;
import 'package:flutter/painting.dart' show Color, Rect;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;

import 'formulas.dart';
import 'xlsx_extras.dart';

class CellStyleData {
  CellStyleData({
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.color,
    this.fill,
    this.align = '',
    this.valign = 'c',
    this.fmt = '',
    this.size = 11,
    this.wrap = false,
    this.border = '',
  });
  bool bold, italic, underline, strike, wrap;
  int? color, fill;
  String align; // '' auto, l, c, r
  String valign; // t c b
  String fmt; // '', num, eur, pct, date, time, text, 0, 0.0, 0.00…
  double size;
  String border; // '', all, out, bottom

  bool get isDefault =>
      !bold && !italic && !underline && !strike && !wrap && color == null && fill == null && align.isEmpty &&
      fmt.isEmpty && size == 11 && border.isEmpty && valign == 'c';

  Map<String, dynamic> toJson() => {
        if (bold) 'b': 1,
        if (italic) 'i': 1,
        if (underline) 'u': 1,
        if (strike) 'x': 1,
        if (wrap) 'w': 1,
        if (color != null) 'fc': color,
        if (fill != null) 'bg': fill,
        if (align.isNotEmpty) 'al': align,
        if (valign != 'c') 'va': valign,
        if (fmt.isNotEmpty) 'f': fmt,
        if (size != 11) 'sz': size,
        if (border.isNotEmpty) 'bd': border,
      };

  factory CellStyleData.fromJson(Map? j) => j == null
      ? CellStyleData()
      : CellStyleData(
          bold: j['b'] == 1,
          italic: j['i'] == 1,
          underline: j['u'] == 1,
          strike: j['x'] == 1,
          wrap: j['w'] == 1,
          color: (j['fc'] as num?)?.toInt(),
          fill: (j['bg'] as num?)?.toInt(),
          align: j['al'] as String? ?? '',
          valign: j['va'] as String? ?? 'c',
          fmt: j['f'] as String? ?? '',
          size: (j['sz'] as num?)?.toDouble() ?? 11,
          border: j['bd'] as String? ?? '',
        );

  CellStyleData copy() => CellStyleData.fromJson(toJson());
}

class Cell {
  Cell({this.raw = '', CellStyleData? style, this.note = '', List<String>? list})
      : style = style ?? CellStyleData(),
        list = list ?? [];
  String raw;
  CellStyleData style;
  String note;
  List<String> list; // elenco a discesa

  bool get isEmpty => raw.isEmpty && style.isDefault && note.isEmpty && list.isEmpty;

  Map<String, dynamic> toJson() => {
        if (raw.isNotEmpty) 'v': raw,
        if (!style.isDefault) 's': style.toJson(),
        if (note.isNotEmpty) 'n': note,
        if (list.isNotEmpty) 'dd': list,
      };

  factory Cell.fromJson(Map j) => Cell(
        raw: j['v'] as String? ?? '',
        style: CellStyleData.fromJson(j['s'] as Map?),
        note: j['n'] as String? ?? '',
        list: ((j['dd'] as List?) ?? []).map((e) => '$e').toList(),
      );

  Cell copy() => Cell.fromJson(toJson());
}

class CondRule {
  CondRule(this.ref, this.op, this.a, this.b, this.color);
  String ref, op, a, b; // op: > < = between contains dup top10 neg
  int color;
  Map<String, dynamic> toJson() => {'ref': ref, 'op': op, 'a': a, 'b': b, 'c': color};
  factory CondRule.fromJson(Map j) =>
      CondRule('${j['ref']}', '${j['op']}', '${j['a'] ?? ''}', '${j['b'] ?? ''}', (j['c'] as num).toInt());
}

class TableDef {
  TableDef(this.name, this.ref, {this.style = 0, Map<int, Set<String>>? filters})
      : filters = filters ?? {};
  String name, ref;
  int style;
  Map<int, Set<String>> filters; // colonna assoluta → valori visibili
  Map<String, dynamic> toJson() => {
        'name': name,
        'ref': ref,
        'st': style,
        'flt': {for (final e in filters.entries) '${e.key}': e.value.toList()},
      };
  factory TableDef.fromJson(Map j) => TableDef('${j['name']}', '${j['ref']}',
      style: (j['st'] as num?)?.toInt() ?? 0,
      filters: {
        for (final e in ((j['flt'] as Map?) ?? {}).entries)
          int.parse('${e.key}'): ((e.value as List).map((x) => '$x')).toSet()
      });
}

class ChartDef {
  ChartDef(this.type, this.ref, this.title);
  String type, ref, title; // bar line pie
  Map<String, dynamic> toJson() => {'t': type, 'ref': ref, 'title': title};
  factory ChartDef.fromJson(Map j) => ChartDef('${j['t']}', '${j['ref']}', '${j['title'] ?? ''}');
}

/// Intervallo rettangolare (colonne e righe incluse).
class CellRange {
  const CellRange(this.c1, this.r1, this.c2, this.r2);
  final int c1, r1, c2, r2;
  factory CellRange.of(int a, int b, int c, int d) =>
      CellRange(math.min(a, c), math.min(b, d), math.max(a, c), math.max(b, d));
  static CellRange? parse(String s) {
    final p = s.split(':');
    final a = parseCell(p[0]);
    if (a == null) return null;
    if (p.length == 1) return CellRange(a.$1, a.$2, a.$1, a.$2);
    final b = parseCell(p[1]);
    if (b == null) return null;
    return CellRange.of(a.$1, a.$2, b.$1, b.$2);
  }

  bool contains(int c, int r) => c >= c1 && c <= c2 && r >= r1 && r <= r2;
  bool get single => c1 == c2 && r1 == r2;
  int get width => c2 - c1 + 1;
  int get height => r2 - r1 + 1;
  @override
  String toString() => single ? cellName(c1, r1) : '${cellName(c1, r1)}:${cellName(c2, r2)}';
}

class SheetData {
  SheetData(this.name);
  String name;
  final Map<String, Cell> cells = {};
  final Map<int, double> colW = {};
  final Map<int, double> rowH = {};
  final List<String> merges = [];
  final List<TableDef> tables = [];
  final List<CondRule> rules = [];
  final List<ChartDef> charts = [];
  int freezeR = 0, freezeC = 0;
  bool grid = true;

  static const double defW = 96, defH = 30;
  double w(int c) => colW[c] ?? defW;
  double h(int r) => hidden.contains(r) ? 0 : (rowH[r] ?? defH);

  /// Righe nascoste dai filtri delle tabelle.
  Set<int> hidden = {};

  Cell? at(int c, int r) => cells[cellName(c, r)];
  Cell cell(int c, int r) => cells.putIfAbsent(cellName(c, r), () => Cell());

  (int, int) get usedSize {
    var mc = 0, mr = 0;
    for (final k in cells.keys) {
      final p = parseCell(k)!;
      if (cells[k]!.isEmpty) continue;
      mc = math.max(mc, p.$1 + 1);
      mr = math.max(mr, p.$2 + 1);
    }
    return (mc, mr);
  }

  CellRange? mergeAt(int c, int r) {
    for (final m in merges) {
      final rg = CellRange.parse(m);
      if (rg != null && rg.contains(c, r)) return rg;
    }
    return null;
  }

  TableDef? tableAt(int c, int r) {
    for (final t in tables) {
      final rg = CellRange.parse(t.ref);
      if (rg != null && rg.contains(c, r)) return t;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'cells': {for (final e in cells.entries) if (!e.value.isEmpty) e.key: e.value.toJson()},
        if (colW.isNotEmpty) 'cw': {for (final e in colW.entries) '${e.key}': e.value},
        if (rowH.isNotEmpty) 'rh': {for (final e in rowH.entries) '${e.key}': e.value},
        if (merges.isNotEmpty) 'mg': merges,
        if (tables.isNotEmpty) 'tb': tables.map((t) => t.toJson()).toList(),
        if (rules.isNotEmpty) 'cf': rules.map((t) => t.toJson()).toList(),
        if (charts.isNotEmpty) 'ch': charts.map((t) => t.toJson()).toList(),
        if (freezeR > 0) 'fr': freezeR,
        if (freezeC > 0) 'fc': freezeC,
        if (!grid) 'ng': 1,
      };

  factory SheetData.fromJson(Map j) {
    final s = SheetData('${j['name'] ?? 'Foglio1'}');
    for (final e in ((j['cells'] as Map?) ?? {}).entries) {
      s.cells['${e.key}'] = Cell.fromJson(e.value as Map);
    }
    for (final e in ((j['cw'] as Map?) ?? {}).entries) {
      s.colW[int.parse('${e.key}')] = (e.value as num).toDouble();
    }
    for (final e in ((j['rh'] as Map?) ?? {}).entries) {
      s.rowH[int.parse('${e.key}')] = (e.value as num).toDouble();
    }
    s.merges.addAll(((j['mg'] as List?) ?? []).map((e) => '$e'));
    s.tables.addAll(((j['tb'] as List?) ?? []).map((e) => TableDef.fromJson(e as Map)));
    s.rules.addAll(((j['cf'] as List?) ?? []).map((e) => CondRule.fromJson(e as Map)));
    s.charts.addAll(((j['ch'] as List?) ?? []).map((e) => ChartDef.fromJson(e as Map)));
    s.freezeR = (j['fr'] as num?)?.toInt() ?? 0;
    s.freezeC = (j['fc'] as num?)?.toInt() ?? 0;
    s.grid = j['ng'] != 1;
    return s;
  }
}

class Workbook {
  Workbook(this.sheets, {this.active = 0});
  final List<SheetData> sheets;
  int active;

  SheetData get sheet => sheets[active.clamp(0, sheets.length - 1)];
  SheetData? byName(String n) {
    for (final s in sheets) {
      if (s.name.toLowerCase() == n.toLowerCase()) return s;
    }
    return null;
  }

  factory Workbook.empty() => Workbook([SheetData('Foglio1')]);

  Map<String, dynamic> toJson() => {'sheets': sheets.map((s) => s.toJson()).toList(), 'active': active};

  factory Workbook.fromJson(Map<String, dynamic> j) {
    final l = ((j['sheets'] as List?) ?? []).map((e) => SheetData.fromJson(e as Map)).toList();
    if (l.isEmpty) l.add(SheetData('Foglio1'));
    final wb = Workbook(l, active: (j['active'] as num?)?.toInt() ?? 0);
    for (final s in wb.sheets) {
      wb.applyFilters(s);
    }
    return wb;
  }

  // ---------------------------------------------------------------------------
  // Calcolo

  final Map<String, dynamic> _values = {};
  final Set<String> _visiting = {};

  void invalidate() => _values.clear();

  /// Valore calcolato di una cella (numero, testo, booleano, FErr o null).
  dynamic value(String sheetName, int c, int r) {
    final key = '${sheetName.toLowerCase()}!$c:$r';
    if (_values.containsKey(key)) return _values[key];
    final s = byName(sheetName);
    if (s == null) return FErr.ref;
    final cell = s.at(c, r);
    if (cell == null || cell.raw.isEmpty) return null;
    if (_visiting.contains(key)) return FErr.cycle;
    _visiting.add(key);
    final v = parseRaw(cell.raw, s.name);
    _visiting.remove(key);
    _values[key] = v;
    return v;
  }

  dynamic parseRaw(String raw, String sheetName) {
    if (raw.startsWith('=') && raw.length > 1) {
      return Formula.evaluate(raw, FCtx(sheetName, value, sheetExists: (n) => byName(n) != null));
    }
    return literal(raw);
  }

  static dynamic literal(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    if (raw.startsWith("'")) return raw.substring(1);
    final up = t.toUpperCase();
    if (up == 'VERO' || up == 'TRUE') return true;
    if (up == 'FALSO' || up == 'FALSE') return false;
    var s = t.replaceAll('€', '').replaceAll(' ', '');
    final pct = s.endsWith('%');
    if (pct) s = s.substring(0, s.length - 1);
    // 1.234,56 / 1234,56 / 1234.56
    if (RegExp(r'^-?\d{1,3}(\.\d{3})+(,\d+)?$').hasMatch(s)) {
      s = s.replaceAll('.', '').replaceAll(',', '.');
    } else if (RegExp(r'^-?\d+,\d+$').hasMatch(s)) {
      s = s.replaceAll(',', '.');
    }
    final d = double.tryParse(s);
    if (d != null) return pct ? d / 100 : d;
    final dt = parseDate(t);
    if (dt != null && RegExp(r'^\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}$').hasMatch(t)) return toSerial(dt);
    return raw;
  }

  /// Testo da mostrare nella cella.
  String display(SheetData s, int c, int r) {
    final cell = s.at(c, r);
    if (cell == null || cell.raw.isEmpty) return '';
    final v = value(s.name, c, r);
    var fmt = cell.style.fmt;
    if (fmt.isEmpty && !cell.raw.startsWith('=')) {
      final t = cell.raw.trim();
      if (t.endsWith('%')) fmt = 'pct';
      if (RegExp(r'^\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}$').hasMatch(t)) fmt = 'date';
      if (t.contains('€')) fmt = 'eur';
    }
    if (fmt == 'text') return cell.raw;
    return formatCell(v, fmt);
  }

  static String formatCell(dynamic v, String fmt) {
    if (v is FErr) return v.code;
    if (v == null) return '';
    if (v is bool) return v ? 'VERO' : 'FALSO';
    if (v is! num) return v.toString();
    switch (fmt) {
      case 'num':
        return formatValue(v, '#.##0,00');
      case 'eur':
        return formatValue(v, 'eur2');
      case 'pct':
        return formatValue(v, '0%');
      case 'pct2':
        return formatValue(v, '0,00%');
      case 'date':
        return formatValue(v, 'gg/mm/aaaa');
      case 'datetime':
        return formatValue(v, 'gg/mm/aaaa hh:mm');
      case 'time':
        return formatValue(v, 'hh:mm');
      case '':
        return fmtNum(v.toDouble()).replaceAll('.', ',');
      default:
        if (fmt.startsWith('dec')) return formatValue(v, '0,${'0' * (int.tryParse(fmt.substring(3)) ?? 2)}');
        return formatValue(v, fmt);
    }
  }

  // ---------------------------------------------------------------------------
  // Filtri, regole

  void applyFilters(SheetData s) {
    final hidden = <int>{};
    for (final t in s.tables) {
      final rg = CellRange.parse(t.ref);
      if (rg == null || t.filters.isEmpty) continue;
      for (var r = rg.r1 + 1; r <= rg.r2; r++) {
        for (final f in t.filters.entries) {
          final txt = display(s, f.key, r);
          if (!f.value.contains(txt)) {
            hidden.add(r);
            break;
          }
        }
      }
    }
    s.hidden = hidden;
  }

  /// Colore di sfondo dato dalle regole di formattazione condizionale.
  int? ruleFill(SheetData s, int c, int r) {
    for (final rule in s.rules) {
      final rg = CellRange.parse(rule.ref);
      if (rg == null || !rg.contains(c, r)) continue;
      final v = value(s.name, c, r);
      if (_ruleMatches(s, rule, rg, v, c, r)) return rule.color;
    }
    return null;
  }

  bool _ruleMatches(SheetData s, CondRule rule, CellRange rg, dynamic v, int c, int r) {
    double? n(String x) => double.tryParse(x.replaceAll(',', '.'));
    switch (rule.op) {
      case '>':
        return v is num && n(rule.a) != null && v > n(rule.a)!;
      case '<':
        return v is num && n(rule.a) != null && v < n(rule.a)!;
      case '=':
        return v is num ? v == n(rule.a) : '$v'.toLowerCase() == rule.a.toLowerCase();
      case 'between':
        return v is num && n(rule.a) != null && n(rule.b) != null && v >= n(rule.a)! && v <= n(rule.b)!;
      case 'contains':
        return v != null && '$v'.toLowerCase().contains(rule.a.toLowerCase());
      case 'neg':
        return v is num && v < 0;
      case 'empty':
        return v == null || v == '';
      case 'dup':
        if (v == null || v == '') return false;
        var count = 0;
        for (var rr = rg.r1; rr <= rg.r2; rr++) {
          for (var cc = rg.c1; cc <= rg.c2; cc++) {
            if (value(s.name, cc, rr) == v) count++;
            if (count > 1) return true;
          }
        }
        return false;
      case 'top':
        if (v is! num) return false;
        final all = <num>[];
        for (var rr = rg.r1; rr <= rg.r2; rr++) {
          for (var cc = rg.c1; cc <= rg.c2; cc++) {
            final x = value(s.name, cc, rr);
            if (x is num) all.add(x);
          }
        }
        all.sort((a, b) => b.compareTo(a));
        final k = (int.tryParse(rule.a) ?? 10).clamp(1, all.length);
        return all.isNotEmpty && v >= all[k - 1];
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Righe e colonne

  void insertRows(SheetData s, int at, int n) => _shift(s, rowAt: at, dr: n);
  void insertCols(SheetData s, int at, int n) => _shift(s, colAt: at, dc: n);
  void deleteRows(SheetData s, int at, int n) => _shift(s, rowAt: at, dr: -n, deleting: true);
  void deleteCols(SheetData s, int at, int n) => _shift(s, colAt: at, dc: -n, deleting: true);

  void _shift(SheetData s, {int? rowAt, int? colAt, int dr = 0, int dc = 0, bool deleting = false}) {
    final moved = <String, Cell>{};
    for (final e in s.cells.entries) {
      final p = parseCell(e.key)!;
      var c = p.$1, r = p.$2;
      if (deleting) {
        if (rowAt != null && r >= rowAt && r < rowAt - dr) continue;
        if (colAt != null && c >= colAt && c < colAt - dc) continue;
      }
      if (rowAt != null && r >= rowAt) r += dr;
      if (colAt != null && c >= colAt) c += dc;
      if (r < 0 || c < 0) continue;
      moved[cellName(c, r)] = e.value;
    }
    s.cells
      ..clear()
      ..addAll(moved);
    // formule in tutti i fogli che puntano a questo foglio
    for (final sh in sheets) {
      for (final cell in sh.cells.values) {
        if (!cell.raw.startsWith('=')) continue;
        cell.raw = Formula.shift(cell.raw,
            dr: dr, dc: dc, fromRow: rowAt, fromCol: colAt, onlySheet: s.name, currentSheet: sh.name);
      }
    }
    if (rowAt != null) {
      final nh = <int, double>{};
      s.rowH.forEach((k, v) => nh[k >= rowAt ? k + dr : k] = v);
      s.rowH
        ..clear()
        ..addAll(nh);
    }
    if (colAt != null) {
      final nw = <int, double>{};
      s.colW.forEach((k, v) => nw[k >= colAt ? k + dc : k] = v);
      s.colW
        ..clear()
        ..addAll(nw);
    }
    String shiftRef(String ref) {
      final rg = CellRange.parse(ref);
      if (rg == null) return ref;
      int sc(int c) => colAt != null && c >= colAt ? math.max(colAt, c + dc) : c;
      int srr(int r) => rowAt != null && r >= rowAt ? math.max(rowAt, r + dr) : r;
      return CellRange.of(sc(rg.c1), srr(rg.r1), sc(rg.c2), srr(rg.r2)).toString();
    }

    for (var i = 0; i < s.merges.length; i++) {
      s.merges[i] = shiftRef(s.merges[i]);
    }
    for (final t in s.tables) {
      t.ref = shiftRef(t.ref);
    }
    for (final t in s.rules) {
      t.ref = shiftRef(t.ref);
    }
    invalidate();
  }

  /// Rinomina un foglio aggiornando i collegamenti nelle formule.
  void renameSheet(SheetData s, String newName) {
    final old = s.name;
    final q = RegExp("(?:'${RegExp.escape(old)}'|(?<![A-Za-z0-9_.])${RegExp.escape(old)})!", caseSensitive: false);
    final repl = RegExp(r'^[A-Za-zÀ-ÿ_][A-Za-zÀ-ÿ0-9_]*$').hasMatch(newName) ? '$newName!' : "'$newName'!";
    for (final sh in sheets) {
      for (final cell in sh.cells.values) {
        if (cell.raw.startsWith('=')) cell.raw = cell.raw.replaceAll(q, repl);
      }
    }
    s.name = newName;
    invalidate();
  }

  // ---------------------------------------------------------------------------
  // Importazione / esportazione

  static int? _hex(String? h) {
    if (h == null || h.isEmpty || h.toLowerCase() == 'none') return null;
    var x = h.replaceAll('#', '');
    if (x.length == 6) x = 'FF$x';
    if (x.length != 8) return null;
    return int.tryParse(x, radix: 16);
  }

  static String _hexOf(int c) => '#${(c & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  static Workbook fromXlsx(List<int> bytes) {
    final ex = xl.Excel.decodeBytes(bytes);
    final sheets = <SheetData>[];
    for (final name in ex.tables.keys) {
      final t = ex.tables[name]!;
      final s = SheetData(name);
      for (final row in t.rows) {
        for (final d in row) {
          if (d == null) continue;
          final c = d.columnIndex, r = d.rowIndex;
          final cv = d.value;
          String raw = '';
          String fmt = '';
          if (cv is xl.FormulaCellValue) {
            raw = '=${cv.formula}';
          } else if (cv is xl.IntCellValue) {
            raw = '${cv.value}';
          } else if (cv is xl.DoubleCellValue) {
            raw = fmtNum(cv.value);
          } else if (cv is xl.BoolCellValue) {
            raw = cv.value ? 'VERO' : 'FALSO';
          } else if (cv is xl.DateCellValue) {
            raw = fmtNum(toSerial(DateTime(cv.year, cv.month, cv.day)));
            fmt = 'date';
          } else if (cv is xl.DateTimeCellValue) {
            raw = fmtNum(toSerial(DateTime(cv.year, cv.month, cv.day, cv.hour, cv.minute, cv.second)));
            fmt = 'datetime';
          } else if (cv is xl.TimeCellValue) {
            raw = fmtNum((cv.hour * 3600 + cv.minute * 60 + cv.second) / 86400);
            fmt = 'time';
          } else if (cv is xl.TextCellValue) {
            raw = cv.value.toString();
          } else if (cv != null) {
            raw = cv.toString();
          }
          final st = CellStyleData(fmt: fmt);
          final cs = d.cellStyle;
          if (cs != null) {
            st.bold = cs.isBold;
            st.italic = cs.isItalic;
            st.underline = cs.underline != xl.Underline.None;
            st.color = _hex(cs.fontColor.colorHex);
            if (st.color == 0xFF000000) st.color = null;
            st.fill = _hex(cs.backgroundColor.colorHex);
            if (st.fill == 0xFFFFFFFF) st.fill = null;
            st.align = switch (cs.horizontalAlignment) {
              xl.HorizontalAlign.Center => 'c',
              xl.HorizontalAlign.Right => 'r',
              _ => '',
            };
            if (cs.fontSize != null) st.size = cs.fontSize!.toDouble();
            final nf = cs.numberFormat.toString().toLowerCase();
            if (fmt.isEmpty) {
              if (nf.contains('%')) {
                st.fmt = 'pct';
              } else if (nf.contains('€') || nf.contains(r'[$')) {
                st.fmt = 'eur';
              } else if (nf.contains('0.00')) {
                st.fmt = 'num';
              }
            }
          }
          if (raw.isEmpty && st.isDefault) continue;
          s.cells[cellName(c, r)] = Cell(raw: raw, style: st);
        }
      }
      try {
        s.merges.addAll(t.spannedItems);
      } catch (_) {}
      sheets.add(s);
    }
    if (sheets.isEmpty) sheets.add(SheetData('Foglio1'));
    return Workbook(sheets);
  }

  List<int> toXlsx() {
    final ex = xl.Excel.createExcel();
    final defaultName = ex.getDefaultSheet() ?? 'Sheet1';
    for (var i = 0; i < sheets.length; i++) {
      final s = sheets[i];
      if (i == 0) {
        ex.rename(defaultName, s.name);
      }
      final t = ex[s.name];
      for (final e in s.cells.entries) {
        final p = parseCell(e.key)!;
        final cell = e.value;
        final idx = xl.CellIndex.indexByColumnRow(columnIndex: p.$1, rowIndex: p.$2);
        xl.CellValue? v;
        if (cell.raw.startsWith('=')) {
          v = xl.FormulaCellValue(normalizeFormula(cell.raw).substring(1));
        } else {
          final lit = literal(cell.raw);
          if (lit is double) {
            v = lit == lit.roundToDouble() && lit.abs() < 1e15 ? xl.IntCellValue(lit.toInt()) : xl.DoubleCellValue(lit);
          } else if (lit is bool) {
            v = xl.BoolCellValue(lit);
          } else if (lit != null) {
            v = xl.TextCellValue('$lit');
          }
        }
        final st = cell.style;
        final border = st.border.isNotEmpty ? xl.Border(borderStyle: xl.BorderStyle.Thin) : null;
        final style = xl.CellStyle(
          bold: st.bold,
          italic: st.italic,
          underline: st.underline ? xl.Underline.Single : xl.Underline.None,
          fontColorHex: st.color != null ? xl.ExcelColor.fromHexString(_hexOf(st.color!)) : xl.ExcelColor.black,
          backgroundColorHex: st.fill != null ? xl.ExcelColor.fromHexString(_hexOf(st.fill!)) : xl.ExcelColor.none,
          horizontalAlign: switch (st.align) {
            'c' => xl.HorizontalAlign.Center,
            'r' => xl.HorizontalAlign.Right,
            _ => xl.HorizontalAlign.Left,
          },
          fontSize: st.size.round(),
          textWrapping: st.wrap ? xl.TextWrapping.WrapText : null,
          leftBorder: border,
          rightBorder: border,
          topBorder: border,
          bottomBorder: border,
          numberFormat: switch (st.fmt) {
            'pct' => xl.NumFormat.standard_9,
            'pct2' => xl.NumFormat.standard_10,
            'num' => xl.NumFormat.standard_4,
            'date' => xl.NumFormat.standard_14,
            'time' => xl.NumFormat.standard_20,
            'eur' => xl.CustomNumericNumFormat(formatCode: '#,##0.00 [\$€-410]'),
            _ => xl.NumFormat.standard_0,
          },
        );
        t.updateCell(idx, v, cellStyle: style);
      }
      for (final m in s.merges) {
        final rg = CellRange.parse(m);
        if (rg == null) continue;
        t.merge(xl.CellIndex.indexByColumnRow(columnIndex: rg.c1, rowIndex: rg.r1),
            xl.CellIndex.indexByColumnRow(columnIndex: rg.c2, rowIndex: rg.r2));
      }
      s.colW.forEach((c, w) => t.setColumnWidth(c, w / 7));
    }
    ex.setDefaultSheet(sheets[active.clamp(0, sheets.length - 1)].name);
    return addXlsxExtras(ex.save() ?? [], this);
  }

  String toCsv(SheetData s) {
    final (mc, mr) = s.usedSize;
    final b = StringBuffer();
    for (var r = 0; r < mr; r++) {
      final row = <String>[];
      for (var c = 0; c < mc; c++) {
        var t = display(s, c, r);
        if (t.contains(';') || t.contains('"') || t.contains('\n')) t = '"${t.replaceAll('"', '""')}"';
        row.add(t);
      }
      b.writeln(row.join(';'));
    }
    return b.toString();
  }

  static Workbook fromCsv(String text, String name) {
    final s = SheetData(name);
    final lines = const LineSplitter().convert(text);
    final sep = lines.isNotEmpty && lines.first.split(';').length >= lines.first.split(',').length ? ';' : ',';
    for (var r = 0; r < lines.length; r++) {
      final parts = _splitCsv(lines[r], sep);
      for (var c = 0; c < parts.length; c++) {
        if (parts[c].isNotEmpty) s.cells[cellName(c, r)] = Cell(raw: parts[c]);
      }
    }
    return Workbook([s]);
  }

  static List<String> _splitCsv(String line, String sep) {
    final out = <String>[];
    final b = StringBuffer();
    var q = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        if (q && i + 1 < line.length && line[i + 1] == '"') {
          b.write('"');
          i++;
        } else {
          q = !q;
        }
      } else if (ch == sep && !q) {
        out.add(b.toString());
        b.clear();
      } else {
        b.write(ch);
      }
    }
    out.add(b.toString());
    return out;
  }

  /// PDF del foglio attivo (tabella con i valori calcolati).
  Future<List<int>> toPdf(SheetData s) async {
    final doc = sf.PdfDocument();
    doc.pageSettings.orientation = sf.PdfPageOrientation.landscape;
    doc.pageSettings.margins.all = 24;
    final page = doc.pages.add();
    final (mc, mr) = s.usedSize;
    final grid = sf.PdfGrid();
    grid.columns.add(count: math.max(1, mc));
    final font = sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 8);
    for (var r = 0; r < mr; r++) {
      if (s.hidden.contains(r)) continue;
      final row = grid.rows.add();
      for (var c = 0; c < mc; c++) {
        row.cells[c].value = display(s, c, r);
        final st = s.at(c, r)?.style;
        row.cells[c].style = sf.PdfGridCellStyle(
          font: sf.PdfStandardFont(sf.PdfFontFamily.helvetica, 8,
              style: st?.bold == true ? sf.PdfFontStyle.bold : sf.PdfFontStyle.regular),
          backgroundBrush: st?.fill != null
              ? sf.PdfSolidBrush(sf.PdfColor((st!.fill! >> 16) & 0xFF, (st.fill! >> 8) & 0xFF, st.fill! & 0xFF))
              : null,
        );
      }
    }
    grid.style = sf.PdfGridStyle(font: font, cellPadding: sf.PdfPaddings(left: 3, right: 3, top: 2, bottom: 2));
    grid.draw(page: page, bounds: const Rect.fromLTWH(0, 0, 0, 0));
    final bytes = await doc.save();
    doc.dispose();
    return bytes;
  }
}

Color colorOf(int v) => Color(v);

extension FileBytes on File {
  Future<Workbook> readWorkbook() async {
    final low = path.toLowerCase();
    if (low.endsWith('.csv')) return Workbook.fromCsv(await readAsString(), 'Foglio1');
    return Workbook.fromXlsx(await readAsBytes());
  }
}
