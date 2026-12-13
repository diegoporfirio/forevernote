import 'package:flutter/foundation.dart';
import 'package:winrt_ocr_flutter/winrt_ocr_flutter.dart';

import 'ocr_input.dart';
import 'ocr_service.dart';

/// OCR on Windows through the native Windows.Media.Ocr engine.
class WindowsOcrService implements OcrService {
  const WindowsOcrService({
    this.prepareInput = prepareOcrInput,
    this.recognizeText = WinrtOcr.recognizeText,
    this.disposeInput = disposeOcrInput,
  });

  final Future<String> Function(Uint8List imageBytes) prepareInput;
  final Future<String> Function(String imagePath) recognizeText;
  final Future<void> Function(String imagePath) disposeInput;

  @override
  Future<String?> recognize(Uint8List imageBytes) async {
    if (imageBytes.isEmpty) {
      return null;
    }
    String? input;
    try {
      input = await prepareInput(imageBytes);
      final text = await recognizeText(input);
      final normalized = text.trim();
      return normalized.isEmpty ? null : normalized;
    } on Object catch (error) {
      if (kDebugMode) {
        debugPrint('Windows OCR unavailable: $error');
      }
      return null;
    } finally {
      if (input != null) {
        await disposeInput(input);
      }
    }
  }
}
