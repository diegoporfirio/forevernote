import 'dart:convert';

import 'package:flutter_quill/quill_delta.dart' show Delta;
import 'package:markdown/markdown.dart' as md;
import 'package:markdown_quill/markdown_quill.dart';

class MarkdownService {
  const MarkdownService();

  /// Converte o Delta de uma nota em Markdown para exportação.
  String exportDelta(String deltaJson) {
    try {
      final decoded = jsonDecode(deltaJson);
      if (decoded is! List) {
        return '';
      }
      final delta = Delta.fromJson(decoded);
      return DeltaToMarkdown().convert(delta);
    } catch (_) {
      return '';
    }
  }

  /// Converte Markdown importado em Delta pronto para salvar na nota.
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
