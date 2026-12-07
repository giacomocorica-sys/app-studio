import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Conversione tra file Word (.docx) e il formato del documento modificabile
/// dell'app (Delta): titoli, grassetto, corsivo, sottolineato, barrato,
/// colori, evidenziato, dimensione, allineamento, elenchi, tabelle e immagini.
class WordDoc {
  // ---------------------------------------------------------------------------
  // Lettura .docx → Delta

  /// Restituisce (contenuto, intestazione, piè di pagina).
  static Future<(List<Map<String, dynamic>>, String, String)> read(String docxPath, String saveMediaDir) async {
    final zip = ZipDecoder().decodeBytes(await File(docxPath).readAsBytes());
    final docFile = zip.findFile('word/document.xml');
    if (docFile == null) throw Exception('Il file non sembra un documento Word valido');
    final xml = XmlDocument.parse(utf8.decode(docFile.content as List<int>, allowMalformed: true));
    final rels = <String, String>{};
    final relFile = zip.findFile('word/_rels/document.xml.rels');
    if (relFile != null) {
      final rx = XmlDocument.parse(utf8.decode(relFile.content as List<int>, allowMalformed: true));
      for (final r in rx.findAllElements('Relationship')) {
        final id = r.getAttribute('Id'), t = r.getAttribute('Target');
        if (id != null && t != null) rels[id] = t.startsWith('/') ? t.substring(1) : 'word/$t';
      }
    }
    String partText(String kind) {
      // Primo file di intestazione/piè di pagina collegato al corpo.
      final ref = xml.findAllElements('w:${kind}Reference').firstOrNull;
      final path = ref == null ? null : rels[ref.getAttribute('r:id') ?? ''];
      final f = path == null ? null : zip.findFile(path);
      if (f == null) return '';
      final x = XmlDocument.parse(utf8.decode(f.content as List<int>, allowMalformed: true));
      return x.findAllElements('w:p').map((p) => p.findAllElements('w:t').map((t) => t.innerText).join()).where((t) => t.trim().isNotEmpty).join('\n');
    }
    final header = partText('header'), footer = partText('footer');
    final numFmt = _numberingFormats(zip);
    final ops = <Map<String, dynamic>>[];
    var imgN = 0;

    Future<void> paragraph(XmlElement p) async {
      final pPr = p.getElement('w:pPr');
      final style = pPr?.getElement('w:pStyle')?.getAttribute('w:val')?.toLowerCase() ?? '';
      final block = <String, dynamic>{};
      if (style.contains('title') || style == 'titolo') {
        block['header'] = 1;
      } else {
        final m = RegExp(r'(heading|titolo)\s*(\d)').firstMatch(style);
        if (m != null) block['header'] = int.parse(m.group(2)!).clamp(1, 3);
      }
      final numPr = pPr?.getElement('w:numPr');
      if (numPr != null) {
        final numId = numPr.getElement('w:numId')?.getAttribute('w:val') ?? '';
        final ilvl = int.tryParse(numPr.getElement('w:ilvl')?.getAttribute('w:val') ?? '0') ?? 0;
        block['list'] = numFmt[numId] == 'bullet' ? 'bullet' : 'ordered';
        if (ilvl > 0) block['indent'] = ilvl.clamp(1, 5);
      }
      final jc = pPr?.getElement('w:jc')?.getAttribute('w:val');
      if (jc == 'center') block['align'] = 'center';
      if (jc == 'right' || jc == 'end') block['align'] = 'right';
      if (jc == 'both') block['align'] = 'justify';

      bool nested(XmlElement e) {
        for (XmlNode? a = e.parent; a != null && a != p; a = a.parent) {
          if (a is XmlElement && (a.name.qualified == 'w:txbxContent' || a.name.qualified == 'mc:Fallback')) return true;
        }
        return false;
      }

      for (final r in p.findAllElements('w:r').where((r) => !nested(r))) {
        final rPr = r.getElement('w:rPr');
        final a = <String, dynamic>{};
        bool on(String tag) {
          final e = rPr?.getElement(tag);
          if (e == null) return false;
          final v = e.getAttribute('w:val');
          return v == null || (v != 'false' && v != '0' && v != 'none');
        }

        if (on('w:b')) a['bold'] = true;
        if (on('w:i')) a['italic'] = true;
        if (on('w:u')) a['underline'] = true;
        if (on('w:strike')) a['strike'] = true;
        final col = rPr?.getElement('w:color')?.getAttribute('w:val');
        if (col != null && col != 'auto' && col.length == 6) a['color'] = '#$col';
        final hl = rPr?.getElement('w:highlight')?.getAttribute('w:val');
        const hlMap = {
          'yellow': '#FFF59D', 'green': '#C5E1A5', 'cyan': '#B2EBF2', 'magenta': '#F8BBD0',
          'blue': '#BBDEFB', 'red': '#FFCDD2', 'lightGray': '#E0E0E0',
        };
        if (hl != null && hlMap[hl] != null) a['background'] = hlMap[hl];
        final sz = int.tryParse(rPr?.getElement('w:sz')?.getAttribute('w:val') ?? '');
        if (sz != null && block['header'] == null && (sz / 2 - 11).abs() >= 2) a['size'] = '${(sz / 2).round()}';

        for (final c in r.children.whereType<XmlElement>()) {
          switch (c.name.qualified) {
            case 'w:t':
              if (c.innerText.isNotEmpty) ops.add({'insert': c.innerText, if (a.isNotEmpty) 'attributes': a});
              break;
            case 'w:tab':
              ops.add({'insert': '\t'});
              break;
            case 'w:br':
              ops.add({'insert': '\n'});
              break;
            case 'w:drawing':
              final rid = c.findAllElements('a:blip').firstOrNull?.getAttribute('r:embed');
              final path = rid == null ? null : rels[rid];
              final f = path == null ? null : zip.findFile(path);
              if (f != null) {
                final ext = path!.split('.').last.toLowerCase();
                if (['png', 'jpg', 'jpeg', 'gif', 'webp', 'emf', 'wmf', 'svg', 'bmp', 'tif', 'tiff'].contains(ext)) {
                  final name = 'img_doc_${DateTime.now().microsecondsSinceEpoch}_${imgN++}.$ext';
                  await File('$saveMediaDir/$name').writeAsBytes(f.content as List<int>);
                  ops.add({'insert': '\n'});
                  ops.add({
                    'insert': {'image': name}
                  });
                  ops.add({'insert': '\n'});
                }
              }
              break;
          }
        }
      }
      ops.add({'insert': '\n', if (block.isNotEmpty) 'attributes': block});
      // Caselle di testo: il loro contenuto diventa paragrafi normali.
      final boxes = p.findAllElements('w:txbxContent').where((b) => !nested(b)).toList();
      for (final b in boxes) {
        for (final bp in b.findElements('w:p')) {
          await paragraph(bp);
        }
      }
    }

    final body = xml.findAllElements('w:body').first;
    for (final node in body.children.whereType<XmlElement>()) {
      if (node.name.qualified == 'w:p') {
        await paragraph(node);
      } else if (node.name.qualified == 'w:tbl') {
        ops.add({
          'insert': {'custom': jsonEncode({'table': jsonEncode(tableFromXml(node))})}
        });
        ops.add({'insert': '\n'});
      }
    }
    if (ops.isEmpty || !(ops.last['insert'] is String && (ops.last['insert'] as String).endsWith('\n'))) {
      ops.add({'insert': '\n'});
    }
    return (ops, header, footer);
  }

