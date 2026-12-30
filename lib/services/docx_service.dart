import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;
import 'package:xml/xml.dart';

import '../core/delta_utils.dart';
import '../core/note_table.dart';
import '../l10n/app_strings.dart';

const String _documentRelationshipType =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument';
const String _stylesRelationshipType =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles';
const String _numberingRelationshipType =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering';
const String _imageRelationshipType =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/image';
const String _hyperlinkRelationshipType =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink';
const String _corePropertiesRelationshipType =
    'http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties';

class DocxException implements Exception {
  const DocxException(this.message);

  final String message;

  @override
  String toString() => message;
}

class DocxParseResult {
  const DocxParseResult({required this.deltaJson, required this.plainText});

  final String deltaJson;
  final String plainText;
}

/// Reads and writes Word `.docx` files entirely on the device.
///
/// A `.docx` is a ZIP package with WordprocessingML parts. Reading only looks
/// at the main document, styles, numbering, relationships and referenced
/// media; macros, headers/footers, footnotes, comments and tracked deletions
/// are ignored. Limits guard against zip bombs and pathologically large
/// documents.
class DocxService {
  const DocxService({
    this.maxFileBytes = defaultMaxFileBytes,
    this.maxUncompressedBytes = defaultMaxUncompressedBytes,
    this.maxEntries = defaultMaxEntries,
    this.maxImageBytes = defaultMaxImageBytes,
    this.maxTotalImageBytes = defaultMaxTotalImageBytes,
  });

  static const String docxMimeType =
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document';

  static const int defaultMaxFileBytes = 50 * 1024 * 1024;
  static const int defaultMaxUncompressedBytes = 120 * 1024 * 1024;
  static const int defaultMaxEntries = 4096;
  static const int defaultMaxImageBytes = 8 * 1024 * 1024;
  static const int defaultMaxTotalImageBytes = 24 * 1024 * 1024;

  final int maxFileBytes;
  final int maxUncompressedBytes;
  final int maxEntries;
  final int maxImageBytes;
  final int maxTotalImageBytes;

  static bool isDocx({required String mimeType, required String name}) {
    final mime = mimeType.trim().toLowerCase();
    final lowerName = name.trim().toLowerCase();
    return mime == docxMimeType || lowerName.endsWith('.docx');
  }

  String get _corruptMessage => AppStrings.tr(
    'Não foi possível abrir o documento Word. O arquivo está corrompido ou não é um .docx válido.',
  );

  String get _tooLargeMessage => AppStrings.tr(
    'O documento Word é grande demais para abrir neste aparelho.',
  );

  /// Parses [bytes] into a Quill Delta and plain text.
  ///
  /// Set [includeImages] to false for search indexing and previews that only
  /// need text. Throws [DocxException] for invalid or oversized files.
  DocxParseResult parse(Uint8List bytes, {bool includeImages = true}) {
    if (bytes.isEmpty) {
      throw DocxException(_corruptMessage);
    }
    if (bytes.length > maxFileBytes) {
      throw DocxException(_tooLargeMessage);
    }
    final package = _DocxPackage.open(
      bytes,
      maxUncompressedBytes: maxUncompressedBytes,
      maxEntries: maxEntries,
      corruptMessage: _corruptMessage,
      tooLargeMessage: _tooLargeMessage,
    );
    final documentPath = package.mainDocumentPath(
      corruptMessage: _corruptMessage,
    );
    final documentXml = package.readXml(documentPath, _corruptMessage);
    final documentDir = _parentPath(documentPath);
    final rels = _DocxRelationships.parse(
      package.readOptionalXml(_relsPathFor(documentPath), _corruptMessage),
    );
    final styles = _DocxStyles.parse(
      package.readOptionalXml('word/styles.xml', _corruptMessage),
    );
    final numbering = _DocxNumbering.parse(
      package.readOptionalXml('word/numbering.xml', _corruptMessage),
    );
    final parser = _DocxParser(
      package: package,
      documentDir: documentDir,
      rels: rels,
      styles: styles,
      numbering: numbering,
      includeImages: includeImages,
      maxImageBytes: maxImageBytes,
      maxTotalImageBytes: maxTotalImageBytes,
    );
    final ops = parser.parseDocument(documentXml);
    final deltaJson = jsonEncode(ops);
    return DocxParseResult(
      deltaJson: deltaJson,
      plainText: plainTextFromDeltaJson(deltaJson),
    );
  }

  /// Converts a `.docx` attachment or file into a Quill Delta JSON string.
  String importDocx(Uint8List bytes) => parse(bytes).deltaJson;

  /// Extracts plain text for search indexing.
  String extractText(Uint8List bytes) =>
      parse(bytes, includeImages: false).plainText;

  /// Builds a Word `.docx` package from a note's Delta JSON.
  ///
  /// Throws [DocxException] when the note content cannot be parsed.
  Uint8List exportDelta(String deltaJson, {String? title}) {
    List<dynamic> ops;
    try {
      final decoded = jsonDecode(deltaJsonForExport(deltaJson));
      if (decoded is! List) {
        throw const FormatException();
      }
      ops = decoded;
    } on Object {
      throw DocxException(AppStrings.tr('Conteúdo da nota inválido.'));
    }
    final writer = _DocxWriter(
      title: title ?? AppStrings.tr('Nota'),
      maxImageBytes: maxImageBytes,
    );
    writer.addOperations(ops);
    return writer.build();
  }
}

/// Opened ZIP package with normalized, lowercased part names.
class _DocxPackage {
  _DocxPackage(this._files);

  final Map<String, ArchiveFile> _files;

