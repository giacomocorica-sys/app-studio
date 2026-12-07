// Aggiunge al file .xlsx ciò che la libreria "excel" non scrive:
// grafici, formattazione condizionale ed elenchi a discesa.

import 'dart:convert';

import 'package:archive/archive.dart';

import 'formulas.dart';
import 'sheet_model.dart';

String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');
String _hex(int c) => (c & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();
String _q(String sheet) => "'${sheet.replaceAll("'", "''")}'";

List<int> addXlsxExtras(List<int> bytes, Workbook wb) {
  try {
    final arc = ZipDecoder().decodeBytes(bytes);
    final files = <String, List<int>>{};
    for (final f in arc.files) {
      if (f.isFile) files[f.name] = f.content as List<int>;
    }
    String? text(String n) => files[n] == null ? null : utf8.decode(files[n]!, allowMalformed: true);
    void put(String n, String t) => files[n] = utf8.encode(t);

    // nome del foglio → file xml
    final wbXml = text('xl/workbook.xml') ?? '';
    final rels = text('xl/_rels/workbook.xml.rels') ?? '';
    final target = <String, String>{};
    for (final m in RegExp(r'<sheet\b[^>]*?name="([^"]*)"[^>]*?r:id="([^"]*)"').allMatches(wbXml)) {
      final name = m.group(1)!.replaceAll('&amp;', '&').replaceAll('&quot;', '"').replaceAll('&lt;', '<').replaceAll('&gt;', '>');
      final rel = RegExp('<Relationship\\b[^>]*?Id="${RegExp.escape(m.group(2)!)}"[^>]*?Target="([^"]*)"').firstMatch(rels) ??
          RegExp('<Relationship\\b[^>]*?Target="([^"]*)"[^>]*?Id="${RegExp.escape(m.group(2)!)}"').firstMatch(rels);
      if (rel == null) continue;
      var t = rel.group(1)!;
      t = t.startsWith('/') ? t.substring(1) : 'xl/$t';
      target[name] = t;
    }

    final dxfs = <String>[];
    final ct = StringBuffer();
    var chartN = 0, drawingN = 0;

    for (final s in wb.sheets) {
      final path = target[s.name];
      if (path == null) continue;
      var xml = text(path);
      if (xml == null) continue;

      // --- formattazione condizionale
      final cf = StringBuffer();
      var prio = 1;
      for (final r in s.rules) {
        final rg = CellRange.parse(r.ref);
        if (rg == null) continue;
        final dxf = dxfs.length;
        dxfs.add('<dxf><fill><patternFill patternType="solid"><fgColor rgb="FF${_hex(r.color)}"/><bgColor rgb="FF${_hex(r.color)}"/></patternFill></fill></dxf>');
        final tl = cellName(rg.c1, rg.r1);
        String val(String v) => double.tryParse(v.replaceAll(',', '.')) != null ? v.replaceAll(',', '.') : '"${_esc(v.replaceAll('"', '""'))}"';
        final rule = switch (r.op) {
          '>' => '<cfRule type="cellIs" dxfId="$dxf" priority="$prio" operator="greaterThan"><formula>${val(r.a)}</formula></cfRule>',
          '<' => '<cfRule type="cellIs" dxfId="$dxf" priority="$prio" operator="lessThan"><formula>${val(r.a)}</formula></cfRule>',
          '=' => '<cfRule type="cellIs" dxfId="$dxf" priority="$prio" operator="equal"><formula>${val(r.a)}</formula></cfRule>',
          'between' => '<cfRule type="cellIs" dxfId="$dxf" priority="$prio" operator="between"><formula>${val(r.a)}</formula><formula>${val(r.b)}</formula></cfRule>',
          'contains' =>
            '<cfRule type="containsText" dxfId="$dxf" priority="$prio" operator="containsText" text="${_esc(r.a)}"><formula>NOT(ISERROR(SEARCH("${_esc(r.a.replaceAll('"', '""'))}",$tl)))</formula></cfRule>',
          'dup' => '<cfRule type="duplicateValues" dxfId="$dxf" priority="$prio"/>',
          'top10' => '<cfRule type="top10" dxfId="$dxf" priority="$prio" rank="10"/>',
          'neg' => '<cfRule type="cellIs" dxfId="$dxf" priority="$prio" operator="lessThan"><formula>0</formula></cfRule>',
          _ => '',
        };
        if (rule.isEmpty) continue;
        prio++;
        cf.write('<conditionalFormatting sqref="${r.ref}">$rule</conditionalFormatting>');
      }

      // --- elenchi a discesa
      final lists = <String, List<(int, int)>>{};
      s.cells.forEach((k, c) {
        if (c.list.isEmpty) return;
        final p = parseCell(k);
        if (p != null) (lists[c.list.join('\u0001')] ??= []).add(p);
      });
      final dv = StringBuffer();
      var dvCount = 0;
      lists.forEach((key, cells) {
        final opts = key.split('\u0001').map((o) => o.replaceAll(',', ' ').replaceAll('"', "'")).join(',');
        if (opts.length > 250) return;
        cells.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
        final refs = <String>[];
        var i = 0;
        while (i < cells.length) {
          var j = i;
          while (j + 1 < cells.length && cells[j + 1].$1 == cells[i].$1 && cells[j + 1].$2 == cells[j].$2 + 1) {
            j++;
          }
          refs.add(i == j ? cellName(cells[i].$1, cells[i].$2) : '${cellName(cells[i].$1, cells[i].$2)}:${cellName(cells[j].$1, cells[j].$2)}');
          i = j + 1;
        }
        dvCount++;
        dv.write('<dataValidation type="list" allowBlank="1" showInputMessage="1" showErrorMessage="1" sqref="${refs.join(' ')}"><formula1>"${_esc(opts)}"</formula1></dataValidation>');
      });

      if (cf.isNotEmpty || dv.isNotEmpty) {
        final block = '$cf${dv.isEmpty ? '' : '<dataValidations count="$dvCount">$dv</dataValidations>'}';
        xml = xml.replaceAll(RegExp(r'<conditionalFormatting\b.*?</conditionalFormatting>', dotAll: true), '');
        xml = xml.replaceAll(RegExp(r'<dataValidations\b.*?</dataValidations>', dotAll: true), '');
        final anchors = ['</mergeCells>', '</sheetData>', '<sheetData/>'];
        for (final a in anchors) {
          final i = xml!.indexOf(a);
          if (i >= 0) {
            xml = xml.replaceRange(i + a.length, i + a.length, block);
            break;
          }
        }
      }

      // --- grafici
      if (s.charts.isNotEmpty) {
        drawingN++;
        final anchors = StringBuffer();
        final drels = StringBuffer();
        var row = 1;
        for (var ci = 0; ci < s.charts.length; ci++) {
          final ch = s.charts[ci];
          final rg = CellRange.parse(ch.ref);
          if (rg == null) continue;
          chartN++;
          put('xl/charts/chart$chartN.xml', _chartXml(wb, s, ch, rg));
          ct.write('<Override PartName="/xl/charts/chart$chartN.xml" ContentType="application/vnd.openxmlformats-officedocument.drawingml.chart+xml"/>');
          final rid = 'rId${ci + 1}';
          drels.write('<Relationship Id="$rid" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/chart" Target="../charts/chart$chartN.xml"/>');
          final col = rg.c2 + 2;
          anchors.write('<xdr:twoCellAnchor><xdr:from><xdr:col>$col</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>$row</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>'
              '<xdr:to><xdr:col>${col + 8}</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>${row + 16}</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>'
              '<xdr:graphicFrame macro=""><xdr:nvGraphicFramePr><xdr:cNvPr id="${ci + 2}" name="Grafico ${ci + 1}"/><xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr>'
              '<xdr:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></xdr:xfrm><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/chart">'
              '<c:chart xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" r:id="$rid"/></a:graphicData></a:graphic></xdr:graphicFrame><xdr:clientData/></xdr:twoCellAnchor>');
          row += 18;
        }
        put('xl/drawings/drawing$drawingN.xml',
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">$anchors</xdr:wsDr>');
        put('xl/drawings/_rels/drawing$drawingN.xml.rels',
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">$drels</Relationships>');
        ct.write('<Override PartName="/xl/drawings/drawing$drawingN.xml" ContentType="application/vnd.openxmlformats-officedocument.drawing+xml"/>');
        // relazione dal foglio al disegno
        final i = path.lastIndexOf('/');
        final relPath = '${path.substring(0, i)}/_rels/${path.substring(i + 1)}.rels';
        var srels = text(relPath) ??
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"></Relationships>';
        const did = 'rIdFolioDrawing';
        srels = srels.replaceFirst('</Relationships>',
            '<Relationship Id="$did" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/drawing" Target="../drawings/drawing$drawingN.xml"/></Relationships>');
        put(relPath, srels);
        if (!xml!.contains('xmlns:r=')) {
          xml = xml.replaceFirst('<worksheet ', '<worksheet xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" ');
        }
        final tag = '<drawing r:id="$did"/>';
        final before = ['<legacyDrawing', '<tableParts', '<extLst', '</worksheet>'];
        for (final b in before) {
          final k = xml!.indexOf(b);
          if (k >= 0) {
            xml = xml.replaceRange(k, k, tag);
            break;
          }
        }
      }
      put(path, xml!);
    }

    // stili per la formattazione condizionale
    if (dxfs.isNotEmpty) {
      var st = text('xl/styles.xml');
      if (st != null) {
        st = st.replaceAll(RegExp(r'<dxfs\b[^>]*/>'), '').replaceAll(RegExp(r'<dxfs\b.*?</dxfs>', dotAll: true), '');
        final block = '<dxfs count="${dxfs.length}">${dxfs.join()}</dxfs>';
        final k = st.indexOf('</cellStyles>');
        if (k >= 0) {
          st = st.replaceRange(k + 13, k + 13, block);
        } else {
          final j = st.indexOf('<tableStyles');
          st = j >= 0 ? st.replaceRange(j, j, block) : st.replaceFirst('</styleSheet>', '$block</styleSheet>');
        }
        put('xl/styles.xml', st);
      }
    }
    if (ct.isNotEmpty) {
      final c = text('[Content_Types].xml');
      if (c != null) put('[Content_Types].xml', c.replaceFirst('</Types>', '$ct</Types>'));
    }

    final out = Archive();
    for (final e in files.entries) {
      out.addFile(ArchiveFile(e.key, e.value.length, e.value));
    }
    return ZipEncoder().encode(out) ?? bytes;
  } catch (_) {
    return bytes;
  }
}

