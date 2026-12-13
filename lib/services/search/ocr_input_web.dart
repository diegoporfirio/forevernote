import 'dart:convert';
import 'dart:typed_data';

/// Tesseract.js on the web accepts a data URL directly.
Future<String> prepareOcrInput(Uint8List bytes) async {
  return 'data:image/png;base64,${base64Encode(bytes)}';
}
