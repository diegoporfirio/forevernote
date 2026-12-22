import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../core/app_config.dart';
import '../../core/delta_utils.dart';
import '../../core/text_truncation.dart';
import '../html_service.dart';
import '../markdown_service.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../security/vault_controller.dart';
import 'snapshot_document.dart';
import 'snapshot_file.dart';

/// Builds selective `.fnec` snapshots and portable ZIP exports without reading
/// the whole vault.
class SelectiveExportService {
  SelectiveExportService(this._database);

  final AppDatabase _database;

  Future<SnapshotDocument> buildSnapshot(Iterable<int> noteIds) async {
    final requested = noteIds.toSet().toList();
    if (requested.isEmpty) {
      throw ArgumentError.value(noteIds, 'noteIds', 'must not be empty');
    }
    final missing = await _database.ensureAllBlobsCached();
    if (missing > 0) {
      throw StateError(
        AppStrings.tr(
          'Alguns anexos só estão no Google Drive. Conecte a conta e aguarde o download antes de exportar.',
        ),
      );
    }
    return _database.transaction(() async {
      await _database.ensureAllSyncIds();
      final notes = await _database.notesByIds(requested);
      if (notes.isEmpty) {
        throw StateError(
          AppStrings.tr('Nenhuma nota encontrada para exportar.'),
        );
      }
      final noteIdsFound = notes.map((note) => note.id).toSet();
      final notebookIds = {
        for (final note in notes)
          if (note.notebookId != null) note.notebookId!,
      };
      final allNotebooks = await _database.allNotebooks();
      final notebooks = allNotebooks
          .where((notebook) => notebookIds.contains(notebook.id))
          .toList();
      final allNoteTags = await _database.allNoteTags();
      final noteTags = allNoteTags
          .where((row) => noteIdsFound.contains(row.noteId))
          .toList();
      final tagIds = noteTags.map((row) => row.tagId).toSet();
      final tags = (await _database.allTags())
          .where((tag) => tagIds.contains(tag.id))
          .toList();
      final notebooksIncluded = {for (final row in notebooks) row.id};
      final tagsIncluded = {for (final row in tags) row.id};
      final attachments = await _database.attachmentsForNotes(noteIdsFound);
      final versions = await _database.noteVersionsForNotes(noteIdsFound);
      final reminders = await _database.remindersForNotes(noteIdsFound);
      final reminderIds = {for (final row in reminders) row.id};
      final syncIds = (await _database.allSyncIds()).where((row) {
        return switch (row.entity) {
          'note' => noteIdsFound.contains(row.localId),
          'notebook' => notebooksIncluded.contains(row.localId),
          'tag' => tagsIncluded.contains(row.localId),
          'reminder' => reminderIds.contains(row.localId),
          _ => false,
        };
      }).toList();

      final noteContents = <int, String>{};
      for (final note in notes) {
        noteContents[note.id] = await _database.dehydrateContentMedia(
          note.content,
        );
      }
      final versionContents = <int, String>{};
      for (final version in versions) {
        versionContents[version.id] = await _database.dehydrateContentMedia(
          version.content,
        );
      }
      final mediaHashes = <String>{
        for (final content in noteContents.values)
          ...mediaReferenceHashesInContent(content),
        for (final content in versionContents.values)
          ...mediaReferenceHashesInContent(content),
      };
      final media = await _database.mediaBlobsForHashes(mediaHashes);
      final deviceId = await _database.getOrCreateDeviceId();

      return SnapshotDocument(
        schemaVersion: SnapshotDocument.currentSchemaVersion,
        createdAt: DateTime.now().toUtc(),
        deviceId: deviceId,
        appVersion: AppConfig.appVersion,
        partial: true,
        notebooks: notebooks
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'name': row.name,
                'color': row.color,
                'sortOrder': row.sortOrder,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        notes: notes
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'notebookId': row.notebookId,
                'title': row.title,
                'content': noteContents[row.id]!,
                'plainText': row.plainText,
                'isPinned': row.isPinned,
                'isTrashed': row.isTrashed,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
                'revision': row.revision,
              },
            )
            .toList(),
        tags: tags
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'name': row.name,
                'color': row.color,
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        noteTags: noteTags
            .map(
              (row) => <String, dynamic>{
                'noteId': row.noteId,
                'tagId': row.tagId,
              },
            )
            .toList(),
        attachments: attachments
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'noteId': row.noteId,
                'name': row.name,
                'mimeType': row.mimeType,
                'size': row.size,
                'sha256': row.sha256,
                'bytes': row.bytes,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        settings: const [],
        syncIds: syncIds
            .map(
              (row) => <String, dynamic>{
                'entity': row.entity,
                'localId': row.localId,
                'syncId': row.syncId,
              },
            )
            .toList(),
        tombstones: const [],
        templates: const [],
        noteVersions: versions
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'noteId': row.noteId,
                'title': row.title,
                'content': versionContents[row.id]!,
                'plainText': row.plainText,
                'label': row.label,
                'isCheckpoint': row.isCheckpoint,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        reminders: reminders
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'noteId': row.noteId,
                'remindAt': row.remindAt.toUtc().toIso8601String(),
                'message': row.message,
                'done': row.done,
                'recurrence': row.recurrence,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
                'updatedAt': (row.updatedAt ?? row.createdAt)
                    .toUtc()
                    .toIso8601String(),
              },
            )
            .toList(),
        media: media
            .map(
              (row) => <String, dynamic>{
                'sha256': row.sha256,
                'mimeType': row.mimeType,
                'size': row.size,
                'bytes': row.bytes,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        documentKind: SnapshotDocumentKind.snapshot,
      );
    });
  }

  Future<Uint8List> exportFnec({
    required VaultSession session,
    required Iterable<int> noteIds,
  }) async {
    final document = await buildSnapshot(noteIds);
    return SnapshotFile.seal(
      document: document,
      metadata: session.metadata,
      masterKey: session.masterKey,
    );
  }

  Future<Uint8List> exportZip({
    required Iterable<int> noteIds,
    bool includeMarkdown = true,
    bool includeHtml = true,
    bool includeAttachments = true,
  }) async {
    final requested = noteIds.toSet().toList();
    if (requested.isEmpty) {
      throw ArgumentError.value(noteIds, 'noteIds', 'must not be empty');
    }
    final missing = await _database.ensureAllBlobsCached();
    if (missing > 0) {
      throw StateError(
        AppStrings.tr(
          'Alguns anexos só estão no Google Drive. Conecte a conta e aguarde o download antes de exportar.',
        ),
      );
    }
    final notes = await _database.notesByIds(requested);
    if (notes.isEmpty) {
      throw StateError(AppStrings.tr('Nenhuma nota encontrada para exportar.'));
    }
    final archive = Archive();
    final usedNames = <String>{};
    final manifestNotes = <Map<String, dynamic>>[];
    const markdownService = MarkdownService();
    const htmlService = HtmlService();

    for (final note in notes) {
      final content = await _database.hydrateContentMedia(note.content);
      final rawTitle = note.title.trim().isEmpty ? 'Nota' : note.title.trim();
      final baseName = _uniqueStem(rawTitle, note.id, usedNames);
      final files = <String>[];
      String? exportError;
      if (includeMarkdown) {
        final markdown = markdownService.exportDelta(content);
        if (markdown.trim().isEmpty && note.plainText.trim().isNotEmpty) {
          // Converters swallow failures as ''; never ship an empty file
          // pretending the note exported fine — record it in the manifest.
          exportError = 'conversion-failed';
        } else {
          final path = 'notes/$baseName.md';
          archive.add(ArchiveFile.string(path, markdown));
          files.add(path);
        }
      }
      if (includeHtml) {
        final html = htmlService.exportDelta(content, title: rawTitle);
        if (html.trim().isEmpty && note.plainText.trim().isNotEmpty) {
          exportError = 'conversion-failed';
        } else {
          final path = 'notes/$baseName.html';
          archive.add(ArchiveFile.string(path, html));
          files.add(path);
        }
      }
      manifestNotes.add({
        'id': note.id,
        'title': rawTitle,
        'createdAt': note.createdAt.toUtc().toIso8601String(),
        'updatedAt': note.updatedAt.toUtc().toIso8601String(),
        'files': files,
        'error': ?exportError,
      });
    }

    if (includeAttachments) {
      final attachments = await _database.attachmentsForNotes(
        notes.map((note) => note.id),
      );
      for (final attachment in attachments) {
        final safeName = _safeSegment(attachment.name);
        final path =
            'attachments/${attachment.noteId}/${attachment.id}_$safeName';
        archive.add(ArchiveFile.bytes(path, attachment.bytes));
      }
    }

    archive.add(
      ArchiveFile.string(
        'manifest.json',
        const JsonEncoder.withIndent('  ').convert({
          'app': AppConfig.appName,
          'appVersion': AppConfig.appVersion,
          'exportedAt': DateTime.now().toUtc().toIso8601String(),
          'notes': manifestNotes,
        }),
      ),
    );

    return ZipEncoder().encodeBytes(archive);
  }

  static String _uniqueStem(String raw, int noteId, Set<String> used) {
    var stem = _safeSegment(raw);
    if (stem.length > 80) {
      stem = truncateText(stem, 80).trim();
    }
    if (stem.isEmpty) {
      stem = 'nota-$noteId';
    }
    var candidate = stem;
    var suffix = 2;
    while (used.contains(candidate.toLowerCase())) {
      candidate = '$stem-$suffix';
      suffix++;
    }
    used.add(candidate.toLowerCase());
    return candidate;
  }

  static String _safeSegment(String raw) {
    return raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '-')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'^\.+$'), '');
  }
}
