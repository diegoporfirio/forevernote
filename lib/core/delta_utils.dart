import 'dart:convert';

import '../l10n/app_strings.dart';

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
      if (operation is! Map) {
        continue;
      }
      final insert = operation['insert'];
      if (insert is String) {
        buffer.write(insert);
      } else if (insert is Map && insert.containsKey('encrypted_text')) {
        buffer.write(' ${AppStrings.tr('[texto criptografado]')} ');
      } else if (insert is Map && insert['youtube'] is String) {
        buffer.write(' https://youtu.be/${insert['youtube']} ');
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

/// Replaces encrypted embeds with a readable placeholder for export/share.
String deltaJsonForExport(String content) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    final sanitized = decoded.map((operation) {
      if (operation is Map) {
        final insert = operation['insert'];
        if (insert is Map && insert.containsKey('encrypted_text')) {
          return <String, dynamic>{
            'insert': ' [${AppStrings.tr('[texto criptografado]')}] ',
          };
        }
        if (insert is Map && insert['youtube'] is String) {
          return <String, dynamic>{
            'insert': 'https://youtu.be/${insert['youtube']}',
          };
        }
      }
      return operation;
    }).toList();
    return jsonEncode(sanitized);
  } catch (_) {
    return content;
  }
}
