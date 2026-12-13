import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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
}
