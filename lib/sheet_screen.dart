// Interfaccia del foglio di calcolo (Excel).

import 'dart:async';
import 'dart:convert';
import 'io.dart';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'paths.dart';
import 'package:share_plus/share_plus.dart';

import 'formulas.dart';
import 'main.dart' show AppColors;
import 'models.dart';
import 'office_common.dart';
import 'office_extras.dart';
import 'more_features2.dart' show SheetStats;
import 'research.dart' show ForestPlot, ScreeningScreen;
import 'search_index.dart';
import 'sheet_model.dart';
import 'smart_ink.dart';
import 'storage.dart';
import 'sync.dart';
import 'io_helpers.dart';
import 'web_ink.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

class SheetScreen extends StatefulWidget {
  const SheetScreen({super.key, required this.notebookId, this.initialCell = ''});
  final String notebookId;

  /// Cella da mostrare all'apertura, es. "Foglio1!B4".
  final String initialCell;

  @override
  State<SheetScreen> createState() => _SheetScreenState();
}

class _SheetScreenState extends State<SheetScreen> with SingleTickerProviderStateMixin {
  Notebook? _nb;
  Workbook? _wb;
  int _ac = 0, _ar = 0, _fc = 0, _fr = 0; // ancora e fine della selezione
  double _sx = 0, _sy = 0, _z = 1;
  final TextEditingController _edit = TextEditingController();
  final FocusNode _editFocus = FocusNode();
  final List<String> _undo = [], _redo = [];
  Timer? _saveTimer;
  StreamSubscription? _remote;
  bool _showFormulas = false;
  static List<List<Cell?>>? _clip;
  static String _clipSheet = '';
  static int _clipC = 0, _clipR = 0;

  // Scelta di un intervallo in un altro foglio (collegamenti)
  int? _pickFromSheet;
  int _pickC = 0, _pickR = 0;
  TextSelection? _pickSel;

  // Gesti
  late final Ticker _ticker;
  Offset _vel = Offset.zero;
  String _drag = ''; // '', pan, select, fill, colw, rowh
  int _resizeIdx = 0;
  double _startZ = 1;
  Offset _lastFocal = Offset.zero;
  CellRange? _fillTo;

  static const double _hw = 46, _hh = 26;

