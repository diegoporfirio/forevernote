import 'dart:typed_data';

/// Detects the image format of [bytes] so OCR engines receive a matching
/// file extension or MIME type. Falls back to PNG when the signature is
/// unknown; the engine then reports a decode failure instead of reading the
/// wrong format.
String ocrImageExtension(Uint8List bytes) {
  if (_startsWith(bytes, const [0x89, 0x50, 0x4E, 0x47])) {
    return 'png';
  }
  if (_startsWith(bytes, const [0xFF, 0xD8, 0xFF])) {
    return 'jpg';
  }
  if (_startsWith(bytes, const [0x47, 0x49, 0x46, 0x38])) {
    return 'gif';
  }
  if (_startsWith(bytes, const [0x42, 0x4D])) {
    return 'bmp';
  }
  if (_startsWith(bytes, const [0x49, 0x49, 0x2A, 0x00]) ||
      _startsWith(bytes, const [0x4D, 0x4D, 0x00, 0x2A])) {
    return 'tif';
  }
  if (_isWebP(bytes)) {
    return 'webp';
  }
  if (_isHeif(bytes)) {
    return 'heic';
  }
  return 'png';
}

/// MIME type for a format returned by [ocrImageExtension].
String ocrImageMimeType(String extension) {
  return switch (extension) {
    'jpg' => 'image/jpeg',
    'tif' => 'image/tiff',
    _ => 'image/$extension',
  };
}

bool _startsWith(Uint8List bytes, List<int> signature) {
  if (bytes.length < signature.length) {
    return false;
  }
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) {
      return false;
    }
  }
  return true;
}

bool _isWebP(Uint8List bytes) {
  if (bytes.length < 12) {
    return false;
  }
  return bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50;
}

bool _isHeif(Uint8List bytes) {
  if (bytes.length < 12) {
    return false;
  }
  if (bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return false;
  }
  final brand = String.fromCharCodes(bytes.sublist(8, 12));
  return const {'heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1'}.contains(brand);
}
