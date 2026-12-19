import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/core/internal_links.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/enex_importer.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/markdown_service.dart';
import 'package:forevernote/services/search/search_fts_query.dart';

String _randomText(Random random, int maxLength) {
  const alphabet =
      'abcABC012 áéíóúçãõ[[ ]]{}()<>"\\\'|:;,\n\r\t\x00\u200B\uFEFF-[]{}%_*';
  final length = random.nextInt(maxLength + 1);
  final buffer = StringBuffer();
  for (var i = 0; i < length; i++) {
    buffer.write(alphabet[random.nextInt(alphabet.length)]);
  }
  return buffer.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('delta, link, markdown and HTML helpers tolerate fuzz inputs', () {
    final random = Random(20261219);
    const html = HtmlService();
    const markdown = MarkdownService();
    for (var index = 0; index < 250; index++) {
      final input = _randomText(random, 400);
      expect(() => plainTextFromDeltaJson(input), returnsNormally);
      expect(() => isValidDeltaJson(input), returnsNormally);
      expect(() => inlineImageHashes(input), returnsNormally);
      expect(() => stripInternalLinks(input), returnsNormally);
      expect(
        () => annotateInternalLinks(input, (title) => title.length),
        returnsNormally,
      );
      expect(() => SearchFtsQuery.build(input), returnsNormally);
      expect(() => SearchFtsQuery.likeTerms(input), returnsNormally);
      expect(() => html.importHtml(input), returnsNormally);
      expect(() => html.exportDelta(input, title: input), returnsNormally);
      expect(() => markdown.importMarkdown(input), returnsNormally);
      expect(() => markdown.exportDelta(input), returnsNormally);
    }
  });

  test('malformed tables and FTS operators never throw', () {
    final random = Random(7);
    for (var index = 0; index < 100; index++) {
      final input = _randomText(random, 200);
      expect(() => NoteTable.tryDecode(input), returnsNormally);
      final match = SearchFtsQuery.build(input);
      if (match != null) {
        expect(match, isNot(contains(' AND AND ')));
      }
    }
    for (final query in ['AND', 'OR', 'NOT', 'a AND b', '"frase" OR x']) {
      final match = SearchFtsQuery.build(query);
      expect(match, isNotNull);
      expect(match, matches(RegExp(r'^"[^"]+"(\*)?( AND "[^"]+"(\*)?)*$')));
    }
    expect(SearchFtsQuery.build('*'), isNull);
  });

  test('malformed ENEX rolls back without leaving notes behind', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final before = (await database.allNotes()).length;
    final importer = EnexImporter(database);
    for (final invalid in [
      'not xml',
      '<en-export><note></en-export>',
      '<en-export><note><title>x</title><content><![CDATA[<en-note>bad',
      '<en-export></en-export>',
    ]) {
      await expectLater(
        importer.import(xmlContent: invalid, notebookName: 'Fuzz'),
        throwsA(isA<FormatException>()),
      );
    }
    expect((await database.allNotes()).length, before);
    expect(
      (await database.allNotebooks()).any((item) => item.name == 'Fuzz'),
      isFalse,
    );
  });

  test('truncated snapshot payloads fail as format errors', () async {
    final document = SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.utc(2026, 1, 1),
      deviceId: 'fuzz',
      appVersion: '0.22.5',
      notebooks: const [
        {'id': 1, 'name': 'N'},
      ],
      notes: const [
        {'id': 1, 'title': 'T', 'content': '[{"insert":"x\\n"}]'},
      ],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
    );
    final jsonBytes = utf8.encode(jsonEncode(document.toJson()));
    for (var cut = 0; cut < jsonBytes.length; cut += 7) {
      final truncated = jsonBytes.sublist(0, cut);
      expect(
        () => decodeSnapshotJson(truncated),
        throwsA(isA<FormatException>()),
      );
    }
    final random = Random(99);
    for (var index = 0; index < 100; index++) {
      final length = random.nextInt(120);
      final bytes = List<int>.generate(length, (_) => random.nextInt(256));
      expect(
        () => SnapshotFile.parse(Uint8List.fromList(bytes)),
        throwsA(isA<FormatException>()),
      );
    }
    expect(() => decodeSnapshotJson(utf8.encode('[]')), throwsFormatException);
  });

  test('internal link annotation and stripping are stable', () {
    final random = Random(123);
    for (var index = 0; index < 80; index++) {
      final title = 'Nota ${random.nextInt(100)}';
      final text = _randomText(random, 100).replaceAll('\n', ' ');
      final delta = jsonEncode([
        {'insert': 'Veja [[$title]] e $text\n'},
      ]);
      final annotated = annotateInternalLinks(delta, (value) {
        return value == title ? 7 : null;
      });
      final stripped = stripInternalLinks(annotated);
      String textOf(String json) => (jsonDecode(json) as List)
          .map((op) => (op as Map)['insert'])
          .whereType<String>()
          .join();
      expect(textOf(stripped), textOf(delta));
    }
  });
}
