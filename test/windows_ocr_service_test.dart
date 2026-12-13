import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/search/windows_ocr_service.dart';

void main() {
  test('recognizes text and deletes the temporary input', () async {
    final disposed = <String>[];
    final service = WindowsOcrService(
      prepareInput: (bytes) async => 'C:\\temp\\ocr.png',
      recognizeText: (path) async {
        expect(path, 'C:\\temp\\ocr.png');
        return '  texto reconhecido  ';
      },
      disposeInput: (path) async => disposed.add(path),
    );

    expect(
      await service.recognize(Uint8List.fromList([1, 2, 3])),
      'texto reconhecido',
    );
    expect(disposed, ['C:\\temp\\ocr.png']);
  });

  test('returns null for empty input without preparing a file', () async {
    var prepared = false;
    final service = WindowsOcrService(
      prepareInput: (bytes) async {
        prepared = true;
        return 'path';
      },
      recognizeText: (path) async => 'texto',
      disposeInput: (path) async {},
    );

    expect(await service.recognize(Uint8List(0)), isNull);
    expect(prepared, isFalse);
  });

  test('returns null and still cleans up when the engine fails', () async {
    final disposed = <String>[];
    final service = WindowsOcrService(
      prepareInput: (bytes) async => 'path',
      recognizeText: (path) async => throw StateError('no language pack'),
      disposeInput: (path) async => disposed.add(path),
    );

    expect(await service.recognize(Uint8List.fromList([1])), isNull);
    expect(disposed, ['path']);
  });

  test('returns null when the engine finds no text', () async {
    final service = WindowsOcrService(
      prepareInput: (bytes) async => 'path',
      recognizeText: (path) async => '   ',
      disposeInput: (path) async {},
    );

    expect(await service.recognize(Uint8List.fromList([1])), isNull);
  });
}
