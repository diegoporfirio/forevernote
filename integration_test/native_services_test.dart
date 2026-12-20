import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/data/database_bootstrap_io.dart';
import 'package:forevernote/services/search/apple_vision_ocr_service.dart';
import 'package:forevernote/services/search/ocr_service.dart';
import 'package:forevernote/services/search/windows_ocr_service.dart';
import 'package:image/image.dart' as img;
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

const _testKey =
    '1111111111111111111111111111111111111111111111111111111111111111';

Future<bool> _hasSqliteHeader(File file) async {
  final handle = await file.open();
  try {
    final header = await handle.read(16);
    return header.length == 16 &&
        String.fromCharCodes(header.sublist(0, 15)) == 'SQLite format 3';
  } finally {
    await handle.close();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('SQLCipher stores and reopens an encrypted database on device', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_device_sqlcipher_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'forevernote.sqlite'));

    final database = await openDatabaseAt(file, _testKey);
    final cipher = await database.customSelect('PRAGMA cipher_version').get();
    expect(cipher, isNotEmpty);
    await database.createNote(
      title: 'Nota cifrada no aparelho',
      content: '[{"insert":"conteúdo protegido\\n"}]',
    );
    await database.close();

    expect(await _hasSqliteHeader(file), isFalse);

    final reopened = await openDatabaseAt(file, _testKey);
    final notes = await reopened.allNotes();
    expect(
      notes.any((note) => note.title == 'Nota cifrada no aparelho'),
      isTrue,
    );
    await reopened.close();
  });

  testWidgets('SQLCipher migrates a legacy plaintext database on device', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_device_migration_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'forevernote.sqlite'));

    final plaintext = AppDatabase(NativeDatabase(file));
    await plaintext.createNote(
      title: 'Nota legada no aparelho',
      content: '[{"insert":"conteúdo preservado\\n"}]',
    );
    await plaintext.close();
    expect(await _hasSqliteHeader(file), isTrue);

    final encrypted = await openDatabaseAt(file, _testKey);
    final cipher = await encrypted.customSelect('PRAGMA cipher_version').get();
    expect(cipher, isNotEmpty);
    expect(
      (await encrypted.allNotes()).any(
        (note) => note.title == 'Nota legada no aparelho',
      ),
      isTrue,
    );
    await encrypted.close();
    expect(await _hasSqliteHeader(file), isFalse);
    expect(await File('${file.path}.plaintext.bak').exists(), isFalse);
  });

  testWidgets('device OCR reads text from an image', (tester) async {
    final image = img.Image(width: 900, height: 240);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    img.drawString(
      image,
      'HELLO OCR 123',
      font: img.arial48,
      x: 30,
      y: 80,
      color: img.ColorRgb8(0, 0, 0),
    );
    final png = Uint8List.fromList(img.encodePng(image));

    final OcrService service = switch (defaultTargetPlatform) {
      TargetPlatform.android => const TesseractOcrService(),
      TargetPlatform.iOS ||
      TargetPlatform.macOS => const AppleVisionOcrService(),
      TargetPlatform.windows => const WindowsOcrService(),
      _ => throw UnsupportedError('OCR integration is not supported here'),
    };
    final text = await service.recognize(png);
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // No OCR engine is bundled on Windows (the previous binding's
      // license barred redistribution); unsupported must be graceful.
      expect(text, isNull);
    } else {
      expect(text?.toUpperCase(), contains('HELLO'));
      expect(text, contains('123'));
    }
  });
}
