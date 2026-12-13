import 'package:flutter/foundation.dart';
import 'package:tesseract_ocr/ocr_engine_config.dart';
import 'package:tesseract_ocr/tesseract_ocr.dart';

import '../../l10n/app_strings.dart';
import 'ocr_input.dart';

/// On-device OCR. Returns `null` when the platform has no OCR engine.
abstract class OcrService {
  Future<String?> recognize(Uint8List imageBytes);
}

class TesseractOcrService implements OcrService {
  const TesseractOcrService();

  @override
  Future<String?> recognize(Uint8List imageBytes) async {
    if (imageBytes.isEmpty) {
      return null;
    }
    String? input;
    try {
      input = await prepareOcrInput(imageBytes);
      final text = await TesseractOcr.extractText(
        input,
        config: OCRConfig(
          language: AppStrings.locale.languageCode == 'pt'
              ? 'por+eng'
              : 'eng+por',
          engine: !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS
              ? OCREngine.vision
              : OCREngine.tesseract,
        ),
      );
      final normalized = text.trim();
      return normalized.isEmpty ? null : normalized;
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('OCR unavailable: $error');
      }
      return null;
    } finally {
      if (input != null) {
        await disposeOcrInput(input);
      }
    }
  }
}

class NoopOcrService implements OcrService {
  const NoopOcrService();

  @override
  Future<String?> recognize(Uint8List imageBytes) async => null;
}
