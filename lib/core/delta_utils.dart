import 'dart:convert';

const String emptyDeltaJson = '[{"insert":"\\n"}]';

/// Extrai texto simples de um Delta do Quill, suficiente para busca e prévia.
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

/// Valida se o texto é um Delta serializado em JSON.
bool isValidDeltaJson(String content) {
  try {
    final decoded = jsonDecode(content);
    return decoded is List;
  } catch (_) {
    return false;
  }
}
