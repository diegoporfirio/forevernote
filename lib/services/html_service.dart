import 'dart:convert';

import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';
import 'package:vsc_quill_delta_to_html/vsc_quill_delta_to_html.dart';

import '../core/delta_utils.dart';

import '../l10n/app_strings.dart';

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
      final body = QuillDeltaToHtmlConverter(
        ops,
        ConverterOptions.forEmail(),
      ).convert();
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

  /// Converts an HTML document into a Quill Delta.
  String importHtml(String html) {
    final delta = HtmlToDelta().convert(html);
    return jsonEncode(delta.toJson());
  }
}