  SheetData get _s => _wb!.sheet;
  CellRange get _sel => CellRange.of(_ac, _ar, _fc, _fr);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
    _load();
    _remote = SyncService.instance.remoteChanges.stream.listen((id) async {
      if (id != widget.notebookId || _editFocus.hasFocus) return;
      final d = await Storage.instance.loadOffice(id);
      if (!mounted || d.isEmpty) return;
      setState(() {
        final act = _wb?.active ?? 0;
        _wb = Workbook.fromJson(d)..active = act;
      });
    });
    _editFocus.addListener(() => setState(() {}));
  }

  Future<void> _load() async {
    final nb = await Storage.instance.load(widget.notebookId);
    final d = await Storage.instance.loadOffice(widget.notebookId);
    if (!mounted) return;
    setState(() {
      _nb = nb;
      _wb = d.isEmpty ? Workbook.empty() : Workbook.fromJson(d);
    });
    if (widget.initialCell.isNotEmpty) {
      final parts = widget.initialCell.split('!');
      final sheet = parts.length > 1 ? parts.first : _s.name;
      final i = _wb!.sheets.indexWhere((x) => x.name == sheet);
      if (i >= 0) _wb!.active = i;
      final p = parseCell(parts.last);
      if (p != null) WidgetsBinding.instance.addPostFrameCallback((_) => _select(p.$1, p.$2));
    }
    _syncEdit();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _saveTimer?.cancel();
    _remote?.cancel();
    if (_nb != null && _wb != null) Storage.instance.saveOffice(_nb!, _wb!.toJson());
    _edit.dispose();
    _editFocus.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Modifiche

  void _snapshot() {
    _undo.add(jsonEncode(_wb!.toJson()));
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  void _changed() {
    _wb!.invalidate();
    _wb!.applyFilters(_s);
    setState(() {});
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), () {
      if (_nb != null) Storage.instance.saveOffice(_nb!, _wb!.toJson());
    });
  }

  Future<void> _stats() async {
    final out = await SheetStats.run(context, _wb!, _s, _sel);
    if (out == null || !mounted) return;
    _mutate(() {
      _wb!.sheets.add(out);
      _wb!.active = _wb!.sheets.length - 1;
    });
  }

  Future<void> _forest() async {
    await ForestPlot.show(context, _wb!, _s, _sel, (sheet) {
      _mutate(() {
        _wb!.sheets.add(sheet);
        _wb!.active = _wb!.sheets.length - 1;
      });
    });
  }

  Future<void> _screening() async {
    if (_nb != null) await Storage.instance.saveOffice(_nb!, _wb!.toJson());
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => ScreeningScreen(notebookId: widget.notebookId)));
    final d = await Storage.instance.loadOffice(widget.notebookId);
    if (mounted) setState(() => _wb = Workbook.fromJson(d));
  }

  Future<void> _tableFromPhoto() async {
    final rows = await TableFromPhoto.run(context);
    if (rows == null || !mounted) return;
    if (rows.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Non ho trovato una tabella nella foto')));
      return;
    }
    final c0 = _ac, r0 = _ar;
    _mutate(() {
      for (var r = 0; r < rows.length; r++) {
        for (var c = 0; c < rows[r].length; c++) {
          final v = TableFromPhoto.clean(rows[r][c]);
          if (v.isEmpty) continue;
          final cell = _s.cells[cellName(c0 + c, r0 + r)] ??= Cell();
          cell.raw = v;
          if (r == 0) cell.style.bold = true;
        }
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${rows.length} righe inserite da ${cellName(c0, r0)}: controlla i valori')));
  }

  Future<void> _notesPanel() async {
    final notes = [
      for (final sh in _wb!.sheets)
        for (final e in sh.cells.entries)
          if (e.value.note.isNotEmpty) (sh, e.key, e.value.note)
    ];
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, sc) => Column(children: [
          ListTile(title: Text('Commenti · ${notes.length}', style: const TextStyle(fontWeight: FontWeight.w700))),
          const Divider(height: 1),
          Expanded(
            child: notes.isEmpty
                ? const Center(child: Text('Nessun commento: usa Inserisci → Nota su una cella'))
                : ListView.builder(
                    controller: sc,
                    itemCount: notes.length,
                    itemBuilder: (_, i) {
                      final n = notes[i];
                      return ListTile(
                        leading: CircleAvatar(radius: 18, child: Text(n.$2, style: const TextStyle(fontSize: 11))),
                        title: Text(n.$3),
                        subtitle: Text(n.$1.name),
                        trailing: IconButton(
                          tooltip: 'Risolvi',
                          icon: const Icon(Icons.check),
                          onPressed: () {
                            _mutate(() => n.$1.cells[n.$2]?.note = '');
                            Navigator.pop(ctx);
                          },
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          final p = parseCell(n.$2);
                          if (p == null) return;
                          setState(() => _wb!.active = _wb!.sheets.indexOf(n.$1));
                          _select(p.$1, p.$2);
                        },
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }

  void _mutate(void Function() f) {
    _snapshot();
    f();
    _changed();
  }

  void _undoAct() {
    if (_undo.isEmpty) return;
    _redo.add(jsonEncode(_wb!.toJson()));
    final act = _wb!.active;
    _wb = Workbook.fromJson(jsonDecode(_undo.removeLast()) as Map<String, dynamic>)..active = act;
    _changed();
    _syncEdit();
  }

  void _redoAct() {
    if (_redo.isEmpty) return;
    _undo.add(jsonEncode(_wb!.toJson()));
    final act = _wb!.active;
    _wb = Workbook.fromJson(jsonDecode(_redo.removeLast()) as Map<String, dynamic>)..active = act;
    _changed();
    _syncEdit();
  }

  void _syncEdit() {
    if (_wb == null) return;
    final c = _s.at(_ac, _ar);
    _edit.text = c?.raw ?? '';
  }

  void _commitEdit({bool moveDown = true}) {
    final raw = normalizeFormula(_edit.text);
    final cur = _s.at(_ac, _ar)?.raw ?? '';
    if (raw != cur) {
      _mutate(() => _s.cell(_ac, _ar).raw = raw);
    }
    _editFocus.unfocus();
    if (moveDown) _select(_ac, _ar + 1);
  }

  void _select(int c, int r, {bool extend = false}) {
    c = c.clamp(0, 16383);
    r = r.clamp(0, 1048575);
    setState(() {
      if (extend) {
        _fc = c;
        _fr = r;
      } else {
        final m = _s.mergeAt(c, r);
        _ac = m?.c1 ?? c;
        _ar = m?.r1 ?? r;
        _fc = m?.c2 ?? c;
        _fr = m?.r2 ?? r;
      }
    });
    if (!extend) _syncEdit();
    _ensureVisible(c, r);
  }

  void _forSel(void Function(Cell cell, int c, int r) f) {
    final rg = _sel;
    for (var r = rg.r1; r <= rg.r2; r++) {
      for (var c = rg.c1; c <= rg.c2; c++) {
        f(_s.cell(c, r), c, r);
      }
    }
  }

  void _style(void Function(CellStyleData s) f) => _mutate(() => _forSel((cell, c, r) => f(cell.style)));

  // ---------------------------------------------------------------------------
  // Geometria

  double _colX(int c) {
    var x = 0.0;
    for (var i = 0; i < c; i++) {
      x += _s.w(i);
    }
    return x;
  }

  double _rowY(int r) {
    var y = 0.0;
    for (var i = 0; i < r; i++) {
      y += _s.h(i);
    }
    return y;
  }

  double get _frozenW => _colX(_s.freezeC);
  double get _frozenH => _rowY(_s.freezeR);

  /// Da posizione sullo schermo (nell'area della griglia) a cella.
  (int, int) _hit(Offset p) {
    final x = (p.dx - _hw * _z) / _z, y = (p.dy - _hh * _z) / _z;
    final fw = _frozenW, fh = _frozenH;
    final cx = x < fw ? x : x + _sx;
    final cy = y < fh ? y : y + _sy;
    var c = 0, acc = 0.0;
    while (c < 16383 && acc + _s.w(c) <= cx) {
      acc += _s.w(c);
      c++;
    }
    var r = 0;
    acc = 0;
    while (r < 1048575 && acc + _s.h(r) <= cy) {
      acc += _s.h(r);
      r++;
    }
    return (c, r);
  }

  Size _gridSize = Size.zero;

  void _ensureVisible(int c, int r) {
    if (_gridSize == Size.zero) return;
    final vw = _gridSize.width / _z - _hw, vh = _gridSize.height / _z - _hh;
    final x = _colX(c), y = _rowY(r);
    final fw = _frozenW, fh = _frozenH;
    if (c >= _s.freezeC) {
      if (x - _sx < fw) _sx = math.max(0, x - fw);
      if (x + _s.w(c) - _sx > vw) _sx = x + _s.w(c) - vw;
    }
    if (r >= _s.freezeR) {
      if (y - _sy < fh) _sy = math.max(0, y - fh);
      if (y + _s.h(r) - _sy > vh) _sy = y + _s.h(r) - vh;
    }
  }

  void _tick(Duration _) {
    if (_vel.distance < 20) {
      _ticker.stop();
      return;
    }
    setState(() {
      _sx = math.max(0, _sx - _vel.dx / 60 / _z);
      _sy = math.max(0, _sy - _vel.dy / 60 / _z);
      _vel *= 0.93;
    });
  }

  // ---------------------------------------------------------------------------
  // Gesti sulla griglia

  bool get _editingFormula => _editFocus.hasFocus && _edit.text.startsWith('=');

  void _insertRef(String ref) {
    final sel = _edit.selection;
    final t = _edit.text;
    final start = sel.isValid ? sel.start : t.length, end = sel.isValid ? sel.end : t.length;
    final nt = t.replaceRange(start, end, ref);
    _edit.value = TextEditingValue(text: nt, selection: TextSelection.collapsed(offset: start + ref.length));
  }

  Rect _selRectScreen(CellRange rg) {
    double sx(int c) => (_hw + _colX(c) - (c < _s.freezeC ? 0 : _sx)) * _z;
    double sy(int r) => (_hh + _rowY(r) - (r < _s.freezeR ? 0 : _sy)) * _z;
    return Rect.fromLTRB(sx(rg.c1), sy(rg.r1), sx(rg.c2) + _s.w(rg.c2) * _z, sy(rg.r2) + _s.h(rg.r2) * _z);
  }

  void _onScaleStart(ScaleStartDetails d) {
    _ticker.stop();
    _startZ = _z;
    _lastFocal = d.localFocalPoint;
    final p = d.localFocalPoint;
    _drag = 'pan';
    if (d.pointerCount == 1) {
      final sr = _selRectScreen(_sel);
      if ((p - sr.bottomRight).distance < 22 && !_editingFormula) {
        _drag = 'fill';
        _fillTo = _sel;
        return;
      }
      if (p.dy < _hh * _z && p.dx > _hw * _z) {
        // bordo di colonna: ridimensiona
        final (c, _) = _hit(Offset(p.dx, _hh * _z + 1));
        final right = (_hw + _colX(c + 1) - (c < _s.freezeC ? 0 : _sx)) * _z;
        final left = (_hw + _colX(c) - (c < _s.freezeC ? 0 : _sx)) * _z;
        if ((p.dx - right).abs() < 14) {
          _drag = 'colw';
          _resizeIdx = c;
        } else if ((p.dx - left).abs() < 14 && c > 0) {
          _drag = 'colw';
          _resizeIdx = c - 1;
        }
      } else if (p.dx < _hw * _z && p.dy > _hh * _z) {
        final (_, r) = _hit(Offset(_hw * _z + 1, p.dy));
        final bottom = (_hh + _rowY(r + 1) - (r < _s.freezeR ? 0 : _sy)) * _z;
        if ((p.dy - bottom).abs() < 12) {
          _drag = 'rowh';
          _resizeIdx = r;
        }
      }
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final delta = d.localFocalPoint - _lastFocal;
    _lastFocal = d.localFocalPoint;
    switch (_drag) {
      case 'fill':
        final (c, r) = _hit(d.localFocalPoint);
        final s = _sel;
        setState(() {
          if ((r - s.r2).abs() >= (c - s.c2).abs()) {
            _fillTo = CellRange.of(s.c1, s.r1, s.c2, math.max(s.r2, r));
            if (r < s.r1) _fillTo = CellRange.of(s.c1, r, s.c2, s.r2);
          } else {
            _fillTo = CellRange.of(s.c1, s.r1, math.max(s.c2, c), s.r2);
            if (c < s.c1) _fillTo = CellRange.of(c, s.r1, s.c2, s.r2);
          }
        });
        return;
      case 'select':
        final (c, r) = _hit(d.localFocalPoint);
        _select(c, r, extend: true);
        return;
      case 'colw':
        setState(() => _s.colW[_resizeIdx] = math.max(24, _s.w(_resizeIdx) + delta.dx / _z));
        return;
      case 'rowh':
        setState(() => _s.rowH[_resizeIdx] = math.max(16, _s.h(_resizeIdx) + delta.dy / _z));
        return;
    }
    setState(() {
      if (d.pointerCount > 1) _z = (_startZ * d.scale).clamp(0.5, 2.5);
      _sx = math.max(0, _sx - delta.dx / _z);
      _sy = math.max(0, _sy - delta.dy / _z);
    });
  }

  void _onScaleEnd(ScaleEndDetails d) {
    if (_drag == 'fill' && _fillTo != null) {
      _doFill(_sel, _fillTo!);
      _fillTo = null;
    } else if (_drag == 'colw' || _drag == 'rowh') {
      _changed();
    } else if (_drag == 'pan' && d.velocity.pixelsPerSecond.distance > 300) {
      _vel = d.velocity.pixelsPerSecond;
      _ticker.start();
    }
    _drag = '';
  }

  void _onTap(TapUpDetails d) {
    final p = d.localPosition;
    if (p.dy < _hh * _z && p.dx > _hw * _z) {
      final (c, _) = _hit(Offset(p.dx, _hh * _z + 1));
      setState(() {
        _ac = _fc = c;
        _ar = 0;
        _fr = math.max(99, _s.usedSize.$2 - 1); // colonna (righe usate)
      });
      _syncEdit();
      return;
    }
    if (p.dx < _hw * _z && p.dy > _hh * _z) {
      final (_, r) = _hit(Offset(_hw * _z + 1, p.dy));
      setState(() {
        _ar = _fr = r;
        _ac = 0;
        _fc = 51;
      });
      _syncEdit();
      return;
    }
    if (p.dx < _hw * _z && p.dy < _hh * _z) {
      final (mc, mr) = _s.usedSize;
      setState(() {
        _ac = 0;
        _ar = 0;
        _fc = math.max(0, mc - 1);
        _fr = math.max(0, mr - 1);
      });
      return;
    }
    final (c, r) = _hit(p);
    if (_editingFormula) {
      _insertRef(cellName(c, r));
      return;
    }
    if (_editFocus.hasFocus) _commitEdit(moveDown: false);
    // filtro dalla riga di intestazione della tabella
    final t = _s.tableAt(c, r);
    if (t != null && CellRange.parse(t.ref)!.r1 == r && c == _ac && r == _ar) {
      _filterDialog(c);
      return;
    }
    _select(c, r);
    final cell = _s.at(c, r);
    if (cell != null && cell.list.isNotEmpty) _pickFromList(cell);
  }

  void _onDoubleTap() {
    _editFocus.requestFocus();
    _edit.selection = TextSelection.collapsed(offset: _edit.text.length);
  }

  void _onLongPressStart(LongPressStartDetails d) {
    final (c, r) = _hit(d.localPosition);
    HapticFeedback.selectionClick();
    if (_editingFormula) {
      _pickC = c;
      _pickR = r;
      _drag = 'refrange';
      _insertRef(cellName(c, r));
      _pickSel = _edit.selection;
      return;
    }
    _select(c, r);
    _drag = 'select';
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    final (c, r) = _hit(d.localPosition);
    if (_drag == 'refrange') {
      final ref = CellRange.of(_pickC, _pickR, c, r).toString();
      final t = _edit.text;
      final end = _pickSel?.end ?? t.length;
      final start = t.lastIndexOf(cellName(_pickC, _pickR), end);
      if (start >= 0) {
        final old = RegExp(r'[A-Z]+\d+(:[A-Z]+\d+)?').matchAsPrefix(t, start);
        final oe = old?.end ?? end;
        _edit.value = TextEditingValue(
            text: t.replaceRange(start, oe, ref), selection: TextSelection.collapsed(offset: start + ref.length));
      }
      return;
    }
    if (_drag == 'select') _select(c, r, extend: true);
  }

  void _onLongPressEnd(LongPressEndDetails d) => _drag = '';

  // ---------------------------------------------------------------------------
  // Riempimento automatico

  void _doFill(CellRange src, CellRange to) {
    if (to.c1 == src.c1 && to.c2 == src.c2 && to.r1 == src.r1 && to.r2 == src.r2) return;
    _mutate(() {
      final vertical = to.width == src.width;
      if (vertical) {
        for (var c = src.c1; c <= src.c2; c++) {
          final seq = [for (var r = src.r1; r <= src.r2; r++) _s.at(c, r)];
          final targets = [for (var r = to.r1; r <= to.r2; r++) if (r < src.r1 || r > src.r2) r];
          for (final r in targets) {
            _fillCell(seq, src.r1, r, c, c, vertical: true);
          }
        }
      } else {
        for (var r = src.r1; r <= src.r2; r++) {
          final seq = [for (var c = src.c1; c <= src.c2; c++) _s.at(c, r)];
          final targets = [for (var c = to.c1; c <= to.c2; c++) if (c < src.c1 || c > src.c2) c];
          for (final c in targets) {
            _fillCell(seq, src.c1, c, r, r, vertical: false, row: r);
          }
        }
      }
    });
    setState(() {
      _ac = to.c1;
      _ar = to.r1;
      _fc = to.c2;
      _fr = to.r2;
    });
  }

  void _fillCell(List<Cell?> seq, int start, int target, int c, int _, {required bool vertical, int row = 0}) {
    final n = seq.length;
    final offset = target - start;
    final srcIdx = ((offset % n) + n) % n;
    final src = seq[srcIdx];
    final dest = vertical ? _s.cell(c, target) : _s.cell(target, row);
    if (src == null) {
      dest.raw = '';
      return;
    }
    dest.style = src.style.copy();
    if (src.raw.startsWith('=')) {
      final d = offset - srcIdx;
      dest.raw = Formula.shift(src.raw, dr: vertical ? d : 0, dc: vertical ? 0 : d);
      return;
    }
    // serie numerica o di date
    final nums = seq.map((x) => x == null ? null : Workbook.literal(x.raw)).toList();
    if (nums.every((v) => v is double)) {
      final vals = nums.cast<double>();
      final step = n > 1 ? vals[n - 1] - vals[n - 2] : 1.0;
      final v = vals[n - 1] + step * (offset - (n - 1));
      final isDate = RegExp(r'^\d{1,2}[/.-]').hasMatch(src.raw);
      dest.raw = isDate ? formatValue(v, 'gg/mm/aaaa') : fmtNum(v).replaceAll('.', ',');
      return;
    }
    // giorni e mesi
    const days = ['lunedì', 'martedì', 'mercoledì', 'giovedì', 'venerdì', 'sabato', 'domenica'];
    const months = ['gennaio', 'febbraio', 'marzo', 'aprile', 'maggio', 'giugno', 'luglio', 'agosto', 'settembre', 'ottobre', 'novembre', 'dicembre'];
    for (final list in [days, months]) {
      final last = seq.last?.raw.toLowerCase() ?? '';
      final i = list.indexOf(last);
      if (i >= 0) {
        final w = list[(i + offset - (n - 1)) % list.length];
        final orig = seq.last!.raw;
        dest.raw = orig[0] == orig[0].toUpperCase() ? '${w[0].toUpperCase()}${w.substring(1)}' : w;
        return;
      }
    }
    // testo con numero finale (es. "Letto 1")
    final m = RegExp(r'^(.*?)(\d+)$').firstMatch(seq.last?.raw ?? '');
    if (m != null && n == 1) {
      dest.raw = '${m.group(1)}${int.parse(m.group(2)!) + offset}';
      return;
    }
    dest.raw = src.raw;
  }

  // ---------------------------------------------------------------------------
  // Appunti

  void _copy({bool cut = false}) {
    final rg = _sel;
    _clip = [
      for (var r = rg.r1; r <= rg.r2; r++) [for (var c = rg.c1; c <= rg.c2; c++) _s.at(c, r)?.copy()]
    ];
    _clipSheet = _s.name;
    _clipC = rg.c1;
    _clipR = rg.r1;
    final text = [
      for (var r = rg.r1; r <= rg.r2; r++) [for (var c = rg.c1; c <= rg.c2; c++) _wb!.display(_s, c, r)].join('\t')
    ].join('\n');
    Clipboard.setData(ClipboardData(text: text));
    if (cut) _mutate(() => _forSel((cell, c, r) => cell.raw = ''));
    _snack(cut ? 'Tagliato' : 'Copiato');
  }

  Future<void> _paste({bool valuesOnly = false}) async {
    final clip = _clip;
    if (clip == null) {
      final t = (await Clipboard.getData('text/plain'))?.text;
      if (t == null) return;
      _mutate(() {
        final rows = t.replaceAll('\r', '').split('\n');
        while (rows.isNotEmpty && rows.last.trim().isEmpty) {
          rows.removeLast();
        }
        // incolla intelligente: riconosce tabulazioni, punto e virgola, virgole o spazi multipli
        String sep = '\t';
        if (!t.contains('\t')) {
          final semi = rows.where((r) => r.contains(';')).length, multi = rows.where((r) => RegExp(r' {2,}').hasMatch(r)).length;
          sep = semi >= rows.length * 0.6 && semi > 0 ? ';' : (multi >= rows.length * 0.6 && multi > 0 ? '  ' : '\t');
        }
        String clean(String v) {
          var x = v.trim();
          if (x.startsWith('"') && x.endsWith('"') && x.length > 1) x = x.substring(1, x.length - 1).replaceAll('""', '"');
          final num = x.replaceAll(RegExp(r'[€$%\s]'), '');
          if (RegExp(r'^-?\d{1,3}(\.\d{3})+(,\d+)?$').hasMatch(num)) return num.replaceAll('.', '').replaceAll(',', '.');
          if (RegExp(r'^-?\d+,\d+$').hasMatch(num)) return num.replaceAll(',', '.');
          return x;
        }
        for (var i = 0; i < rows.length; i++) {
          final cols = sep == '  ' ? rows[i].trim().split(RegExp(r' {2,}')) : rows[i].split(sep);
          for (var j = 0; j < cols.length; j++) {
            _s.cell(_ac + j, _ar + i).raw = clean(cols[j]);
          }
        }
      });
      return;
    }
    _mutate(() {
      for (var i = 0; i < clip.length; i++) {
        for (var j = 0; j < clip[i].length; j++) {
          final src = clip[i][j];
          final dest = _s.cell(_ac + j, _ar + i);
          if (src == null) {
            dest.raw = '';
            continue;
          }
          if (valuesOnly) {
            dest.raw = Workbook.formatCell(_wb!.value(_clipSheet, _clipC + j, _clipR + i), '');
          } else {
            dest.style = src.style.copy();
            dest.raw = src.raw.startsWith('=')
                ? Formula.shift(src.raw, dr: _ar - _clipR, dc: _ac - _clipC)
                : src.raw;
          }
        }
      }
    });
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s), duration: const Duration(seconds: 2)));

  // ---------------------------------------------------------------------------
  // UI

  @override
  Widget build(BuildContext context) {
    final wb = _wb;
    if (wb == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(children: [
          Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: const Color(0xFF1D6F42), borderRadius: BorderRadius.circular(6)),
            child: const Text('X', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(_nb!.title, overflow: TextOverflow.ellipsis)),
        ]),
        actions: [
          IconButton(tooltip: 'Annulla', icon: const Icon(Icons.undo), onPressed: _undo.isEmpty ? null : _undoAct),
          IconButton(tooltip: 'Ripeti', icon: const Icon(Icons.redo), onPressed: _redo.isEmpty ? null : _redoAct),
          PresenceBar(nb: _nb!, where: () => '${_s.name}!${cellName(_ac, _ar)}'),
          ClaudeButton(fileFor: _exportXlsxPath),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'xlsx', child: Text('Esporta Excel (.xlsx)')),
              PopupMenuItem(value: 'csv', child: Text('Esporta CSV')),
              PopupMenuItem(value: 'pdf', child: Text('Esporta PDF')),
              PopupMenuItem(value: 'print', child: Text('Stampa il foglio')),
              PopupMenuItem(value: 'history', child: Text('Versioni precedenti')),
              PopupMenuItem(value: 'rename', child: Text('Rinomina')),
            ],
          ),
        ],
      ),
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoAct,
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoAct,
          const SingleActivator(LogicalKeyboardKey.keyC, control: true): () => _copy(),
          const SingleActivator(LogicalKeyboardKey.keyX, control: true): () => _copy(cut: true),
          const SingleActivator(LogicalKeyboardKey.keyV, control: true): () => _paste(),
          const SingleActivator(LogicalKeyboardKey.keyB, control: true): () => _style((s) => s.bold = !s.bold),
          const SingleActivator(LogicalKeyboardKey.keyI, control: true): () => _style((s) => s.italic = !s.italic),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _select(_ac, _ar + 1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _select(_ac, _ar - 1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _select(_ac - 1, _ar),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _select(_ac + 1, _ar),
          const SingleActivator(LogicalKeyboardKey.delete): () => _mutate(() => _forSel((cell, c, r) => cell.raw = '')),
          const SingleActivator(LogicalKeyboardKey.f2): _onDoubleTap,
        },
        child: Focus(
          autofocus: true,
          child: Column(
            children: [
              _Ribbon(state: this),
              _formulaBar(cs),
              if (_pickFromSheet != null) _pickBanner(cs),
              Expanded(child: _grid()),
              _sheetTabs(cs),
            ],
          ),
        ),
      ),
    );
  }

  Widget _formulaBar(ColorScheme cs) {
    final cell = _s.at(_ac, _ar);
    return Container(
      color: cs.surfaceContainerLow,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(children: [
        InkWell(
          onTap: _goToDialog,
          child: Container(
            width: 74,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            decoration: BoxDecoration(border: Border.all(color: cs.outlineVariant), borderRadius: BorderRadius.circular(8)),
            child: Text(_sel.toString(), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
        IconButton(
          tooltip: 'Inserisci una funzione',
          icon: Text('fx', style: TextStyle(fontStyle: FontStyle.italic, fontWeight: FontWeight.w700, color: cs.primary, fontSize: 17)),
          onPressed: () => _functionPicker(),
        ),
        Expanded(
          child: TextField(
            controller: _edit,
            focusNode: _editFocus,
            minLines: 1,
            maxLines: 3,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              isDense: true,
              hintText: cell?.list.isNotEmpty == true ? 'Scegli dall\'elenco ▾' : 'Valore o formula (es. =SOMMA(A1:A10))',
              border: const OutlineInputBorder(),
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
            onSubmitted: (_) => _commitEdit(),
          ),
        ),
        if (_editFocus.hasFocus) ...[
          IconButton(tooltip: 'Annulla', icon: const Icon(Icons.close), onPressed: () {
            _syncEdit();
            _editFocus.unfocus();
          }),
          IconButton(tooltip: 'Conferma', icon: Icon(Icons.check, color: cs.primary), onPressed: _commitEdit),
        ],
      ]),
    );
  }

  Widget _pickBanner(ColorScheme cs) => Container(
        color: cs.primaryContainer,
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        child: Row(children: [
          Expanded(
            child: Text('Seleziona in «${_s.name}» la cella o l\'intervallo (tieni premuto e trascina), poi tocca Inserisci',
                style: TextStyle(color: cs.onPrimaryContainer)),
          ),
          TextButton(onPressed: () => _finishPick(cancel: true), child: const Text('Annulla')),
          FilledButton(onPressed: _finishPick, child: const Text('Inserisci')),
        ]),
      );

  void _finishPick({bool cancel = false}) {
    final from = _pickFromSheet;
    if (from == null) return;
    final target = _s;
    final ref = _sel.toString();
    final name = RegExp(r'^[A-Za-zÀ-ÿ_][A-Za-zÀ-ÿ0-9_]*$').hasMatch(target.name) ? target.name : "'${target.name}'";
    setState(() {
      _wb!.active = from;
      _pickFromSheet = null;
      _ac = _fc = _pickC;
      _ar = _fr = _pickR;
    });
    _edit.value = TextEditingValue(text: _pickText, selection: _pickSel ?? TextSelection.collapsed(offset: _pickText.length));
    if (!cancel) _insertRef('$name!$ref');
    _editFocus.requestFocus();
  }

  String _pickText = '';

  Widget _grid() {
    return LayoutBuilder(builder: (context, cons) {
      _gridSize = cons.biggest;
      return ClipRect(
        child: GestureDetector(
          onScaleStart: _onScaleStart,
          onScaleUpdate: _onScaleUpdate,
          onScaleEnd: _onScaleEnd,
          onTapUp: _onTap,
          onDoubleTap: _onDoubleTap,
          onLongPressStart: _onLongPressStart,
          onLongPressMoveUpdate: _onLongPressMove,
          onLongPressEnd: _onLongPressEnd,
          child: Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) {
                setState(() {
                  if (HardwareKeyboard.instance.isControlPressed) {
                    _z = (_z * (e.scrollDelta.dy > 0 ? 0.9 : 1.1)).clamp(0.5, 2.5);
                  } else if (HardwareKeyboard.instance.isShiftPressed) {
                    _sx = math.max(0, _sx + e.scrollDelta.dy / _z);
                  } else {
                    _sx = math.max(0, _sx + e.scrollDelta.dx / _z);
                    _sy = math.max(0, _sy + e.scrollDelta.dy / _z);
                  }
                });
              }
            },
            child: CustomPaint(
              size: cons.biggest,
              painter: _GridPainter(
                wb: _wb!,
                s: _s,
                sx: _sx,
                sy: _sy,
                z: _z,
                sel: _sel,
                active: (_ac, _ar),
                fill: _fillTo,
                refs: _editingFormula ? Formula.refs(_edit.text) : const [],
                showFormulas: _showFormulas,
                dark: Theme.of(context).brightness == Brightness.dark,
                hw: _hw,
                hh: _hh,
              ),
            ),
          ),
        ),
      );
    });
  }

  Widget _sheetTabs(ColorScheme cs) {
    return Container(
      height: 44,
      color: cs.surfaceContainerLow,
      child: Row(children: [
        IconButton(tooltip: 'Nuovo foglio', icon: const Icon(Icons.add), onPressed: _addSheet),
        Expanded(
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: _wb!.sheets.length,
            itemBuilder: (_, i) {
              final sel = i == _wb!.active;
              return GestureDetector(
                onTap: () => _switchSheet(i),
                onLongPress: () => _sheetMenu(i),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: sel ? cs.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    border: sel ? Border(bottom: BorderSide(color: const Color(0xFF1D6F42), width: 3)) : null,
                  ),
                  child: Text(_wb!.sheets[i].name,
                      style: TextStyle(fontWeight: sel ? FontWeight.w700 : FontWeight.w500)),
                ),
              );
            },
          ),
        ),
        IconButton(tooltip: 'Fogli', icon: const Icon(Icons.more_horiz), onPressed: () => _sheetMenu(_wb!.active)),
      ]),
    );
  }

  void _switchSheet(int i) {
    if (_editFocus.hasFocus && !_editingFormula && _pickFromSheet == null) _commitEdit(moveDown: false);
    setState(() {
      _wb!.active = i;
      _sx = _sy = 0;
      if (_pickFromSheet == null) {
        _ac = _fc = 0;
        _ar = _fr = 0;
      }
    });
    if (_pickFromSheet == null) _syncEdit();
  }

  // ---------------------------------------------------------------------------
  // Menu e finestre

  Future<String> _exportXlsxPath() async {
    if (_editFocus.hasFocus) _commitEdit(moveDown: false);
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/${safeName(_nb!.title)}.xlsx');
    await f.writeAsBytes(_wb!.toXlsx());
    return f.path;
  }

  Future<void> _menu(String v) async {
    switch (v) {
      case 'xlsx':
        await Share.shareXFiles([xFile(await _exportXlsxPath())]);
        break;
      case 'csv':
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/${safeName(_nb!.title)} - ${_s.name}.csv');
        await f.writeAsString('﻿${_wb!.toCsv(_s)}');
        await Share.shareXFiles([xFile(f.path)]);
        break;
      case 'pdf':
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/${safeName(_nb!.title)}.pdf');
        await f.writeAsBytes(await _wb!.toPdf(_s));
        await Share.shareXFiles([xFile(f.path)]);
        break;
      case 'print':
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/${safeName(_nb!.title)}.pdf');
        await f.writeAsBytes(await _wb!.toPdf(_s));
        if (mounted) await printPdf(context, f.path, _nb!.title);
        break;
      case 'history':
        final content = await OfficeHistory.show(context, _nb!);
        if (content == null || !mounted) return;
        _mutate(() {
          final act = _wb!.active;
          _wb = Workbook.fromJson(Map<String, dynamic>.from((jsonDecode(content) as List).first as Map));
          _wb!.active = act.clamp(0, _wb!.sheets.length - 1);
        });
        break;
      case 'rename':
        final n = await askText(context, 'Rinomina', _nb!.title);
        if (n != null && n.trim().isNotEmpty) {
          _nb!.title = n.trim();
          await Storage.instance.saveOffice(_nb!, _wb!.toJson());
          setState(() {});
        }
        break;
    }
  }

  Future<void> _goToDialog() async {
    final t = await askText(context, 'Vai alla cella', _sel.toString(), hint: 'es. B12 oppure A1:D20');
    if (t == null) return;
    final rg = CellRange.parse(t.trim().toUpperCase());
    if (rg == null) return;
    setState(() {
      _ac = rg.c1;
      _ar = rg.r1;
      _fc = rg.c2;
      _fr = rg.r2;
    });
    _ensureVisible(rg.c1, rg.r1);
    _syncEdit();
  }

  void _addSheet() {
    var n = _wb!.sheets.length + 1;
    while (_wb!.byName('Foglio$n') != null) {
      n++;
    }
    _mutate(() {
      _wb!.sheets.add(SheetData('Foglio$n'));
      _wb!.active = _wb!.sheets.length - 1;
    });
  }

  Future<void> _sheetMenu(int i) async {
    final s = _wb!.sheets[i];
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ScrollSheet(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w700))),
          ListTile(leading: const Icon(Icons.edit_outlined), title: const Text('Rinomina'), onTap: () => Navigator.pop(ctx, 'rename')),
          ListTile(leading: const Icon(Icons.copy_all_outlined), title: const Text('Duplica'), onTap: () => Navigator.pop(ctx, 'dup')),
          if (i > 0)
            ListTile(leading: const Icon(Icons.arrow_back), title: const Text('Sposta a sinistra'), onTap: () => Navigator.pop(ctx, 'left')),
          if (i < _wb!.sheets.length - 1)
            ListTile(leading: const Icon(Icons.arrow_forward), title: const Text('Sposta a destra'), onTap: () => Navigator.pop(ctx, 'right')),
          if (_wb!.sheets.length > 1)
            ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
                title: const Text('Elimina'),
                onTap: () => Navigator.pop(ctx, 'del')),
        ]),
      ),
    );
    switch (v) {
      case 'rename':
        final n = await askText(context, 'Nome del foglio', s.name,
            hint: 'Le formule che lo collegano si aggiornano da sole');
        if (n != null && n.trim().isNotEmpty && _wb!.byName(n.trim()) == null) {
          _mutate(() => _wb!.renameSheet(s, n.trim()));
        }
        break;
      case 'dup':
        _mutate(() {
          final copy = SheetData.fromJson(jsonDecode(jsonEncode(s.toJson())) as Map);
          var k = 2;
          while (_wb!.byName('${s.name} ($k)') != null) {
            k++;
          }
          copy.name = '${s.name} ($k)';
          _wb!.sheets.insert(i + 1, copy);
        });
        break;
      case 'left':
      case 'right':
        _mutate(() {
          final j = v == 'left' ? i - 1 : i + 1;
          final t = _wb!.sheets.removeAt(i);
          _wb!.sheets.insert(j, t);
          _wb!.active = j;
        });
        break;
      case 'del':
        if (await confirmDialog(context, 'Eliminare «${s.name}»?', 'Le formule che lo usano mostreranno #RIF!.')) {
          _mutate(() {
            _wb!.sheets.removeAt(i);
            _wb!.active = _wb!.active.clamp(0, _wb!.sheets.length - 1);
          });
        }
        break;
    }
  }

  Future<void> _pickFromList(Cell cell) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ScrollSheet(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Scegli un valore')),
          for (final item in cell.list)
            ListTile(title: Text(item), trailing: cell.raw == item ? const Icon(Icons.check) : null, onTap: () => Navigator.pop(ctx, item)),
          ListTile(leading: const Icon(Icons.clear), title: const Text('Svuota'), onTap: () => Navigator.pop(ctx, '')),
        ]),
      ),
    );
    if (v == null) return;
    _mutate(() => cell.raw = v);
    _syncEdit();
  }

  // --- Funzioni
  Future<void> _functionPicker() async {
    final name = await showFunctionPicker(context);
    if (name == null) return;
    if (!_editFocus.hasFocus) {
      _editFocus.requestFocus();
      if (!_edit.text.startsWith('=')) _edit.text = '=';
      _edit.selection = TextSelection.collapsed(offset: _edit.text.length);
    }
    if (!_edit.text.startsWith('=')) {
      _edit.text = '=${_edit.text}';
    }
    final sel = _edit.selection.isValid ? _edit.selection : TextSelection.collapsed(offset: _edit.text.length);
    final ins = '$name()';
    final nt = _edit.text.replaceRange(sel.start, sel.end, ins);
    _edit.value = TextEditingValue(text: nt, selection: TextSelection.collapsed(offset: sel.start + ins.length - 1));
    _snack('Tocca le celle o tieni premuto e trascina per inserire gli intervalli');
  }

  Future<void> _linkPicker() async {
    final i = await showLinkPicker(context, _wb!.sheets.map((s) => s.name).toList(), _wb!.active);
    if (i == null) return;
    if (!_editFocus.hasFocus || !_edit.text.startsWith('=')) {
      _edit.text = _edit.text.startsWith('=') ? _edit.text : '=';
    }
    _pickText = _edit.text;
    _pickSel = TextSelection.collapsed(offset: _edit.text.length);
    setState(() {
      _pickFromSheet = _wb!.active;
      _pickC = _ac;
      _pickR = _ar;
      _wb!.active = i;
      _ac = _fc = 0;
      _ar = _fr = 0;
      _sx = _sy = 0;
    });
  }

  void _autoSum() {
    // somma della colonna sopra la cella (o della selezione)
    final rg = _sel;
    if (!rg.single) {
      _mutate(() {
        for (var c = rg.c1; c <= rg.c2; c++) {
          _s.cell(c, rg.r2 + 1).raw = '=SUM(${cellName(c, rg.r1)}:${cellName(c, rg.r2)})';
        }
      });
      return;
    }
    var r = _ar - 1;
    while (r >= 0 && _wb!.value(_s.name, _ac, r) is num) {
      r--;
    }
    final top = r + 1;
    if (top >= _ar) {
      _edit.text = '=SUM()';
    } else {
      _edit.text = '=SUM(${cellName(_ac, top)}:${cellName(_ac, _ar - 1)})';
    }
    _editFocus.requestFocus();
    _edit.selection = TextSelection.collapsed(offset: _edit.text.length);
  }

  Future<void> _aiFormula() async {
    final q = await askText(context, 'Scrivi la formula con l\'AI', '',
        hint: 'es. somma le uscite di dicembre, conta i pazienti sopra i 65 anni');
    if (q == null || q.trim().isEmpty || !mounted) return;
    final (mc, mr) = _s.usedSize;
    final header = [for (var c = 0; c < math.min(mc, 20); c++) '${colName(c)}: ${_wb!.display(_s, c, 0)}'].join(', ');
    final sample = [
      for (var r = 1; r < math.min(mr, 6); r++) [for (var c = 0; c < math.min(mc, 12); c++) _wb!.display(_s, c, r)].join(' | ')
    ].join('\n');
    final out = await withProgress(context, 'Scrivo la formula…', () => AiQuick.ask(
        'Sei un esperto di Excel. Rispondi SOLO con una formula Excel valida che inizia con =, nomi delle funzioni in inglese e virgola come separatore.',
        'Foglio "${_s.name}" (righe usate: $mr). Intestazioni: $header\nPrime righe:\n$sample\n'
        'Altri fogli: ${_wb!.sheets.map((s) => s.name).join(', ')}\nLa formula va nella cella ${cellName(_ac, _ar)}.\nRichiesta: $q'));
    if (out == null || !mounted) return;
    final f = RegExp(r'=.+').firstMatch(out.replaceAll('`', ''))?.group(0)?.trim() ?? out.trim();
    _edit.text = f;
    _editFocus.requestFocus();
    _edit.selection = TextSelection.collapsed(offset: f.length);
    _snack('Controlla la formula e conferma con ✓');
  }

  // --- Inserisci
  void _insertRowCol(String what) {
    final rg = _sel;
    _mutate(() {
      switch (what) {
        case 'rowAbove':
          _wb!.insertRows(_s, rg.r1, rg.height);
          break;
        case 'rowBelow':
          _wb!.insertRows(_s, rg.r2 + 1, rg.height);
          break;
        case 'colLeft':
          _wb!.insertCols(_s, rg.c1, rg.width);
          break;
        case 'colRight':
          _wb!.insertCols(_s, rg.c2 + 1, rg.width);
          break;
        case 'delRow':
          _wb!.deleteRows(_s, rg.r1, rg.height);
          break;
        case 'delCol':
          _wb!.deleteCols(_s, rg.c1, rg.width);
          break;
      }
    });
  }

  Future<void> _insertTable() async {
    var rg = _sel;
    if (rg.single) {
      // allarga all'area di dati intorno
      final (mc, mr) = _s.usedSize;
      rg = CellRange(0, 0, math.max(0, mc - 1), math.max(0, mr - 1));
    }
    final res = await showTableDialog(context, rg.toString());
    if (res == null) return;
    final r2 = CellRange.parse(res.$1);
    if (r2 == null) return;
    _mutate(() {
      _s.tables.add(TableDef('Tabella${_s.tables.length + 1}', r2.toString(), style: res.$2));
      for (var c = r2.c1; c <= r2.c2; c++) {
        final h = _s.cell(c, r2.r1);
        h.style.bold = true;
        if (h.raw.isEmpty) h.raw = 'Colonna${c - r2.c1 + 1}';
      }
    });
    _snack('Tabella creata: tocca due volte un\'intestazione per filtrare e ordinare');
  }

  Future<void> _chart() async {
    var rg = _sel;
    if (rg.single) {
      final (mc, mr) = _s.usedSize;
      rg = CellRange(0, 0, math.max(0, mc - 1), math.max(0, mr - 1));
    }
    final save = await showChartDialog(context, _wb!, _s, rg);
    if (save != null) {
      _mutate(() => _s.charts.add(save));
      _snack('Grafico salvato: lo trovi in Visualizza → Grafici');
    }
  }

  Future<void> _chartsList() async {
    if (_s.charts.isEmpty) {
      _snack('Nessun grafico in questo foglio: selezionali dati e usa Inserisci → Grafico');
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        builder: (ctx, sc) => ListView(
          controller: sc,
          padding: const EdgeInsets.all(16),
          children: [
            for (final ch in [..._s.charts])
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(children: [
                    Row(children: [
                      Expanded(child: Text(ch.title.isEmpty ? 'Grafico ${ch.ref}' : ch.title, style: const TextStyle(fontWeight: FontWeight.w700))),
                      IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _mutate(() => _s.charts.remove(ch));
                          }),
                    ]),
                    SizedBox(height: 240, child: ChartView(wb: _wb!, s: _s, def: ch)),
                  ]),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _noteDialog() async {
    final cell = _s.cell(_ac, _ar);
    final t = await askText(context, 'Nota sulla cella ${cellName(_ac, _ar)}', cell.note, multiline: true);
    if (t == null) return;
    _mutate(() => cell.note = t.trim());
  }

  Future<void> _dropdownDialog() async {
    final cell = _s.cell(_ac, _ar);
    final t = await askText(context, 'Elenco a discesa', cell.list.join('; '),
        hint: 'Valori separati da punto e virgola, es. Sì; No; Da verificare');
    if (t == null) return;
    final items = t.split(RegExp(r'[;\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    _mutate(() => _forSel((c, _, __) => c.list = items));
    _snack(items.isEmpty ? 'Elenco tolto' : 'Tocca la cella per scegliere dall\'elenco');
  }

  Future<void> _handwriting() async {
    final text = await showHandwritingPad(context);
    if (text == null || text.isEmpty) return;
    _mutate(() => _s.cell(_ac, _ar).raw = text);
    _syncEdit();
  }

  // --- Dati
  void _sort(bool asc) {
    var rg = _sel;
    var header = false;
    final t = _s.tableAt(_ac, _ar);
    if (t != null) {
      rg = CellRange.parse(t.ref)!;
      header = true;
    } else if (rg.height == 1) {
      final (mc, mr) = _s.usedSize;
      rg = CellRange(0, 0, math.max(0, mc - 1), math.max(0, mr - 1));
      header = _wb!.value(_s.name, _ac, 0) is String;
    }
    final keyCol = _ac.clamp(rg.c1, rg.c2);
    _mutate(() {
      final start = header ? rg.r1 + 1 : rg.r1;
      final rows = [
        for (var r = start; r <= rg.r2; r++) [for (var c = rg.c1; c <= rg.c2; c++) _s.at(c, r)?.copy()]
      ];
      final keys = [for (var r = start; r <= rg.r2; r++) _wb!.value(_s.name, keyCol, r)];
      final idx = List.generate(rows.length, (i) => i);
      int cmp(dynamic a, dynamic b) {
        if (a == null && b == null) return 0;
        if (a == null) return 1;
        if (b == null) return -1;
        if (a is num && b is num) return a.compareTo(b);
        if (a is num) return -1;
        if (b is num) return 1;
        return '$a'.toLowerCase().compareTo('$b'.toLowerCase());
      }

      idx.sort((x, y) => asc ? cmp(keys[x], keys[y]) : -cmp(keys[x], keys[y]));
      for (var i = 0; i < idx.length; i++) {
        for (var c = rg.c1; c <= rg.c2; c++) {
          final src = rows[idx[i]][c - rg.c1];
          final key = cellName(c, start + i);
          if (src == null) {
            _s.cells.remove(key);
          } else {
            _s.cells[key] = src;
          }
        }
      }
    });
  }

  Future<void> _filterDialog([int? col]) async {
    final c = col ?? _ac;
    var t = _s.tableAt(c, _ar);
    if (t == null) {
      _snack('I filtri funzionano sulle tabelle: crea prima una tabella (Inserisci → Tabella)');
      return;
    }
    final rg = CellRange.parse(t.ref)!;
    final values = <String>{};
    for (var r = rg.r1 + 1; r <= rg.r2; r++) {
      values.add(_wb!.display(_s, c, r));
    }
    final sorted = values.toList()..sort();
    final current = t.filters[c] ?? values;
    final res = await showFilterDialog(context, _wb!.display(_s, c, rg.r1), sorted, current);
    if (res == null) return;
    if (res.$1 != null) {
      _ac = c;
      _sort(res.$1!);
      return;
    }
    _mutate(() {
      if (res.$2.length == values.length) {
        t.filters.remove(c);
      } else {
        t.filters[c] = res.$2;
      }
    });
  }

  Future<void> _findReplace() async {
    final res = await showFindDialog(context);
    if (res == null) return;
    final (find, repl, replaceAll) = res;
    if (find.isEmpty) return;
    final low = find.toLowerCase();
    final hits = <(int, int)>[];
    for (final e in _s.cells.entries) {
      if (e.value.raw.toLowerCase().contains(low) || _wb!.display(_s, parseCell(e.key)!.$1, parseCell(e.key)!.$2).toLowerCase().contains(low)) {
        hits.add(parseCell(e.key)!);
      }
    }
    hits.sort((a, b) => a.$2 != b.$2 ? a.$2.compareTo(b.$2) : a.$1.compareTo(b.$1));
    if (hits.isEmpty) {
      _snack('Nessun risultato');
      return;
    }
    if (replaceAll) {
      _mutate(() {
        for (final h in hits) {
          final cell = _s.cell(h.$1, h.$2);
          cell.raw = cell.raw.replaceAll(RegExp(RegExp.escape(find), caseSensitive: false), repl);
        }
      });
      _snack('${hits.length} sostituzioni');
    } else {
      final next = hits.firstWhere((h) => h.$2 > _ar || (h.$2 == _ar && h.$1 > _ac), orElse: () => hits.first);
      _select(next.$1, next.$2);
      _snack('${hits.length} risultati · tocca di nuovo Trova per il successivo');
    }
  }

  Future<void> _condFormat() async {
    final rule = await showCondDialog(context, _sel.toString());
    if (rule == null) return;
    _mutate(() => _s.rules.add(rule));
  }

  void _removeDuplicates() {
    var rg = _sel;
    final t = _s.tableAt(_ac, _ar);
    if (t != null) rg = CellRange.parse(t.ref)!;
    var removed = 0;
    _mutate(() {
      final seen = <String>{};
      final keep = <List<Cell?>>[];
      final start = t != null ? rg.r1 + 1 : rg.r1;
      for (var r = start; r <= rg.r2; r++) {
        final key = [for (var c = rg.c1; c <= rg.c2; c++) _wb!.display(_s, c, r)].join('\u0001');
        if (seen.add(key)) {
          keep.add([for (var c = rg.c1; c <= rg.c2; c++) _s.at(c, r)?.copy()]);
        } else {
          removed++;
        }
      }
      for (var r = start; r <= rg.r2; r++) {
        for (var c = rg.c1; c <= rg.c2; c++) {
          final i = r - start;
          final src = i < keep.length ? keep[i][c - rg.c1] : null;
          if (src == null) {
            _s.cells.remove(cellName(c, r));
          } else {
            _s.cells[cellName(c, r)] = src;
          }
        }
      }
    });
    _snack(removed == 0 ? 'Nessun duplicato' : '$removed righe duplicate rimosse');
  }

  Future<void> _pivot() async {
    var rg = _sel;
    final t = _s.tableAt(_ac, _ar);
    if (t != null) rg = CellRange.parse(t.ref)!;
    if (rg.height < 2) {
      final (mc, mr) = _s.usedSize;
      rg = CellRange(0, 0, math.max(0, mc - 1), math.max(0, mr - 1));
    }
    final headers = [for (var c = rg.c1; c <= rg.c2; c++) _wb!.display(_s, c, rg.r1)];
    final res = await showPivotDialog(context, headers);
    if (res == null) return;
    final (gi, vi, op) = res;
    final gc = rg.c1 + gi, vc = rg.c1 + vi;
    final keys = <String>[];
    for (var r = rg.r1 + 1; r <= rg.r2; r++) {
      final k = _wb!.display(_s, gc, r);
      if (k.isNotEmpty && !keys.contains(k)) keys.add(k);
    }
    keys.sort();
    final src = RegExp(r'^[A-Za-zÀ-ÿ_][A-Za-zÀ-ÿ0-9_]*$').hasMatch(_s.name) ? _s.name : "'${_s.name}'";
    final gR = '$src!\$${colName(gc)}\$${rg.r1 + 2}:\$${colName(gc)}\$${rg.r2 + 1}';
    final vR = '$src!\$${colName(vc)}\$${rg.r1 + 2}:\$${colName(vc)}\$${rg.r2 + 1}';
    _mutate(() {
      var n = 1;
      while (_wb!.byName('Riepilogo $n') != null) {
        n++;
      }
      final p = SheetData('Riepilogo $n');
      p.cells['A1'] = Cell(raw: headers[gi], style: CellStyleData(bold: true, fill: 0xFFDCEFE3));
      const opNames = {'SUM': 'Somma', 'COUNT': 'Conteggio', 'AVERAGE': 'Media', 'MAX': 'Massimo', 'MIN': 'Minimo'};
      p.cells['B1'] = Cell(raw: '${opNames[op]} di ${headers[vi]}', style: CellStyleData(bold: true, fill: 0xFFDCEFE3));
      for (var i = 0; i < keys.length; i++) {
        final r = i + 2;
        p.cells['A$r'] = Cell(raw: keys[i]);
        final f = switch (op) {
          'COUNT' => '=COUNTIF($gR,A$r)',
          'AVERAGE' => '=AVERAGEIF($gR,A$r,$vR)',
          'MAX' => '=MAXIFS($vR,$gR,A$r)',
          'MIN' => '=MINIFS($vR,$gR,A$r)',
          _ => '=SUMIF($gR,A$r,$vR)',
        };
        p.cells['B$r'] = Cell(raw: f, style: CellStyleData(fmt: op == 'AVERAGE' ? 'num' : ''));
      }
      final tr = keys.length + 2;
      p.cells['A$tr'] = Cell(raw: 'Totale', style: CellStyleData(bold: true));
      p.cells['B$tr'] = Cell(raw: '=SUM(B2:B${tr - 1})', style: CellStyleData(bold: true, border: 'all'));
      p.colW[0] = 160;
      p.colW[1] = 150;
      p.tables.add(TableDef('Riepilogo$n', 'A1:B${tr - 1}', style: 1));
      _wb!.sheets.add(p);
      _wb!.active = _wb!.sheets.length - 1;
    });
    _snack('Riepilogo creato: si aggiorna da solo quando cambi i dati');
  }

  // --- Visualizza
  void _freeze(String how) {
    _mutate(() {
      switch (how) {
        case 'row':
          _s.freezeR = 1;
          _s.freezeC = 0;
          break;
        case 'col':
          _s.freezeR = 0;
          _s.freezeC = 1;
          break;
        case 'here':
          _s.freezeR = _ar;
          _s.freezeC = _ac;
          break;
        default:
          _s.freezeR = 0;
          _s.freezeC = 0;
      }
    });
  }
}

// -----------------------------------------------------------------------------
// Barra multifunzione

class _Ribbon extends StatefulWidget {
  const _Ribbon({required this.state});
  final _SheetScreenState state;

  @override
  State<_Ribbon> createState() => _RibbonState();
}

class _RibbonState extends State<_Ribbon> {
  int _tab = 0;
  static const _tabs = ['Home', 'Inserisci', 'Formule', 'Dati', 'Visualizza'];

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final cs = Theme.of(context).colorScheme;
    final st = s._s.at(s._ac, s._ar)?.style ?? CellStyleData();

    Widget b(IconData i, String tip, VoidCallback? f, {bool on = false, String? label}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1),
          child: label == null
              ? IconButton(
                  tooltip: tip,
                  isSelected: on,
                  style: IconButton.styleFrom(backgroundColor: on ? cs.primaryContainer : null),
                  icon: Icon(i, size: 21),
                  onPressed: f)
              : TextButton.icon(onPressed: f, icon: Icon(i, size: 19), label: Text(label)),
        );
    const div = SizedBox(height: 26, child: VerticalDivider(width: 12));

    final List<Widget> items = switch (_tab) {
      0 => [
          b(Icons.content_cut, 'Taglia', () => s._copy(cut: true)),
          b(Icons.copy, 'Copia', () => s._copy()),
          b(Icons.content_paste, 'Incolla', () => s._paste()),
          b(Icons.content_paste_go, 'Incolla solo valori', () => s._paste(valuesOnly: true)),
          div,
          b(Icons.format_bold, 'Grassetto', () => s._style((x) => x.bold = !st.bold), on: st.bold),
          b(Icons.format_italic, 'Corsivo', () => s._style((x) => x.italic = !st.italic), on: st.italic),
          b(Icons.format_underline, 'Sottolineato', () => s._style((x) => x.underline = !st.underline), on: st.underline),
          b(Icons.format_strikethrough, 'Barrato', () => s._style((x) => x.strike = !st.strike), on: st.strike),
          b(Icons.text_decrease, 'Testo più piccolo', () => s._style((x) => x.size = math.max(7, st.size - 1))),
          b(Icons.text_increase, 'Testo più grande', () => s._style((x) => x.size = math.min(36, st.size + 1))),
          b(Icons.format_color_text, 'Colore del testo', () async {
            final c = await pickColor(context, 'Colore del testo');
            if (c != null) s._style((x) => x.color = c == 0 ? null : c);
          }),
          b(Icons.format_color_fill, 'Colore di riempimento', () async {
            final c = await pickColor(context, 'Riempimento');
            if (c != null) s._style((x) => x.fill = c == 0 ? null : c);
          }),
          div,
          b(Icons.format_align_left, 'Allinea a sinistra', () => s._style((x) => x.align = 'l'), on: st.align == 'l'),
          b(Icons.format_align_center, 'Centra', () => s._style((x) => x.align = 'c'), on: st.align == 'c'),
          b(Icons.format_align_right, 'Allinea a destra', () => s._style((x) => x.align = 'r'), on: st.align == 'r'),
          b(Icons.wrap_text, 'Testo a capo', () => s._style((x) => x.wrap = !st.wrap), on: st.wrap),
          b(Icons.border_all, 'Bordi', () async {
            final v = await pickFrom(context, 'Bordi', {'all': 'Tutti i bordi', 'bottom': 'Bordo inferiore', '': 'Nessun bordo'});
            if (v != null) s._style((x) => x.border = v);
          }),
          b(Icons.call_merge, 'Unisci celle', () {
            final rg = s._sel;
            final existing = s._s.mergeAt(s._ac, s._ar);
            s._mutate(() {
              if (existing != null) {
                s._s.merges.remove(existing.toString());
              } else if (!rg.single) {
                s._s.merges.add(rg.toString());
                s._s.cell(rg.c1, rg.r1).style.align = 'c';
              }
            });
          }),
          div,
          b(Icons.pin_outlined, 'Formato dei numeri', () async {
            final v = await pickFrom(context, 'Formato', {
              '': 'Generale',
              'num': 'Numero (1.234,56)',
              'dec0': 'Senza decimali',
              'dec1': '1 decimale',
              'dec3': '3 decimali',
              'eur': 'Euro (€ 1.234,56)',
              'pct': 'Percentuale (12%)',
              'pct2': 'Percentuale (12,34%)',
              'date': 'Data (25/12/2026)',
              'datetime': 'Data e ora',
              'time': 'Ora (14:30)',
              'text': 'Testo',
            });
            if (v != null) s._style((x) => x.fmt = v);
          }),
          b(Icons.euro, 'Euro', () => s._style((x) => x.fmt = 'eur'), on: st.fmt == 'eur'),
          b(Icons.percent, 'Percentuale', () => s._style((x) => x.fmt = 'pct'), on: st.fmt == 'pct'),
          b(Icons.draw_outlined, 'Scrivi a mano nella cella', s._handwriting),
          b(Icons.format_clear, 'Cancella formati', () => s._style((x) {
                x
                  ..bold = false
                  ..italic = false
                  ..underline = false
                  ..strike = false
                  ..color = null
                  ..fill = null
                  ..align = ''
                  ..fmt = ''
                  ..size = 11
                  ..border = ''
                  ..wrap = false;
              })),
          b(Icons.backspace_outlined, 'Cancella contenuto', () => s._mutate(() => s._forSel((cell, c, r) => cell.raw = ''))),
        ],
      1 => [
          b(Icons.table_rows, 'Riga sopra', () => s._insertRowCol('rowAbove'), label: 'Riga sopra'),
          b(Icons.table_rows_outlined, 'Riga sotto', () => s._insertRowCol('rowBelow'), label: 'Riga sotto'),
          b(Icons.view_column, 'Colonna a sinistra', () => s._insertRowCol('colLeft'), label: 'Col. sinistra'),
          b(Icons.view_column_outlined, 'Colonna a destra', () => s._insertRowCol('colRight'), label: 'Col. destra'),
          b(Icons.delete_sweep_outlined, 'Elimina righe', () => s._insertRowCol('delRow'), label: 'Elimina righe'),
          b(Icons.delete_outline, 'Elimina colonne', () => s._insertRowCol('delCol'), label: 'Elimina colonne'),
          div,
          b(Icons.table_chart_outlined, 'Tabella', s._insertTable, label: 'Tabella'),
          b(Icons.bar_chart, 'Grafico', s._chart, label: 'Grafico'),
          b(Icons.sticky_note_2_outlined, 'Nota', s._noteDialog, label: 'Nota'),
          b(Icons.arrow_drop_down_circle_outlined, 'Elenco a discesa', s._dropdownDialog, label: 'Elenco'),
          b(Icons.functions, 'Funzione', s._functionPicker, label: 'Funzione'),
          b(Icons.link, 'Collegamento ad altro foglio', s._linkPicker, label: 'Collegamento'),
          div,
          b(Icons.document_scanner_outlined, 'Tabella da una foto', s._tableFromPhoto, label: 'Da foto'),
          b(Icons.forum_outlined, 'Tutti i commenti', s._notesPanel, label: 'Commenti'),
        ],
      2 => [
          b(Icons.functions, 'Tutte le funzioni', s._functionPicker, label: 'Funzioni'),
          b(Icons.summarize_outlined, 'Somma automatica', s._autoSum, label: 'Σ Somma'),
          b(Icons.link, 'Collegamento tra fogli', s._linkPicker, label: 'Tra fogli'),
          b(Icons.auto_awesome, 'Formula con l\'AI', s._aiFormula, label: 'Chiedi all\'AI'),
          b(s._showFormulas ? Icons.visibility_off : Icons.visibility, 'Mostra formule', () => s.setState(() => s._showFormulas = !s._showFormulas),
              label: s._showFormulas ? 'Mostra valori' : 'Mostra formule'),
          b(Icons.refresh, 'Ricalcola', () => s._changed(), label: 'Ricalcola'),
        ],
      3 => [
          b(Icons.arrow_upward, 'Ordina A→Z', () => s._sort(true), label: 'A→Z'),
          b(Icons.arrow_downward, 'Ordina Z→A', () => s._sort(false), label: 'Z→A'),
          b(Icons.filter_alt_outlined, 'Filtro', () => s._filterDialog(), label: 'Filtro'),
          b(Icons.find_replace, 'Trova e sostituisci', s._findReplace, label: 'Trova'),
          b(Icons.format_paint_outlined, 'Formattazione condizionale', s._condFormat, label: 'Regole colore'),
          b(Icons.layers_clear_outlined, 'Rimuovi duplicati', s._removeDuplicates, label: 'Duplicati'),
          b(Icons.pivot_table_chart, 'Tabella di riepilogo', s._pivot, label: 'Riepilogo'),
          b(Icons.rule, 'Togli le regole colore', () => s._mutate(() => s._s.rules.clear()), label: 'Togli regole'),
          div,
          b(Icons.query_stats, 'Analisi statistica sulla selezione', s._stats, label: 'Statistica'),
          b(Icons.forest_outlined, 'Forest plot e metanalisi della selezione', s._forest, label: 'Forest plot'),
          if (s._wb!.sheets.any((x) => x.name == 'Screening')) b(Icons.fact_check_outlined, 'Apri lo screening', s._screening, label: 'Screening'),
        ],
      _ => [
          b(Icons.vertical_align_top, 'Blocca la prima riga', () => s._freeze('row'), label: 'Blocca riga 1'),
          b(Icons.border_left, 'Blocca la prima colonna', () => s._freeze('col'), label: 'Blocca colonna A'),
          b(Icons.grid_on, 'Blocca fino alla cella', () => s._freeze('here'), label: 'Blocca qui'),
          b(Icons.lock_open, 'Sblocca', () => s._freeze(''), label: 'Sblocca'),
          div,
          b(Icons.zoom_out, 'Riduci', () => s.setState(() => s._z = math.max(0.5, s._z - 0.15))),
          b(Icons.zoom_in, 'Ingrandisci', () => s.setState(() => s._z = math.min(2.5, s._z + 0.15))),
          b(s._s.grid ? Icons.grid_off : Icons.grid_4x4, 'Griglia', () => s._mutate(() => s._s.grid = !s._s.grid),
              label: s._s.grid ? 'Nascondi griglia' : 'Mostra griglia'),
          b(Icons.insert_chart_outlined, 'Grafici del foglio', s._chartsList, label: 'Grafici'),
        ],
    };

    return Container(
      color: cs.surface,
      child: Column(children: [
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [
              for (var i = 0; i < _tabs.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(_tabs[i]),
                    selected: _tab == i,
                    selectedColor: const Color(0xFF1D6F42).withOpacity(0.18),
                    onSelected: (_) => setState(() => _tab = i),
                  ),
                ),
            ],
          ),
        ),
        SizedBox(
          height: 46,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 6), children: [
            for (final w in items) Center(child: w),
          ]),
        ),
        const Divider(height: 1),
      ]),
    );
  }
}

