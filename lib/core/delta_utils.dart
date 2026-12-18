import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../l10n/app_strings.dart';
import 'note_table.dart';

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
      } else if (insert is Map && insert.containsKey(tableEmbedType)) {
        final table = NoteTable.tryDecode(insert[tableEmbedType]);
        if (table != null) {
          buffer.write(' ${table.toPlainText()} ');
        }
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

String inlineImageHash(String dataUri) =>
    sha256.convert(utf8.encode(dataUri)).toString();

/// Returns the hashes of inline images embedded in a Quill Delta.
Set<String> inlineImageHashes(String content) {
  final hashes = <String>{};
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return hashes;
    }
    for (final operation in decoded) {
      if (operation is! Map) {
        continue;
      }
      final insert = operation['insert'];
      if (insert is Map && insert['image'] is String) {
        hashes.add(inlineImageHash(insert['image'] as String));
      }
    }
  } catch (_) {
    // Ignore malformed content.
  }
  return hashes;
}

/// Finds the data URI of an inline image matching [imageHash].
String? inlineImageDataUri(String content, String imageHash) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return null;
    }
    for (final operation in decoded) {
      if (operation is! Map) {
        continue;
      }
      final insert = operation['insert'];
      if (insert is Map && insert['image'] is String) {
        final uri = insert['image'] as String;
        if (inlineImageHash(uri) == imageHash) {
          return uri;
        }
      }
    }
  } catch (_) {
    // Ignore malformed content.
  }
  return null;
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
