import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/features/notes/encrypted_text_embed.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/security/snippet_crypto.dart';

void main() {
  test(
    'replaces selected text with an encrypted embed and keeps it secret',
    () async {
      final payload = await SnippetCrypto(
        memoryKib: 1024,
        iterations: 1,
        parallelism: 1,
      ).encrypt(text: 'segredo', password: 'senha-teste-123', hint: 'teste');

      final document = Document.fromJson([
        {'insert': 'início segredo fim\n'},
      ]);
      final controller = QuillController(
        document: document,
        selection: const TextSelection.collapsed(offset: 0),
      );

      controller.replaceText(
        7,
        7,
        BlockEmbed(encryptedTextEmbedType, jsonEncode(payload.toJson())),
        const TextSelection.collapsed(offset: 8),
      );

      final serialized = jsonEncode(document.toDelta().toJson());
      expect(document.toPlainText(), isNot(contains('segredo')));
      expect(serialized, isNot(contains('segredo')));
      expect(serialized, contains(encryptedTextEmbedType));

      final decoded = jsonDecode(serialized) as List;
      final embed = decoded
          .whereType<Map>()
          .map((row) => row['insert'])
          .whereType<Map>()
          .firstWhere((row) => row.containsKey(encryptedTextEmbedType));
      final restored = EncryptedSnippetPayload.fromJson(
        (jsonDecode(embed[encryptedTextEmbedType] as String) as Map)
            .cast<String, dynamic>(),
      );
      expect(
        await SnippetCrypto(
          memoryKib: 1024,
          iterations: 1,
          parallelism: 1,
        ).decrypt(payload: restored, password: 'senha-teste-123'),
        'segredo',
      );

      final html = const HtmlService().exportDelta(serialized);
      expect(html, isNot(contains('segredo')));
      expect(html.toLowerCase(), contains('encrypted'));
    },
  );
}
