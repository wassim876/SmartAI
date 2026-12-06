import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:xml/xml.dart';

String extractPptxText(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final slidePattern = RegExp(r'^ppt/slides/slide(\d+)\.xml$');
  final slideFiles = _numberedFiles(archive, slidePattern);
  final slides = <String>[];

  for (final file in slideFiles) {
    final slideNumber = _fileNumber(slidePattern, file.name);
    final document = _readXmlEntry(archive, file.name);
    if (document == null) continue;

    final text = _localElements(document, 't')
        .map((element) => element.innerText.trim())
        .where((value) => value.isNotEmpty)
        .join(' ');
    if (text.isNotEmpty) slides.add('Slide $slideNumber:\n$text');
  }

  return slides.join('\n\n');
}

String extractDocxText(List<int> bytes) {
  final document =
      _readXmlEntry(ZipDecoder().decodeBytes(bytes), 'word/document.xml');
  if (document == null) return '';

  return _localElements(document, 'p')
      .map((paragraph) =>
          _localElements(paragraph, 't').map((text) => text.innerText).join())
      .where((text) => text.trim().isNotEmpty)
      .join('\n');
}

String extractXlsxText(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final sharedStringsDocument = _readXmlEntry(archive, 'xl/sharedStrings.xml');
  final sharedStrings = sharedStringsDocument == null
      ? <String>[]
      : _localElements(sharedStringsDocument, 'si')
          .map((item) => item.innerText.trim())
          .toList();
  final sheetPattern = RegExp(r'^xl/worksheets/sheet(\d+)\.xml$');
  final sheets = <String>[];

  for (final file in _numberedFiles(archive, sheetPattern)) {
    final document = _readXmlEntry(archive, file.name);
    if (document == null) continue;

    final rows = _localElements(document, 'row').map((row) {
      final rowNumber = row.getAttribute('r');
      final cells = _localElements(row, 'c')
          .map((cell) => _xlsxCellText(cell, sharedStrings))
          .where((cell) => cell.isNotEmpty)
          .toList();
      if (cells.isEmpty) return '';
      return '${rowNumber == null ? '' : 'Row $rowNumber: '}${cells.join(' | ')}';
    }).where((row) => row.isNotEmpty);

    final text = rows.join('\n');
    if (text.isNotEmpty) {
      sheets.add('Sheet ${_fileNumber(sheetPattern, file.name)}:\n$text');
    }
  }

  return sheets.join('\n\n');
}

String extractOpenDocumentText(List<int> bytes, String extension) {
  final document =
      _readXmlEntry(ZipDecoder().decodeBytes(bytes), 'content.xml');
  if (document == null) return '';

  if (extension == 'ods') {
    final rows = _localElements(document, 'table-row').map((row) {
      final cells = row.descendantElements
          .where((element) =>
              element.name.local == 'table-cell' ||
              element.name.local == 'covered-table-cell')
          .map(_odfCellText)
          .toList();
      if (cells.every((cell) => cell.isEmpty)) return '';
      return cells.join(' | ');
    }).where((row) => row.isNotEmpty);
    return rows.join('\n');
  }

  if (extension == 'odp') {
    final pages = _localElements(document, 'page').map((page) {
      final paragraphs = _odfParagraphs(page);
      return paragraphs.isEmpty ? '' : paragraphs.join('\n');
    }).where((page) => page.isNotEmpty);
    final pageTexts = pages.toList();
    return List.generate(
      pageTexts.length,
      (index) => 'Slide ${index + 1}:\n${pageTexts[index]}',
    ).join('\n\n');
  }

  return _odfParagraphs(document).join('\n');
}

String extractHtmlText(List<int> bytes) {
  final document = html_parser.parse(utf8.decode(bytes, allowMalformed: true));
  final body = document.body;
  if (body == null) return '';

  final text = _htmlNodeText(body);
  return text
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
}

