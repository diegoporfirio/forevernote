import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/app_config.dart';
import '../../core/delta_utils.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';

/// Returns the raw bytes stored in a snapshot attachment/media row.
///
/// Documents captured from the database keep blobs as [Uint8List] so sealing
/// can stream Base64 directly into gzip instead of keeping encoded copies in
/// memory. Decoded JSON documents and legacy snapshots store Base64 strings.
Uint8List? snapshotBlobBytes(Object? value) {
  if (value is Uint8List) {
    return value;
  }
  if (value is List<int>) {
    return Uint8List.fromList(value);
  }
  if (value is String) {
    try {
      return base64Decode(value);
    } on FormatException {
      return null;
    }
  }
  return null;
}

/// Purpose of a sealed `.fnec` payload. Snapshots replace all local data on
/// restore; deltas are partial documents that may only be merged.
enum SnapshotDocumentKind { snapshot, delta }

/// Represents a complete snapshot of the local database, ready to be compressed
/// and encrypted.
class SnapshotDocument {
  const SnapshotDocument({
    required this.schemaVersion,
    required this.createdAt,
    required this.deviceId,
    required this.appVersion,
    required this.notebooks,
    required this.notes,
    required this.tags,
    required this.noteTags,
    required this.attachments,
    required this.settings,
    required this.syncIds,
    required this.tombstones,
    this.templates = const [],
    this.noteVersions = const [],
    this.reminders = const [],
    this.media = const [],
    this.documentKind = SnapshotDocumentKind.snapshot,
    this.legacyDocumentKind = false,
  });

  static const int currentSchemaVersion = 7;

  final int schemaVersion;
  final DateTime createdAt;
  final String deviceId;
  final String appVersion;
  final List<Map<String, dynamic>> notebooks;
  final List<Map<String, dynamic>> notes;
  final List<Map<String, dynamic>> tags;
  final List<Map<String, dynamic>> noteTags;
  final List<Map<String, dynamic>> attachments;
  final List<Map<String, dynamic>> settings;
  final List<Map<String, dynamic>> syncIds;
  final List<Map<String, dynamic>> tombstones;
  final List<Map<String, dynamic>> templates;
  final List<Map<String, dynamic>> noteVersions;
  final List<Map<String, dynamic>> reminders;
  final List<Map<String, dynamic>> media;
  final SnapshotDocumentKind documentKind;

  /// True only for payloads produced before [documentKind] was serialized.
  final bool legacyDocumentKind;

  int get noteCount => notes.length;
  int get attachmentCount => attachments.length;

  Map<String, dynamic> toJson() => {
    ...toStreamableJson(),
    'attachments': _jsonBlobRows(attachments),
    'media': _jsonBlobRows(media),
  };

  /// Returns the document map with raw blob bytes kept as [Uint8List].
  ///
  /// Used by the streaming `.fnec` writer so blob bytes are Base64-encoded in
  /// bounded chunks instead of materialising a Base64 string per attachment.
  Map<String, dynamic> toStreamableJson() => {
    'schemaVersion': schemaVersion,
    'documentKind': documentKind.name,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'deviceId': deviceId,
    'appVersion': appVersion,
    'notebooks': notebooks,
    'notes': notes,
    'tags': tags,
    'noteTags': noteTags,
    'attachments': attachments,
    'settings': settings,
    'syncIds': syncIds,
    'tombstones': tombstones,
    'templates': templates,
    'noteVersions': noteVersions,
    'reminders': reminders,
    'media': media,
  };

  static List<Map<String, dynamic>> _jsonBlobRows(
    List<Map<String, dynamic>> rows,
  ) {
    return [
      for (final row in rows)
        {
          for (final entry in row.entries)
            entry.key:
                entry.key == 'bytes' &&
                    (entry.value is Uint8List || entry.value is List<int>)
                ? base64Encode(snapshotBlobBytes(entry.value)!)
                : entry.value,
        },
    ];
  }

