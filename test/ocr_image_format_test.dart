import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/search/ocr_image_format.dart';

Uint8List _bytes(List<int> prefix, {int length = 16}) {
  final bytes = Uint8List(length);
  bytes.setRange(0, prefix.length, prefix);
  return bytes;
}

void main() {
  test('detects common image signatures', () {
    expect(ocrImageExtension(_bytes([0x89, 0x50, 0x4E, 0x47])), 'png');
    expect(ocrImageExtension(_bytes([0xFF, 0xD8, 0xFF])), 'jpg');
    expect(ocrImageExtension(_bytes([0x47, 0x49, 0x46, 0x38])), 'gif');
    expect(ocrImageExtension(_bytes([0x42, 0x4D])), 'bmp');
    expect(ocrImageExtension(_bytes([0x49, 0x49, 0x2A, 0x00])), 'tif');
    expect(ocrImageExtension(_bytes([0x4D, 0x4D, 0x00, 0x2A])), 'tif');
  });

  test('detects WebP and HEIF containers', () {
    final webp = _bytes([
      0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, //
      0x57, 0x45, 0x42, 0x50,
    ]);
    expect(ocrImageExtension(webp), 'webp');

    final heic = _bytes([
      0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, //
      0x68, 0x65, 0x69, 0x63,
    ]);
    expect(ocrImageExtension(heic), 'heic');
  });

  test('falls back to PNG for unknown or short input', () {
    expect(ocrImageExtension(Uint8List(0)), 'png');
    expect(ocrImageExtension(_bytes([1, 2, 3])), 'png');
  });

  test('maps extensions to MIME types', () {
    expect(ocrImageMimeType('png'), 'image/png');
    expect(ocrImageMimeType('jpg'), 'image/jpeg');
    expect(ocrImageMimeType('tif'), 'image/tiff');
    expect(ocrImageMimeType('webp'), 'image/webp');
  });
}