String _chartXml(Workbook wb, SheetData s, ChartDef ch, CellRange rg) {
  final headerRow = wb.value(s.name, rg.c1 + (rg.width > 1 ? 1 : 0), rg.r1) is! num;
  final labelCol = rg.width > 1 && wb.value(s.name, rg.c1, rg.r1 + (headerRow ? 1 : 0)) is! num;
  final r0 = headerRow ? rg.r1 + 1 : rg.r1;
  final c0 = labelCol ? rg.c1 + 1 : rg.c1;
  final sh = _q(s.name);
  String abs(int c, int r) => '\$${colName(c)}\$${r + 1}';
  final ser = StringBuffer();
  final cols = ch.type == 'pie' ? [c0] : [for (var c = c0; c <= rg.c2; c++) c];
  const palette = [0x2B579A, 0xC43E1C, 0x1D6F42, 0xB08D57, 0x6B4FA0, 0x0F8B8D];
  for (var i = 0; i < cols.length; i++) {
    final c = cols[i];
    final n = r0 > rg.r2 ? 0 : rg.r2 - r0 + 1;
    final pts = StringBuffer();
    final cats = StringBuffer();
    for (var r = r0; r <= rg.r2; r++) {
      final v = wb.value(s.name, c, r);
      if (v is num) pts.write('<c:pt idx="${r - r0}"><c:v>$v</c:v></c:pt>');
      cats.write('<c:pt idx="${r - r0}"><c:v>${_esc(labelCol ? wb.display(s, rg.c1, r) : '${r - r0 + 1}')}</c:v></c:pt>');
    }
    final name = headerRow ? wb.display(s, c, rg.r1) : colName(c);
    final color = palette[i % palette.length];
    final fill = ch.type == 'line'
        ? '<c:spPr><a:ln w="28575"><a:solidFill><a:srgbClr val="${color.toRadixString(16).padLeft(6, '0').toUpperCase()}"/></a:solidFill></a:ln></c:spPr><c:marker><c:symbol val="circle"/></c:marker>'
        : ch.type == 'pie'
            ? ''
            : '<c:spPr><a:solidFill><a:srgbClr val="${color.toRadixString(16).padLeft(6, '0').toUpperCase()}"/></a:solidFill></c:spPr>';
    ser.write('<c:ser><c:idx val="$i"/><c:order val="$i"/>'
        '<c:tx>${headerRow ? '<c:strRef><c:f>$sh!${abs(c, rg.r1)}</c:f><c:strCache><c:ptCount val="1"/><c:pt idx="0"><c:v>${_esc(name)}</c:v></c:pt></c:strCache></c:strRef>' : '<c:v>${_esc(name)}</c:v>'}</c:tx>'
        '$fill'
        '${ch.type == 'pie' ? '<c:dLbls><c:showLegendKey val="0"/><c:showVal val="0"/><c:showCatName val="0"/><c:showSerName val="0"/><c:showPercent val="1"/><c:showBubbleSize val="0"/></c:dLbls>' : ''}'
        '<c:cat>${labelCol ? '<c:strRef><c:f>$sh!${abs(rg.c1, r0)}:${abs(rg.c1, rg.r2)}</c:f><c:strCache><c:ptCount val="$n"/>$cats</c:strCache></c:strRef>' : '<c:strLit><c:ptCount val="$n"/>$cats</c:strLit>'}</c:cat>'
        '<c:val><c:numRef><c:f>$sh!${abs(c, r0)}:${abs(c, rg.r2)}</c:f><c:numCache><c:formatCode>General</c:formatCode><c:ptCount val="$n"/>$pts</c:numCache></c:numRef></c:val>'
        '${ch.type == 'line' ? '<c:smooth val="0"/>' : ''}</c:ser>');
  }
  final axes = '<c:catAx><c:axId val="111"/><c:scaling><c:orientation val="minMax"/></c:scaling><c:delete val="0"/><c:axPos val="b"/><c:numFmt formatCode="General" sourceLinked="0"/><c:tickLblPos val="nextTo"/><c:crossAx val="222"/><c:crosses val="autoZero"/><c:auto val="1"/><c:lblAlgn val="ctr"/><c:lblOffset val="100"/></c:catAx>'
      '<c:valAx><c:axId val="222"/><c:scaling><c:orientation val="minMax"/></c:scaling><c:delete val="0"/><c:axPos val="l"/><c:majorGridlines/><c:numFmt formatCode="General" sourceLinked="1"/><c:tickLblPos val="nextTo"/><c:crossAx val="111"/><c:crosses val="autoZero"/><c:crossBetween val="between"/></c:valAx>';
  final plot = switch (ch.type) {
    'line' => '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>$ser<c:marker val="1"/><c:axId val="111"/><c:axId val="222"/></c:lineChart>$axes',
    'pie' => '<c:pieChart><c:varyColors val="1"/>$ser<c:firstSliceAng val="0"/></c:pieChart>',
    _ => '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/><c:varyColors val="0"/>$ser<c:gapWidth val="80"/><c:axId val="111"/><c:axId val="222"/></c:barChart>$axes',
  };
  final title = ch.title.isEmpty
      ? '<c:autoTitleDeleted val="1"/>'
      : '<c:title><c:tx><c:rich><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>${_esc(ch.title)}</a:t></a:r></a:p></c:rich></c:tx><c:overlay val="0"/></c:title><c:autoTitleDeleted val="0"/>';
  return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<c:roundedCorners val="0"/><c:chart>$title<c:plotArea><c:layout/>$plot</c:plotArea><c:legend><c:legendPos val="b"/><c:overlay val="0"/></c:legend><c:plotVisOnly val="1"/><c:dispBlanksAs val="gap"/></c:chart></c:chartSpace>';
}
