import 'dart:typed_data';

import '../../core/non_fatal_errors.dart';
import 'ocr_input.dart';
import 'ocr_service.dart';

/// OCR on Windows through the native Windows.Media.Ocr engine.
///
/// There is currently no bundled recognizer: the binding previously used
/// here (`winrt_ocr_flutter`) shipped under an "All Rights Reserved"
/// license, which does not allow redistribution, so the dependency was
/// removed rather than shipped. Until a permissively licensed binding
/// replaces it, [recognize] reports unsupported (null) on Windows. Tests
/// inject a fake recognizer through [recognizeText].
class WindowsOcrService implements OcrService {
  const WindowsOcrService({
    this.prepareInput = prepareOcrInput,
    this.recognizeText,
    this.disposeInput = disposeOcrInput,
  });

  final Future<String> Function(Uint8List imageBytes) prepareInput;

  /// Optional recognizer seam. Null means no engine is bundled.
  final Future<String> Function(String imagePath)? recognizeText;

  final Future<void> Function(String imagePath) disposeInput;

  @override
  Future<String?> recognize(Uint8List imageBytes) async {
    if (imageBytes.isEmpty) {
      return null;
    }
    final recognizeText = this.recognizeText;
    if (recognizeText == null) {
      return null;
    }
    String? input;
    try {
      input = await prepareInput(imageBytes);
      final text = await recognizeText(input);
      final normalized = text.trim();
      return normalized.isEmpty ? null : normalized;
    } on Object catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'windows-ocr',
        stackTrace: stackTrace,
      );
      return null;
    } finally {
      if (input != null) {
        await disposeInput(input);
      }
    }
  }
}