  /// Tabella Word → {rows: [[testo cella]], header: bool}
  static Map<String, dynamic> tableFromXml(XmlElement tbl) {
    final rows = <List<String>>[];
    for (final tr in tbl.findElements('w:tr')) {
      final row = <String>[];
      for (final tc in tr.findElements('w:tc')) {
        final text = tc
            .findElements('w:p')
            .map((p) => p.findAllElements('w:t').map((t) => t.innerText).join())
            .join('\n');
        final span = int.tryParse(tc.getElement('w:tcPr')?.getElement('w:gridSpan')?.getAttribute('w:val') ?? '1') ?? 1;
        row.add(text);
        for (var k = 1; k < span; k++) {
          row.add('');
        }
      }
      rows.add(row);
    }
    final cols = rows.fold<int>(0, (a, r) => r.length > a ? r.length : a);
    for (final r in rows) {
      while (r.length < cols) {
        r.add('');
      }
    }
    final firstBold = tbl.findElements('w:tr').firstOrNull?.findAllElements('w:b').isNotEmpty ?? false;
    return {'rows': rows, 'header': firstBold};
  }

  static Map<String, String> _numberingFormats(Archive zip) {
    final out = <String, String>{};
    final f = zip.findFile('word/numbering.xml');
    if (f == null) return out;
    try {
      final x = XmlDocument.parse(utf8.decode(f.content as List<int>, allowMalformed: true));
      final abs = <String, String>{};
      for (final a in x.findAllElements('w:abstractNum')) {
        final fmt = a.findAllElements('w:numFmt').firstOrNull?.getAttribute('w:val') ?? 'bullet';
        abs[a.getAttribute('w:abstractNumId') ?? ''] = fmt;
      }
      for (final n in x.findAllElements('w:num')) {
        final aid = n.getElement('w:abstractNumId')?.getAttribute('w:val') ?? '';
        out[n.getAttribute('w:numId') ?? ''] = abs[aid] ?? 'bullet';
      }
    } catch (_) {}
    return out;
  }

