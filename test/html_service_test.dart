import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/services/html_service.dart';

void main() {
  const service = HtmlService();
  const delta = [
    {'insert': 'Título'},
    {
      'insert': '\n',
      'attributes': {'header': 1},
    },
    {'insert': 'Olá '},
    {
      'insert': 'mundo',
      'attributes': {'bold': true},
    },
    {'insert': '.\n\n'},
    {'insert': 'item um'},
    {
      'insert': '\n',
      'attributes': {'list': 'bullet'},
    },
    {'insert': 'item dois'},
    {
      'insert': '\n',
      'attributes': {'list': 'bullet'},
    },
    {
      'insert': 'link',
      'attributes': {'link': 'https://example.com'},
    },
    {'insert': '\n'},
  ];

  test('exports Delta to a complete HTML document', () {
    final html = service.exportDelta(jsonEncode(delta), title: 'Minha nota');
    expect(html, contains('<!DOCTYPE html>'));
    expect(html, contains('<title>Minha nota</title>'));
    expect(html, contains('<h1>'));
    expect(html, contains('<strong>mundo</strong>'));
    expect(html, contains('<ul>'));
    expect(html, contains('https://example.com'));
  });

  test('imports HTML back into Delta', () {
    final html = '''
<html><body>
<h1>Título</h1>
<p>Olá <strong>mundo</strong>.</p>
<ul><li>item um</li><li>item dois</li></ul>
</body></html>
''';
    final deltaJson = service.importHtml(html);
    expect(deltaJson, contains('Título'));
    expect(deltaJson, contains('mundo'));
    expect(deltaJson, contains('item um'));
  });

  test('round-trips export and import', () {
    final html = service.exportDelta(jsonEncode(delta), title: 'Teste');
    final imported = service.importHtml(html);
    expect(imported, contains('Título'));
    expect(imported, contains('mundo'));
    expect(imported, contains('item um'));
  });

  test('does not break on invalid Delta', () {
    expect(service.exportDelta('não é json'), isEmpty);
  });

  test('exports and imports tables as HTML tables', () {
    final table = NoteTable.empty(rows: 2, columns: 2)
        .withCell(0, 0, 'Nome')
        .withCell(0, 1, 'Valor')
        .withCell(1, 0, 'A')
        .withCell(1, 1, 'B');
    final html = service.exportDelta(
      jsonEncode([
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
    );
    expect(html, contains('<table'));
    expect(html, contains('<th>Nome</th>'));
    expect(html, contains('<td>A</td>'));

    final imported = service.importHtml('''
<html><body>
<p>Antes</p>
<table>
  <thead><tr><th>Nome</th><th>Valor</th></tr></thead>
  <tbody>
    <tr><td>A</td><td>B</td></tr>
    <tr><td>C</td><td>D</td></tr>
  </tbody>
</table>
<p>Depois</p>
</body></html>
''');
    expect(imported, contains(tableEmbedType));
    expect(imported, contains('Antes'));
    expect(imported, contains('Depois'));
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
    expect(restored!.headerRow, isTrue);
    expect(restored.rows, [
      ['Nome', 'Valor'],
      ['A', 'B'],
      ['C', 'D'],
    ]);
  });

  test('keeps table line breaks and placement around paragraphs', () {
    final table = NoteTable.empty(rows: 2, columns: 2)
        .withCell(0, 0, 'Nome')
        .withCell(0, 1, 'Valor')
        .withCell(1, 0, 'linha 1\nlinha 2')
        .withCell(1, 1, 'B');
    final html = service.exportDelta(
      jsonEncode([
        {'insert': 'Antes\n'},
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
        {'insert': 'Depois\n'},
      ]),
    );
    expect(html, contains('<td>linha 1<br>linha 2</td>'));

    final imported = service.importHtml(
      '<html><body><p>Antes</p><table>'
      '<thead><tr><th>Nome</th><th>Valor</th></tr></thead>'
      '<tbody><tr><td>linha 1<br>linha 2</td><td>B</td></tr></tbody>'
      '</table><p>Depois</p></body></html>',
    );
    final decoded = jsonDecode(imported) as List;
    final embedIndex = decoded.indexWhere(
      (op) =>
          op is Map &&
          op['insert'] is Map &&
          (op['insert'] as Map).containsKey(tableEmbedType),
    );
    expect(embedIndex, greaterThan(0));
    expect(decoded[embedIndex - 1]['insert'], endsWith('\n'));
    final restored = NoteTable.tryDecode(
      (decoded[embedIndex]['insert'] as Map)[tableEmbedType],
    );
    expect(restored, isNotNull);
    expect(restored!.rows[1][0], 'linha 1\nlinha 2');
    final beforeText = decoded
        .take(embedIndex)
        .whereType<Map>()
        .where((op) => op['insert'] is String)
        .map((op) => op['insert'] as String)
        .join();
    expect(beforeText, 'Antes\n');
    final afterText = decoded
        .skip(embedIndex + 1)
        .whereType<Map>()
        .where((op) => op['insert'] is String)
        .map((op) => op['insert'] as String)
        .join();
    expect(afterText, startsWith('\nDepois'));
  });
}