String extractRtfText(String rtf) {
  final output = StringBuffer();
  final states = <_RtfState>[_RtfState()];
  var fallbackCharacters = 0;
  var binaryCharacters = 0;
  var index = 0;

  void emit(String value) {
    final state = states.last;
    if (state.skipDestination) return;
    if (fallbackCharacters > 0) {
      fallbackCharacters--;
    } else {
      output.write(value);
    }
  }

  while (index < rtf.length) {
    final character = rtf[index];
    if (binaryCharacters > 0) {
      binaryCharacters--;
      index++;
      continue;
    }
    if (character == '{') {
      states.add(states.last.copy());
      index++;
      continue;
    }
    if (character == '}') {
      if (states.length > 1) states.removeLast();
      index++;
      continue;
    }
    if (character != '\\') {
      if (character != '\r' && character != '\n') emit(character);
      index++;
      continue;
    }
    if (index + 1 >= rtf.length) break;

    final next = rtf[index + 1];
    if (next == '\\' || next == '{' || next == '}') {
      emit(next);
      index += 2;
      continue;
    }
    if (next == "'") {
      if (index + 3 < rtf.length) {
        final value =
            int.tryParse(rtf.substring(index + 2, index + 4), radix: 16);
        if (value != null) emit(_decodeWindows1252(value));
        index += 4;
      } else {
        index += 2;
      }
      continue;
    }
    if (next == '*') {
      states.last.skipDestination = true;
      index += 2;
      continue;
    }
    if (next == '~' || next == '_' || next == '-') {
      if (next == '~') emit(' ');
      if (next == '_') emit('\u2011');
      index += 2;
      continue;
    }
    if (next == '\r' || next == '\n') {
      index += 2;
      continue;
    }
    if (!RegExp(r'[A-Za-z]').hasMatch(next)) {
      index += 2;
      continue;
    }

    var end = index + 1;
    while (end < rtf.length && RegExp(r'[A-Za-z]').hasMatch(rtf[end])) {
      end++;
    }
    final word = rtf.substring(index + 1, end).toLowerCase();
    final numberStart = end;
    if (end < rtf.length && rtf[end] == '-') end++;
    while (end < rtf.length && RegExp(r'\d').hasMatch(rtf[end])) {
      end++;
    }
    final parameter = end == numberStart
        ? null
        : int.tryParse(rtf.substring(numberStart, end));
    if (end < rtf.length && rtf[end] == ' ') end++;
    index = end;

    final state = states.last;
    if (_rtfDestinations.contains(word)) {
      state.skipDestination = true;
    } else if (word == 'uc' && parameter != null) {
      state.unicodeFallback = parameter.clamp(0, 16).toInt();
    } else if (word == 'u' && parameter != null) {
      final codeUnit = parameter < 0 ? parameter + 65536 : parameter;
      if (!state.skipDestination) output.writeCharCode(codeUnit);
      fallbackCharacters = state.unicodeFallback;
    } else if (word == 'bin' && parameter != null) {
      binaryCharacters = parameter;
    } else if (word == 'par' || word == 'line' || word == 'row') {
      emit('\n');
    } else if (word == 'tab' || word == 'cell') {
      emit('\t');
    } else if (word == 'emdash') {
      emit('\u2014');
    } else if (word == 'endash') {
      emit('\u2013');
    } else if (word == 'bullet') {
      emit('\u2022');
    } else if (word == 'lquote') {
      emit('\u2018');
    } else if (word == 'rquote') {
      emit('\u2019');
    } else if (word == 'ldblquote') {
      emit('\u201c');
    } else if (word == 'rdblquote') {
      emit('\u201d');
    }
  }

  return output
      .toString()
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
      .where((line) => line.isNotEmpty)
      .join('\n');
}

XmlDocument? _readXmlEntry(Archive archive, String name) {
  for (final file in archive.files) {
    if (file.name != name) continue;
    final bytes = file.readBytes();
    if (bytes == null) return null;
    return XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
  }
  return null;
}

List<ArchiveFile> _numberedFiles(Archive archive, RegExp pattern) {
  final files = archive.files
      .where((file) => file.isFile && pattern.hasMatch(file.name))
      .toList()
    ..sort((a, b) =>
        _fileNumber(pattern, a.name).compareTo(_fileNumber(pattern, b.name)));
  return files;
}

