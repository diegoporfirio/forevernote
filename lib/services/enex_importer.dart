import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../core/delta_utils.dart';
import '../core/safe_file_name.dart';
import '../data/app_database.dart';
import '../l10n/app_strings.dart';
import 'search/search_index_service.dart';

/// One note that could not be imported; the rest of the file still imports.
class EnexImportError {
  const EnexImportError({required this.title, required this.message});

  final String title;
  final String message;
}

class EnexImportResult {
  const EnexImportResult({
    required this.notebookName,
    required this.notesImported,
    required this.attachmentsImported,
    required this.tagsCreated,
    this.duplicatesSkipped = 0,
    this.skippedResources = 0,
    this.truncatedNames = 0,
    this.errors = const [],
  });

  final String notebookName;
  final int notesImported;
  final int attachmentsImported;
  final int tagsCreated;
  final int duplicatesSkipped;
  final int skippedResources;
  final int truncatedNames;
  final List<EnexImportError> errors;
}

class EnexImporter {
  EnexImporter(
    this._database, {
    this.searchIndex,
    this.maxFileBytes = defaultMaxFileBytes,
    this.maxResourceBytes = defaultMaxResourceBytes,
  });

  final AppDatabase _database;
  final SearchIndexService? searchIndex;
  final int maxFileBytes;

  /// Per-resource cap applied to every imported attachment, mirroring
  /// `AttachmentService.maxAttachmentBytes` so a large `.enex` cannot
  /// bypass the attachment limit one resource at a time. Oversized
  /// resources are skipped and counted in `skippedResources`.
  final int maxResourceBytes;

  static const int _maxInlineImageBytes = 3 * 1024 * 1024;
  static const int defaultMaxFileBytes = 200 * 1024 * 1024;
  static const int defaultMaxResourceBytes = 80 * 1024 * 1024;

