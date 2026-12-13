import 'dart:convert';
import 'dart:typed_data';

import 'ocr_image_format.dart';

/// Tesseract.js on the web accepts a data URL directly.
Future<String> prepareOcrInput(Uint8List bytes) async {
  final extension = ocrImageExtension(bytes);
  final mime = ocrImageMimeType(extension);
  return 'data:$mime;base64,${base64Encode(bytes)}';
}

Future<void> disposeOcrInput(String input) async {}
