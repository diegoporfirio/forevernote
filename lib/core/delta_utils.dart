import 'dart:convert';

const String emptyDeltaJson = '[{"insert":"\\n"}]';

/// Extracts plain text from a Quill Delta, enough for search and preview.
String plainTextFromDeltaJson(String content) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return '';
    }
    final buffer = StringBuffer();
    for (final operation in decoded) {
      if (operation is Map && operation['insert'] is String) {
        buffer.write(operation['insert'] as String);
      }
    }
    return buffer.toString().replaceAll('﻿', '');
  } catch (_) {
    return '';
  }
}

/// Validates whether the text is a Delta serialized as JSON.
bool isValidDeltaJson(String content) {
  try {
    final decoded = jsonDecode(content);
    return decoded is List;
  } catch (_) {
    return false;
  }
}
