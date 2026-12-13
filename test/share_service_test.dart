import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/share_service.dart';

class _FakeGateway implements ShareGateway {
  String? text;
  String? subject;
  List<ShareFileData>? files;
  int calls = 0;

  @override
  Future<void> shareText({required String text, String? subject}) async {
    this.text = text;
    this.subject = subject;
    calls++;
  }

  @override
  Future<void> shareFiles({
    required List<ShareFileData> files,
    String? text,
    String? subject,
  }) async {
    this.files = files;
    this.text = text;
    this.subject = subject;
    calls++;
  }
}

void main() {
  test('builds the text with title and body', () async {
    final gateway = _FakeGateway();
    final service = ShareService(gateway);

    await service.shareNote(
      title: 'Minha nota',
      body: 'Conteúdo compartilhado',
    );

    expect(gateway.calls, 1);
    expect(gateway.subject, 'Minha nota');
    expect(gateway.text, 'Minha nota\n\nConteúdo compartilhado');
  });

  test('shares only the body when there is no title', () async {
    final gateway = _FakeGateway();
    final service = ShareService(gateway);
    await service.shareNote(title: '  ', body: 'Somente corpo');
    expect(gateway.subject, isNull);
    expect(gateway.text, 'Somente corpo');
  });

  test('rejects an empty note', () async {
    final service = ShareService(_FakeGateway());
    await expectLater(
      service.shareNote(title: '  ', body: ''),
      throwsA(isA<FormatException>()),
    );
  });

  test('shares a file with name, bytes, and mime type', () async {
    final gateway = _FakeGateway();
    final service = ShareService(gateway);
    final bytes = Uint8List.fromList([1, 2, 3]);
    await service.shareFile(
      file: ShareFileData(
        name: 'nota.pdf',
        bytes: bytes,
        mimeType: 'application/pdf',
      ),
      title: 'Minha nota',
    );
    expect(gateway.calls, 1);
    expect(gateway.files?.single.name, 'nota.pdf');
    expect(gateway.files?.single.bytes, bytes);
    expect(gateway.files?.single.mimeType, 'application/pdf');
    expect(gateway.subject, 'Minha nota');
  });
}