  static _DocxPackage open(
    Uint8List bytes, {
    required int maxUncompressedBytes,
    required int maxEntries,
    required String corruptMessage,
    required String tooLargeMessage,
  }) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on Object {
      throw DocxException(corruptMessage);
    }
    if (archive.length > maxEntries) {
      throw DocxException(tooLargeMessage);
    }
    var total = 0;
    final files = <String, ArchiveFile>{};
    for (final entry in archive) {
      if (!entry.isFile) {
        continue;
      }
      final size = entry.size;
      if (size < 0) {
        throw DocxException(corruptMessage);
      }
      total += size;
      if (size > maxUncompressedBytes || total > maxUncompressedBytes) {
        throw DocxException(tooLargeMessage);
      }
      final name = _normalizePartName(entry.name);
      if (name.isEmpty || name.contains('..')) {
        continue;
      }
      files[name] = entry;
    }
    if (files.isEmpty) {
      throw DocxException(corruptMessage);
    }
    return _DocxPackage(files);
  }

  ArchiveFile? entry(String path) => _files[_normalizePartName(path)];

  String mainDocumentPath({required String corruptMessage}) {
    final rootRels = readOptionalXml('_rels/.rels', corruptMessage);
    if (rootRels != null) {
      for (final element in rootRels.descendantElements) {
        if (element.name.local != 'Relationship') {
          continue;
        }
        final type = _xmlAttribute(element, 'Type') ?? '';
        if (!type.endsWith('/officeDocument')) {
          continue;
        }
        final target = _xmlAttribute(element, 'Target');
        final resolved = _resolvePartTarget('', target);
        if (resolved != null && entry(resolved) != null) {
          return resolved;
        }
      }
    }
    if (entry('word/document.xml') != null) {
      return 'word/document.xml';
    }
    throw DocxException(corruptMessage);
  }

  String? readText(
    String path,
    String corruptMessage, {
    int limit = 32 * 1024 * 1024,
  }) {
    final file = entry(path);
    if (file == null) {
      return null;
    }
    if (file.size > limit) {
      throw DocxException(
        AppStrings.tr(
          'O documento Word é grande demais para abrir neste aparelho.',
        ),
      );
    }
    Uint8List? bytes;
    try {
      bytes = file.readBytes();
    } on Object {
      throw DocxException(corruptMessage);
    }
    if (bytes == null) {
      throw DocxException(corruptMessage);
    }
    try {
      var text = utf8.decode(bytes);
      if (text.startsWith('\uFEFF')) {
        text = text.substring(1);
      }
      return text;
    } on FormatException {
      throw DocxException(corruptMessage);
    }
  }

  XmlDocument readXml(String path, String corruptMessage) {
    final text = readText(path, corruptMessage);
    if (text == null) {
      throw DocxException(corruptMessage);
    }
    return _parseXml(text, corruptMessage);
  }

  XmlDocument? readOptionalXml(String path, String corruptMessage) {
    final text = readText(path, corruptMessage);
    return text == null ? null : _parseXml(text, corruptMessage);
  }
}

XmlDocument _parseXml(String text, String corruptMessage) {
  try {
    return XmlDocument.parse(text);
  } on Object {
    throw DocxException(corruptMessage);
  }
}

String _normalizePartName(String name) {
  var value = name.replaceAll('\\', '/');
  while (value.startsWith('/')) {
    value = value.substring(1);
  }
  return value.toLowerCase();
}

String _parentPath(String path) {
  final slash = path.lastIndexOf('/');
  return slash <= 0 ? '' : path.substring(0, slash);
}

String _relsPathFor(String partPath) {
  final parent = _parentPath(partPath);
  final name = partPath.substring(partPath.lastIndexOf('/') + 1);
  return parent.isEmpty ? '_rels/$name.rels' : '$parent/_rels/$name.rels';
}

String? _resolvePartTarget(String baseDir, String? target) {
  if (target == null) {
    return null;
  }
  var value = target.trim().replaceAll('\\', '/');
  if (value.isEmpty) {
    return null;
  }
  if (value.startsWith('/')) {
    value = value.substring(1);
    baseDir = '';
  }
  final segments = <String>[];
  if (baseDir.isNotEmpty) {
    segments.addAll(baseDir.split('/'));
  }
  for (final part in value.split('/')) {
    if (part.isEmpty || part == '.') {
      continue;
    }
    if (part == '..') {
      if (segments.isEmpty) {
        return null;
      }
      segments.removeLast();
      continue;
    }
    segments.add(part);
  }
  return segments.isEmpty ? null : segments.join('/').toLowerCase();
}

String? _xmlAttribute(XmlElement element, String localName) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == localName) {
      return attribute.value;
    }
  }
  return null;
}

String? _xmlAttributeOfChild(
  XmlElement parent,
  String childLocalName,
  String attributeLocalName,
) {
  final child = _firstChild(parent, childLocalName);
  return child == null ? null : _xmlAttribute(child, attributeLocalName);
}

XmlElement? _firstChild(XmlElement element, String localName) {
  for (final child in element.childElements) {
    if (child.name.local == localName) {
      return child;
    }
  }
  return null;
}

Iterable<XmlElement> _childrenNamed(XmlElement element, String localName) {
  return element.childElements.where((child) => child.name.local == localName);
}

bool _isOn(XmlElement? element) {
  if (element == null) {
    return false;
  }
  final value = _xmlAttribute(element, 'val');
  if (value == null) {
    return true;
  }
  final lower = value.trim().toLowerCase();
  return lower != '0' && lower != 'false' && lower != 'off' && lower != 'none';
}

String? _parseHexColor(String? raw) {
  if (raw == null) {
    return null;
  }
  var hex = raw.trim().replaceFirst('#', '').toUpperCase();
  if (hex.length == 3) {
    hex = hex.split('').map((char) => '$char$char').join();
  }
  if (!RegExp(r'^[0-9A-F]{6}$').hasMatch(hex)) {
    return null;
  }
  return '#${hex.toLowerCase()}';
}

String? _sniffImageMime(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'image/png';
  }
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'image/jpeg';
  }
  if (bytes.length >= 6 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38 &&
      (bytes[4] == 0x37 || bytes[4] == 0x39) &&
      bytes[5] == 0x61) {
    return 'image/gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  return null;
}

class _DocxRelationship {
  const _DocxRelationship({
    required this.id,
    required this.type,
    required this.target,
    required this.external,
  });

  final String id;
  final String type;
  final String target;
  final bool external;
}

class _DocxRelationships {
  const _DocxRelationships(this._byId);

  static const empty = _DocxRelationships(<String, _DocxRelationship>{});

  final Map<String, _DocxRelationship> _byId;

  static _DocxRelationships parse(XmlDocument? document) {
    if (document == null) {
      return empty;
    }
    final byId = <String, _DocxRelationship>{};
    for (final element in document.descendantElements) {
      if (element.name.local != 'Relationship') {
        continue;
      }
      final id = _xmlAttribute(element, 'Id');
      final target = _xmlAttribute(element, 'Target');
      if (id == null || target == null) {
        continue;
      }
      final external =
          (_xmlAttribute(element, 'TargetMode') ?? '').toLowerCase() ==
          'external';
      byId[id] = _DocxRelationship(
        id: id,
        type: _xmlAttribute(element, 'Type') ?? '',
        target: target,
        external: external,
      );
    }
    return _DocxRelationships(byId);
  }

  _DocxRelationship? byId(String? id) => id == null ? null : _byId[id];

  String? hyperlinkTarget(String? id) => byId(id)?.target;

  String? imagePath(String? id, String documentDir) {
    final rel = byId(id);
    if (rel == null || rel.external) {
      return null;
    }
    return _resolvePartTarget(documentDir, rel.target);
  }
}

class _BlockStyle {
  const _BlockStyle({this.headingLevel, this.quote = false, this.code = false});

  final int? headingLevel;
  final bool quote;
  final bool code;

  static const normal = _BlockStyle();
  static const quoteStyle = _BlockStyle(quote: true);
  static const codeStyle = _BlockStyle(code: true);

  static _BlockStyle heading(int level) {
    final clamped = level.clamp(1, 6);
    return _BlockStyle(headingLevel: clamped);
  }

