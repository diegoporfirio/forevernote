import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../l10n/app_strings.dart';
import 'note_table.dart';

const String emptyDeltaJson = '[{"insert":"\\n"}]';

const String pdfAttachmentEmbedType = 'pdf_attachment';
const String attachmentEmbedType = 'attachment';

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
      } else if (insert is Map && insert[pdfAttachmentEmbedType] is String) {
        buffer.write(' ${AppStrings.tr('[PDF anexado]')} ');
      } else if (insert is Map && insert[attachmentEmbedType] is String) {
        buffer.write(' ${AppStrings.tr('[anexo]')} ');
      }
    }
    return buffer.toString().replaceAll('﻿', '');
  } catch (_) {
    return '';
  }
}

/// Whether a link URL uses an allowed scheme. Anything else (`javascript:`,
/// `data:`, custom app schemes, ...) must never be stored in a note or
/// handed to the OS launcher: imported/synced content is untrusted.
bool isAllowedLinkUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !uri.hasScheme) {
    return false;
  }
  return switch (uri.scheme.toLowerCase()) {
    'http' || 'https' || 'mailto' || 'forevernote' => true,
    _ => false,
  };
}

/// Strips `link` attributes with disallowed schemes from a Delta JSON
/// document, keeping the linked text itself. Returns the input unchanged
/// when nothing needs stripping (or it does not parse).
String sanitizeDeltaLinks(String content) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    for (final operation in decoded) {
      if (operation is Map) {
        final attributes = operation['attributes'];
        if (attributes is Map && attributes['link'] is String) {
          final link = attributes['link'] as String;
          if (!isAllowedLinkUrl(link)) {
            attributes.remove('link');
            changed = true;
            if (attributes.isEmpty) {
              operation.remove('attributes');
            }
          }
        }
      }
    }
    return changed ? jsonEncode(decoded) : content;
  } catch (_) {
    return content;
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

String inlineImageHash(String dataUri) {
  final canonical = canonicalImageDataUri(dataUri);
  return sha256.convert(utf8.encode(canonical ?? dataUri)).toString();
}

/// Canonical identifier of a media blob: SHA-256 of its canonical data URI.
///
/// The same bytes/mime always produce the same hash regardless of how the
/// original data URI was formatted (whitespace, padding, base64 variants).
String mediaDataUriHash(String mimeType, Uint8List bytes) =>
    sha256.convert(utf8.encode(buildImageDataUri(mimeType, bytes))).toString();

const String mediaReferencePrefix = 'fnmedia:';

String mediaReference(String sha256) => '$mediaReferencePrefix$sha256';

String? mediaReferenceHash(Object? value) {
  if (value is! String || !value.startsWith(mediaReferencePrefix)) {
    return null;
  }
  final hash = value.substring(mediaReferencePrefix.length);
  return hash.isEmpty ? null : hash;
}

/// Extracts the MIME type from an embedded `data:image/...;base64,` URI.
String? dataUriMimeType(String value) {
  if (!value.startsWith('data:image/')) {
    return null;
  }
  final headerEnd = value.indexOf(',');
  if (headerEnd <= 5) {
    return null;
  }
  final header = value.substring(5, headerEnd);
  final semi = header.indexOf(';base64');
  if (semi <= 0) {
    return null;
  }
  return header.substring(0, semi);
}

Uint8List? decodeDataUriBytes(String value) {
  if (dataUriMimeType(value) == null) {
    return null;
  }
  final comma = value.indexOf(',');
  if (comma < 0) {
    return null;
  }
  // Accept the same whitespace-tolerant base64 accepted by the image embed
  // validator, then canonicalize when hashing/storing.
  final cleaned = value.substring(comma + 1).replaceAll(RegExp(r'\s+'), '');
  try {
    return Uint8List.fromList(base64Decode(cleaned));
  } on FormatException {
    return null;
  }
}

String buildImageDataUri(String mimeType, Uint8List bytes) =>
    'data:$mimeType;base64,${base64Encode(bytes)}';

/// Canonical form of an embedded image data URI, or null when malformed.
String? canonicalImageDataUri(String dataUri) {
  final mimeType = dataUriMimeType(dataUri);
  if (mimeType == null) {
    return null;
  }
  final bytes = decodeDataUriBytes(dataUri);
  if (bytes == null) {
    return null;
  }
  return buildImageDataUri(mimeType, bytes);
}

/// Rewrites embedded `data:image/...;base64` embeds to `fnmedia:<hash>`
/// references without touching any database. Hashing/sync comparisons use
/// this canonical form so a hydrated local note and a dehydrated remote note
/// with the same image compare equal.
String dehydrateInlineImages(String content) {
  if (!content.contains('data:image/')) {
    return content;
  }
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    final ops = <dynamic>[];
    for (final raw in decoded) {
      if (raw is Map) {
        final insert = raw['insert'];
        if (insert is Map && insert['image'] is String) {
          final image = insert['image'] as String;
          if (dataUriMimeType(image) != null) {
            final nextInsert = Map<String, dynamic>.from(insert)
              ..['image'] = mediaReference(inlineImageHash(image));
            ops.add({...raw.cast<String, dynamic>(), 'insert': nextInsert});
            changed = true;
            continue;
          }
        }
      }
      ops.add(raw);
    }
    return changed ? jsonEncode(ops) : content;
  } catch (_) {
    return content;
  }
}

