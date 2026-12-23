import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/search/apple_vision_ocr_service.dart';
import 'package:forevernote/services/search/ocr_service.dart';
import 'package:forevernote/services/search/windows_ocr_service.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('service providers resolve the expected implementations', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final database = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(() async {
      container.dispose();
      await database.close();
    });

    expect(container.read(ocrServiceProvider), isA<TesseractOcrService>());
    expect(container.read(pdfTextExtractorProvider), isNotNull);
    expect(container.read(attachmentTextExtractorProvider), isNotNull);
    expect(container.read(searchIndexServiceProvider), isNotNull);
    expect(container.read(attachmentServiceProvider), isNotNull);
    expect(container.read(enexImporterProvider), isNotNull);
    expect(container.read(markdownServiceProvider), isNotNull);
    expect(container.read(htmlServiceProvider), isNotNull);
    expect(container.read(pdfServiceProvider), isNotNull);
    expect(container.read(shareServiceProvider), isNotNull);
    expect(
      container.read(webClipperServiceProvider).canClipExternalPages,
      isTrue,
    );
    expect(container.read(reminderSchedulerProvider), isNotNull);
    expect(container.read(snippetCryptoProvider), isNotNull);
    expect(container.read(externalImageServiceProvider), isNotNull);
    expect(container.read(selectiveExportServiceProvider), isNotNull);
    expect(container.read(storageManagerProvider), isNotNull);
    expect(container.read(quickCaptureServiceProvider), isNotNull);
    expect(container.read(reminderServiceProvider), isNotNull);
    await container.read(searchReadyProvider.future);
  });

  test(
    'OCR provider picks Apple Vision on Apple and Windows OCR on Windows',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      Object readOcr(TargetPlatform platform) {
        debugDefaultTargetPlatformOverride = platform;
        final container = ProviderContainer(
          overrides: [databaseProvider.overrideWithValue(database)],
        );
        final service = container.read(ocrServiceProvider);
        container.dispose();
        return service;
      }

      expect(readOcr(TargetPlatform.macOS), isA<AppleVisionOcrService>());
      expect(readOcr(TargetPlatform.iOS), isA<AppleVisionOcrService>());
      expect(readOcr(TargetPlatform.windows), isA<WindowsOcrService>());
      expect(readOcr(TargetPlatform.linux), isA<TesseractOcrService>());
      expect(readOcr(TargetPlatform.android), isA<TesseractOcrService>());
    },
  );
}
