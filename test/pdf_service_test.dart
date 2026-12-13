import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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

  test('gera um PDF válido a partir do Delta', () async {
    final bytes = await service.exportDelta(
      jsonEncode(delta),
      title: 'Relatório de teste',
    );
    expect(bytes.length, greaterThan(100));
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });

  test('rejeita conteúdo inválido', () async {
    await expectLater(
      service.exportDelta('não é json'),
      throwsA(isA<FormatException>()),
    );
  });
}