// -----------------------------------------------------------------------------
// Disegno della griglia

class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.wb,
    required this.s,
    required this.sx,
    required this.sy,
    required this.z,
    required this.sel,
    required this.active,
    required this.fill,
    required this.refs,
    required this.showFormulas,
    required this.dark,
    required this.hw,
    required this.hh,
  });

  final Workbook wb;
  final SheetData s;
  final double sx, sy, z, hw, hh;
  final CellRange sel;
  final (int, int) active;
  final CellRange? fill;
  final List<(String?, int, int, int, int)> refs;
  final bool showFormulas, dark;

  static const _tableColors = [0xFF1D6F42, 0xFF2B579A, 0xFFC43E1C, 0xFF7A4BA0, 0xFF4A4A4A];
  static const _refColors = [0xFF2B6CE6, 0xFFE0473D, 0xFF8E44AD, 0xFF1E9E5A, 0xFFE38B12];

  @override
  void paint(Canvas canvas, Size size) {
    final bg = dark ? const Color(0xFF16181D) : Colors.white;
    final gridC = dark ? const Color(0xFF2E323A) : const Color(0xFFE2E4E8);
    final headBg = dark ? const Color(0xFF22262E) : const Color(0xFFF3F4F6);
    final txt = dark ? const Color(0xFFE8E8EA) : const Color(0xFF1F2328);
    canvas.drawRect(Offset.zero & size, Paint()..color = bg);
    canvas.save();
    canvas.scale(z);
    final w = size.width / z, h = size.height / z;
    // limiti di colonne e righe
    final colX = <double>[0];
    final rowY = <double>[0];
    final fw = _sum(s.freezeC, s.w), fh = _sum(s.freezeR, s.h);
    var c = 0;
    while (colX.last - sx < w - hw + 200 && c < 16384) {
      colX.add(colX.last + s.w(c));
      c++;
    }
    var r = 0;
    while (rowY.last - sy < h - hh + 200 && r < 1048576) {
      rowY.add(rowY.last + s.h(r));
      r++;
    }
    final maxC = colX.length - 1, maxR = rowY.length - 1;
    double X(int c) => hw + (c < s.freezeC ? colX[c] : colX[c] - sx);
    double Y(int r) => hh + (r < s.freezeR ? rowY[r] : rowY[r] - sy);

    void region(Rect clip, bool Function(int c) colOk, bool Function(int r) rowOk) {
      canvas.save();
      canvas.clipRect(clip);
      final linePaint = Paint()
        ..color = gridC
        ..strokeWidth = 1 / z;
      // celle
      for (var rr = 0; rr < maxR; rr++) {
        if (!rowOk(rr) || s.h(rr) == 0) continue;
        final y0 = Y(rr), y1 = y0 + s.h(rr);
        if (y1 < clip.top || y0 > clip.bottom) continue;
        for (var cc = 0; cc < maxC; cc++) {
          if (!colOk(cc)) continue;
          final x0 = X(cc), x1 = x0 + s.w(cc);
          if (x1 < clip.left || x0 > clip.right) continue;
          if (s.grid) {
            canvas.drawLine(Offset(x1, y0), Offset(x1, y1), linePaint);
            canvas.drawLine(Offset(x0, y1), Offset(x1, y1), linePaint);
          }
        }
      }
      for (var rr = 0; rr < maxR; rr++) {
        if (!rowOk(rr) || s.h(rr) == 0) continue;
        final y0 = Y(rr);
        if (y0 + s.h(rr) < clip.top || y0 > clip.bottom) continue;
        for (var cc = 0; cc < maxC; cc++) {
          if (!colOk(cc)) continue;
          final x0 = X(cc);
          if (x0 + s.w(cc) < clip.left || x0 > clip.right) continue;
          final m = s.mergeAt(cc, rr);
          if (m != null && (m.c1 != cc || m.r1 != rr)) continue;
          var rect = Rect.fromLTWH(x0, y0, s.w(cc), s.h(rr));
          if (m != null) {
            rect = Rect.fromLTRB(x0, y0, X(math.min(m.c2, maxC - 1)) + s.w(m.c2), Y(math.min(m.r2, maxR - 1)) + s.h(m.r2));
          }
          _cell(canvas, cc, rr, rect, txt, m != null, bg);
        }
      }
      canvas.restore();
    }

    final body = Rect.fromLTRB(hw + fw, hh + fh, w, h);
    region(body, (c) => c >= s.freezeC, (r) => r >= s.freezeR);
    if (s.freezeR > 0) region(Rect.fromLTRB(hw + fw, hh, w, hh + fh), (c) => c >= s.freezeC, (r) => r < s.freezeR);
    if (s.freezeC > 0) region(Rect.fromLTRB(hw, hh + fh, hw + fw, h), (c) => c < s.freezeC, (r) => r >= s.freezeR);
    if (s.freezeR > 0 && s.freezeC > 0) region(Rect.fromLTRB(hw, hh, hw + fw, hh + fh), (c) => c < s.freezeC, (r) => r < s.freezeR);
    if (s.freezeR > 0 || s.freezeC > 0) {
      final fp = Paint()
        ..color = const Color(0xFF1D6F42)
        ..strokeWidth = 2 / z;
      if (s.freezeR > 0) canvas.drawLine(Offset(hw, hh + fh), Offset(w, hh + fh), fp);
      if (s.freezeC > 0) canvas.drawLine(Offset(hw + fw, hh), Offset(hw + fw, h), fp);
    }

    // riferimenti della formula in modifica
    for (var i = 0; i < refs.length; i++) {
      final rf = refs[i];
      if (rf.$1 != null && rf.$1!.toLowerCase() != s.name.toLowerCase()) continue;
      if (rf.$2 >= maxC || rf.$3 >= maxR) continue;
      final col = Color(_refColors[i % _refColors.length]);
      final rect = Rect.fromLTRB(X(rf.$2), Y(rf.$3), X(math.min(rf.$4, maxC - 1)) + s.w(rf.$4), Y(math.min(rf.$5, maxR - 1)) + s.h(rf.$5));
      canvas.drawRect(rect, Paint()..color = col.withOpacity(0.10));
      canvas.drawRect(rect, Paint()
        ..color = col
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2 / z);
    }

    // selezione
    if (sel.c1 < maxC && sel.r1 < maxR) {
      final selC = const Color(0xFF1D6F42);
      final r2 = math.min(sel.r2, maxR - 1), c2 = math.min(sel.c2, maxC - 1);
      final rect = Rect.fromLTRB(X(sel.c1), Y(sel.r1), X(c2) + s.w(c2), Y(r2) + s.h(r2));
      if (!sel.single) canvas.drawRect(rect, Paint()..color = selC.withOpacity(0.10));
      canvas.drawRect(rect, Paint()
        ..color = selC
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2 / z);
      canvas.drawRect(Rect.fromCenter(center: rect.bottomRight, width: 9 / z + 3, height: 9 / z + 3), Paint()..color = selC);
      canvas.drawRect(Rect.fromCenter(center: rect.bottomRight, width: 9 / z + 3, height: 9 / z + 3), Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2 / z);
      final f = fill;
      if (f != null) {
        final fr = Rect.fromLTRB(X(f.c1), Y(f.r1), X(math.min(f.c2, maxC - 1)) + s.w(f.c2), Y(math.min(f.r2, maxR - 1)) + s.h(f.r2));
        _dashed(canvas, fr, selC);
      }
    }

    // intestazioni
    final hp = Paint()..color = headBg;
    canvas.drawRect(Rect.fromLTWH(0, 0, w, hh), hp);
    canvas.drawRect(Rect.fromLTWH(0, 0, hw, h), hp);
    final lp = Paint()
      ..color = gridC
      ..strokeWidth = 1 / z;
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(hw, 0, w, hh));
    for (var cc = 0; cc < maxC; cc++) {
      final x0 = X(cc);
      if (cc >= s.freezeC && x0 < hw + fw - 1) continue;
      final inSel = cc >= sel.c1 && cc <= sel.c2;
      if (inSel) canvas.drawRect(Rect.fromLTWH(x0, 0, s.w(cc), hh), Paint()..color = const Color(0xFF1D6F42).withOpacity(0.18));
      _text(canvas, colName(cc), Rect.fromLTWH(x0, 0, s.w(cc), hh), 11, inSel ? const Color(0xFF1D6F42) : txt.withOpacity(0.7), 'c', bold: inSel);
      canvas.drawLine(Offset(x0 + s.w(cc), 0), Offset(x0 + s.w(cc), hh), lp);
    }
    canvas.restore();
    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, hh, hw, h));
    for (var rr = 0; rr < maxR; rr++) {
      if (s.h(rr) == 0) continue;
      final y0 = Y(rr);
      if (rr >= s.freezeR && y0 < hh + fh - 1) continue;
      final inSel = rr >= sel.r1 && rr <= sel.r2;
      if (inSel) canvas.drawRect(Rect.fromLTWH(0, y0, hw, s.h(rr)), Paint()..color = const Color(0xFF1D6F42).withOpacity(0.18));
      _text(canvas, '${rr + 1}', Rect.fromLTWH(0, y0, hw, s.h(rr)), 11, inSel ? const Color(0xFF1D6F42) : txt.withOpacity(0.7), 'c', bold: inSel);
      canvas.drawLine(Offset(0, y0 + s.h(rr)), Offset(hw, y0 + s.h(rr)), lp);
    }
    canvas.restore();
    canvas.drawLine(Offset(0, hh), Offset(w, hh), lp);
    canvas.drawLine(Offset(hw, 0), Offset(hw, h), lp);
    canvas.restore();
  }

  double _sum(int n, double Function(int) f) {
    var t = 0.0;
    for (var i = 0; i < n; i++) {
      t += f(i);
    }
    return t;
  }

  void _dashed(Canvas canvas, Rect r, Color c) {
    final p = Paint()
      ..color = c
      ..strokeWidth = 1.6 / z;
    const d = 5.0;
    for (var x = r.left; x < r.right; x += d * 2) {
      canvas.drawLine(Offset(x, r.top), Offset(math.min(x + d, r.right), r.top), p);
      canvas.drawLine(Offset(x, r.bottom), Offset(math.min(x + d, r.right), r.bottom), p);
    }
    for (var y = r.top; y < r.bottom; y += d * 2) {
      canvas.drawLine(Offset(r.left, y), Offset(r.left, math.min(y + d, r.bottom)), p);
      canvas.drawLine(Offset(r.right, y), Offset(r.right, math.min(y + d, r.bottom)), p);
    }
  }

  void _cell(Canvas canvas, int c, int r, Rect rect, Color txt, bool merged, Color bg) {
    final cell = s.at(c, r);
    final t = s.tableAt(c, r);
    int? fillC = cell?.style.fill;
    var bold = cell?.style.bold ?? false;
    var color = cell?.style.color != null ? Color(cell!.style.color!) : txt;
    if (t != null) {
      final rg = CellRange.parse(t.ref)!;
      final base = Color(_tableColors[t.style % _tableColors.length]);
      if (r == rg.r1) {
        fillC ??= base.value;
        bold = true;
        if (cell?.style.color == null) color = Colors.white;
      } else if ((r - rg.r1).isEven) {
        fillC ??= Color.alphaBlend(base.withOpacity(dark ? 0.18 : 0.08), bg).value;
      }
    }
    fillC = wb.ruleFill(s, c, r) ?? fillC;
    if (fillC != null) {
      canvas.drawRect(rect, Paint()..color = Color(fillC));
    } else if (merged) {
      canvas.drawRect(rect.deflate(0.5), Paint()..color = bg);
    }
    if (cell != null && cell.style.border.isNotEmpty) {
      final bp = Paint()
        ..color = dark ? Colors.white70 : Colors.black87
        ..strokeWidth = 1.2 / z;
      if (cell.style.border == 'all') {
        canvas.drawRect(rect, bp..style = PaintingStyle.stroke);
      } else {
        canvas.drawLine(rect.bottomLeft, rect.bottomRight, bp);
      }
    }
    if (t != null && r == CellRange.parse(t.ref)!.r1) {
      // freccia del filtro
      final filtered = t.filters.containsKey(c);
      final a = Offset(rect.right - 14, rect.center.dy - 2);
      final path = Path()
        ..moveTo(a.dx - 4, a.dy)
        ..lineTo(a.dx + 4, a.dy)
        ..lineTo(a.dx, a.dy + 5)
        ..close();
      canvas.drawPath(path, Paint()..color = filtered ? Colors.amberAccent : Colors.white70);
    }
    if (cell == null) return;
    if (cell.note.isNotEmpty) {
      final p = Path()
        ..moveTo(rect.right - 8, rect.top)
        ..lineTo(rect.right, rect.top)
        ..lineTo(rect.right, rect.top + 8)
        ..close();
      canvas.drawPath(p, Paint()..color = const Color(0xFFE0473D));
    }
    if (cell.raw.isEmpty) return;
    final display = showFormulas && cell.raw.startsWith('=') ? cell.raw : wb.display(s, c, r);
    final v = wb.value(s.name, c, r);
    var align = cell.style.align;
    if (align.isEmpty) align = (v is num && !showFormulas) ? 'r' : (v is bool || v is FErr ? 'c' : 'l');
    if (v is FErr) color = const Color(0xFFC62828);
    final inner = Rect.fromLTRB(rect.left + 4, rect.top + 1, rect.right - (t != null && r == CellRange.parse(t.ref)!.r1 ? 20 : 4), rect.bottom - 1);
    _text(canvas, display, inner, cell.style.size, color, align,
        bold: bold, italic: cell.style.italic, underline: cell.style.underline, strike: cell.style.strike, wrap: cell.style.wrap);
  }

  void _text(Canvas canvas, String t, Rect r, double size, Color color, String align,
      {bool bold = false, bool italic = false, bool underline = false, bool strike = false, bool wrap = false}) {
    if (t.isEmpty) return;
    final tp = TextPainter(
      text: TextSpan(
        text: t,
        style: TextStyle(
          fontSize: size * 1.12,
          color: color,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
          fontStyle: italic ? FontStyle.italic : FontStyle.normal,
          decoration: TextDecoration.combine([
            if (underline) TextDecoration.underline,
            if (strike) TextDecoration.lineThrough,
          ]),
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: wrap ? 6 : 1,
      ellipsis: wrap ? '…' : null,
    )..layout(maxWidth: wrap ? math.max(1, r.width) : double.infinity);
    canvas.save();
    canvas.clipRect(r);
    final dx = switch (align) {
      'c' => r.left + (r.width - tp.width) / 2,
      'r' => r.right - tp.width,
      _ => r.left,
    };
    tp.paint(canvas, Offset(dx, r.top + (r.height - tp.height) / 2));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) => true;
}

// -----------------------------------------------------------------------------
// Grafici

class ChartView extends StatelessWidget {
  const ChartView({super.key, required this.wb, required this.s, required this.def});
  final Workbook wb;
  final SheetData s;
  final ChartDef def;

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _ChartPainter(wb, s, def, Theme.of(context).brightness == Brightness.dark),
        size: Size.infinite,
      );
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.wb, this.s, this.def, this.dark);
  final Workbook wb;
  final SheetData s;
  final ChartDef def;
  final bool dark;
  static const _pal = [0xFF1D6F42, 0xFF2B579A, 0xFFC43E1C, 0xFFE3A21A, 0xFF7A4BA0, 0xFF16A3A3, 0xFF8C564B];

  @override
  void paint(Canvas canvas, Size size) {
    final rg = CellRange.parse(def.ref);
    if (rg == null) return;
    final txt = dark ? Colors.white70 : Colors.black87;
    // prima colonna = etichette; prima riga = nomi delle serie se è testo
    final headerRow = wb.value(s.name, rg.c1 + (rg.width > 1 ? 1 : 0), rg.r1) is! num;
    final labelCol = rg.width > 1 && wb.value(s.name, rg.c1, rg.r1 + (headerRow ? 1 : 0)) is! num;
    final r0 = headerRow ? rg.r1 + 1 : rg.r1;
    final c0 = labelCol ? rg.c1 + 1 : rg.c1;
    final labels = [for (var r = r0; r <= rg.r2; r++) labelCol ? wb.display(s, rg.c1, r) : '${r - r0 + 1}'];
    final series = <(String, List<double>)>[
      for (var c = c0; c <= rg.c2; c++)
        (
          headerRow ? wb.display(s, c, rg.r1) : colName(c),
          [
            for (var r = r0; r <= rg.r2; r++)
              () {
                final v = wb.value(s.name, c, r);
                return v is num ? v.toDouble() : 0.0;
              }()
          ]
        )
    ];
    if (series.isEmpty || labels.isEmpty) return;
    void text(String t, Offset o, {double size = 10, bool center = false, Color? color}) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: TextStyle(fontSize: size, color: color ?? txt)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…')
        ..layout(maxWidth: 90);
      tp.paint(canvas, center ? o - Offset(tp.width / 2, 0) : o);
    }

    if (def.type == 'pie') {
      final vals = series.first.$2;
      final tot = vals.fold<double>(0, (a, b) => a + b.abs());
      if (tot == 0) return;
      final radius = math.min(size.width * 0.32, size.height / 2 - 10);
      final center = Offset(radius + 12, size.height / 2);
      var a = -math.pi / 2;
      for (var i = 0; i < vals.length; i++) {
        final sweep = vals[i].abs() / tot * math.pi * 2;
        canvas.drawArc(Rect.fromCircle(center: center, radius: radius), a, sweep, true, Paint()..color = Color(_pal[i % _pal.length]));
        a += sweep;
      }
      for (var i = 0; i < math.min(vals.length, 12); i++) {
        final y = 12.0 + i * 18;
        canvas.drawRect(Rect.fromLTWH(center.dx + radius + 24, y + 2, 10, 10), Paint()..color = Color(_pal[i % _pal.length]));
        text('${labels[i]} · ${(vals[i].abs() / tot * 100).toStringAsFixed(1)}%', Offset(center.dx + radius + 40, y));
      }
      return;
    }
    final all = series.expand((s) => s.$2).toList();
    var maxV = all.reduce(math.max), minV = math.min(0.0, all.reduce(math.min));
    if (maxV == minV) maxV = minV + 1;
    const left = 44.0, bottom = 34.0, top = 18.0;
    final pw = size.width - left - 10, ph = size.height - bottom - top;
    double yOf(double v) => top + ph - (v - minV) / (maxV - minV) * ph;
    final axis = Paint()
      ..color = txt.withOpacity(0.3)
      ..strokeWidth = 1;
    for (var k = 0; k <= 4; k++) {
      final v = minV + (maxV - minV) * k / 4;
      final y = yOf(v);
      canvas.drawLine(Offset(left, y), Offset(left + pw, y), axis);
      text(fmtNum(double.parse(v.toStringAsPrecision(3))), Offset(2, y - 7), size: 9);
    }
    final n = labels.length;
    final slot = pw / n;
    for (var i = 0; i < n; i++) {
      if (n <= 12 || i % (n ~/ 12 + 1) == 0) text(labels[i], Offset(left + slot * (i + 0.5), top + ph + 6), size: 9, center: true);
    }
    for (var si = 0; si < series.length; si++) {
      final col = Color(_pal[si % _pal.length]);
      final vals = series[si].$2;
      if (def.type == 'line') {
        final path = Path();
        for (var i = 0; i < n; i++) {
          final p = Offset(left + slot * (i + 0.5), yOf(vals[i]));
          i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
          canvas.drawCircle(p, 3, Paint()..color = col);
        }
        canvas.drawPath(path, Paint()
          ..color = col
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4);
      } else {
        final bw = slot * 0.75 / series.length;
        for (var i = 0; i < n; i++) {
          final x = left + slot * i + slot * 0.125 + bw * si;
          final y0 = yOf(0), y1 = yOf(vals[i]);
          canvas.drawRRect(
              RRect.fromRectAndCorners(Rect.fromLTRB(x, math.min(y0, y1), x + bw - 1, math.max(y0, y1)),
                  topLeft: const Radius.circular(3), topRight: const Radius.circular(3)),
              Paint()..color = col);
        }
      }
    }
    if (series.length > 1) {
      for (var si = 0; si < series.length; si++) {
        final x = left + si * 100.0;
        canvas.drawRect(Rect.fromLTWH(x, 2, 10, 10), Paint()..color = Color(_pal[si % _pal.length]));
        text(series[si].$1, Offset(x + 14, 0));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

Future<ChartDef?> showChartDialog(BuildContext context, Workbook wb, SheetData s, CellRange rg) {
  var type = 'bar';
  final title = TextEditingController();
  final key = GlobalKey();
  return showDialog<ChartDef>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Grafico'),
        content: SizedBox(
          width: 560,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'bar', icon: Icon(Icons.bar_chart), label: Text('Barre')),
                ButtonSegment(value: 'line', icon: Icon(Icons.show_chart), label: Text('Linee')),
                ButtonSegment(value: 'pie', icon: Icon(Icons.pie_chart_outline), label: Text('Torta')),
              ],
              selected: {type},
              onSelectionChanged: (v) => setS(() => type = v.first),
            ),
            const SizedBox(height: 10),
            TextField(controller: title, decoration: const InputDecoration(labelText: 'Titolo (facoltativo)')),
            const SizedBox(height: 10),
            Text('Dati: ${rg.toString()} · prima colonna = etichette, prima riga = nomi delle serie',
                style: Theme.of(ctx).textTheme.bodySmall),
            const SizedBox(height: 8),
            RepaintBoundary(
              key: key,
              child: Container(
                color: Theme.of(ctx).colorScheme.surface,
                height: 260,
                child: ChartView(wb: wb, s: s, def: ChartDef(type, rg.toString(), title.text)),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              final boundary = key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
              if (boundary == null) return;
              final img = await boundary.toImage(pixelRatio: 3);
              final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
              final f = File('${(await getTemporaryDirectory()).path}/grafico.png');
              await f.writeAsBytes(bytes!.buffer.asUint8List());
              await Share.shareXFiles([xFile(f.path)]);
            },
            child: const Text('Condividi immagine'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ChartDef(type, rg.toString(), title.text)), child: const Text('Salva nel foglio')),
        ],
      ),
    ),
  );
}

