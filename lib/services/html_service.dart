import 'dart:convert';

import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:vsc_quill_delta_to_html/vsc_quill_delta_to_html.dart';

import '../core/delta_utils.dart';
import '../core/note_table.dart';
import '../l10n/app_strings.dart';
import '../services/external_image_service.dart';

const String blockEmbedImageKey = 'image';

class HtmlService {
  const HtmlService();

  /// Converts a note Delta into a self-contained HTML document.
  String exportDelta(String deltaJson, {String? title}) {
    final effectiveTitle = title ?? AppStrings.tr('Nota');
    try {
      final decoded = jsonDecode(deltaJsonForExport(deltaJson));
      if (decoded is! List) {
        return '';
      }
      final ops = decoded
          .whereType<Map>()
          .map((row) => row.cast<String, dynamic>())
          .toList();
      final body = _convertOpsToHtml(ops);
      final safeTitle = const HtmlEscape().convert(effectiveTitle);
      return '''<!DOCTYPE html>
<html lang="${AppStrings.locale.languageCode == 'pt' ? 'pt-BR' : 'en'}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>$safeTitle</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
           max-width: 760px; margin: 40px auto; padding: 0 20px; line-height: 1.7; color: #222; }
    img { max-width: 100%; height: auto; }
    blockquote { border-left: 4px solid #ccc; margin-left: 0; padding-left: 16px; color: #555; }
    pre { background: #f4f4f4; padding: 12px; overflow: auto; }
    code { background: #f4f4f4; padding: 2px 4px; }
    table { border-collapse: collapse; margin: 12px 0; }
    th, td { border: 1px solid #ccc; padding: 6px 10px; text-align: left; vertical-align: top; }
    a { color: #1f5c4d; }
  </style>
</head>
<body>
$body
</body>
</html>''';
    } catch (_) {
      return '';
    }
  }

  String _convertOpsToHtml(List<Map<String, dynamic>> ops) {
    final buffer = StringBuffer();
    final pending = <Map<String, dynamic>>[];
    var skipNextNewline = false;

    void flush() {
      if (pending.isEmpty) {
        return;
      }
      final converter = QuillDeltaToHtmlConverter(
        pending.map((op) => Map<String, dynamic>.from(op)).toList(),
        ConverterOptions.forEmail(),
      );
      buffer.write(converter.convert());
      pending.clear();
    }

    for (final op in ops) {
      final insert = op['insert'];
      if (insert is Map && insert.containsKey(tableEmbedType)) {
        final table = NoteTable.tryDecode(insert[tableEmbedType]);
        if (table != null) {
          flush();
          buffer.write(table.toHtml());
          skipNextNewline = true;
          continue;
        }
      }
      if (insert is Map && insert.containsKey(blockEmbedImageKey)) {
        final source = insert[blockEmbedImageKey];
        if (source is! String || !isEmbeddedImageData(source)) {
          if (skipNextNewline) {
            skipNextNewline = false;
          }
          pending.add(<String, dynamic>{
            'insert': ' [${AppStrings.tr('Imagem externa bloqueada')}] ',
          });
          continue;
        }
      }
      if (skipNextNewline) {
        skipNextNewline = false;
        if (insert == '\n' && op['attributes'] == null) {
          continue;
        }
      }
      pending.add(op);
    }
    flush();
    return buffer.toString();
  }

  /// Converts an HTML document into a Quill Delta.
  String importHtml(String html) {
    final parsed = html_parser.parse(html);
    _sanitizeDocument(parsed);
    final tables = <String, NoteTable>{};
    final nonce = newTableTokenNonce(html);
    for (final element in parsed.querySelectorAll('table')) {
      final table = _noteTableFromElement(element);
      if (table == null) {
        continue;
      }
      final token = tableToken(tables.length, nonce: nonce);
      tables[token] = table;
      element.replaceWith(dom.Element.tag('p')..text = token);
    }
    final source = parsed.body?.innerHtml ?? html;
    final delta = HtmlToDelta().convert(source);
    if (tables.isEmpty) {
      return jsonEncode(delta.toJson());
    }
    final ops = replaceTablePlaceholdersInDelta(delta.toJson(), tables);
    return jsonEncode(ops);
  }

