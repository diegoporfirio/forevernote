import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_quill_delta_from_html/flutter_quill_delta_from_html.dart';
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../data/app_database.dart';
import '../l10n/app_strings.dart';
import 'search/search_index_service.dart';

class EnexImportResult {
  const EnexImportResult({
    required this.notebookName,
    required this.notesImported,
    required this.attachmentsImported,
    required this.tagsCreated,
  });

  final String notebookName;
  final int notesImported;
  final int attachmentsImported;
  final int tagsCreated;
}

class EnexImporter {
  EnexImporter(
    this._database, {
    this.searchIndex,
    this.maxFileBytes = defaultMaxFileBytes,
  });

  final AppDatabase _database;
  final SearchIndexService? searchIndex;
  final int maxFileBytes;

  static const int _maxInlineImageBytes = 3 * 1024 * 1024;
  static const int defaultMaxFileBytes = 200 * 1024 * 1024;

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
    final result = await _database.transaction(() async {
      final notebookId = await _database.ensureNotebook(notebookName);
      final knownTags = <String, int>{};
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

        final resources = note.findElements('resource').toList();
        final inlineImages = <String, String>{};
        final inlineResources = <String, _EnexResource>{};
        final storedResources = <_EnexResource>[];

        for (final resource in resources) {
          final parsed = _parseResource(resource);
          if (parsed == null) {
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
        final noteId = await _database.createNote(
          notebookId: notebookId,
          title: title == null || title.isEmpty
              ? AppStrings.tr('Sem título')
              : title,
          content: content,
          createdAt: createdAt,
          updatedAt: updatedAt,
        );
        importedNoteIds.add(noteId);

        final tagIds = <int>[];
        for (final tag in tags) {
          final cached = knownTags[tag];
          if (cached != null) {
            tagIds.add(cached);
            continue;
          }
          final entity = await _database.ensureTag(tag);
          knownTags[tag] = entity.id;
          tagIds.add(entity.id);
        }
        if (tagIds.isNotEmpty) {
          await _database.setNoteTags(noteId, tagIds, touchNote: false);
        }

        for (final resource in storedResources) {
          final saved = await _databaseAttachment(
            noteId: noteId,
            name: resource.fileName,
            mimeType: resource.mimeType,
            bytes: resource.bytes,
          );
          if (saved) {
            attachmentsImported++;
          }
        }

        notesImported++;
        onProgress?.call(index + 1, noteElements.length);
      }

      return EnexImportResult(
        notebookName: notebookName,
        notesImported: notesImported,
        attachmentsImported: attachmentsImported,
        tagsCreated: knownTags.length,
      );
    });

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

  String _htmlToDeltaJson(String html) {
    try {
      final delta = HtmlToDelta().convert(html);
      return jsonEncode(delta.toJson());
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
    html = html.replaceFirst(RegExp(r'<!DOCTYPE[^>]*>'), '');
    html = html.replaceAll('<en-note>', '<div>');
    html = html.replaceAll('</en-note>', '</div>');
    html = html.replaceAll(
      RegExp(r'<en-crypt[^>]*>.*?</en-crypt>', dotAll: true),
      '<p>${AppStrings.tr('[Conteúdo criptografado do Evernote — não importado]')}</p>',
    );
    html = html.replaceAllMapped(
      RegExp(
        r'<en-media[^>]*hash="([0-9a-fA-F]+)"[^>]*/?>',
        caseSensitive: false,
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
      fileName: (fileName == null || fileName.isEmpty)
          ? _fallbackFileName(mimeType)
          : fileName,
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