  _BlockStyle merge(_BlockStyle other) {
    if (other.headingLevel != null) {
      return other;
    }
    if (other.quote) {
      return quoteStyle;
    }
    if (other.code) {
      return codeStyle;
    }
    return this;
  }
}

_BlockStyle _classifyStyle(String raw) {
  final value = raw.trim().toLowerCase();
  if (value.isEmpty) {
    return _BlockStyle.normal;
  }
  if (value == 'title' || value == 'título' || value == 'titulo') {
    return _BlockStyle.heading(1);
  }
  if (value == 'subtitle' || value == 'subtítulo' || value == 'subtitulo') {
    return _BlockStyle.heading(2);
  }
  final headingMatch = RegExp(
    r'^(?:heading|t[ií]tulo|titulo|ttulo|h)\s*([1-6])$',
  ).firstMatch(value);
  if (headingMatch != null) {
    return _BlockStyle.heading(int.parse(headingMatch.group(1)!));
  }
  if (value.contains('quote') ||
      value.contains('citation') ||
      value.contains('citação') ||
      value.contains('citacao')) {
    return _BlockStyle.quoteStyle;
  }
  if (value == 'code' ||
      value == 'code block' ||
      value == 'código' ||
      value == 'codigo' ||
      value.contains('preformatted')) {
    return _BlockStyle.codeStyle;
  }
  return _BlockStyle.normal;
}

class _DocxStyles {
  const _DocxStyles(this._byId);

  final Map<String, _BlockStyle> _byId;

  static _DocxStyles parse(XmlDocument? document) {
    if (document == null) {
      return const _DocxStyles(<String, _BlockStyle>{});
    }
    final byId = <String, _BlockStyle>{};
    for (final element in document.descendantElements) {
      if (element.name.local != 'style') {
        continue;
      }
      final type = (_xmlAttribute(element, 'type') ?? '').toLowerCase();
      if (type.isNotEmpty && type != 'paragraph') {
        continue;
      }
      final styleId = _xmlAttribute(element, 'styleId');
      if (styleId == null || styleId.isEmpty) {
        continue;
      }
      final name = _xmlAttributeOfChild(element, 'name', 'val') ?? '';
      final resolved = _classifyStyle(name).merge(_classifyStyle(styleId));
      if (resolved.headingLevel != null || resolved.quote || resolved.code) {
        byId[styleId.toLowerCase()] = resolved;
        if (name.isNotEmpty) {
          byId[name.toLowerCase()] = resolved;
        }
      }
    }
    return _DocxStyles(byId);
  }

  _BlockStyle resolve(String styleId) {
    return _byId[styleId.trim().toLowerCase()] ?? _classifyStyle(styleId);
  }
}

class _DocxNumbering {
  const _DocxNumbering(this._formatsByNumId);

  final Map<String, Map<int, String>> _formatsByNumId;

  static _DocxNumbering parse(XmlDocument? document) {
    if (document == null) {
      return const _DocxNumbering(<String, Map<int, String>>{});
    }
    final abstractFormats = <String, Map<int, String>>{};
    final numToAbstract = <String, String>{};
    for (final element in document.descendantElements) {
      final local = element.name.local;
      if (local == 'abstractNum') {
        final id = _xmlAttribute(element, 'abstractNumId');
        if (id == null) {
          continue;
        }
        final levels = <int, String>{};
        for (final level in _childrenNamed(element, 'lvl')) {
          final ilvl = int.tryParse(_xmlAttribute(level, 'ilvl') ?? '');
          final format = _xmlAttributeOfChild(level, 'numFmt', 'val');
          if (ilvl != null && format != null) {
            levels[ilvl] = format.toLowerCase();
          }
        }
        abstractFormats[id] = levels;
      } else if (local == 'num') {
        final numId = _xmlAttribute(element, 'numId');
        final abstractId = _xmlAttributeOfChild(
          element,
          'abstractNumId',
          'val',
        );
        if (numId != null && abstractId != null) {
          numToAbstract[numId] = abstractId;
        }
      }
    }
    final formats = <String, Map<int, String>>{};
    for (final entry in numToAbstract.entries) {
      final levels = abstractFormats[entry.value];
      if (levels != null) {
        formats[entry.key] = levels;
      }
    }
    return _DocxNumbering(formats);
  }

  /// Returns `bullet` or `ordered` for a numbering reference, or null when
  /// the reference does not exist or disables numbering.
  String? listType(String? numId, int level) {
    if (numId == null) {
      return null;
    }
    final levels = _formatsByNumId[numId];
    if (levels == null) {
      return null;
    }
    final format =
        levels[level] ?? (levels.isEmpty ? null : levels.values.first);
    if (format == null || format == 'none') {
      return null;
    }
    return format == 'bullet' ? 'bullet' : 'ordered';
  }
}

class _DeltaAccumulator {
  final List<Map<String, dynamic>> ops = [];

  void addText(String text, Map<String, dynamic> attributes) {
    if (text.isEmpty) {
      return;
    }
    if (ops.isNotEmpty) {
      final last = ops.last;
      final insert = last['insert'];
      if (insert is String && _sameAttributes(last['attributes'], attributes)) {
        last['insert'] = '$insert$text';
        return;
      }
    }
    ops.add({
      'insert': text,
      if (attributes.isNotEmpty)
        'attributes': Map<String, dynamic>.from(attributes),
    });
  }

  void addEmbed(String type, String data) {
    ops.add({
      'insert': {type: data},
    });
  }

  void endLine(Map<String, dynamic> attributes) {
    addText('\n', attributes);
  }

  bool get endsWithNewline {
    if (ops.isEmpty) {
      return false;
    }
    final insert = ops.last['insert'];
    return insert is String && insert.endsWith('\n');
  }

  bool get endsWithEmbed {
    return ops.isNotEmpty && ops.last['insert'] is Map;
  }

  List<Map<String, dynamic>> finish() {
    if (ops.isEmpty) {
      return [
        {'insert': '\n'},
      ];
    }
    if (endsWithEmbed) {
      endLine(const {});
    }
    if (!endsWithNewline) {
      endLine(const {});
    }
    return ops;
  }
}