  Future<EnexImportResult> import({
    required String xmlContent,
    required String notebookName,
    void Function(int current, int total)? onProgress,
  }) async {
    if (xmlContent.length > maxFileBytes ||
        utf8.encode(xmlContent).length > maxFileBytes) {
      throw FormatException(
        AppStrings.tr(
          'Arquivo .enex muito grande (limite de {size} bytes).',
          args: {'size': maxFileBytes},
        ),
      );
    }
    // Never let DTD entity declarations reach the parser: they are the
    // classic XML entity-expansion (billion laughs) vector and legitimate
    // ENEX exports have no use for them.
    if (RegExp(r'<!ENTITY\b', caseSensitive: false).hasMatch(xmlContent)) {
      throw FormatException(
        AppStrings.tr(
          'Arquivo .enex inválido: entidades XML não são suportadas.',
        ),
      );
    }
    final XmlDocument document;
    try {
      document = XmlDocument.parse(xmlContent);
    } on XmlException catch (error) {
      throw FormatException(
        AppStrings.tr(
          'Arquivo .enex inválido: {error}',
          args: {'error': error},
        ),
      );
    }

    final noteElements = document.findAllElements('note').toList();
    if (noteElements.isEmpty) {
      throw FormatException(
        AppStrings.tr('Nenhuma nota encontrada neste arquivo .enex.'),
      );
    }

    final importedNoteIds = <int>[];
    final errors = <EnexImportError>[];
    var duplicatesSkipped = 0;
    var skippedResources = 0;
    var truncatedNames = 0;
    final truncatedTagNames = <String>{};

    String truncateName(String name, int maxLength) {
      final trimmed = name.trim();
      if (trimmed.runes.length <= maxLength) {
        return trimmed;
      }
      truncatedNames++;
      return String.fromCharCodes(trimmed.runes.take(maxLength)).trimRight();
    }

    final truncatedNotebookName = truncateName(notebookName, 120);
    final notebookId = await _database.ensureNotebook(truncatedNotebookName);
    final knownTags = <String, int>{};
    final existingNoteKeys = <String>{
      for (final note in await _database.noteImportDedupRows())
        _dedupKey(note.title, note.createdAt, note.plainText),
    };
    final seenGuids = <String>{};
    var notesImported = 0;
    var attachmentsImported = 0;

    for (var index = 0; index < noteElements.length; index++) {
      final note = noteElements[index];
      final title = _firstText(note, 'title')?.trim();
      final rawContent = _firstText(note, 'content') ?? '';
      final createdAt = _parseEnexDate(_firstText(note, 'created'));
      final updatedAt =
          _parseEnexDate(_firstText(note, 'updated')) ?? createdAt;
      final tags = note
          .findElements('tag')
          .map((element) => element.innerText.trim())
          .where((tag) => tag.isNotEmpty)
          .toSet();

      // Intra-file GUID duplicates (and re-imports matched below by
      // title+date+content) must not create copy after copy.
      final guid =
          note.getAttribute('guid') ?? _firstText(note, 'guid')?.trim();
      if (guid != null && guid.isNotEmpty && !seenGuids.add(guid)) {
        duplicatesSkipped++;
        onProgress?.call(index + 1, noteElements.length);
        continue;
      }

      final resources = note.findElements('resource').toList();
      final inlineImages = <String, String>{};
      final inlineResources = <String, _EnexResource>{};
      final storedResources = <_EnexResource>[];

      for (final resource in resources) {
        final parsed = _parseResource(resource);
        if (parsed == null || parsed.bytes.length > maxResourceBytes) {
          skippedResources++;
          continue;
        }
        final isInline =
            parsed.isImage &&
            parsed.bytes.length <= _maxInlineImageBytes &&
            _supportsInline(parsed.mimeType);
        if (isInline) {
          inlineImages[parsed.hash] =
              'data:${parsed.mimeType};base64,${base64Encode(parsed.bytes)}';
          inlineResources[parsed.hash] = parsed;
        } else {
          storedResources.add(parsed);
        }
      }

      final usedInlineHashes = <String>{};
      final html = _prepareHtml(
        rawContent,
        inlineImages,
        usedInlineHashes: usedInlineHashes,
      );
      // Small images not referenced by <en-media> must not disappear.
      for (final entry in inlineResources.entries) {
        if (!usedInlineHashes.contains(entry.key)) {
          storedResources.add(entry.value);
        }
      }
      final content = _htmlToDeltaJson(html);
      final resolvedTitle = title == null || title.isEmpty
          ? AppStrings.tr('Sem título')
          : title;
      final dedupKey = _dedupKey(
        resolvedTitle,
        createdAt,
        plainTextFromDeltaJson(content),
      );
      if (existingNoteKeys.contains(dedupKey)) {
        duplicatesSkipped++;
        onProgress?.call(index + 1, noteElements.length);
        continue;
      }

      // One transaction per note: a single bad note (constraint, oversized
      // attachment, ...) rolls back only itself, not the whole file.
      final newTags = <String, int>{};
      var savedAttachments = 0;
      try {
        final noteId = await _database.transaction(() async {
          final createdId = await _database.createNote(
            notebookId: notebookId,
            title: resolvedTitle,
            content: content,
            createdAt: createdAt,
            updatedAt: updatedAt,
          );

          final tagIds = <int>[];
          for (final rawTag in tags) {
            // Tag names are capped at 60 chars by the schema; truncate
            // instead of failing the whole note (and with it, the import).
            var tag = rawTag;
            if (tag.runes.length > 60) {
              if (truncatedTagNames.add(rawTag)) {
                truncatedNames++;
              }
              tag = String.fromCharCodes(tag.runes.take(60)).trimRight();
            }
            final cached = knownTags[tag] ?? newTags[tag];
            if (cached != null) {
              tagIds.add(cached);
              continue;
            }
            final entity = await _database.ensureTag(tag);
            newTags[tag] = entity.id;
            tagIds.add(entity.id);
          }
          if (tagIds.isNotEmpty) {
            await _database.setNoteTags(createdId, tagIds, touchNote: false);
          }

          for (final resource in storedResources) {
            final saved = await _databaseAttachment(
              noteId: createdId,
              name: resource.fileName,
              mimeType: resource.mimeType,
              bytes: resource.bytes,
            );
            if (saved) {
              savedAttachments++;
            }
          }
          return createdId;
        });
        importedNoteIds.add(noteId);
        knownTags.addAll(newTags);
        existingNoteKeys.add(dedupKey);
        attachmentsImported += savedAttachments;
        notesImported++;
      } catch (error) {
        errors.add(
          EnexImportError(title: resolvedTitle, message: error.toString()),
        );
      }
      onProgress?.call(index + 1, noteElements.length);
    }

    final result = EnexImportResult(
      notebookName: truncatedNotebookName,
      notesImported: notesImported,
      attachmentsImported: attachmentsImported,
      tagsCreated: knownTags.length,
      duplicatesSkipped: duplicatesSkipped,
      skippedResources: skippedResources,
      truncatedNames: truncatedNames,
      errors: errors,
    );

    final index = searchIndex;
    if (index != null && importedNoteIds.isNotEmpty) {
      try {
        await index.indexNotes(importedNoteIds);
      } catch (_) {
        // The import succeeded; startup processing retries pending indexing.
      }
    }
    return result;
  }