/// Rewrites `fnmedia:<old>` references using [renames].
String replaceMediaReferenceHashes(
  String content,
  Map<String, String> renames,
) {
  if (renames.isEmpty || !content.contains(mediaReferencePrefix)) {
    return content;
  }
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    final ops = <dynamic>[];
    for (final raw in decoded) {
      if (raw is Map) {
        final insert = raw['insert'];
        if (insert is Map && insert['image'] is String) {
          final image = insert['image'] as String;
          final oldHash = mediaReferenceHash(image);
          final replacement = oldHash == null ? null : renames[oldHash];
          if (oldHash != null && replacement != null) {
            final nextInsert = Map<String, dynamic>.from(insert)
              ..['image'] = mediaReference(replacement);
            ops.add({...raw.cast<String, dynamic>(), 'insert': nextInsert});
            changed = true;
            continue;
          }
        }
      }
      ops.add(raw);
    }
    return changed ? jsonEncode(ops) : content;
  } catch (_) {
    return content;
  }
}

/// Replaces `fnmedia:<hash>` image references using [dataUrisByHash].
String hydrateMediaReferences(
  String content,
  Map<String, String> dataUrisByHash,
) {
  if (dataUrisByHash.isEmpty || !content.contains(mediaReferencePrefix)) {
    return content;
  }
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    final ops = <dynamic>[];
    for (final raw in decoded) {
      if (raw is Map) {
        final insert = raw['insert'];
        if (insert is Map && insert['image'] is String) {
          final hash = mediaReferenceHash(insert['image']);
          final uri = hash == null ? null : dataUrisByHash[hash];
          if (hash != null && uri != null) {
            final nextInsert = Map<String, dynamic>.from(insert)
              ..['image'] = uri;
            ops.add({...raw.cast<String, dynamic>(), 'insert': nextInsert});
            changed = true;
            continue;
          }
        }
      }
      ops.add(raw);
    }
    return changed ? jsonEncode(ops) : content;
  } catch (_) {
    return content;
  }
}

/// Returns the media hashes referenced by image embeds in [content].
Set<String> mediaReferenceHashesInContent(String content) {
  final hashes = <String>{};
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return hashes;
    }
    for (final raw in decoded) {
      if (raw is! Map) {
        continue;
      }
      final insert = raw['insert'];
      if (insert is Map) {
        final hash = mediaReferenceHash(insert['image']);
        if (hash != null) {
          hashes.add(hash);
        }
      }
    }
  } catch (_) {
    // Ignore malformed content.
  }
  return hashes;
}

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
        final image = insert['image'] as String;
        hashes.add(mediaReferenceHash(image) ?? inlineImageHash(image));
      }
    }
  } catch (_) {
    // Ignore malformed content.
  }
  return hashes;
}

/// Finds the data URI of an inline image matching [imageHash].
String? inlineImageDataUri(String content, String imageHash) {
  return inlineImageDataUrisByHash(content)[imageHash];
}