  void _sanitizeDocument(dom.Document parsed) {
    for (final selector in const [
      'script',
      'style',
      'iframe',
      'frame',
      'frameset',
      'object',
      'embed',
      'link',
      'meta',
      'base',
      'form',
      'input',
      'button',
      'select',
      'textarea',
      'video',
      'audio',
      'source',
      'track',
      'svg',
      'math',
      'canvas',
      'template',
    ]) {
      for (final element in parsed.querySelectorAll(selector)) {
        element.remove();
      }
    }
    for (final element in parsed.querySelectorAll('*')) {
      final names = element.attributes.keys.toList();
      for (final name in names) {
        final lower = name.toString().toLowerCase();
        if (lower.startsWith('on') ||
            lower == 'style' ||
            lower == 'srcset' ||
            lower == 'poster' ||
            lower == 'background' ||
            lower == 'srcdoc' ||
            lower == 'formaction') {
          element.attributes.remove(name);
        }
      }
    }
    for (final image in parsed.querySelectorAll('img')) {
      final source = image.attributes['src']?.trim() ?? '';
      if (isEmbeddedImageData(source)) {
        final alt = image.attributes['alt'];
        image.attributes
          ..clear()
          ..['src'] = source;
        if (alt != null && alt.isNotEmpty) {
          image.attributes['alt'] = alt;
        }
        continue;
      }
      final alt = image.attributes['alt']?.trim();
      final label = AppStrings.tr('Imagem externa bloqueada');
      image.replaceWith(
        dom.Text(
          alt == null || alt.isEmpty ? ' [$label] ' : ' [$label: $alt] ',
        ),
      );
    }
    for (final link in parsed.querySelectorAll('a')) {
      final href = link.attributes['href']?.trim();
      if (href == null || href.isEmpty) {
        link.attributes.remove('href');
        continue;
      }
      final uri = Uri.tryParse(href);
      final allowed =
          uri != null &&
          (uri.scheme == 'http' ||
              uri.scheme == 'https' ||
              uri.scheme == 'mailto');
      if (!allowed) {
        link.attributes.remove('href');
      }
    }
  }

  NoteTable? _noteTableFromElement(dom.Element element) {
    final rows = <List<String>>[];
    var headerRow = true;
    for (final row in _tableRows(element)) {
      final cells = row.children
          .where((cell) => cell.localName == 'td' || cell.localName == 'th')
          .toList();
      if (cells.isEmpty) {
        continue;
      }
      if (rows.isEmpty) {
        headerRow = cells.any((cell) => cell.localName == 'th');
      }
      rows.add([for (final cell in cells) _cellText(cell)]);
    }
    if (rows.isEmpty) {
      return null;
    }
    try {
      return NoteTable(rows: rows, headerRow: headerRow);
    } on ArgumentError {
      return null;
    }
  }

  String _cellText(dom.Element cell) {
    final buffer = StringBuffer();
    void visit(dom.Node node) {
      if (node is dom.Text) {
        buffer.write(node.data);
        return;
      }
      if (node is dom.Element) {
        if (node.localName == 'br') {
          buffer.write('\n');
          return;
        }
        for (final child in node.nodes) {
          visit(child);
        }
      }
    }

    for (final child in cell.nodes) {
      visit(child);
    }
    return buffer
        .toString()
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .join('\n')
        .trim();
  }

  Iterable<dom.Element> _tableRows(dom.Element table) sync* {
    for (final child in table.children) {
      final name = child.localName;
      if (name == 'tr') {
        yield child;
      } else if (name == 'thead' || name == 'tbody' || name == 'tfoot') {
        for (final row in child.children) {
          if (row.localName == 'tr') {
            yield row;
          }
        }
      }
    }
  }
}