bool _sameAttributes(Object? first, Object? second) {
  final a = first is Map ? first : const <Object?, Object?>{};
  final b = second is Map ? second : const <Object?, Object?>{};
  if (a.length != b.length) {
    return false;
  }
  for (final entry in a.entries) {
    if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}

class _DocxParser {
  _DocxParser({
    required this.package,
    required this.documentDir,
    required this.rels,
    required this.styles,
    required this.numbering,
    required this.includeImages,
    required this.maxImageBytes,
    required this.maxTotalImageBytes,
  });

  final _DocxPackage package;
  final String documentDir;
  final _DocxRelationships rels;
  final _DocxStyles styles;
  final _DocxNumbering numbering;
  final bool includeImages;
  final int maxImageBytes;
  final int maxTotalImageBytes;

  final _DeltaAccumulator _delta = _DeltaAccumulator();
  final Map<String, String?> _imageCache = {};
  int _totalImageBytes = 0;

  List<Map<String, dynamic>> parseDocument(XmlDocument document) {
    final root = document.rootElement;
    final body = _firstChild(root, 'body');
    if (body == null) {
      throw DocxException(
        AppStrings.tr(
          'Não foi possível abrir o documento Word. O arquivo está corrompido ou não é um .docx válido.',
        ),
      );
    }
    _parseBlocks(body);
    return _delta.finish();
  }

  void _parseBlocks(XmlElement container) {
    for (final child in container.childElements) {
      switch (child.name.local) {
        case 'p':
          _parseParagraph(child);
        case 'tbl':
          _parseTable(child);
        case 'sdt':
          final content = _firstChild(child, 'sdtContent');
          if (content != null) {
            _parseBlocks(content);
          }
        case 'customXml':
        case 'ins':
        case 'moveTo':
          _parseBlocks(child);
      }
    }
  }

  void _parseParagraph(XmlElement paragraph) {
    final block = _paragraphBlock(paragraph);
    final tokens = <_InlineToken>[];
    _walkInline(paragraph, null, tokens);
    final blockAttributes = block.attributes;

    var hasPendingText = false;
    var lastWasImageLine = false;
    var hasAnyContent = false;

    void endCurrentLine(Map<String, dynamic> attributes) {
      _delta.endLine(attributes);
      hasPendingText = false;
    }

    void addTextToken(String text, Map<String, dynamic> attributes) {
      if (text.isEmpty) {
        return;
      }
      hasAnyContent = true;
      final pieces = text.split('\n');
      for (var index = 0; index < pieces.length; index++) {
        final piece = pieces[index];
        if (piece.isNotEmpty) {
          _delta.addText(
            piece,
            attributes.isEmpty
                ? const <String, dynamic>{}
                : Map<String, dynamic>.from(attributes),
          );
          hasPendingText = true;
          lastWasImageLine = false;
        }
        if (index < pieces.length - 1) {
          endCurrentLine(blockAttributes);
          lastWasImageLine = false;
        }
      }
    }

    for (final token in tokens) {
      if (token.isImage) {
        if (hasPendingText) {
          endCurrentLine(blockAttributes);
        }
        _delta.addEmbed('image', token.text!);
        _delta.endLine(const {});
        lastWasImageLine = true;
        hasAnyContent = true;
      } else {
        addTextToken(token.text!, token.attributes);
      }
    }

    if (!hasAnyContent || hasPendingText || !lastWasImageLine) {
      endCurrentLine(blockAttributes);
    }
  }

  _ParagraphBlock _paragraphBlock(XmlElement paragraph) {
    final properties = _firstChild(paragraph, 'pPr');
    final attributes = <String, dynamic>{};
    if (properties == null) {
      return _ParagraphBlock(attributes);
    }
    var style = _BlockStyle.normal;
    final styleId = _xmlAttributeOfChild(properties, 'pStyle', 'val');
    if (styleId != null && styleId.isNotEmpty) {
      style = styles.resolve(styleId);
    }
    if (style.headingLevel == null) {
      final outline = _xmlAttributeOfChild(properties, 'outlineLvl', 'val');
      final level = int.tryParse(outline ?? '');
      if (level != null && level >= 0 && level <= 5) {
        style = _BlockStyle.heading(level + 1);
      }
    }
    if (style.headingLevel != null) {
      attributes['header'] = style.headingLevel;
    } else if (style.quote) {
      attributes['blockquote'] = true;
    } else if (style.code) {
      attributes['code-block'] = true;
    }
    final alignment = _xmlAttributeOfChild(
      properties,
      'jc',
      'val',
    )?.toLowerCase();
    switch (alignment) {
      case 'center':
        attributes['align'] = 'center';
      case 'right':
      case 'end':
        attributes['align'] = 'right';
      case 'both':
      case 'distribute':
        attributes['align'] = 'justify';
    }
    final numberProperties = _firstChild(properties, 'numPr');
    if (numberProperties != null) {
      final numId = _xmlAttributeOfChild(numberProperties, 'numId', 'val');
      final level =
          int.tryParse(
            _xmlAttributeOfChild(numberProperties, 'ilvl', 'val') ?? '',
          ) ??
          0;
      final listType = numbering.listType(numId, level);
      if (listType != null) {
        attributes['list'] = listType;
        if (level > 0) {
          attributes['indent'] = level.clamp(1, 8);
        }
      }
    }
    return _ParagraphBlock(attributes);
  }

  void _walkInline(XmlElement parent, String? link, List<_InlineToken> tokens) {
    for (final child in parent.childElements) {
      switch (child.name.local) {
        case 'r':
          _parseRun(child, link, tokens);
        case 'hyperlink':
          final relId = _xmlAttribute(child, 'id');
          final target = rels.hyperlinkTarget(relId);
          final allowed = target != null && isAllowedLinkUrl(target)
              ? target
              : null;
          _walkInline(child, allowed, tokens);
        case 'ins':
        case 'smartTag':
        case 'fldSimple':
        case 'customXml':
        case 'sdtContent':
          _walkInline(child, link, tokens);
        case 'sdt':
          final content = _firstChild(child, 'sdtContent');
          if (content != null) {
            _walkInline(content, link, tokens);
          }
        case 'del':
        case 'moveFrom':
        case 'pPr':
        case 'bookmarkStart':
        case 'bookmarkEnd':
        case 'proofErr':
        case 'commentRangeStart':
        case 'commentRangeEnd':
          // Deletions and formatting/bookmark markers have no visible text.
          break;
      }
    }
  }

  void _parseRun(XmlElement run, String? link, List<_InlineToken> tokens) {
    final attributes = <String, dynamic>{};
    final properties = _firstChild(run, 'rPr');
    if (properties != null) {
      if (_isOn(_firstChild(properties, 'b'))) {
        attributes['bold'] = true;
      }
      if (_isOn(_firstChild(properties, 'i'))) {
        attributes['italic'] = true;
      }
      final underline = _firstChild(properties, 'u');
      if (underline != null &&
          (_xmlAttribute(underline, 'val') ?? '').toLowerCase() != 'none') {
        attributes['underline'] = true;
      }
      if (_isOn(_firstChild(properties, 'strike')) ||
          _isOn(_firstChild(properties, 'dstrike'))) {
        attributes['strike'] = true;
      }
      final runStyle = _xmlAttributeOfChild(
        properties,
        'rStyle',
        'val',
      )?.toLowerCase();
      if (runStyle != null && runStyle.contains('code')) {
        attributes['code'] = true;
      }
      final color = _parseHexColor(
        _xmlAttributeOfChild(properties, 'color', 'val'),
      );
      if (color != null) {
        attributes['color'] = color;
      }
      final shading = _firstChild(properties, 'shd');
      if (shading != null) {
        final background = _parseHexColor(_xmlAttribute(shading, 'fill'));
        if (background != null && background != '#ffffff') {
          attributes['background'] = background;
        }
      }
      final verticalAlign = _xmlAttributeOfChild(
        properties,
        'vertAlign',
        'val',
      )?.toLowerCase();
      if (verticalAlign == 'superscript') {
        attributes['script'] = 'super';
      } else if (verticalAlign == 'subscript') {
        attributes['script'] = 'sub';
      }
    }
    if (link != null) {
      attributes['link'] = link;
    }
    for (final child in run.childElements) {
      switch (child.name.local) {
        case 't':
          _addText(tokens, child.innerText, attributes);
        case 'tab':
          _addText(tokens, '\t', attributes);
        case 'br':
        case 'cr':
          _addText(tokens, '\n', attributes);
        case 'noBreakHyphen':
          _addText(tokens, '-', attributes);
        case 'drawing':
          final embedId = _findEmbeddedImageId(child, 'embed');
          _addImage(tokens, embedId);
        case 'pict':
          final embedId = _findEmbeddedImageId(child, 'id');
          _addImage(tokens, embedId);
        case 'rPr':
        case 'instrText':
        case 'delText':
        case 'fldChar':
        case 'softHyphen':
        case 'lastRenderedPageBreak':
        case 'sym':
        case 'footnoteReference':
        case 'endnoteReference':
        case 'commentReference':
          break;
      }
    }
  }

  void _addText(
    List<_InlineToken> tokens,
    String text,
    Map<String, dynamic> attributes,
  ) {
    if (text.isEmpty) {
      return;
    }
    tokens.add(
      _InlineToken.text(
        text,
        attributes.isEmpty
            ? const <String, dynamic>{}
            : Map<String, dynamic>.from(attributes),
      ),
    );
  }

  String? _findEmbeddedImageId(XmlElement element, String attributeLocalName) {
    String? result;
    void visit(XmlElement node) {
      if (result != null) {
        return;
      }
      final local = node.name.local;
      if (local == 'blip' || local == 'imagedata') {
        final strict = local == 'blip' ? 'embed' : 'id';
        final value =
            _xmlAttribute(node, strict) ??
            _xmlAttribute(node, attributeLocalName);
        if (value != null && value.isNotEmpty) {
          result = value;
          return;
        }
      }
      for (final child in node.childElements) {
        visit(child);
      }
    }

    visit(element);
    return result;
  }

  void _addImage(List<_InlineToken> tokens, String? relationshipId) {
    if (!includeImages || relationshipId == null) {
      return;
    }
    final path = rels.imagePath(relationshipId, documentDir);
    if (path == null) {
      return;
    }
    final cached = _imageCache.containsKey(path);
    final dataUri = _imageCache[path];
    if (cached) {
      if (dataUri != null) {
        tokens.add(_InlineToken.image(dataUri));
      }
      return;
    }
    final entry = package.entry(path);
    if (entry == null ||
        entry.size <= 0 ||
        entry.size > maxImageBytes ||
        _totalImageBytes + entry.size > maxTotalImageBytes) {
      _imageCache[path] = null;
      return;
    }
    Uint8List? bytes;
    try {
      bytes = entry.readBytes();
    } on Object {
      _imageCache[path] = null;
      return;
    }
    if (bytes == null || bytes.isEmpty || bytes.length > maxImageBytes) {
      _imageCache[path] = null;
      return;
    }
    final mime = _sniffImageMime(bytes);
    if (mime == null) {
      _imageCache[path] = null;
      return;
    }
    _totalImageBytes += bytes.length;
    final uri = buildImageDataUri(mime, bytes);
    _imageCache[path] = uri;
    tokens.add(_InlineToken.image(uri));
  }

  void _parseTable(XmlElement table) {
    final rows = <List<String>>[];
    var headerRow = false;
    for (final row in _childrenNamed(table, 'tr')) {
      final rowProperties = _firstChild(row, 'trPr');
      if (rowProperties != null &&
          _isOn(_firstChild(rowProperties, 'tblHeader'))) {
        if (rows.isEmpty) {
          headerRow = true;
        }
      }
      final cells = <String>[];
      for (final cell in _childrenNamed(row, 'tc')) {
        cells.add(_cellText(cell));
      }
      if (cells.isNotEmpty) {
        rows.add(cells);
      }
    }
    if (rows.isEmpty) {
      return;
    }
    final NoteTable noteTable;
    try {
      noteTable = NoteTable(rows: rows, headerRow: headerRow);
    } on ArgumentError {
      return;
    }
    if (!_delta.endsWithNewline) {
      _delta.endLine(const {});
    }
    _delta.addEmbed(tableEmbedType, noteTable.encode());
    _delta.endLine(const {});
  }

  String _cellText(XmlElement cell) {
    final paragraphs = <String>[];
    void collect(XmlElement container) {
      for (final child in container.childElements) {
        switch (child.name.local) {
          case 'p':
            paragraphs.add(_plainTextOfParagraph(child));
          case 'sdt':
            final content = _firstChild(child, 'sdtContent');
            if (content != null) {
              collect(content);
            }
          case 'ins':
          case 'customXml':
            collect(child);
        }
      }
    }

    collect(cell);
    return paragraphs.join('\n').trim();
  }

  String _plainTextOfParagraph(XmlElement paragraph) {
    final buffer = StringBuffer();
    void walk(XmlElement parent) {
      for (final child in parent.childElements) {
        switch (child.name.local) {
          case 'r':
            for (final runChild in child.childElements) {
              switch (runChild.name.local) {
                case 't':
                  buffer.write(runChild.innerText);
                case 'tab':
                  buffer.write('\t');
                case 'br':
                case 'cr':
                  buffer.write('\n');
                case 'noBreakHyphen':
                  buffer.write('-');
              }
            }
          case 'hyperlink':
          case 'ins':
          case 'smartTag':
          case 'fldSimple':
          case 'customXml':
          case 'sdtContent':
            walk(child);
          case 'sdt':
            final content = _firstChild(child, 'sdtContent');
            if (content != null) {
              walk(content);
            }
          case 'del':
          case 'moveFrom':
          case 'pPr':
            break;
        }
      }
    }

    walk(paragraph);
    return buffer.toString();
  }
}

class _ParagraphBlock {
  const _ParagraphBlock(this.attributes);

  final Map<String, dynamic> attributes;
}

class _InlineToken {
  const _InlineToken.text(this.text, this.attributes) : isImage = false;
  const _InlineToken.image(this.text)
    : attributes = const <String, dynamic>{},
      isImage = true;

  final String? text;
  final Map<String, dynamic> attributes;
  final bool isImage;
}

// --- DOCX export -----------------------------------------------------------

class _DocxWriter {
  _DocxWriter({required this.title, required this.maxImageBytes});

  final String title;
  final int maxImageBytes;

  final StringBuffer _body = StringBuffer();
  final List<_ExportRun> _pending = [];
  final Map<String, _ExportImage> _imagesByUri = {};
  final List<_ExportImage> _images = [];
  final List<_ExportRelationship> _relationships = [
    const _ExportRelationship(
      id: 'rId1',
      type: _stylesRelationshipType,
      target: 'styles.xml',
    ),
    const _ExportRelationship(
      id: 'rId2',
      type: _numberingRelationshipType,
      target: 'numbering.xml',
    ),
  ];
  final Map<String, String> _hyperlinkIds = {};
  int _nextRelationshipId = 3;
  int _nextDrawingId = 1;
  bool _skipNextEmptyLine = false;
  bool _lastBlockWasTable = false;
  bool _wroteBlock = false;

  void addOperations(List<dynamic> ops) {
    for (final raw in ops) {
      if (raw is! Map) {
        continue;
      }
      final insert = raw['insert'];
      final attributes = _attributes(raw['attributes']);
      if (insert is String) {
        _addText(insert, attributes);
      } else if (insert is Map) {
        if (insert.containsKey(tableEmbedType)) {
          final table = NoteTable.tryDecode(insert[tableEmbedType]);
          if (table != null) {
            _addTable(table);
          }
        } else if (insert['image'] is String) {
          _addImage(insert['image'] as String);
        } else {
          _addText(AppStrings.tr('[conteúdo não suportado]'), const {});
        }
      }
    }
    if (_pending.isNotEmpty) {
      _writeParagraph(const {});
    }
  }

  Map<String, dynamic> _attributes(Object? raw) {
    if (raw is! Map) {
      return const <String, dynamic>{};
    }
    return raw.map((key, value) => MapEntry('$key', value));
  }

  void _addText(String text, Map<String, dynamic> attributes) {
    var value = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (value.isEmpty) {
      return;
    }
    if (_skipNextEmptyLine && _pending.isEmpty) {
      if (value.startsWith('\n') && !_hasBlockAttributes(attributes)) {
        value = value.substring(1);
      }
      _skipNextEmptyLine = false;
      if (value.isEmpty) {
        return;
      }
    }
    final pieces = value.split('\n');
    for (var index = 0; index < pieces.length; index++) {
      final piece = pieces[index];
      if (piece.isNotEmpty) {
        _pending.add(_ExportRun.text(piece, attributes));
      }
      if (index < pieces.length - 1) {
        _writeParagraph(attributes);
      }
    }
  }

  bool _hasBlockAttributes(Map<String, dynamic> attributes) {
    return attributes.containsKey('header') ||
        attributes.containsKey('list') ||
        attributes.containsKey('blockquote') ||
        attributes.containsKey('code-block') ||
        attributes.containsKey('align') ||
        attributes.containsKey('indent');
  }

  void _addTable(NoteTable table) {
    if (_pending.isNotEmpty) {
      _writeParagraph(const {});
    }
    _writeTable(table);
    _skipNextEmptyLine = true;
  }

  void _addImage(String dataUri) {
    final image = _imageFor(dataUri);
    if (image == null) {
      _pending.add(
        _ExportRun.text(
          AppStrings.tr('Imagem incorporada inválida'),
          const <String, dynamic>{},
        ),
      );
      return;
    }
    _pending.add(_ExportRun.image(image));
  }

  _ExportImage? _imageFor(String dataUri) {
    if (_imagesByUri.containsKey(dataUri)) {
      return _imagesByUri[dataUri];
    }
    final mime = dataUriMimeType(dataUri);
    final bytes = decodeDataUriBytes(dataUri);
    if (mime == null || bytes == null || bytes.isEmpty) {
      return null;
    }
    if (bytes.length > maxImageBytes) {
      return null;
    }
    final decoded = img.decodeImage(bytes);
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }
    Uint8List outputBytes;
    String extension;
    String outputMime;
    if (mime == 'image/png') {
      outputBytes = bytes;
      extension = 'png';
      outputMime = 'image/png';
    } else if (mime == 'image/jpeg' || mime == 'image/jpg') {
      outputBytes = bytes;
      extension = 'jpeg';
      outputMime = 'image/jpeg';
    } else if (mime == 'image/gif') {
      outputBytes = bytes;
      extension = 'gif';
      outputMime = 'image/gif';
    } else {
      try {
        outputBytes = img.encodePng(decoded);
      } on Object {
        return null;
      }
      extension = 'png';
      outputMime = 'image/png';
    }
    final mediaName = 'image${_images.length + 1}.$extension';
    final relationshipId = _nextRelationship();
    _relationships.add(
      _ExportRelationship(
        id: relationshipId,
        type: _imageRelationshipType,
        target: 'media/$mediaName',
      ),
    );
    const emuPerPixel = 9525;
    const maxWidthEmu = 6 * 914400;
    var cx = decoded.width * emuPerPixel;
    var cy = decoded.height * emuPerPixel;
    if (cx > maxWidthEmu) {
      final scale = maxWidthEmu / cx;
      cx = maxWidthEmu;
      cy = (cy * scale).round();
    }
    if (cy <= 0) {
      cy = emuPerPixel;
    }
    final image = _ExportImage(
      bytes: outputBytes,
      extension: extension,
      mimeType: outputMime,
      mediaName: mediaName,
      relationshipId: relationshipId,
      widthEmu: cx,
      heightEmu: cy,
    );
    _images.add(image);
    _imagesByUri[dataUri] = image;
    return image;
  }

  String _nextRelationship() => 'rId${_nextRelationshipId++}';

  void _writeParagraph(Map<String, dynamic> attributes) {
    final runs = List<_ExportRun>.of(_pending);
    _pending.clear();
    final properties = _paragraphProperties(attributes);
    final content = StringBuffer();
    var index = 0;
    while (index < runs.length) {
      final link = _linkOf(runs[index]);
      if (link != null) {
        var end = index + 1;
        while (end < runs.length && _linkOf(runs[end]) == link) {
          end++;
        }
        final relationshipId = _hyperlinkRelationship(link);
        if (relationshipId != null) {
          content.write('<w:hyperlink r:id="$relationshipId">');
          for (var i = index; i < end; i++) {
            content.write(_runXml(runs[i]));
          }
          content.write('</w:hyperlink>');
        } else {
          for (var i = index; i < end; i++) {
            content.write(_runXml(runs[i]));
          }
        }
        index = end;
        continue;
      }
      content.write(_runXml(runs[index]));
      index++;
    }
    final body = content.toString();
    if (properties.isEmpty && body.isEmpty) {
      _body.writeln('<w:p/>');
    } else {
      _body.writeln(
        '<w:p>${properties.isEmpty ? '' : '<w:pPr>$properties</w:pPr>'}$body</w:p>',
      );
    }
    _wroteBlock = true;
    _lastBlockWasTable = false;
  }

  String? _linkOf(_ExportRun run) {
    final link = run.attributes['link'];
    if (link is String && isAllowedLinkUrl(link)) {
      return link.trim();
    }
    return null;
  }

  String? _hyperlinkRelationship(String url) {
    final existing = _hyperlinkIds[url];
    if (existing != null) {
      return existing;
    }
    final id = _nextRelationship();
    _relationships.add(
      _ExportRelationship(
        id: id,
        type: _hyperlinkRelationshipType,
        target: url,
        external: true,
      ),
    );
    _hyperlinkIds[url] = id;
    return id;
  }

  String _paragraphProperties(Map<String, dynamic> attributes) {
    final buffer = StringBuffer();
    final header = attributes['header'];
    if (header is num && header >= 1) {
      final level = header.round().clamp(1, 3);
      buffer.write('<w:pStyle w:val="Heading$level"/>');
    } else if (attributes['blockquote'] == true) {
      buffer.write('<w:pStyle w:val="Quote"/>');
    } else if (attributes['code-block'] == true) {
      buffer.write('<w:pStyle w:val="CodeBlock"/>');
    }
    final list = attributes['list'];
    if (list is String) {
      final ordered = list == 'ordered';
      final bullet =
          list == 'bullet' || list == 'checked' || list == 'unchecked';
      if (ordered || bullet) {
        final indent = attributes['indent'];
        final level = indent is num ? indent.round().clamp(0, 8) : 0;
        buffer.write(
          '<w:numPr><w:ilvl w:val="$level"/><w:numId w:val="${ordered ? 2 : 1}"/></w:numPr>',
        );
      }
    }
    final align = attributes['align'];
    if (align is String) {
      final value = switch (align) {
        'center' => 'center',
        'right' => 'right',
        'justify' => 'both',
        _ => null,
      };
      if (value != null) {
        buffer.write('<w:jc w:val="$value"/>');
      }
    }
    return buffer.toString();
  }

  String _runProperties(Map<String, dynamic> attributes) {
    final buffer = StringBuffer();
    if (attributes['code'] == true) {
      buffer.write('<w:rStyle w:val="InlineCode"/>');
      buffer.write(
        '<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:cs="Consolas"/>',
      );
    }
    if (attributes['bold'] == true) {
      buffer.write('<w:b/>');
    }
    if (attributes['italic'] == true) {
      buffer.write('<w:i/>');
    }
    if (attributes['strike'] == true) {
      buffer.write('<w:strike/>');
    }
    final color = _parseHexColor(attributes['color'] as String?);
    if (color != null) {
      buffer.write('<w:color w:val="${color.substring(1)}"/>');
    }
    final size = _fontSizeHalfPoints(attributes['size']);
    if (size != null) {
      buffer.write('<w:sz w:val="$size"/><w:szCs w:val="$size"/>');
    }
    if (attributes['underline'] == true) {
      buffer.write('<w:u w:val="single"/>');
    }
    final background = _parseHexColor(attributes['background'] as String?);
    if (background != null) {
      buffer.write(
        '<w:shd w:val="clear" w:color="auto" w:fill="${background.substring(1)}"/>',
      );
    }
    final script = attributes['script'];
    if (script == 'super') {
      buffer.write('<w:vertAlign w:val="superscript"/>');
    } else if (script == 'sub') {
      buffer.write('<w:vertAlign w:val="subscript"/>');
    }
    return buffer.toString();
  }

  int? _fontSizeHalfPoints(Object? raw) {
    if (raw is num) {
      final points = raw.toDouble();
      if (points > 0) {
        return (points * 2).round().clamp(8, 144);
      }
      return null;
    }
    if (raw is String) {
      final value = raw.trim().toLowerCase();
      final named = switch (value) {
        'small' => 18,
        'large' => 28,
        'huge' => 40,
        _ => null,
      };
      if (named != null) {
        return named;
      }
      final parsed = double.tryParse(value.replaceAll('px', '').trim());
      if (parsed != null && parsed > 0) {
        return (parsed * 1.5).round().clamp(8, 144);
      }
    }
    return null;
  }

  String _runXml(_ExportRun run) {
    final image = run.image;
    if (image != null) {
      return _drawingXml(image);
    }
    final text = _sanitizeXmlText(run.text ?? '');
    if (text.isEmpty) {
      return '';
    }
    final properties = _runProperties(run.attributes);
    final buffer = StringBuffer('<w:r>');
    if (properties.isNotEmpty) {
      buffer.write('<w:rPr>$properties</w:rPr>');
    }
    final chunks = text.split('\t');
    for (var index = 0; index < chunks.length; index++) {
      final chunk = chunks[index];
      if (chunk.isNotEmpty) {
        buffer.write('<w:t xml:space="preserve">${_xmlText(chunk)}</w:t>');
      }
      if (index < chunks.length - 1) {
        buffer.write('<w:tab/>');
      }
    }
    buffer.write('</w:r>');
    return buffer.toString();
  }

  String _drawingXml(_ExportImage image) {
    final id = _nextDrawingId++;
    final cx = image.widthEmu;
    final cy = image.heightEmu;
    return '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/>'
        '<wp:docPr id="$id" name="Imagem $id"/>'
        '<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
        '<pic:pic><pic:nvPicPr><pic:cNvPr id="$id" name="${image.mediaName}"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="${image.relationshipId}"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic>'
        '</a:graphicData></a:graphic></wp:inline></w:drawing></w:r>';
  }

  void _writeTable(NoteTable table) {
    final buffer = StringBuffer();
    buffer.write(
      '<w:tbl><w:tblPr><w:tblW w:w="0" w:type="auto"/>'
      '<w:tblBorders>'
      '<w:top w:val="single" w:sz="4" w:space="0" w:color="auto"/>'
      '<w:left w:val="single" w:sz="4" w:space="0" w:color="auto"/>'
      '<w:bottom w:val="single" w:sz="4" w:space="0" w:color="auto"/>'
      '<w:right w:val="single" w:sz="4" w:space="0" w:color="auto"/>'
      '<w:insideH w:val="single" w:sz="4" w:space="0" w:color="auto"/>'
      '<w:insideV w:val="single" w:sz="4" w:space="0" w:color="auto"/>'
      '</w:tblBorders></w:tblPr>',
    );
    final columnWidth = table.columnCount == 0
        ? 0
        : (9000 / table.columnCount).round();
    buffer.write('<w:tblGrid>');
    for (var column = 0; column < table.columnCount; column++) {
      buffer.write('<w:gridCol w:w="$columnWidth"/>');
    }
    buffer.write('</w:tblGrid>');
    for (var rowIndex = 0; rowIndex < table.rowCount; rowIndex++) {
      final isHeader = table.headerRow && rowIndex == 0;
      buffer.write('<w:tr>');
      if (isHeader) {
        buffer.write('<w:trPr><w:tblHeader/></w:trPr>');
      }
      for (final cell in table.rows[rowIndex]) {
        buffer.write('<w:tc><w:tcPr><w:tcW w:w="0" w:type="auto"/></w:tcPr>');
        final lines = cell
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n')
            .split('\n');
        for (final line in lines) {
          final text = _sanitizeXmlText(line);
          if (text.isEmpty) {
            buffer.write('<w:p/>');
            continue;
          }
          final bufferText = StringBuffer('<w:p><w:r>');
          if (isHeader) {
            bufferText.write('<w:rPr><w:b/></w:rPr>');
          }
          final chunks = text.split('\t');
          for (var index = 0; index < chunks.length; index++) {
            if (chunks[index].isNotEmpty) {
              bufferText.write(
                '<w:t xml:space="preserve">${_xmlText(chunks[index])}</w:t>',
              );
            }
            if (index < chunks.length - 1) {
              bufferText.write('<w:tab/>');
            }
          }
          bufferText.write('</w:r></w:p>');
          buffer.write(bufferText);
        }
        buffer.write('</w:tc>');
      }
      buffer.write('</w:tr>');
    }
    buffer.write('</w:tbl>');
    _body.writeln(buffer);
    _wroteBlock = true;
    _lastBlockWasTable = true;
  }

  Uint8List build() {
    if (!_wroteBlock) {
      _body.writeln('<w:p/>');
    } else if (_lastBlockWasTable) {
      // Word expects a paragraph between a trailing table and sectPr.
      _body.writeln('<w:p/>');
    }
    final documentXml =
        '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>$_body<w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1134" w:right="1134" w:bottom="1134" w:left="1134" w:header="709" w:footer="709" w:gutter="0"/></w:sectPr></w:body></w:document>''';
    final documentRelsXml = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">',
    );
    for (final relationship in _relationships) {
      documentRelsXml.write(
        '<Relationship Id="${relationship.id}" Type="${relationship.type}" '
        'Target="${_xmlAttributeValue(relationship.target)}"'
        '${relationship.external ? ' TargetMode="External"' : ''}/>',
      );
    }
    documentRelsXml.write('</Relationships>');

    final rootRelsXml =
        '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$_documentRelationshipType" Target="word/document.xml"/><Relationship Id="rId2" Type="$_corePropertiesRelationshipType" Target="docProps/core.xml"/></Relationships>''';

    final mediaContentTypes = <String, String>{};
    for (final image in _images) {
      mediaContentTypes[image.extension] = image.mimeType;
    }
    final contentTypes = StringBuffer(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>',
    );
    for (final entry in mediaContentTypes.entries) {
      contentTypes.write(
        '<Default Extension="${entry.key}" ContentType="${entry.value}"/>',
      );
    }
    contentTypes.write(
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
      '<Override PartName="/word/numbering.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"/>'
      '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
      '</Types>',
    );

    final coreXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:dcmitype="http://purl.org/dc/dcmitype/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>${_xmlText(_sanitizeXmlText(title))}</dc:title><dc:creator>ForeverNote</dc:creator><cp:lastModifiedBy>ForeverNote</cp:lastModifiedBy></cp:coreProperties>''';

    final archive = Archive();
    void addString(String name, String content) {
      archive.add(ArchiveFile.string(name, content));
    }

    addString('[Content_Types].xml', contentTypes.toString());
    addString('_rels/.rels', rootRelsXml);
    addString('word/document.xml', documentXml);
    addString('word/_rels/document.xml.rels', documentRelsXml.toString());
    addString('word/styles.xml', _stylesXml);
    addString('word/numbering.xml', _numberingXml);
    addString('docProps/core.xml', coreXml);
    for (final image in _images) {
      archive.add(
        ArchiveFile.bytes('word/media/${image.mediaName}', image.bytes),
      );
    }
    return ZipEncoder().encodeBytes(archive);
  }
}