  Future<bool> _databaseAttachment({
    required int noteId,
    required String name,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final id = const Uuid().v4();
    await _database.insertAttachment(
      AttachmentsCompanion.insert(
        id: id,
        noteId: noteId,
        name: name,
        mimeType: mimeType,
        size: bytes.length,
        sha256: sha256.convert(bytes).toString(),
        bytes: bytes,
      ),
      touchNote: false,
    );
    return true;
  }

  static String _dedupKey(String title, DateTime? createdAt, String plainText) {
    final seconds = createdAt == null
        ? -1
        : createdAt.millisecondsSinceEpoch ~/ 1000;
    final digest = sha256.convert(utf8.encode(plainText)).toString();
    return '$title\u0000$seconds\u0000$digest';
  }

  String _htmlToDeltaJson(String html) {
    try {
      final delta = HtmlToDelta().convert(html);
      // ENEX HTML bypasses HtmlService.importHtml's link sanitizer, so
      // strip disallowed link schemes here at the conversion boundary.
      return sanitizeDeltaLinks(jsonEncode(delta.toJson()));
    } catch (_) {
      final plain = html
          .replaceAll(RegExp(r'<[^>]+>'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      return jsonEncode(<Map<String, dynamic>>[
        {'insert': '$plain\n'},
      ]);
    }
  }

  String _prepareHtml(
    String rawContent,
    Map<String, String> inlineImages, {
    Set<String>? usedInlineHashes,
  }) {
    var html = rawContent;
    html = html.replaceFirst(RegExp(r'<\?xml[^>]*\?>'), '');
    html = _stripDoctype(html);
    html = html.replaceAll(
      RegExp(r'<en-note\b[^>]*>', caseSensitive: false),
      '<div>',
    );
    html = html.replaceAll(
      RegExp(r'</en-note>', caseSensitive: false),
      '</div>',
    );
    html = html.replaceAll(
      RegExp(
        r'<(script|style|iframe|object|embed)\b[^>]*>.*?</\1>',
        caseSensitive: false,
        dotAll: true,
      ),
      '',
    );
    html = html.replaceAll(
      RegExp(r'<en-crypt[^>]*>.*?</en-crypt>', dotAll: true),
      '<p>${AppStrings.tr('[Conteúdo criptografado do Evernote — não importado]')}</p>',
    );
    html = html.replaceAllMapped(
      RegExp(
        r'''<en-media\b[^>]*hash=["']([0-9a-fA-F]+)["'][^>]*(?:/>|>.*?</en-media>)''',
        caseSensitive: false,
        dotAll: true,
      ),
      (match) {
        final hash = match.group(1)?.toLowerCase();
        final dataUri = hash == null ? null : inlineImages[hash];
        if (dataUri == null) {
          return '';
        }
        if (hash != null) {
          usedInlineHashes?.add(hash);
        }
        return '<img src="$dataUri" />';
      },
    );
    return html;
  }

  /// Removes a leading DOCTYPE declaration. A regex stopping at the first
  /// `>` breaks on internal subsets (`[ <!ENTITY ...> ]`), so scan with
  /// bracket/quote awareness instead.
  static String _stripDoctype(String html) {
    final match = RegExp(r'<!DOCTYPE', caseSensitive: false).firstMatch(html);
    if (match == null) {
      return html;
    }
    var depth = 0;
    String? quote;
    for (var i = match.start; i < html.length; i++) {
      final char = html[i];
      if (quote != null) {
        if (char == quote) {
          quote = null;
        }
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
      } else if (char == '[') {
        depth++;
      } else if (char == ']') {
        depth--;
      } else if (char == '>' && depth <= 0) {
        return html.substring(0, match.start) + html.substring(i + 1);
      }
    }
    return html;
  }

  static _EnexResource? _parseResource(XmlElement resource) {
    final dataElement = _firstElement(resource, 'data');
    if (dataElement == null) {
      return null;
    }
    final raw = dataElement.innerText.replaceAll(RegExp(r'\s'), '');
    if (raw.isEmpty) {
      return null;
    }
    final Uint8List bytes;
    try {
      bytes = base64Decode(raw);
    } on FormatException {
      return null;
    }
    final mimeType =
        _firstText(resource, 'mime')?.trim() ??
        dataElement.getAttribute('mime') ??
        'application/octet-stream';
    final attributes = _firstElement(resource, 'resource-attributes');
    final fileName = attributes == null
        ? null
        : _firstText(attributes, 'file-name')?.trim();
    return _EnexResource(
      hash: md5.convert(bytes).toString(),
      mimeType: mimeType,
      // File names come from the imported XML; strip any path components
      // before the name is ever handed to a saver or share sheet.
      fileName: (fileName == null || fileName.isEmpty)
          ? _fallbackFileName(mimeType)
          : safeAttachmentFileName(fileName),
      bytes: bytes,
    );
  }

  static String _fallbackFileName(String mimeType) {
    final extension = switch (mimeType) {
      'image/png' => 'png',
      'image/jpeg' => 'jpg',
      'image/gif' => 'gif',
      'image/webp' => 'webp',
      'application/pdf' => 'pdf',
      _ => 'bin',
    };
    return 'anexo-evernote.$extension';
  }

  static bool _supportsInline(String mimeType) {
    return mimeType == 'image/png' ||
        mimeType == 'image/jpeg' ||
        mimeType == 'image/gif' ||
        mimeType == 'image/webp';
  }

  static DateTime? _parseEnexDate(String? value) {
    if (value == null || value.isEmpty) {
      return null;
    }
    final match = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$')
        .firstMatch(value.trim());
    if (match == null) {
      return DateTime.tryParse(value);
    }
    return DateTime.utc(
      int.parse(match.group(1)!),
      int.parse(match.group(2)!),
      int.parse(match.group(3)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }

  static XmlElement? _firstElement(XmlElement parent, String name) {
    final elements = parent.findElements(name);
    return elements.isEmpty ? null : elements.first;
  }

  static String? _firstText(XmlElement parent, String name) {
    return _firstElement(parent, name)?.innerText;
  }
}

class _EnexResource {
  const _EnexResource({
    required this.hash,
    required this.mimeType,
    required this.fileName,
    required this.bytes,
  });

  final String hash;
  final String mimeType;
  final String fileName;
  final Uint8List bytes;

  bool get isImage => mimeType.startsWith('image/');
}