/// Decodes [content] once and returns every inline image's canonical hash to
/// its data URI. Avoids re-parsing and re-hashing a note per pending image.
Map<String, String> inlineImageDataUrisByHash(String content) {
  final result = <String, String>{};
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return result;
    }
    for (final operation in decoded) {
      if (operation is! Map) {
        continue;
      }
      final insert = operation['insert'];
      if (insert is Map && insert['image'] is String) {
        final uri = insert['image'] as String;
        final hash = mediaReferenceHash(uri) ?? inlineImageHash(uri);
        result.putIfAbsent(hash, () => uri);
      }
    }
  } catch (_) {
    // Ignore malformed content.
  }
  return result;
}

/// Whether [content] already contains an inline PDF embed for [attachmentId].
bool deltaContainsPdfAttachment(String content, String attachmentId) {
  return _deltaContainsAttachmentEmbed(content, attachmentId, const [
    pdfAttachmentEmbedType,
  ]);
}

/// Whether [content] already contains any inline embed for [attachmentId].
bool deltaContainsAttachment(String content, String attachmentId) {
  return _deltaContainsAttachmentEmbed(content, attachmentId, const [
    attachmentEmbedType,
    pdfAttachmentEmbedType,
  ]);
}

bool _deltaContainsAttachmentEmbed(
  String content,
  String attachmentId,
  List<String> embedTypes,
) {
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return false;
    }
    for (final raw in decoded) {
      if (raw is! Map) {
        continue;
      }
      final insert = raw['insert'];
      if (insert is Map &&
          embedTypes.any((type) => insert[type] == attachmentId)) {
        return true;
      }
    }
  } catch (_) {
    // Ignore malformed content.
  }
  return false;
}

/// Rewrites inline attachment/PDF embed IDs in [content] according to [idMap].
///
/// Used when duplicating a note: the copy owns independent attachment rows, so
/// embeds in the copied body must point at the duplicate attachments.
String remapAttachmentEmbedIds(String content, Map<String, String> idMap) {
  if (idMap.isEmpty) {
    return content;
  }
  try {
    final decoded = jsonDecode(content);
    if (decoded is! List) {
      return content;
    }
    var changed = false;
    for (final raw in decoded) {
      if (raw is! Map) {
        continue;
      }
      final insert = raw['insert'];
      if (insert is! Map) {
        continue;
      }
      for (final type in const [attachmentEmbedType, pdfAttachmentEmbedType]) {
        final rawId = insert[type];
        if (rawId is String) {
          final next = idMap[rawId.trim()];
          if (next != null && next != rawId) {
            insert[type] = next;
            changed = true;
          }
        }
      }
    }
    return changed ? jsonEncode(decoded) : content;
  } catch (_) {
    return content;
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
        if (insert is Map && insert[pdfAttachmentEmbedType] is String) {
          return <String, dynamic>{
            'insert': ' [${AppStrings.tr('[PDF anexado]')}] ',
          };
        }
        if (insert is Map && insert[attachmentEmbedType] is String) {
          return <String, dynamic>{'insert': ' [${AppStrings.tr('[anexo]')}] '};
        }
        if (insert is Map && insert['image'] is String) {
          final src = (insert['image'] as String).trim();
          if (!src.startsWith('data:image/')) {
            final lower = src.toLowerCase();
            final isExternal =
                lower.startsWith('http://') || lower.startsWith('https://');
            return <String, dynamic>{
              'insert': isExternal
                  ? ' [${AppStrings.tr('Imagem externa bloqueada')}] '
                  : ' [${AppStrings.tr('Imagem local bloqueada')}] ',
            };
          }
        }
      }
      return operation;
    }).toList();
    // Exported HTML/Markdown/PDF must not carry active or internal link schemes.
    final withoutInternal = _stripInternalLinksForExport(sanitized);
    return sanitizeDeltaLinks(jsonEncode(withoutInternal));
  } catch (_) {
    return content;
  }
}

List<dynamic> _stripInternalLinksForExport(List<dynamic> ops) {
  return ops.map((operation) {
    if (operation is! Map) {
      return operation;
    }
    final attrs = operation['attributes'];
    if (attrs is! Map) {
      return operation;
    }
    final link = attrs['link'];
    if (link is String &&
        link.trim().toLowerCase().startsWith('forevernote://')) {
      final copy = Map<String, dynamic>.from(operation);
      final nextAttrs = Map<String, dynamic>.from(attrs)..remove('link');
      if (nextAttrs.isEmpty) {
        copy.remove('attributes');
      } else {
        copy['attributes'] = nextAttrs;
      }
      return copy;
    }
    return operation;
  }).toList();
}