String _sanitizeXmlText(String value) {
  return value.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F]'), '');
}

String _xmlText(String value) {
  return _sanitizeXmlText(value)
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}

String _xmlAttributeValue(String value) {
  return _xmlText(value).replaceAll('"', '&quot;').replaceAll("'", '&apos;');
}

class _ExportRelationship {
  const _ExportRelationship({
    required this.id,
    required this.type,
    required this.target,
    this.external = false,
  });

  final String id;
  final String type;
  final String target;
  final bool external;
}

class _ExportImage {
  const _ExportImage({
    required this.bytes,
    required this.extension,
    required this.mimeType,
    required this.mediaName,
    required this.relationshipId,
    required this.widthEmu,
    required this.heightEmu,
  });

  final Uint8List bytes;
  final String extension;
  final String mimeType;
  final String mediaName;
  final String relationshipId;
  final int widthEmu;
  final int heightEmu;
}

class _ExportRun {
  const _ExportRun.text(this.text, this.attributes) : image = null;
  const _ExportRun.image(this.image)
    : text = null,
      attributes = const <String, dynamic>{};

  final String? text;
  final Map<String, dynamic> attributes;
  final _ExportImage? image;
}

const String _stylesXml =
    '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults><w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style><w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="160"/></w:pPr><w:rPr><w:b/><w:sz w:val="56"/><w:szCs w:val="56"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="240" w:after="120"/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="36"/><w:szCs w:val="36"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="200" w:after="100"/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:sz w:val="30"/><w:szCs w:val="30"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:spacing w:before="160" w:after="80"/><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:sz w:val="26"/><w:szCs w:val="26"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:ind w:left="720"/></w:pPr><w:rPr><w:i/><w:color w:val="555555"/></w:rPr></w:style><w:style w:type="paragraph" w:styleId="CodeBlock"><w:name w:val="Code Block"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/><w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F4F4F4"/><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr><w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:cs="Consolas"/><w:sz w:val="20"/><w:szCs w:val="20"/></w:rPr></w:style><w:style w:type="character" w:styleId="InlineCode"><w:name w:val="Inline Code"/><w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas" w:cs="Consolas"/><w:shd w:val="clear" w:color="auto" w:fill="F2F2F2"/></w:rPr></w:style></w:styles>''';

const String _numberingXml =
    '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl><w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="◦"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="1440" w:hanging="360"/></w:pPr></w:lvl><w:lvl w:ilvl="2"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="▪"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="2160" w:hanging="360"/></w:pPr></w:lvl><w:lvl w:ilvl="3"><w:start w:val="1"/><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="2880" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum><w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="hybridMultilevel"/><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl><w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%2)"/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="1440" w:hanging="360"/></w:pPr></w:lvl><w:lvl w:ilvl="2"><w:start w:val="1"/><w:numFmt w:val="lowerRoman"/><w:lvlText w:val="%3."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="2160" w:hanging="360"/></w:pPr></w:lvl><w:lvl w:ilvl="3"><w:start w:val="1"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%4."/><w:lvlJc w:val="left"/><w:pPr><w:ind w:left="2880" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum><w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num><w:num w:numId="2"><w:abstractNumId w:val="1"/></w:num></w:numbering>''';