// -----------------------------------------------------------------------------
// Finestra delle funzioni

Future<String?> showFunctionPicker(BuildContext context) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => const _FunctionPicker(),
  );
}

class _FunctionPicker extends StatefulWidget {
  const _FunctionPicker();
  @override
  State<_FunctionPicker> createState() => _FunctionPickerState();
}

class _FunctionPickerState extends State<_FunctionPicker> {
  String _q = '';
  String? _cat;
  static final List<String> _recent = [];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final q = _q.toLowerCase();
    final list = functionCatalog.where((f) {
      if (_cat == 'Recenti') return _recent.contains(f.name);
      if (_cat != null && f.cat != _cat) return false;
      if (q.isEmpty) return true;
      return f.it.toLowerCase().contains(q) || f.name.toLowerCase().contains(q) || f.desc.toLowerCase().contains(q);
    }).toList();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.85,
      maxChildSize: 0.95,
      builder: (ctx, sc) => Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: Row(children: [
            Text('Funzioni', style: Theme.of(context).textTheme.titleLarge),
            const Spacer(),
            Text('${functionCatalog.length} disponibili', style: TextStyle(color: cs.onSurfaceVariant)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            autofocus: false,
            decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Cerca (es. somma, media, data, cerca)', isDense: true, border: OutlineInputBorder()),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            children: [
              for (final c in [null, if (_recent.isNotEmpty) 'Recenti', ...functionCategories])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(label: Text(c ?? 'Tutte'), selected: _cat == c, onSelected: (_) => setState(() => _cat = c)),
                ),
            ],
          ),
        ),
        Expanded(
          child: GridView.builder(
            controller: sc,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 360, mainAxisExtent: 98, crossAxisSpacing: 8, mainAxisSpacing: 8),
            itemCount: list.length,
            itemBuilder: (_, i) {
              final f = list[i];
              return Material(
                color: cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () {
                    _recent.remove(f.name);
                    _recent.insert(0, f.name);
                    if (_recent.length > 12) _recent.removeLast();
                    Navigator.pop(context, f.it);
                  },
                  child: Stack(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 36, 8),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(f.it, style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.3)),
                        const SizedBox(height: 3),
                        Text(f.desc, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
                        const Spacer(),
                        Text(f.cat, style: TextStyle(fontSize: 11, color: const Color(0xFF1D6F42).withOpacity(0.9))),
                      ]),
                    ),
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: IconButton(
                        tooltip: 'A cosa serve',
                        iconSize: 20,
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Icons.info_outline, color: cs.primary),
                        onPressed: () => _info(f),
                      ),
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
      ]),
    );
  }

  void _info(FnSpec f) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(f.it),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(f.desc),
          const SizedBox(height: 12),
          const Text('Come si scrive', style: TextStyle(fontWeight: FontWeight.w700)),
          SelectableText(f.syntax, style: const TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 10),
          const Text('Esempio', style: TextStyle(fontWeight: FontWeight.w700)),
          SelectableText(f.example, style: const TextStyle(fontFamily: 'monospace')),
          const SizedBox(height: 10),
          Text('Nome in inglese (nei file Excel): ${f.name}', style: Theme.of(ctx).textTheme.bodySmall),
          Text('Separa gli argomenti con ; oppure ,', style: Theme.of(ctx).textTheme.bodySmall),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pop(context, f.it);
            },
            child: const Text('Inserisci'),
          ),
        ],
      ),
    );
  }
}

