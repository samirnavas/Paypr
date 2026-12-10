import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

/// Pure-Dart OOXML (.xlsx) encoder and decoder using [archive] and [xml].
class XlsxCodec {
  static Uint8List encode({
    String sheetName = 'Sheet1',
    required List<String> headers,
    required List<List<dynamic>> rows,
  }) {
    final safeSheetName = _escapeXml(
      sheetName.replaceAll(RegExp(r'[:\\/?*\[\]]'), '_').trim().isEmpty
          ? 'Sheet1'
          : sheetName.replaceAll(RegExp(r'[:\\/?*\[\]]'), '_').trim(),
    );

    final archive = Archive();

    void addXml(String path, String xmlContent) {
      final bytes = utf8.encode(xmlContent);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    }

    addXml(
      '[Content_Types].xml',
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
</Types>''',
    );

    addXml(
      '_rels/.rels',
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>''',
    );

    addXml(
      'xl/workbook.xml',
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="$safeSheetName" sheetId="1" r:id="rId1"/>
  </sheets>
</workbook>''',
    );

    addXml(
      'xl/_rels/workbook.xml.rels',
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>''',
    );

    addXml(
      'xl/styles.xml',
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <fonts count="2">
    <font><sz val="11"/><name val="Calibri"/></font>
    <font><b/><sz val="11"/><name val="Calibri"/></font>
  </fonts>
  <fills count="2">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
  </fills>
  <borders count="1">
    <border><left/><right/><top/><bottom/><diagonal/></border>
  </borders>
  <cellStyleXfs count="1">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
  </cellStyleXfs>
  <cellXfs count="2">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
  </cellXfs>
</styleSheet>''',
    );

    final sheetBuf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..writeln(
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">',
      )
      ..writeln('  <sheetData>');

    void writeRow(int rowNum, List<dynamic> cells, {bool isHeader = false}) {
      sheetBuf.writeln('    <row r="$rowNum">');
      for (int c = 0; c < cells.length; c++) {
        final colRef = '${_colName(c)}$rowNum';
        final val = cells[c];
        final styleAttr = isHeader ? ' s="1"' : '';
        if (val is num && val.isFinite) {
          sheetBuf.writeln(
            '      <c r="$colRef"$styleAttr><v>$val</v></c>',
          );
        } else {
          final text = _sanitizeCellText(val?.toString() ?? '');
          sheetBuf.writeln(
            '      <c r="$colRef" t="inlineStr"$styleAttr><is><t>${_escapeXml(text)}</t></is></c>',
          );
        }
      }
      sheetBuf.writeln('    </row>');
    }

    int rowIndex = 1;
    writeRow(rowIndex++, headers, isHeader: true);
    for (final row in rows) {
      writeRow(rowIndex++, row);
    }

    sheetBuf
      ..writeln('  </sheetData>')
      ..writeln('</worksheet>');

    addXml('xl/worksheets/sheet1.xml', sheetBuf.toString());

    final zipped = ZipEncoder().encode(archive);
    return Uint8List.fromList(zipped);
  }

  static List<List<String>> decode(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);

    ArchiveFile? findFile(String name) {
      for (final f in archive.files) {
        if (f.name == name) return f;
      }
      return null;
    }

    final sharedStrings = <String>[];
    final ssFile = findFile('xl/sharedStrings.xml');
    if (ssFile != null) {
      final doc = XmlDocument.parse(utf8.decode(ssFile.content as List<int>));
      for (final si in doc.findAllElements('si')) {
        final textParts = si.findAllElements('t').map((t) => t.innerText).join();
        sharedStrings.add(textParts);
      }
    }

    ArchiveFile? sheetFile = findFile('xl/worksheets/sheet1.xml');
    sheetFile ??= archive.files.cast<ArchiveFile?>().firstWhere(
          (f) => f != null && f.name.startsWith('xl/worksheets/sheet') && f.name.endsWith('.xml'),
          orElse: () => null,
        );
    if (sheetFile == null) {
      throw const FormatException('Invalid XLSX file: no worksheet found.');
    }

    final sheetDoc = XmlDocument.parse(utf8.decode(sheetFile.content as List<int>));
    final result = <List<String>>[];

    for (final rowEl in sheetDoc.findAllElements('row')) {
      final rowValues = <int, String>{};
      int maxCol = -1;

      for (final cellEl in rowEl.findElements('c')) {
        final ref = cellEl.getAttribute('r') ?? '';
        final colIdx = _parseColIndex(ref);
        final resolvedCol = colIdx >= 0 ? colIdx : (maxCol + 1);
        if (resolvedCol > maxCol) maxCol = resolvedCol;

        final type = cellEl.getAttribute('t');
        String value = '';
        if (type == 's') {
          final vText = cellEl.getElement('v')?.innerText;
          final idx = int.tryParse(vText ?? '');
          if (idx != null && idx >= 0 && idx < sharedStrings.length) {
            value = sharedStrings[idx];
          }
        } else if (type == 'inlineStr') {
          value = cellEl.findAllElements('t').map((t) => t.innerText).join();
        } else {
          value = cellEl.getElement('v')?.innerText ?? '';
        }
        rowValues[resolvedCol] = value;
      }

      if (maxCol >= 0) {
        final row = List<String>.generate(maxCol + 1, (i) => rowValues[i] ?? '');
        if (row.any((cell) => cell.trim().isNotEmpty)) {
          result.add(row);
        }
      }
    }

    return result;
  }

  static String _colName(int index) {
    var n = index;
    var name = '';
    while (n >= 0) {
      name = String.fromCharCode(65 + (n % 26)) + name;
      n = (n ~/ 26) - 1;
    }
    return name;
  }

  static int _parseColIndex(String cellRef) {
    final match = RegExp(r'^([A-Za-z]+)').firstMatch(cellRef);
    if (match == null) return -1;
    final letters = match.group(1)!.toUpperCase();
    int col = 0;
    for (int i = 0; i < letters.length; i++) {
      col = col * 26 + (letters.codeUnitAt(i) - 64);
    }
    return col - 1;
  }

  static String _sanitizeCellText(String value) {
    if (value.isEmpty) return value;
    final first = value[0];
    if (first == '=' || first == '+' || first == '-' || first == '@') {
      return "'$value";
    }
    return value;
  }

  static String _escapeXml(String input) => input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

