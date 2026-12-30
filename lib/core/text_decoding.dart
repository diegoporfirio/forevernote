import 'dart:convert';
import 'dart:typed_data';

/// Decodes a text attachment or buffer into a string.
///
/// Supports UTF-8 (with or without BOM), UTF-16 with BOM (common for text
/// files exported by Windows apps) and falls back to Latin-1 for legacy
/// single-byte files instead of rendering replacement characters.
String decodeTextBytes(Uint8List bytes) {
  if (bytes.isEmpty) {
    return '';
  }
  if (bytes.length >= 2) {
    final first = bytes[0];
    final second = bytes[1];
    if (first == 0xFF && second == 0xFE) {
      return _decodeUtf16(bytes, littleEndian: true, offset: 2);
    }
    if (first == 0xFE && second == 0xFF) {
      return _decodeUtf16(bytes, littleEndian: false, offset: 2);
    }
  }
  var offset = 0;
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    offset = 3;
  }
  final slice = offset == 0 ? bytes : Uint8List.sublistView(bytes, offset);
  try {
    return utf8.decode(slice);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

String _decodeUtf16(
  Uint8List bytes, {
  required bool littleEndian,
  required int offset,
}) {
  final units = <int>[];
  for (var index = offset; index + 1 < bytes.length; index += 2) {
    final first = bytes[index];
    final second = bytes[index + 1];
    units.add(littleEndian ? first | (second << 8) : (first << 8) | second);
  }
  return String.fromCharCodes(units);
}