int _fileNumber(RegExp pattern, String name) =>
    int.parse(pattern.firstMatch(name)!.group(1)!);

Iterable<XmlElement> _localElements(XmlNode node, String localName) =>
    node.descendantElements.where((element) => element.name.local == localName);

String _xlsxCellText(XmlElement cell, List<String> sharedStrings) {
  final values = _localElements(cell, 'v').toList();
  final rawValue = values.isEmpty ? '' : values.first.innerText.trim();
  final type = cell.getAttribute('t');

  if (type == 's') {
    final index = int.tryParse(rawValue);
    if (index == null || index < 0 || index >= sharedStrings.length) return '';
    return _withCellAddress(cell, sharedStrings[index]);
  }
  if (type == 'inlineStr') {
    final text =
        _localElements(cell, 't').map((element) => element.innerText).join();
    return _withCellAddress(cell, text.trim());
  }
  if (type == 'b') {
    return _withCellAddress(cell, rawValue == '1' ? 'TRUE' : 'FALSE');
  }
  return _withCellAddress(cell, rawValue);
}

String _withCellAddress(XmlElement cell, String value) {
  if (value.isEmpty) return '';
  final address = cell.getAttribute('r');
  return address == null ? value : '$address: $value';
}

String _odfCellText(XmlElement cell) {
  final paragraphs = _odfParagraphs(cell);
  if (paragraphs.isNotEmpty) return paragraphs.join(' ');

  for (final attribute in cell.attributes) {
    if (const {
      'value',
      'date-value',
      'time-value',
      'boolean-value',
      'string-value',
    }.contains(attribute.name.local)) {
      return attribute.value;
    }
  }
  return '';
}

List<String> _odfParagraphs(XmlNode node) => node.descendantElements
    .where((element) => element.name.local == 'p' || element.name.local == 'h')
    .map((element) => element.innerText.trim())
    .where((text) => text.isNotEmpty)
    .toList();

String _htmlNodeText(Node node) {
  if (node is Text) return node.text;
  if (node is Element) {
    final tag = node.localName ?? '';
    if (const {'script', 'style', 'noscript', 'svg'}.contains(tag)) return '';
    final text = node.nodes.map(_htmlNodeText).join();
    if (const {
      'address',
      'article',
      'blockquote',
      'br',
      'div',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'li',
      'p',
      'section',
      'tr',
    }.contains(tag)) {
      return '$text\n';
    }
    return text;
  }
  return node.nodes.map(_htmlNodeText).join();
}

String _decodeWindows1252(int value) {
  const specialCharacters = {
    0x80: '\u20ac',
    0x82: '\u201a',
    0x83: '\u0192',
    0x84: '\u201e',
    0x85: '\u2026',
    0x86: '\u2020',
    0x87: '\u2021',
    0x88: '\u02c6',
    0x89: '\u2030',
    0x8a: '\u0160',
    0x8b: '\u2039',
    0x8c: '\u0152',
    0x8e: '\u017d',
    0x91: '\u2018',
    0x92: '\u2019',
    0x93: '\u201c',
    0x94: '\u201d',
    0x95: '\u2022',
    0x96: '\u2013',
    0x97: '\u2014',
    0x98: '\u02dc',
    0x99: '\u2122',
    0x9a: '\u0161',
    0x9b: '\u203a',
    0x9c: '\u0153',
    0x9e: '\u017e',
    0x9f: '\u0178',
  };
  return specialCharacters[value] ?? String.fromCharCode(value);
}

const _rtfDestinations = {
  'colortbl',
  'datastore',
  'fonttbl',
  'footer',
  'footerf',
  'footerl',
  'footerr',
  'header',
  'headerf',
  'headerl',
  'headerr',
  'info',
  'listoverridetable',
  'listtable',
  'object',
  'pict',
  'stylesheet',
  'xmlnstbl',
};

class _RtfState {
  bool skipDestination;
  int unicodeFallback;

  _RtfState({this.skipDestination = false, this.unicodeFallback = 1});

  _RtfState copy() => _RtfState(
        skipDestination: skipDestination,
        unicodeFallback: unicodeFallback,
      );
}