  // ---------------------------------------------------------------------------
  // Scrittura Delta → .docx

  static Future<void> write(List<dynamic> ops, String mediaDir, String outPath,
      {String header = '', String footer = ''}) async {
    final body = StringBuffer();
    final rels = StringBuffer();
    final media = <String, List<int>>{};
    var relN = 10;
    var runs = StringBuffer();

    String esc(String s) => s
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;');

    String hex(String? c) {
      if (c == null) return '';
      var h = c.replaceAll('#', '');
      if (h.length == 8) h = h.substring(2);
      return h.length == 6 ? h.toUpperCase() : '';
    }

    void endParagraph(Map<String, dynamic>? block) {
      final ppr = StringBuffer();
      final b = block ?? {};
      if (b['header'] != null) ppr.write('<w:pStyle w:val="Heading${b['header']}"/>');
      if (b['list'] != null) {
        final lvl = (b['indent'] as num?)?.toInt() ?? 0;
        ppr.write('<w:numPr><w:ilvl w:val="$lvl"/><w:numId w:val="${b['list'] == 'bullet' ? 1 : 2}"/></w:numPr>');
      }
      const jc = {'center': 'center', 'right': 'right', 'justify': 'both'};
      if (jc[b['align']] != null) ppr.write('<w:jc w:val="${jc[b['align']]}"/>');
      body.write('<w:p>${ppr.isEmpty ? '' : '<w:pPr>$ppr</w:pPr>'}$runs</w:p>');
      runs = StringBuffer();
    }

    void addRun(String text, Map<String, dynamic>? a) {
      final rpr = StringBuffer();
      if (a != null) {
        if (a['bold'] == true) rpr.write('<w:b/>');
        if (a['italic'] == true) rpr.write('<w:i/>');
        if (a['underline'] == true) rpr.write('<w:u w:val="single"/>');
        if (a['strike'] == true) rpr.write('<w:strike/>');
        final c = hex(a['color'] as String?);
        if (c.isNotEmpty) rpr.write('<w:color w:val="$c"/>');
        final bg = hex(a['background'] as String?);
        if (bg.isNotEmpty) rpr.write('<w:shd w:val="clear" w:color="auto" w:fill="$bg"/>');
        final sz = double.tryParse('${a['size'] ?? ''}');
        if (sz != null) rpr.write('<w:sz w:val="${(sz * 2).round()}"/>');
      }
      final parts = text.split('\t');
      for (var i = 0; i < parts.length; i++) {
        if (i > 0) runs.write('<w:r>${rpr.isEmpty ? '' : '<w:rPr>$rpr</w:rPr>'}<w:tab/></w:r>');
        if (parts[i].isNotEmpty) {
          runs.write('<w:r>${rpr.isEmpty ? '' : '<w:rPr>$rpr</w:rPr>'}<w:t xml:space="preserve">${esc(parts[i])}</w:t></w:r>');
        }
      }
    }

    for (final raw in ops) {
      final op = Map<String, dynamic>.from(raw as Map);
      final ins = op['insert'];
      final attrs = op['attributes'] == null ? null : Map<String, dynamic>.from(op['attributes'] as Map);
      if (ins is Map && ins['custom'] != null) {
        try {
          final c = jsonDecode('${ins['custom']}') as Map;
          if (c['table'] != null) {
            if (runs.isNotEmpty) endParagraph(null);
            final t = jsonDecode('${c['table']}') as Map;
            final rows = ((t['rows'] as List?) ?? []).map((r) => (r as List).map((x) => '$x').toList()).toList();
            final hdr = t['header'] == true;
            final cols = rows.isEmpty ? 0 : rows.first.length;
            final w = cols == 0 ? 0 : 9638 ~/ cols;
            body.write('<w:tbl><w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="0" w:type="auto"/>'
                '<w:tblBorders><w:top w:val="single" w:sz="4" w:color="999999"/><w:left w:val="single" w:sz="4" w:color="999999"/>'
                '<w:bottom w:val="single" w:sz="4" w:color="999999"/><w:right w:val="single" w:sz="4" w:color="999999"/>'
                '<w:insideH w:val="single" w:sz="4" w:color="999999"/><w:insideV w:val="single" w:sz="4" w:color="999999"/></w:tblBorders>'
                '</w:tblPr><w:tblGrid>${List.filled(cols, '<w:gridCol w:w="$w"/>').join()}</w:tblGrid>');
            for (var ri = 0; ri < rows.length; ri++) {
              body.write('<w:tr>');
              for (final cell in rows[ri]) {
                final paras = cell.split('\n').map((line) =>
                    '<w:p><w:r>${ri == 0 && hdr ? '<w:rPr><w:b/></w:rPr>' : ''}<w:t xml:space="preserve">${esc(line)}</w:t></w:r></w:p>').join();
                body.write('<w:tc><w:tcPr><w:tcW w:w="$w" w:type="dxa"/>${ri == 0 && hdr ? '<w:shd w:val="clear" w:color="auto" w:fill="EDEDED"/>' : ''}</w:tcPr>$paras</w:tc>');
              }
              body.write('</w:tr>');
            }
            body.write('</w:tbl>');
          }
        } catch (_) {}
        continue;
      }
      if (ins is Map && ins['image'] != null) {
        final name = '${ins['image']}';
        final f = File('$mediaDir/$name');
        if (!await f.exists()) continue;
        final bytes = await f.readAsBytes();
        final ext = name.split('.').last.toLowerCase();
        final rid = 'rId${relN++}';
        final target = 'media/image$relN.$ext';
        media['word/$target'] = bytes;
        rels.write('<Relationship Id="$rid" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="$target"/>');
        final (w, h) = _imageSize(bytes);
        final eqScale = name.startsWith('eq_') ? 3 : 1; // equazioni salvate a 3x
        var cx = (w > 0 ? w : 600) * 9525 ~/ eqScale, cy = (h > 0 ? h : 400) * 9525 ~/ eqScale;
        const maxCx = 5900000; // circa 16 cm
        if (cx > maxCx) {
          cy = cy * maxCx ~/ cx;
          cx = maxCx;
        }
        runs.write('<w:r><w:drawing><wp:inline><wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$relN" name="Immagine $relN"/>'
            '<a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
            '<pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:nvPicPr><pic:cNvPr id="$relN" name="Immagine $relN"/><pic:cNvPicPr/></pic:nvPicPr>'
            '<pic:blipFill><a:blip r:embed="$rid"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
            '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
            '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>');
        continue;
      }
      if (ins is! String) continue;
      final lines = ins.split('\n');
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].isNotEmpty) addRun(lines[i], attrs);
        if (i < lines.length - 1) endParagraph(attrs);
      }
    }
    if (runs.isNotEmpty) endParagraph(null);

    const ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
        'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"';
    final documentXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document $ns><w:body>$body<w:sectPr>'
        '${header.isNotEmpty ? '<w:headerReference w:type="default" r:id="rIdH1"/>' : ''}'
        '${footer.isNotEmpty ? '<w:footerReference w:type="default" r:id="rIdF1"/>' : ''}'
        '<w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="1417" w:right="1134" w:bottom="1134" w:left="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr></w:body></w:document>';

    String heading(int n, int size) =>
        '<w:style w:type="paragraph" w:styleId="Heading$n"><w:name w:val="heading $n"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/>'
        '<w:pPr><w:keepNext/><w:spacing w:before="240" w:after="80"/><w:outlineLvl w:val="${n - 1}"/></w:pPr>'
        '<w:rPr><w:b/><w:sz w:val="$size"/></w:rPr></w:style>';
    final stylesXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri"/><w:sz w:val="22"/></w:rPr></w:rPrDefault>'
        '<w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>'
        '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
        '${heading(1, 36)}${heading(2, 30)}${heading(3, 26)}</w:styles>';
    String lvls(bool bullet) => List.generate(6, (i) {
          final fmt = bullet ? 'bullet' : 'decimal';
          final txt = bullet ? (i.isEven ? '•' : '◦') : '%${i + 1}.';
          return '<w:lvl w:ilvl="$i"><w:start w:val="1"/><w:numFmt w:val="$fmt"/><w:lvlText w:val="$txt"/>'
              '<w:lvlJc w:val="left"/><w:pPr><w:ind w:left="${720 * (i + 1)}" w:hanging="360"/></w:pPr></w:lvl>';
        }).join();
    final numberingXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:abstractNum w:abstractNumId="0">${lvls(true)}</w:abstractNum>'
        '<w:abstractNum w:abstractNumId="1">${lvls(false)}</w:abstractNum>'
        '<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num></w:numbering>';
    final docRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering" Target="numbering.xml"/>'
        '${header.isNotEmpty ? '<Relationship Id="rIdH1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>' : ''}'
        '${footer.isNotEmpty ? '<Relationship Id="rIdF1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>' : ''}'
        '$rels</Relationships>';
    String hf(String tag, String text) => '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:$tag xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '${text.split('\n').map((l) => '<w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:rPr><w:color w:val="666666"/><w:sz w:val="18"/></w:rPr><w:t xml:space="preserve">${esc(l)}</w:t></w:r></w:p>').join()}'
        '</w:$tag>';
    final contentTypes = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Default Extension="png" ContentType="image/png"/><Default Extension="jpg" ContentType="image/jpeg"/>'
        '<Default Extension="jpeg" ContentType="image/jpeg"/><Default Extension="gif" ContentType="image/gif"/>'
        '<Default Extension="webp" ContentType="image/webp"/><Default Extension="emf" ContentType="image/x-emf"/>'
        '<Default Extension="wmf" ContentType="image/x-wmf"/><Default Extension="svg" ContentType="image/svg+xml"/>'
        '<Default Extension="bmp" ContentType="image/bmp"/><Default Extension="tif" ContentType="image/tiff"/><Default Extension="tiff" ContentType="image/tiff"/>'
        '${header.isNotEmpty ? '<Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>' : ''}'
        '${footer.isNotEmpty ? '<Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>' : ''}'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
        '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>'
        '</Types>';
    const rootRels = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
        '</Relationships>';

    final arc = Archive();
    void add(String name, List<int> data) => arc.addFile(ArchiveFile(name, data.length, data));
    add('[Content_Types].xml', utf8.encode(contentTypes));
    add('_rels/.rels', utf8.encode(rootRels));
    add('word/document.xml', utf8.encode(documentXml));
    add('word/styles.xml', utf8.encode(stylesXml));
    add('word/numbering.xml', utf8.encode(numberingXml));
    add('word/_rels/document.xml.rels', utf8.encode(docRels));
    if (header.isNotEmpty) add('word/header1.xml', utf8.encode(hf('hdr', header)));
    if (footer.isNotEmpty) add('word/footer1.xml', utf8.encode(hf('ftr', footer)));
    media.forEach(add);
    final bytes = ZipEncoder().encode(arc)!;
    await File(outPath).writeAsBytes(bytes, flush: true);
  }

  /// Dimensioni in pixel di un PNG o JPEG (0,0 se sconosciute).
  static (int, int) _imageSize(List<int> b) {
    try {
      if (b.length > 24 && b[0] == 0x89 && b[1] == 0x50) {
        final w = (b[16] << 24) | (b[17] << 16) | (b[18] << 8) | b[19];
        final h = (b[20] << 24) | (b[21] << 16) | (b[22] << 8) | b[23];
        return (w, h);
      }
      if (b.length > 4 && b[0] == 0xFF && b[1] == 0xD8) {
        var i = 2;
        while (i + 9 < b.length) {
          if (b[i] != 0xFF) {
            i++;
            continue;
          }
          final m = b[i + 1];
          final len = (b[i + 2] << 8) | b[i + 3];
          if (m >= 0xC0 && m <= 0xC3) {
            final h = (b[i + 5] << 8) | b[i + 6];
            final w = (b[i + 7] << 8) | b[i + 8];
            return (w, h);
          }
          i += 2 + len;
        }
      }
    } catch (_) {}
    return (0, 0);
  }
}
