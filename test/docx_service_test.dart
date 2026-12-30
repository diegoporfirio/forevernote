import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/services/docx_service.dart';
import 'package:xml/xml.dart';

import 'support/docx_fixture.dart';

List<Map<String, dynamic>> _decodeOps(String deltaJson) {
  return (jsonDecode(deltaJson) as List)
      .whereType<Map>()
      .map((op) => op.cast<String, dynamic>())
      .toList();
}

Map<String, dynamic> _attrsOf(Map<String, dynamic> op) {
  final raw = op['attributes'];
  return raw is Map
      ? raw.map((key, value) => MapEntry('$key', value))
      : const <String, dynamic>{};
}

Map<String, dynamic> _findTextOp(List<Map<String, dynamic>> ops, String text) {
  return ops.firstWhere(
    (op) => op['insert'] is String && (op['insert'] as String).contains(text),
  );
}

List<Map<String, dynamic>> _tableEmbeds(List<Map<String, dynamic>> ops) {
  return ops
      .where(
        (op) =>
            op['insert'] is Map &&
            (op['insert'] as Map).containsKey(tableEmbedType),
      )
      .toList();
}

List<Map<String, dynamic>> _imageEmbeds(List<Map<String, dynamic>> ops) {
  return ops
      .where(
        (op) => op['insert'] is Map && (op['insert'] as Map)['image'] is String,
      )
      .toList();
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  const service = DocxService();

  const stylesXml =
      '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style>'
      '<w:style w:type="paragraph" w:styleId="Ttulo2"><w:name w:val="Título 2"/></w:style>'
      '<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/></w:style>'
      '<w:style w:type="paragraph" w:styleId="Code"><w:name w:val="Code Block"/></w:style>'
      '</w:styles>';

  const numberingXml =
      '<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>'
      '<w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl>'
      '<w:lvl w:ilvl="1"><w:numFmt w:val="lowerLetter"/></w:lvl></w:abstractNum>'
      '<w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>'
      '<w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num>'
      '</w:numbering>';

  String richBody() =>
      '''
<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Título Principal</w:t></w:r></w:p>
<w:p>
  <w:r><w:rPr><w:b/></w:rPr><w:t>Negrito</w:t></w:r>
  <w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve"> e itálico</w:t></w:r>
  <w:r><w:rPr><w:u w:val="single"/></w:rPr><w:t xml:space="preserve"> sublinhado</w:t></w:r>
  <w:r><w:rPr><w:strike/></w:rPr><w:t xml:space="preserve"> riscado</w:t></w:r>
  <w:hyperlink r:id="rIdLink"><w:r><w:t>Site</w:t></w:r></w:hyperlink>
  <w:hyperlink r:id="rIdBadLink"><w:r><w:t>MauLink</w:t></w:r></w:hyperlink>
</w:p>
<w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>Item A</w:t></w:r></w:p>
<w:p><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="2"/></w:numPr></w:pPr><w:r><w:t>Subitem 1</w:t></w:r></w:p>
<w:p><w:pPr><w:pStyle w:val="Quote"/></w:pPr><w:r><w:t>Citação</w:t></w:r></w:p>
<w:p><w:pPr><w:pStyle w:val="Code"/></w:pPr><w:r><w:t>codigo()</w:t></w:r></w:p>
<w:p><w:pPr><w:jc w:val="center"/><w:outlineLvl w:val="1"/></w:pPr>
  <w:r><w:rPr><w:color w:val="FF0000"/><w:shd w:fill="FFFF00"/><w:vertAlign w:val="superscript"/></w:rPr><w:t>Central</w:t></w:r>
  <w:r><w:tab/><w:t>comTab</w:t></w:r>
</w:p>
<w:p><w:r><w:t>Antes </w:t></w:r><w:del><w:r><w:delText>Removido</w:delText></w:r></w:del><w:ins><w:r><w:t>Inserido</w:t></w:r></w:ins></w:p>
<w:tbl>
  <w:tr><w:trPr><w:tblHeader/></w:trPr><w:tc><w:p><w:r><w:t>Coluna A</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Coluna B</w:t></w:r></w:p></w:tc></w:tr>
  <w:tr><w:tc><w:p><w:r><w:t>1</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2</w:t></w:r></w:p></w:tc></w:tr>
</w:tbl>
<w:p>${docxImageRun('rIdImg')}</w:p>
''';

  Uint8List richDocx() {
    return buildDocx(
      body: richBody(),
      stylesXml: stylesXml,
      numberingXml: numberingXml,
      documentRelsXml: docxRelsXml([
        '<Relationship Id="rIdLink" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/docs" TargetMode="External"/>',
        '<Relationship Id="rIdBadLink" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="javascript:alert(1)" TargetMode="External"/>',
        '<Relationship Id="rIdImg" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>',
      ]),
      media: {'word/media/image1.png': tinyPngBytes},
    );
  }

  test('parses headings, inline formatting, links, lists and blocks', () {
    final result = service.parse(richDocx());
    final ops = _decodeOps(result.deltaJson);

    final heading = _findTextOp(ops, 'Título Principal');
    expect(_attrsOf(heading), isNot(contains('bold')));
    final headingLine = ops.firstWhere(
      (op) => op['insert'] == '\n' && _attrsOf(op)['header'] == 1,
    );
    expect(headingLine, isNotNull);

    final bold = _findTextOp(ops, 'Negrito');
    expect(_attrsOf(bold)['bold'], isTrue);
    final italic = _findTextOp(ops, 'itálico');
    expect(_attrsOf(italic)['italic'], isTrue);
    final underline = _findTextOp(ops, 'sublinhado');
    expect(_attrsOf(underline)['underline'], isTrue);
    final strike = _findTextOp(ops, 'riscado');
    expect(_attrsOf(strike)['strike'], isTrue);
    final link = _findTextOp(ops, 'Site');
    expect(_attrsOf(link)['link'], 'https://example.com/docs');
    final badLink = _findTextOp(ops, 'MauLink');
    expect(_attrsOf(badLink).containsKey('link'), isFalse);

    final itemA = _findTextOp(ops, 'Item A');
    expect(itemA, isNotNull);
    expect(
      ops.any(
        (op) =>
            op['insert'] == '\n' &&
            _attrsOf(op)['list'] == 'bullet' &&
            _attrsOf(op)['header'] == null,
      ),
      isTrue,
    );
    expect(
      ops.any(
        (op) =>
            op['insert'] == '\n' &&
            _attrsOf(op)['list'] == 'ordered' &&
            _attrsOf(op)['indent'] == 1,
      ),
      isTrue,
    );
    expect(
      ops.any(
        (op) => op['insert'] == '\n' && _attrsOf(op)['blockquote'] == true,
      ),
      isTrue,
    );
    expect(
      ops.any(
        (op) => op['insert'] == '\n' && _attrsOf(op)['code-block'] == true,
      ),
      isTrue,
    );

    final center = _findTextOp(ops, 'Central');
    expect(_attrsOf(center)['color'], '#ff0000');
    expect(_attrsOf(center)['background'], '#ffff00');
    expect(_attrsOf(center)['script'], 'super');
    expect(
      ops.any(
        (op) => op['insert'] == '\n' && _attrsOf(op)['align'] == 'center',
      ),
      isTrue,
    );
    expect(result.plainText, contains('Central\tcomTab'));

    expect(result.plainText, contains('Antes Inserido'));
    expect(result.plainText, isNot(contains('Removido')));

    final tables = _tableEmbeds(ops);
    expect(tables, hasLength(1));
    final table = NoteTable.tryDecode(
      (tables.single['insert'] as Map)[tableEmbedType],
    );
    expect(table, isNotNull);
    expect(table!.headerRow, isTrue);
    expect(table.rows, [
      ['Coluna A', 'Coluna B'],
      ['1', '2'],
    ]);

    final images = _imageEmbeds(ops);
    expect(images, hasLength(1));
    expect(
      (images.single['insert'] as Map)['image'],
      startsWith('data:image/png;base64,'),
    );

    // Document ends with a newline so Quill can always append content.
    expect(ops.last['insert'], isA<String>());
    expect((ops.last['insert'] as String).endsWith('\n'), isTrue);
  });

  test('extracts plain text without embedding images', () {
    final text = service.extractText(richDocx());
    expect(text, contains('Título Principal'));
    expect(text, contains('Negrito'));
    expect(text, contains('Coluna A'));
    expect(text, isNot(contains('data:image')));
  });

  test('handles empty paragraphs and a body without content', () {
    final empty = buildDocx(body: '');
    final result = service.parse(empty);
    expect(_decodeOps(result.deltaJson), [
      {'insert': '\n'},
    ]);

    final blanks = buildDocx(body: '<w:p/><w:p><w:r><w:t>Oi</w:t></w:r></w:p>');
    final blankOps = _decodeOps(service.parse(blanks).deltaJson);
    expect(blankOps.first['insert'], startsWith('\n'));
    expect(_findTextOp(blankOps, 'Oi'), isNotNull);
  });

  test('rejects invalid, missing and malformed packages', () {
    expect(
      () => service.parse(Uint8List.fromList([1, 2, 3, 4])),
      throwsA(isA<DocxException>()),
    );
    expect(() => service.parse(Uint8List(0)), throwsA(isA<DocxException>()));

    final withoutDocument = buildDocx(
      documentXml: '<w:document/>',
      rootRelsXml: '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>',
    );
    // The package has word/document.xml, but no w:body child.
    expect(() => service.parse(withoutDocument), throwsA(isA<DocxException>()));

    final malformedXml = buildDocx(documentXml: '<w:document>');
    expect(() => service.parse(malformedXml), throwsA(isA<DocxException>()));

    final notAZip = Uint8List.fromList(utf8.encode('not a docx'));
    expect(() => service.parse(notAZip), throwsA(isA<DocxException>()));
  });

  test('enforces file, entry and uncompressed size limits', () {
    final valid = richDocx();

    expect(
      () => const DocxService(maxFileBytes: 10).parse(valid),
      throwsA(
        isA<DocxException>().having(
          (error) => error.message,
          'message',
          contains('grande demais'),
        ),
      ),
    );
    expect(
      () => const DocxService(maxEntries: 2).parse(valid),
      throwsA(isA<DocxException>()),
    );
    expect(
      () => const DocxService(maxUncompressedBytes: 200).parse(valid),
      throwsA(isA<DocxException>()),
    );
  });

  test('skips images over the per-image and total limits', () {
    final singleImage = buildDocx(
      body:
          '<w:p>${docxImageRun('rIdImg')}</w:p><w:p><w:r><w:t>Texto</w:t></w:r></w:p>',
      documentRelsXml: docxRelsXml([
        '<Relationship Id="rIdImg" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>',
      ]),
      media: {'word/media/image1.png': tinyPngBytes},
    );
    final tooSmall = const DocxService(maxImageBytes: 10).parse(singleImage);
    expect(_imageEmbeds(_decodeOps(tooSmall.deltaJson)), isEmpty);
    expect(tooSmall.plainText, contains('Texto'));

    final totalLimit = const DocxService(maxTotalImageBytes: 10)
        .parse(singleImage);
    expect(_imageEmbeds(_decodeOps(totalLimit.deltaJson)), isEmpty);
  });

  test('normalizes relationship targets and ignores unsafe paths', () {
    // Root rels pointing to a custom main document path.
    final docx = buildDocx(
      documentXml: docxDocumentXml(
        '<w:p><w:r><w:t>Documento customizado</w:t></w:r></w:p>',
      ),
      rootRelsXml:
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="/word/document.xml"/>'
          '</Relationships>',
    );
    expect(service.extractText(docx), contains('Documento customizado'));
  });

  test('export produces a valid package and round-trips rich content', () {
    final table = NoteTable(
      rows: [
        ['Nome', 'Valor'],
        ['A', '1'],
        ['B', '2'],
      ],
    );
    final delta = jsonEncode([
      {
        'insert': 'Título & <Teste>\n',
        'attributes': {'header': 1},
      },
      {
        'insert': 'Negrito',
        'attributes': {'bold': true},
      },
      {'insert': ' '},
      {
        'insert': 'Itálico',
        'attributes': {'italic': true},
      },
      {'insert': ' '},
      {
        'insert': 'Sublinhado',
        'attributes': {'underline': true},
      },
      {'insert': ' '},
      {
        'insert': 'Riscado',
        'attributes': {'strike': true},
      },
      {'insert': ' '},
      {
        'insert': 'Link',
        'attributes': {'link': 'https://example.com/page?a=1&b=2'},
      },
      {
        'insert': '\n',
        'attributes': {'align': 'center'},
      },
      {'insert': 'Item bullet'},
      {
        'insert': '\n',
        'attributes': {'list': 'bullet'},
      },
      {'insert': 'Subitem'},
      {
        'insert': '\n',
        'attributes': {'list': 'ordered', 'indent': 1},
      },
      {'insert': 'Citação'},
      {
        'insert': '\n',
        'attributes': {'blockquote': true},
      },
      {'insert': 'codigo()'},
      {
        'insert': '\n',
        'attributes': {'code-block': true},
      },
      {
        'insert': 'Cor',
        'attributes': {
          'color': '#ff0000',
          'background': '#ffff00',
          'script': 'sub',
          'code': true,
        },
      },
      {'insert': '\tcom tab\n'},
      {
        'insert': {'image': buildImageDataUri('image/png', tinyPngBytes)},
      },
      {'insert': '\n'},
      {
        'insert': {tableEmbedType: table.encode()},
      },
      {'insert': '\n'},
      {'insert': 'Texto após tabela\n'},
      {
        'insert': {'encrypted_text': 'segredo'},
      },
      {'insert': '\n'},
    ]);

    final bytes = service.exportDelta(delta, title: 'Minha Nota');
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((file) => file.name).toSet();
    expect(
      names,
      containsAll({
        '[Content_Types].xml',
        '_rels/.rels',
        'word/document.xml',
        'word/_rels/document.xml.rels',
        'word/styles.xml',
        'word/numbering.xml',
        'docProps/core.xml',
        'word/media/image1.png',
      }),
    );
    String part(String name) {
      return utf8.decode(
        archive.files.firstWhere((file) => file.name == name).content,
      );
    }

    final document = XmlDocument.parse(part('word/document.xml'));
    expect(document.rootElement.name.local, 'document');
    final documentXml = part('word/document.xml');
    expect(documentXml, contains('Título &amp; &lt;Teste&gt;'));
    expect(documentXml, contains('w:val="Heading1"'));
    expect(documentXml, contains('w:val="Quote"'));
    expect(documentXml, contains('w:val="CodeBlock"'));
    expect(documentXml, contains('<w:numId w:val="1"/>'));
    expect(documentXml, contains('<w:numId w:val="2"/>'));
    expect(documentXml, contains('w:jc w:val="center"'));
    expect(documentXml, contains('<w:tblHeader/>'));
    expect(documentXml, contains('<a:blip r:embed="rId'));
    expect(part('docProps/core.xml'), contains('Minha Nota'));
    expect(
      part('word/_rels/document.xml.rels'),
      contains('https://example.com/page?a=1&amp;b=2'),
    );
    expect(
      part('word/_rels/document.xml.rels'),
      contains('Target="media/image1.png"'),
    );
    expect(part('[Content_Types].xml'), contains('image/png'));
    for (final file in archive.files) {
      if (file.name.endsWith('.xml') || file.name.endsWith('.rels')) {
        expect(
          () => XmlDocument.parse(utf8.decode(file.content)),
          returnsNormally,
          reason: '${file.name} must be well-formed XML',
        );
      }
    }
    expect(documentXml, isNot(contains('segredo')));
    expect(documentXml, contains('[texto criptografado]'));

    final roundTrip = service.parse(bytes);
    final ops = _decodeOps(roundTrip.deltaJson);
    expect(roundTrip.plainText, contains('Título & <Teste>'));
    expect(
      roundTrip.plainText,
      contains('Negrito Itálico Sublinhado Riscado Link'),
    );
    expect(roundTrip.plainText, contains('Item bullet'));
    expect(roundTrip.plainText, contains('Subitem'));
    expect(roundTrip.plainText, contains('Citação'));
    expect(roundTrip.plainText, contains('codigo()'));
    expect(roundTrip.plainText, contains('Cor\tcom tab'));
    expect(roundTrip.plainText, contains('Texto após tabela'));

    expect(_attrsOf(_findTextOp(ops, 'Negrito'))['bold'], isTrue);
    expect(_attrsOf(_findTextOp(ops, 'Itálico'))['italic'], isTrue);
    expect(_attrsOf(_findTextOp(ops, 'Sublinhado'))['underline'], isTrue);
    expect(_attrsOf(_findTextOp(ops, 'Riscado'))['strike'], isTrue);
    expect(
      _attrsOf(_findTextOp(ops, 'Link'))['link'],
      'https://example.com/page?a=1&b=2',
    );
    expect(_attrsOf(_findTextOp(ops, 'Cor'))['color'], '#ff0000');
    expect(_attrsOf(_findTextOp(ops, 'Cor'))['background'], '#ffff00');
    expect(_attrsOf(_findTextOp(ops, 'Cor'))['script'], 'sub');
    expect(_attrsOf(_findTextOp(ops, 'Cor'))['code'], isTrue);
    expect(ops.any((op) => _attrsOf(op)['header'] == 1), isTrue);
    expect(ops.any((op) => _attrsOf(op)['align'] == 'center'), isTrue);
    expect(ops.any((op) => _attrsOf(op)['list'] == 'bullet'), isTrue);
    expect(
      ops.any(
        (op) =>
            _attrsOf(op)['list'] == 'ordered' && _attrsOf(op)['indent'] == 1,
      ),
      isTrue,
    );
    expect(ops.any((op) => _attrsOf(op)['blockquote'] == true), isTrue);
    expect(ops.any((op) => _attrsOf(op)['code-block'] == true), isTrue);

    final tables = _tableEmbeds(ops);
    expect(tables, hasLength(1));
    final parsedTable = NoteTable.tryDecode(
      (tables.single['insert'] as Map)[tableEmbedType],
    );
    expect(parsedTable?.rows, table.rows);
    expect(parsedTable?.headerRow, isTrue);

    final images = _imageEmbeds(ops);
    expect(images, hasLength(1));
    expect(
      (images.single['insert'] as Map)['image'],
      startsWith('data:image/png;base64,'),
    );
  });

  test('export converts unsupported image formats and skips invalid ones', () {
    final image = img.Image(width: 2, height: 2);
    img.fill(image, color: img.ColorRgb8(255, 0, 0));
    final bmpBytes = Uint8List.fromList(img.encodeBmp(image));
    final delta = jsonEncode([
      {
        'insert': {'image': buildImageDataUri('image/bmp', bmpBytes)},
      },
      {'insert': '\n'},
    ]);
    final converted = service.exportDelta(delta);
    final convertedArchive = ZipDecoder().decodeBytes(converted);
    expect(
      convertedArchive.files.map((file) => file.name),
      contains('word/media/image1.png'),
    );
    expect(
      service.parse(converted).deltaJson,
      contains('data:image/png;base64,'),
    );

    final broken = jsonEncode([
      {
        'insert': {'image': 'data:image/png;base64,AAAA'},
      },
      {'insert': '\n'},
      {
        'insert': {'image': 'https://example.com/remote.png'},
      },
      {'insert': '\n'},
    ]);
    final exported = service.exportDelta(broken);
    final archive = ZipDecoder().decodeBytes(exported);
    expect(
      archive.files.where((file) => file.name.startsWith('word/media/')),
      isEmpty,
    );
    expect(
      utf8.decode(
        archive.files.firstWhere((f) => f.name == 'word/document.xml').content,
      ),
      contains('Imagem externa bloqueada'),
    );
  });

  test('export handles empty and invalid deltas', () {
    final empty = service.exportDelta(emptyDeltaJson);
    expect(service.parse(empty).plainText.trim(), isEmpty);

    expect(
      () => service.exportDelta('not json'),
      throwsA(isA<DocxException>()),
    );
    expect(
      () => service.exportDelta('{"insert":"oi"}'),
      throwsA(isA<DocxException>()),
    );
  });
}
