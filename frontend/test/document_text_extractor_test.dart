import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smartai/services/document_text_extractor.dart';

List<int> _zip(Map<String, String> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  test('extracts PowerPoint text in slide-number order', () {
    final bytes = _zip({
      'ppt/slides/slide2.xml':
          '<p:sld xmlns:p="p" xmlns:a="a"><a:t>Second</a:t></p:sld>',
      'ppt/slides/slide1.xml':
          '<p:sld xmlns:p="p" xmlns:a="a"><a:t>First</a:t><a:t>slide</a:t></p:sld>',
      'ppt/notesSlides/notesSlide1.xml':
          '<p:notes xmlns:p="p" xmlns:a="a"><a:t>Speaker note</a:t></p:notes>',
    });

    final text = extractPptxText(bytes);

    expect(text, 'Slide 1:\nFirst slide\n\nSlide 2:\nSecond');
    expect(text, isNot(contains('Speaker note')));
    expect(extractPptxText(_zip({'ppt/presentation.xml': '<presentation/>'})),
        isEmpty);
  });

  test('extracts Word paragraphs', () {
    final text = extractDocxText(_zip({
      'word/document.xml':
          '<w:document xmlns:w="w"><w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p><w:p><w:r><w:t>World</w:t></w:r></w:p></w:body></w:document>',
    }));

    expect(text, 'Hello\nWorld');
  });

  test('resolves spreadsheet shared strings and cell references', () {
    final text = extractXlsxText(_zip({
      'xl/sharedStrings.xml': '<sst xmlns="s"><si><t>Name</t></si></sst>',
      'xl/worksheets/sheet1.xml':
          '<worksheet xmlns="s"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="inlineStr"><is><t>Age</t></is></c></row><row r="2"><c r="A2"><v>3</v></c></row></sheetData></worksheet>',
    }));

    expect(text, 'Sheet 1:\nRow 1: A1: Name | B1: Age\nRow 2: A2: 3');
  });

  test('extracts OpenDocument text, spreadsheet cells, and slide text', () {
    final odt = extractOpenDocumentText(
      _zip({
        'content.xml':
            '<office:document xmlns:office="o" xmlns:text="t"><text:h>Title</text:h><text:p>Paragraph</text:p></office:document>',
      }),
      'odt',
    );
    final ods = extractOpenDocumentText(
      _zip({
        'content.xml':
            '<office:document xmlns:office="o" xmlns:text="t" xmlns:table="tb"><table:table><table:table-row><table:table-cell><text:p>Cell</text:p></table:table-cell></table:table-row></table:table></office:document>',
      }),
      'ods',
    );
    final odp = extractOpenDocumentText(
      _zip({
        'content.xml':
            '<office:document xmlns:office="o" xmlns:text="t" xmlns:draw="d"><draw:page><text:p>Slide text</text:p></draw:page></office:document>',
      }),
      'odp',
    );

    expect(odt, 'Title\nParagraph');
    expect(ods, 'Cell');
    expect(odp, 'Slide 1:\nSlide text');
  });

  test('extracts HTML text while ignoring scripts and styles', () {
    final text = extractHtmlText(
      '<html><body><p>Hello</p><p>World</p><script>hidden()</script><style>.x{}</style></body></html>'
          .codeUnits,
    );

    expect(text, 'Hello\nWorld');
    expect(text, isNot(contains('hidden')));
  });

  test('extracts RTF paragraphs and Unicode text', () {
    expect(
      extractRtfText(r'{\rtf1\ansi Hello\par {\fonttbl{\f0 Arial;}}\u233?}'),
      'Hello\né',
    );
  });
}