/// Finestra dei collegamenti tra fogli, nello stesso stile delle funzioni.
Future<int?> showLinkPicker(BuildContext context, List<String> sheets, int current) {
  return showModalBottomSheet<int>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) {
      final cs = Theme.of(ctx).colorScheme;
      void info() => showDialog<void>(
            context: ctx,
            builder: (c2) => AlertDialog(
              title: const Text('Collegamenti tra fogli'),
              content: const Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Una formula può usare le celle di un altro foglio scrivendo il nome del foglio, un punto esclamativo e la cella.'),
                SizedBox(height: 12),
                Text('Esempi', style: TextStyle(fontWeight: FontWeight.w700)),
                SelectableText('=Spese!B4\n=SOMMA(Spese!C2:C30)\n=CERCA.VERT(A2; Farmaci!A:C; 3; FALSO)', style: TextStyle(fontFamily: 'monospace')),
                SizedBox(height: 12),
                Text('Se cambi i dati nell\'altro foglio, il risultato si aggiorna da solo. Se rinomini il foglio, i collegamenti seguono il nuovo nome.'),
              ]),
              actions: [TextButton(onPressed: () => Navigator.pop(c2), child: const Text('Ho capito'))],
            ),
          );
      return DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (ctx, sc) => ListView(
          controller: sc,
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
            Row(children: [
              Text('Collega un altro foglio', style: Theme.of(ctx).textTheme.titleLarge),
              const Spacer(),
              IconButton(icon: Icon(Icons.info_outline, color: cs.primary), onPressed: info),
            ]),
            Text('Scegli il foglio, poi seleziona la cella o l\'intervallo da usare nella formula.', style: TextStyle(color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: MediaQuery.of(ctx).size.width > 700 ? 3 : 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: 2.6,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: [
                for (var i = 0; i < sheets.length; i++)
                  if (i != current)
                    Material(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => Navigator.pop(ctx, i),
                        child: Stack(children: [
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Row(children: [
                              const Icon(Icons.grid_on, color: Color(0xFF1D6F42)),
                              const SizedBox(width: 10),
                              Expanded(child: Text(sheets[i], style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis)),
                            ]),
                          ),
                          Positioned(right: 2, bottom: 2, child: IconButton(iconSize: 18, visualDensity: VisualDensity.compact, icon: Icon(Icons.info_outline, color: cs.primary), onPressed: info)),
                        ]),
                      ),
                    ),
              ],
            ),
            if (sheets.length < 2)
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('Hai un solo foglio: aggiungine un altro con il + in basso a sinistra.'),
              ),
          ],
        ),
      );
    },
  );
}