  factory SnapshotDocument.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> list(String key) {
      final raw = json[key];
      if (raw is! List) {
        return const [];
      }
      return raw
          .whereType<Map>()
          .map((row) => row.cast<String, dynamic>())
          .toList();
    }

    final rawKind = json['documentKind'];
    SnapshotDocumentKind documentKind;
    var legacyDocumentKind = false;
    if (rawKind == null) {
      documentKind = SnapshotDocumentKind.snapshot;
      legacyDocumentKind = true;
    } else if (rawKind is String) {
      documentKind = switch (rawKind) {
        'snapshot' => SnapshotDocumentKind.snapshot,
        'delta' => SnapshotDocumentKind.delta,
        _ => throw FormatException(AppStrings.tr('Backup inválido.')),
      };
    } else {
      throw FormatException(AppStrings.tr('Backup inválido.'));
    }

    return SnapshotDocument(
      schemaVersion: json['schemaVersion'] as int? ?? 1,
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ??
          DateTime.now(),
      deviceId: json['deviceId'] as String? ?? '',
      appVersion: json['appVersion'] as String? ?? '',
      notebooks: list('notebooks'),
      notes: list('notes'),
      tags: list('tags'),
      noteTags: list('noteTags'),
      attachments: list('attachments'),
      settings: list('settings'),
      syncIds: list('syncIds'),
      tombstones: list('tombstones'),
      templates: list('templates'),
      noteVersions: list('noteVersions'),
      reminders: list('reminders'),
      media: list('media'),
      documentKind: documentKind,
      legacyDocumentKind: legacyDocumentKind,
    );
  }

  Map<String, String> mediaDataUris() {
    final result = <String, String>{};
    for (final row in media) {
      final hash = row['sha256'] as String?;
      final mime = row['mimeType'] as String?;
      final bytes = snapshotBlobBytes(row['bytes']);
      if (hash == null || mime == null || bytes == null) {
        continue;
      }
      result[hash] = buildImageDataUri(mime, bytes);
    }
    return result;
  }

  /// Expands media references in note content for this snapshot's media map.
  String hydrateContent(String content) =>
      hydrateMediaReferences(content, mediaDataUris());

  static Future<SnapshotDocument> capture(AppDatabase database) async {
    return database.transaction(() async {
      await database.ensureAllSyncIds();
      final deviceId = await database.getOrCreateDeviceId();
      final notebooks = await database.allNotebooks();
      final notes = await database.allNotes();
      final tags = await database.allTags();
      final noteTags = await database.allNoteTags();
      final attachments = await database.allAttachments();
      final settings = await database.allSettings();
      final syncIds = await database.allSyncIds();
      final tombstones = await database.allTombstones();
      final templates = await database.allTemplates();
      final noteVersions = await database.allNoteVersions();
      final reminders = await database.allReminders();
      final noteContents = <int, String>{};
      for (final note in notes) {
        noteContents[note.id] = await database.dehydrateContentMedia(
          note.content,
        );
      }
      final versionContents = <int, String>{};
      for (final version in noteVersions) {
        versionContents[version.id] = await database.dehydrateContentMedia(
          version.content,
        );
      }
      final mediaHashes = <String>{
        for (final content in noteContents.values)
          ...mediaReferenceHashesInContent(content),
        for (final content in versionContents.values)
          ...mediaReferenceHashesInContent(content),
      };
      final mediaRows = await database.mediaBlobsForHashes(mediaHashes);

      final liveSyncIds = <String>{
        for (final row in syncIds)
          if ((row.entity == 'notebook' &&
                  notebooks.any((item) => item.id == row.localId)) ||
              (row.entity == 'note' &&
                  notes.any(
                    (item) => item.id == row.localId && !item.isTrashed,
                  )) ||
              (row.entity == 'tag' &&
                  tags.any((item) => item.id == row.localId)))
            '${row.entity}:${row.syncId}',
      };
      final liveTombstones = tombstones
          .where((row) => !liveSyncIds.contains('${row.entity}:${row.syncId}'))
          .toList();

      return SnapshotDocument(
        schemaVersion: currentSchemaVersion,
        createdAt: DateTime.now().toUtc(),
        deviceId: deviceId,
        appVersion: AppConfig.appVersion,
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
        settings: settings
            .where(
              (row) => !const {
                'deviceId',
                'lastSyncAt',
                'lastBackupAt',
                'lastCloudSnapshotAt',
                'lastOwnSnapshotId',
                'appliedDeltaFiles',
                'autoSyncOnOpen',
                'backupRetentionCount',
                'noteSyncBaselines',
                'noteSyncBaselinesUpdatedAt',
                'noteSyncBaselinesRevision',
                'backupHealthLastAttemptAt',
                'backupHealthLastSuccessAt',
                'backupHealthLastError',
                'backupHealthLastOperation',
              }.contains(row.key),
            )
            .map((row) => <String, dynamic>{'key': row.key, 'value': row.value})
            .toList(),
        syncIds: syncIds
            .map(
              (row) => <String, dynamic>{
                'entity': row.entity,
                'localId': row.localId,
                'syncId': row.syncId,
              },
            )
            .toList(),
        tombstones: liveTombstones
            .map(
              (row) => <String, dynamic>{
                'entity': row.entity,
                'syncId': row.syncId,
                'deletedAt': row.deletedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        templates: templates
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'name': row.name,
                'title': row.title,
                'content': row.content,
                'plainText': row.plainText,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        noteVersions: noteVersions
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
        media: mediaRows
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
      );
    });
  }

  /// Captures only what changed since [since], for incremental sync.
  ///
  /// The resulting document is a partial snapshot: it can be merged by
  /// [SnapshotMergeService] without deleting what is not in it.
  static Future<SnapshotDocument?> captureDelta(
    AppDatabase database, {
    DateTime? since,
    Set<int> extraNoteIds = const <int>{},
  }) async {
    final full = await capture(database);
    DateTime? dateOf(Object? value) {
      if (value is! String) {
        return null;
      }
      return DateTime.tryParse(value);
    }

    final changedNotes = full.notes.where((row) {
      if (extraNoteIds.contains(row['id'])) {
        return true;
      }
      if (since == null) {
        return true;
      }
      final updatedAt = dateOf(row['updatedAt']);
      return updatedAt != null && updatedAt.isAfter(since);
    }).toList();
    final changedNoteIds = changedNotes.map((row) => row['id'] as int).toSet();

    final changedNotebooks = full.notebooks.where((row) {
      if (since == null) {
        return true;
      }
      final updatedAt = dateOf(row['updatedAt']);
      return updatedAt != null && updatedAt.isAfter(since);
    });
    final changedTombstones = full.tombstones.where((row) {
      if (since == null) {
        return true;
      }
      final deletedAt = dateOf(row['deletedAt']);
      return deletedAt != null && deletedAt.isAfter(since);
    }).toList();
    final changedReminders = full.reminders.where((row) {
      if (since == null) {
        return true;
      }
      final updatedAt = dateOf(row['updatedAt']);
      return updatedAt != null && updatedAt.isAfter(since);
    }).toList();

    final hasChanges =
        changedNotes.isNotEmpty ||
        changedTombstones.isNotEmpty ||
        changedNotebooks.isNotEmpty ||
        changedReminders.isNotEmpty;
    if (!hasChanges) {
      return null;
    }

    final deltaMediaHashes = <String>{
      for (final row in changedNotes)
        ...mediaReferenceHashesInContent(row['content'] as String? ?? ''),
    };
    final deltaMedia = full.media
        .where((row) => deltaMediaHashes.contains(row['sha256']))
        .toList();

    return SnapshotDocument(
      schemaVersion: full.schemaVersion,
      createdAt: DateTime.now().toUtc(),
      deviceId: full.deviceId,
      appVersion: full.appVersion,
      notebooks: full.notebooks,
      notes: changedNotes,
      tags: full.tags,
      noteTags: full.noteTags
          .where((row) => changedNoteIds.contains(row['noteId']))
          .toList(),
      attachments: full.attachments
          .where((row) => changedNoteIds.contains(row['noteId']))
          .toList(),
      settings: const [],
      syncIds: full.syncIds,
      tombstones: changedTombstones,
      templates: full.templates,
      reminders: changedReminders,
      media: deltaMedia,
      documentKind: SnapshotDocumentKind.delta,
    );
  }

  void validateForRestore() {
    if (documentKind == SnapshotDocumentKind.delta) {
      throw FormatException(
        AppStrings.tr(
          'Este arquivo é um delta de sincronização e não pode ser restaurado como backup completo.',
        ),
      );
    }
    if (schemaVersion > currentSchemaVersion) {
      throw FormatException(
        AppStrings.tr(
          'Este backup foi criado por uma versão mais nova do ForeverNote.',
        ),
      );
    }
  }

  Future<void> restoreInto(
    AppDatabase database, {
    bool clearRecoveryPoints = false,
  }) async {
    validateForRestore();

    await database.transaction(() async {
      // Derived search data is rebuilt after the rows are restored. Clear the
      // FTS tables so stale matches from the previous vault cannot survive.
      for (final table in const [
        'note_search',
        'attachment_search',
        'image_search',
      ]) {
        try {
          await database.customStatement('DELETE FROM $table');
        } catch (_) {
          // The FTS table may not exist if FTS5 was unavailable.
        }
      }
      await database.delete(database.syncTombstones).go();
      await database.delete(database.syncIds).go();
      await database.delete(database.noteTemplates).go();
      await database.delete(database.noteVersions).go();
      await database.delete(database.mediaBlobs).go();
      await database.delete(database.reminders).go();
      await database.delete(database.attachments).go();
      await database.delete(database.noteTags).go();
      await database.delete(database.tags).go();
      await database.delete(database.notes).go();
      await database.delete(database.notebooks).go();
      await database.delete(database.settings).go();
      if (clearRecoveryPoints) {
        await database.delete(database.recoveryPoints).go();
      }

      final mediaUris = mediaDataUris();
      for (final row in media) {
        final hash = row['sha256'] as String?;
        final mime = row['mimeType'] as String?;
        final bytes = snapshotBlobBytes(row['bytes']);
        if (hash == null || mime == null || bytes == null) {
          continue;
        }
        await database.storeMediaBlob(
          sha256: hash,
          mimeType: mime,
          bytes: bytes,
          createdAt: DateTime.tryParse(row['createdAt'] as String? ?? ''),
        );
      }

      for (final row in notebooks) {
        await database
            .into(database.notebooks)
            .insert(
              NotebooksCompanion(
                id: Value(row['id'] as int),
                name: Value(row['name'] as String? ?? ''),
                color: Value(row['color'] as String?),
                sortOrder: Value(row['sortOrder'] as int? ?? 0),
                createdAt: Value(_date(row['createdAt'])),
                updatedAt: Value(_date(row['updatedAt'])),
              ),
            );
      }

      for (final row in tags) {
        await database
            .into(database.tags)
            .insert(
              TagsCompanion(
                id: Value(row['id'] as int),
                name: Value(row['name'] as String? ?? ''),
                color: Value(row['color'] as String?),
              ),
            );
      }

      for (final row in notes) {
        final id = row['id'] as int;
        final rawContent = row['content'] as String? ?? emptyDeltaJson;
        final content = hydrateMediaReferences(rawContent, mediaUris);
        final safeContent = isValidDeltaJson(content)
            ? content
            : emptyDeltaJson;
        await database
            .into(database.notes)
            .insert(
              NotesCompanion(
                id: Value(id),
                notebookId: Value(row['notebookId'] as int?),
                title: Value(row['title'] as String? ?? ''),
                content: Value(safeContent),
                plainText: Value(
                  row['plainText'] as String? ??
                      plainTextFromDeltaJson(safeContent),
                ),
                isPinned: Value(row['isPinned'] as bool? ?? false),
                isTrashed: Value(row['isTrashed'] as bool? ?? false),
                createdAt: Value(_date(row['createdAt'])),
                updatedAt: Value(_date(row['updatedAt'])),
                revision: Value(row['revision'] as int? ?? 1),
              ),
            );
        for (final hash in inlineImageHashes(safeContent)) {
          await database
              .into(database.noteImageTexts)
              .insert(
                NoteImageTextsCompanion.insert(noteId: id, imageHash: hash),
                mode: InsertMode.insertOrIgnore,
              );
        }
      }

      for (final row in noteTags) {
        await database
            .into(database.noteTags)
            .insert(
              NoteTagsCompanion(
                noteId: Value(row['noteId'] as int),
                tagId: Value(row['tagId'] as int),
              ),
            );
      }

      for (final row in attachments) {
        final bytes = snapshotBlobBytes(row['bytes']);
        if (bytes == null) {
          continue;
        }
        await database
            .into(database.attachments)
            .insert(
              AttachmentsCompanion(
                id: Value(row['id'] as String),
                noteId: Value(row['noteId'] as int),
                name: Value(row['name'] as String? ?? 'anexo'),
                mimeType: Value(
                  row['mimeType'] as String? ?? 'application/octet-stream',
                ),
                size: Value(row['size'] as int? ?? bytes.length),
                sha256: Value(row['sha256'] as String? ?? ''),
                bytes: Value(bytes),
                createdAt: Value(_date(row['createdAt'])),
              ),
            );
      }

      // Recreate pending extraction rows for restored attachments. The
      // search index service fills the text and FTS entries afterwards.
      for (final attachment in await database.allAttachments()) {
        await database
            .into(database.attachmentTexts)
            .insert(
              AttachmentTextsCompanion.insert(
                attachmentId: attachment.id,
                noteId: attachment.noteId,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }

      for (final row in settings) {
        final key = row['key'] as String?;
        if (key == null) {
          continue;
        }
        if (const {
          'deviceId',
          'lastSyncAt',
          'lastBackupAt',
          'lastCloudSnapshotAt',
          'lastOwnSnapshotId',
          'appliedDeltaFiles',
          'autoSyncOnOpen',
          'backupRetentionCount',
          'noteSyncBaselines',
          'noteSyncBaselinesUpdatedAt',
          'noteSyncBaselinesRevision',
          'backupHealthLastAttemptAt',
          'backupHealthLastSuccessAt',
          'backupHealthLastError',
          'backupHealthLastOperation',
        }.contains(key)) {
          continue;
        }
        await database
            .into(database.settings)
            .insertOnConflictUpdate(
              SettingsCompanion.insert(
                key: key,
                value: row['value'] as String? ?? '',
              ),
            );
      }

      final notebookIds = (await database.allNotebooks())
          .map((row) => row.id)
          .toSet();
      final noteIds = (await database.allNotes()).map((row) => row.id).toSet();
      final tagIds = (await database.allTags()).map((row) => row.id).toSet();

      for (final row in syncIds) {
        final entity = row['entity'] as String?;
        final localId = row['localId'] as int?;
        final syncId = row['syncId'] as String?;
        if (entity == null || localId == null || syncId == null) {
          continue;
        }
        final exists = switch (entity) {
          'notebook' => notebookIds.contains(localId),
          'note' => noteIds.contains(localId),
          'tag' => tagIds.contains(localId),
          _ => false,
        };
        if (!exists) {
          continue;
        }
        await database
            .into(database.syncIds)
            .insertOnConflictUpdate(
              SyncIdsCompanion.insert(
                entity: entity,
                localId: localId,
                syncId: syncId,
              ),
            );
      }

      for (final row in tombstones) {
        final entity = row['entity'] as String?;
        final syncId = row['syncId'] as String?;
        final deletedAt = row['deletedAt'] as String?;
        if (entity == null || syncId == null) {
          continue;
        }
        await database
            .into(database.syncTombstones)
            .insertOnConflictUpdate(
              SyncTombstonesCompanion.insert(
                entity: entity,
                syncId: syncId,
                deletedAt: DateTime.tryParse(deletedAt ?? '') ?? DateTime.now(),
              ),
            );
      }

      for (final row in noteVersions) {
        final noteId = row['noteId'] as int?;
        final content = row['content'] as String?;
        if (noteId == null || content == null) {
          continue;
        }
        final storedContent = await database.dehydrateContentMedia(content);
        await database
            .into(database.noteVersions)
            .insert(
              NoteVersionsCompanion.insert(
                noteId: noteId,
                title: row['title'] as String? ?? '',
                content: storedContent,
                plainText:
                    row['plainText'] as String? ??
                    plainTextFromDeltaJson(storedContent),
                label: Value(row['label'] as String?),
                isCheckpoint: Value(row['isCheckpoint'] as bool? ?? false),
                createdAt: Value(_date(row['createdAt'])),
              ),
            );
      }

      for (final row in reminders) {
        final noteId = row['noteId'] as int?;
        final remindAt = row['remindAt'] as String?;
        if (noteId == null || remindAt == null) {
          continue;
        }
        final createdAt = _date(row['createdAt']);
        final updatedAt = row['updatedAt'] is String
            ? _date(row['updatedAt'])
            : createdAt;
        await database
            .into(database.reminders)
            .insert(
              RemindersCompanion.insert(
                id: row['id'] is int
                    ? Value(row['id'] as int)
                    : const Value.absent(),
                noteId: noteId,
                remindAt: _date(remindAt),
                message: Value(row['message'] as String? ?? ''),
                done: Value(row['done'] as bool? ?? false),
                recurrence: Value(row['recurrence'] as String? ?? 'none'),
                createdAt: Value(createdAt),
                updatedAt: Value(updatedAt),
              ),
            );
      }

      // Sync identities for reminders are restored after the reminder rows so
      // the local ID mapping is validated against the restored ones.
      final reminderIds = (await database.allReminders())
          .map((row) => row.id)
          .toSet();
      for (final row in syncIds) {
        if (row['entity'] != 'reminder') {
          continue;
        }
        final localId = row['localId'] as int?;
        final syncId = row['syncId'] as String?;
        if (localId == null ||
            syncId == null ||
            !reminderIds.contains(localId)) {
          continue;
        }
        await database
            .into(database.syncIds)
            .insertOnConflictUpdate(
              SyncIdsCompanion.insert(
                entity: 'reminder',
                localId: localId,
                syncId: syncId,
              ),
            );
      }

      for (final row in templates) {
        final name = row['name'] as String?;
        final content = row['content'] as String?;
        if (name == null || content == null) {
          continue;
        }
        await database
            .into(database.noteTemplates)
            .insert(
              NoteTemplatesCompanion.insert(
                name: name,
                title: Value(row['title'] as String? ?? ''),
                content: content,
                plainText: Value(
                  row['plainText'] as String? ??
                      plainTextFromDeltaJson(content),
                ),
                createdAt: Value(_date(row['createdAt'])),
              ),
            );
      }
      if (schemaVersion < 3) {
        await database.ensureDefaultTemplates();
      }

      await database.assignSeedSyncIdsIfPossible();
      await database.ensureAllSyncIds();
    });
  }

  static DateTime _date(Object? value) {
    if (value is String) {
      return DateTime.tryParse(value)?.toLocal() ?? DateTime.now();
    }
    return DateTime.now();
  }
}

/// Snapshot compression before encryption.
Uint8List encodeSnapshotJson(SnapshotDocument document) {
  // Encode directly to UTF-8 bytes instead of building a full JSON string first.
  return Uint8List.fromList(JsonUtf8Encoder().convert(document.toJson()));
}

SnapshotDocument decodeSnapshotJson(List<int> clearBytes) {
  final decoded = jsonDecode(utf8.decode(clearBytes));
  if (decoded is! Map) {
    throw FormatException(AppStrings.tr('Backup inválido.'));
  }
  return SnapshotDocument.fromJson(decoded.cast<String, dynamic>());
}
