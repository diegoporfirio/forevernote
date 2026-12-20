import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/services/pdf_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const service = PdfService();
  const delta = [
    {'insert': 'Relatório'},
    {
      'insert': '\n',
      'attributes': {'header': 1},
    },
    {'insert': 'Olá '},
    {
      'insert': 'mundo',
      'attributes': {'bold': true},
    },
    {'insert': '.\n'},
  ];

  test('generates a valid PDF from the Delta', () async {
    final bytes = await service.exportDelta(
      jsonEncode(delta),
      title: 'Relatório de teste',
    );
    expect(bytes.length, greaterThan(100));
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });

  test('rejects invalid content', () async {
    await expectLater(
      service.exportDelta('não é json'),
      throwsA(isA<FormatException>()),
    );
  });

  test('generates a valid PDF including table content', () async {
    final table = NoteTable.empty(rows: 2, columns: 2)
        .withCell(0, 0, 'Nome')
        .withCell(0, 1, 'Valor')
        .withCell(1, 0, 'A')
        .withCell(1, 1, 'B');
    final bytes = await service.exportDelta(
      jsonEncode([
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
      title: 'Tabela',
    );
    expect(bytes.length, greaterThan(100));
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });
}