// -----------------------------------------------------------------------------
// Altre finestre

Future<(String, int)?> showTableDialog(BuildContext context, String ref) {
  final c = TextEditingController(text: ref);
  var style = 0;
  return showDialog<(String, int)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Crea tabella'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(controller: c, decoration: const InputDecoration(labelText: 'Intervallo (la prima riga è l\'intestazione)')),
          const SizedBox(height: 14),
          const Text('Stile'),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            for (var i = 0; i < _GridPainter._tableColors.length; i++)
              GestureDetector(
                onTap: () => setS(() => style = i),
                child: Container(
                  width: 44,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Color(_GridPainter._tableColors[i]),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: style == i ? Colors.amber : Colors.transparent, width: 3),
                  ),
                ),
              ),
          ]),
          const SizedBox(height: 10),
          const Text('Righe alternate, intestazione in evidenza, filtri e ordinamento per colonna.', style: TextStyle(fontSize: 12.5)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, (c.text.trim().toUpperCase(), style)), child: const Text('Crea')),
        ],
      ),
    ),
  );
}

Future<(bool?, Set<String>)?> showFilterDialog(BuildContext context, String title, List<String> values, Set<String> current) {
  final sel = {...current};
  var q = '';
  return showDialog<(bool?, Set<String>)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) {
        final shown = values.where((v) => v.toLowerCase().contains(q.toLowerCase())).toList();
        return AlertDialog(
          title: Text('Filtra «$title»'),
          content: SizedBox(
            width: 380,
            height: 420,
            child: Column(children: [
              Row(children: [
                Expanded(child: OutlinedButton.icon(onPressed: () => Navigator.pop(ctx, (true, sel)), icon: const Icon(Icons.arrow_upward), label: const Text('A→Z'))),
                const SizedBox(width: 8),
                Expanded(child: OutlinedButton.icon(onPressed: () => Navigator.pop(ctx, (false, sel)), icon: const Icon(Icons.arrow_downward), label: const Text('Z→A'))),
              ]),
              const SizedBox(height: 8),
              TextField(decoration: const InputDecoration(prefixIcon: Icon(Icons.search), isDense: true, hintText: 'Cerca'), onChanged: (v) => setS(() => q = v)),
              CheckboxListTile(
                dense: true,
                title: const Text('Seleziona tutto'),
                value: sel.length == values.length,
                onChanged: (v) => setS(() => v == true ? sel.addAll(values) : sel.clear()),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(children: [
                  for (final v in shown)
                    CheckboxListTile(
                      dense: true,
                      title: Text(v.isEmpty ? '(vuote)' : v),
                      value: sel.contains(v),
                      onChanged: (x) => setS(() => x == true ? sel.add(v) : sel.remove(v)),
                    ),
                ]),
              ),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
            FilledButton(onPressed: () => Navigator.pop(ctx, (null, sel)), child: const Text('Applica')),
          ],
        );
      },
    ),
  );
}

