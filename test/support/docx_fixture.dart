import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Smallest valid PNG (1x1 pixel) used for embedded media fixtures.
final Uint8List tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

const String _wordNamespaces =
    'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
    'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
    'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
    'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
    'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"';

/// Wraps [body] in a WordprocessingML document root.
String docxDocumentXml(String body) {
  return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document $_wordNamespaces><w:body>$body</w:body></w:document>';
}

/// Renders an inline image run referencing [relationshipId].
String docxImageRun(String relationshipId, {String name = 'Imagem'}) {
  return '<w:r><w:drawing><wp:inline><wp:extent cx="9525" cy="9525"/>'
      '<wp:docPr id="1" name="$name"/>'
      '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
      '<pic:pic><pic:nvPicPr><pic:cNvPr id="1" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
      '<pic:blipFill><a:blip r:embed="$relationshipId"/></pic:blipFill>'
      '<pic:spPr/></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
}

/// Builds a `.docx` ZIP in memory for tests.
///
/// Pass either [documentXml] (a complete WordprocessingML document) or [body]
/// (WordprocessingML body content wrapped in a standard document). Additional
/// parts are added only when provided.
Uint8List buildDocx({
  String? documentXml,
  String? body,
  String? stylesXml,
  String? numberingXml,
  String? documentRelsXml,
  String? rootRelsXml,
  Map<String, List<int>> media = const {},
  List<(String, List<int>)> extraEntries = const [],
}) {
  final archive = Archive();
  void addText(String path, String content) {
    archive.add(ArchiveFile.string(path, content));
  }

  addText(
    '[Content_Types].xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Default Extension="png" ContentType="image/png"/>'
        '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
        '</Types>',
  );
  addText(
    '_rels/.rels',
    rootRelsXml ??
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
            '</Relationships>',
  );
  addText(
    'word/document.xml',
    documentXml ?? docxDocumentXml(body ?? '<w:p/>'),
  );
  if (stylesXml != null) {
    addText('word/styles.xml', stylesXml);
  }
  if (numberingXml != null) {
    addText('word/numbering.xml', numberingXml);
  }
  if (documentRelsXml != null) {
    addText('word/_rels/document.xml.rels', documentRelsXml);
  }
  for (final entry in media.entries) {
    archive.add(ArchiveFile.bytes(entry.key, entry.value));
  }
  for (final extra in extraEntries) {
    archive.add(ArchiveFile.bytes(extra.$1, extra.$2));
  }
  return ZipEncoder().encodeBytes(archive);
}

/// Wraps relationship entries in a `document.xml.rels` part.
String docxRelsXml(List<String> relationships) {
  return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '${relationships.join()}'
      '</Relationships>';
}
