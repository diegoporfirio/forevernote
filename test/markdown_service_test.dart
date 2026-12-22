import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/services/markdown_service.dart';

void main() {
  const service = MarkdownService();

  test('imports Markdown to Delta and exports it back', () {
    const markdown = '''
# Título

Olá **mundo** com *ênfase*.

- item um
- item dois

> citação
''';
    final deltaJson = service.importMarkdown(markdown);
    expect(deltaJson, contains('Título'));
    expect(deltaJson, contains('mundo'));

    final exported = service.exportDelta(deltaJson);
    expect(exported, contains('# Título'));
    expect(exported, contains('**mundo**'));
    expect(exported, contains('item um'));
    expect(exported, contains('citação'));
  });

  test('strips disallowed link schemes on Markdown import', () {
    final deltaJson = service.importMarkdown(
      '[clique](javascript:alert(1)) e [ok](https://example.com)',
    );
    expect(deltaJson, isNot(contains('javascript:')));
    expect(deltaJson, contains('clique'));
    expect(deltaJson, contains('https://example.com'));
  });

  test('exports tables as Markdown and imports Markdown tables', () {
    final table = NoteTable.empty(rows: 2, columns: 2)
        .withCell(0, 0, 'Nome')
        .withCell(0, 1, 'Valor')
        .withCell(1, 0, 'A|B')
        .withCell(1, 1, '10');
    final deltaJson = service.exportDelta(
      jsonEncode([
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
    );
    expect(deltaJson, contains('| Nome | Valor |'));
    expect(deltaJson, contains(r'| A\|B | 10 |'));

    final imported = service.importMarkdown('''
Antes

| Nome | Valor |
| --- | --- |
| A | 10 |
| B | 20 |

Depois
''');
    expect(imported, contains(tableEmbedType));
    final decoded = jsonDecode(imported) as List;
    final embedOp = decoded.cast<Map>().firstWhere(
      (op) =>
          op['insert'] is Map &&
          (op['insert'] as Map).containsKey(tableEmbedType),
    );
    final restored = NoteTable.tryDecode(
      (embedOp['insert'] as Map)[tableEmbedType],
    );
    expect(restored, isNotNull);
    expect(restored!.rows, [
      ['Nome', 'Valor'],
      ['A', '10'],
      ['B', '20'],
    ]);
    expect(imported, contains('Antes'));
    expect(imported, contains('Depois'));
  });

  test('round-trips a table through Markdown', () {
    final table = NoteTable.empty(rows: 2, columns: 2, headerRow: true)
        .withCell(0, 0, 'Coluna 1')
        .withCell(0, 1, 'Coluna 2')
        .withCell(1, 0, 'linha 1')
        .withCell(1, 1, 'linha 2');
    final exported = service.exportDelta(
      jsonEncode([
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
    );
    final imported = service.importMarkdown(exported);
    expect(imported, contains('Coluna 1'));
    expect(imported, contains('linha 2'));
    expect(imported, contains(tableEmbedType));
  });

  test('round-trips headerless tables through Markdown', () {
    final table = NoteTable.empty(rows: 2, columns: 2, headerRow: false)
        .withCell(0, 0, 'a')
        .withCell(0, 1, 'b')
        .withCell(1, 0, 'c')
        .withCell(1, 1, 'd');
    final exported = service.exportDelta(
      jsonEncode([
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
    );
    final imported = service.importMarkdown(exported);
    final decoded = jsonDecode(imported) as List;
    final embedOp = decoded.cast<Map>().firstWhere(
      (op) =>
          op['insert'] is Map &&
          (op['insert'] as Map).containsKey(tableEmbedType),
    );
    final restored = NoteTable.tryDecode(
      (embedOp['insert'] as Map)[tableEmbedType],
    );
    expect(restored, isNotNull);
    expect(restored!.headerRow, isFalse);
    expect(restored.rows, [
      ['a', 'b'],
      ['c', 'd'],
    ]);
  });

  test('round-trips Markdown cells containing backslashes and pipes', () {
    final table = NoteTable(
      rows: [
        ['a\\|b', 'c\\d'],
        ['x|y', 'z\\\\w'],
      ],
      headerRow: true,
    );
    final exported = service.exportDelta(
      jsonEncode([
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
    );
    final imported = service.importMarkdown(exported);
    final decoded = jsonDecode(imported) as List;
    final embedOp = decoded.cast<Map>().firstWhere(
      (op) =>
          op['insert'] is Map &&
          (op['insert'] as Map).containsKey(tableEmbedType),
    );
    final restored = NoteTable.tryDecode(
      (embedOp['insert'] as Map)[tableEmbedType],
    );
    expect(restored, isNotNull);
    expect(restored!.rows, table.rows);
  });
}