Future<(String, String, bool)?> showFindDialog(BuildContext context) {
  final f = TextEditingController(), r = TextEditingController();
  return showDialog<(String, String, bool)>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Trova e sostituisci'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: f, autofocus: true, decoration: const InputDecoration(labelText: 'Trova')),
        TextField(controller: r, decoration: const InputDecoration(labelText: 'Sostituisci con')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
        TextButton(onPressed: () => Navigator.pop(ctx, (f.text, r.text, true)), child: const Text('Sostituisci tutto')),
        FilledButton(onPressed: () => Navigator.pop(ctx, (f.text, r.text, false)), child: const Text('Trova')),
      ],
    ),
  );
}

Future<CondRule?> showCondDialog(BuildContext context, String ref) {
  var op = '>';
  final a = TextEditingController(), b = TextEditingController(), rc = TextEditingController(text: ref);
  var color = 0xFFF8D7DA;
  const ops = {
    '>': 'Maggiore di',
    '<': 'Minore di',
    'between': 'Tra',
    '=': 'Uguale a',
    'contains': 'Il testo contiene',
    'neg': 'Numeri negativi',
    'dup': 'Valori duplicati',
    'top': 'I primi N valori',
    'empty': 'Celle vuote',
  };
  const colors = [0xFFF8D7DA, 0xFFFFF3CD, 0xFFD4EDDA, 0xFFD1ECF1, 0xFFE2D9F3, 0xFFFFD8B1];
  return showDialog<CondRule>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Formattazione condizionale'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: rc, decoration: const InputDecoration(labelText: 'Celle')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: op,
              decoration: const InputDecoration(labelText: 'Colora quando'),
              items: [for (final e in ops.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => setS(() => op = v!),
            ),
            if (!['neg', 'dup', 'empty'].contains(op))
              TextField(controller: a, decoration: InputDecoration(labelText: op == 'top' ? 'N' : 'Valore')),
            if (op == 'between') TextField(controller: b, decoration: const InputDecoration(labelText: 'e')),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              for (final c in colors)
                GestureDetector(
                  onTap: () => setS(() => color = c),
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(color: Color(c), shape: BoxShape.circle, border: Border.all(color: color == c ? Colors.black54 : Colors.black12, width: color == c ? 3 : 1)),
                  ),
                ),
            ]),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, CondRule(rc.text.trim().toUpperCase(), op, a.text, b.text, color)), child: const Text('Applica')),
        ],
      ),
    ),
  );
}

