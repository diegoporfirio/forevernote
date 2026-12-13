import 'package:flutter/services.dart';

import 'ocr_service.dart';

/// OCR for iOS and macOS using Apple's Vision framework.
class AppleVisionOcrService implements OcrService {
  const AppleVisionOcrService();

  static const MethodChannel _channel = MethodChannel('forevernote/ocr');

  @override
  Future<String?> recognize(Uint8List imageBytes) async {
    if (imageBytes.isEmpty) {
      return null;
    }
    try {
      final text = await _channel.invokeMethod<String>('recognize', {
        'bytes': imageBytes,
      });
      final normalized = text?.trim() ?? '';
      return normalized.isEmpty ? null : normalized;
    } on Object {
      return null;
    }
  }
}
