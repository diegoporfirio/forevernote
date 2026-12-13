import 'dart:convert';

import 'package:flutter_quill/quill_delta.dart' show Delta;
import 'package:markdown/markdown.dart' as md;

import '../core/delta_utils.dart';

import 'package:markdown_quill/markdown_quill.dart';

class MarkdownService {
  const MarkdownService();

  /// Converts a note Delta to Markdown for export.
  String exportDelta(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJsonForExport(deltaJson));
      if (decoded is! List) {
        return '';
      }
      final delta = Delta.fromJson(decoded);
      return DeltaToMarkdown().convert(delta);
    } catch (_) {
      return '';
    }
  }

  /// Converts imported Markdown into a Delta ready to be saved in the note.
  String importMarkdown(String markdown) {
    final document = md.Document(
      encodeHtml: false,
      extensionSet: md.ExtensionSet.gitHubFlavored,
    );
    final converter = MarkdownToDelta(markdownDocument: document);
    final delta = converter.convert(markdown);
    return jsonEncode(delta.toJson());
  }
}