Future<(int, int, String)?> showPivotDialog(BuildContext context, List<String> headers) {
  var g = 0, v = headers.length > 1 ? 1 : 0;
  var op = 'SUM';
  return showDialog<(int, int, String)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Tabella di riepilogo'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          DropdownButtonFormField<int>(
            value: g,
            decoration: const InputDecoration(labelText: 'Raggruppa per'),
            items: [for (var i = 0; i < headers.length; i++) DropdownMenuItem(value: i, child: Text(headers[i].isEmpty ? colName(i) : headers[i]))],
            onChanged: (x) => setS(() => g = x!),
          ),
          DropdownButtonFormField<String>(
            value: op,
            decoration: const InputDecoration(labelText: 'Calcola'),
            items: const [
              DropdownMenuItem(value: 'SUM', child: Text('Somma')),
              DropdownMenuItem(value: 'COUNT', child: Text('Conteggio')),
              DropdownMenuItem(value: 'AVERAGE', child: Text('Media')),
              DropdownMenuItem(value: 'MAX', child: Text('Massimo')),
              DropdownMenuItem(value: 'MIN', child: Text('Minimo')),
            ],
            onChanged: (x) => setS(() => op = x!),
          ),
          DropdownButtonFormField<int>(
            value: v,
            decoration: const InputDecoration(labelText: 'Di'),
            items: [for (var i = 0; i < headers.length; i++) DropdownMenuItem(value: i, child: Text(headers[i].isEmpty ? colName(i) : headers[i]))],
            onChanged: (x) => setS(() => v = x!),
          ),
          const SizedBox(height: 10),
          const Text('Il riepilogo va in un foglio nuovo e resta collegato ai dati.', style: TextStyle(fontSize: 12.5)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, (g, v, op)), child: const Text('Crea')),
        ],
      ),
    ),
  );
}

/// Riquadro per scrivere a mano: restituisce il testo riconosciuto.
Future<String?> showHandwritingPad(BuildContext context) {
  final strokes = <Stroke>[];
  List<double> cur = [];
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: const Text('Scrivi a mano'),
        content: SizedBox(
          width: 520,
          height: 200,
          child: Container(
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10), border: Border.all(color: Colors.black12)),
            child: Listener(
              onPointerDown: (e) => setS(() => cur = [e.localPosition.dx, e.localPosition.dy, 0.5, 0, 0]),
              onPointerMove: (e) => setS(() => cur.addAll([e.localPosition.dx, e.localPosition.dy, 0.5, 0, (e.timeStamp.inMilliseconds).toDouble()])),
              onPointerUp: (e) => setS(() {
                strokes.add(Stroke(id: newId(), type: PenType.ballpoint, color: 0xFF111111, width: 2.4, opacity: 1, pts: cur));
                cur = [];
              }),
              child: CustomPaint(painter: _PadPainter(strokes, cur), size: Size.infinite),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => setS(strokes.clear), child: const Text('Cancella')),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annulla')),
          FilledButton(
            onPressed: () async {
              if (strokes.isEmpty) return;
              String text = '';
              if (kIsWeb) {
                text = await WebInk.handwriting(strokes);
              } else {
                final r = await SearchIndex.recognizer();
                if (r != null) {
                  text = await SearchIndex.handwriting(strokes, r);
                  r.close();
                }
              }
              if (ctx.mounted) Navigator.pop(ctx, text.trim());
            },
            child: const Text('Inserisci'),
          ),
        ],
      ),
    ),
  );
}

class _PadPainter extends CustomPainter {
  _PadPainter(this.strokes, this.cur);
  final List<Stroke> strokes;
  final List<double> cur;
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.black
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    void draw(List<double> pts) {
      final path = Path();
      for (var i = 0; i + 1 < pts.length; i += 5) {
        i == 0 ? path.moveTo(pts[i], pts[i + 1]) : path.lineTo(pts[i], pts[i + 1]);
      }
      canvas.drawPath(path, p);
    }

    for (final s in strokes) {
      draw(s.pts);
    }
    draw(cur);
    canvas.drawLine(Offset(12, size.height * 0.72), Offset(size.width - 12, size.height * 0.72), Paint()..color = Colors.black12);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}
