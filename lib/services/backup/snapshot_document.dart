import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../core/app_config.dart';
import '../../core/delta_utils.dart';
import '../../core/habit_schedule.dart';
import '../../core/safe_file_name.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../search/search_index_service.dart';
import 'snapshot_json_stream.dart';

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

/// Settings that describe this device/installation and must never travel in
/// a snapshot: applying another device's values (above all the manifest
/// sequence and applied-delta bookkeeping) corrupts local sync state. This
/// single list is used by both capture and restore so the two cannot drift.
const Set<String> nonPortableSettings = {
  'deviceId',
  'lastSyncAt',
  'lastBackupAt',
  'lastCloudSnapshotAt',
  'lastOwnSnapshotId',
  'appliedDeltaFiles',
  'syncManifestSequence',
  'pendingManifestArtifacts',
  'autoSyncOnOpen',
  'backupRetentionCount',
  'deltaRetentionDays',
  'noteSyncBaselines',
  'noteSyncBaselinesUpdatedAt',
  'noteSyncBaselinesRevision',
  'syncRestoreWatermarkAt',
  'restoreSyncPending',
  'backupHealthLastAttemptAt',
  'backupHealthLastSuccessAt',
  'backupHealthLastError',
  'backupHealthLastOperation',
};

/// Marks a full restore as the new local truth on the next sync: older cloud
/// snapshots and deltas (captured before [restoredAt]) must not be merged back
/// over the restored state, and a fresh snapshot of it is uploaded right away.
///
/// With [syncWithCloud] (a fresh device restoring from the cloud snapshot)
/// the snapshot is only the bootstrap point: deltas already covered by it are
/// marked applied, the restore watermark is cleared so later deltas still on
/// Drive are merged on the next sync, and a prompt sync is requested. An
/// explicit restore over an existing vault keeps the rollback watermark so
/// old cloud state cannot overwrite the restored vault.
Future<void> markRestoredSyncState(
  AppDatabase database, {
  DateTime? restoredAt,
  bool syncWithCloud = false,
  Iterable<String> coveredDeltaIds = const [],
}) async {
  final moment = (restoredAt ?? DateTime.now()).toUtc();
  await database.transaction(() async {
    if (syncWithCloud) {
      await database.setSetting('syncRestoreWatermarkAt', '');
      await database.recordAppliedDeltaIds(coveredDeltaIds);
      await database.setSetting('restoreSyncPending', 'true');
    } else {
      await database.setSetting(
        'syncRestoreWatermarkAt',
        moment.toIso8601String(),
      );
      await database.setSetting('restoreSyncPending', '');
    }
    await database.setSetting('lastSyncAt', moment.toIso8601String());
    await database.setSetting('lastCloudSnapshotAt', '');
  });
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
    this.attachmentTexts = const [],
    this.noteImageTexts = const [],
    this.syncIdAliases = const [],
    this.coversDeltaIds = const [],
    this.habits = const [],
    this.habitEntries = const [],
    this.partial = false,
    this.externalBlobs = false,
    this.documentKind = SnapshotDocumentKind.snapshot,
    this.legacyDocumentKind = false,
  });

  static const int currentSchemaVersion = 9;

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
  final List<Map<String, dynamic>> attachmentTexts;
  final List<Map<String, dynamic>> noteImageTexts;
  final List<Map<String, dynamic>> syncIdAliases;
  final List<Map<String, dynamic>> habits;
  final List<Map<String, dynamic>> habitEntries;

  /// Drive file IDs of deltas this device had applied before capturing this
  /// (full) snapshot. The sync manifest records the same proof so delta
  /// pruning never deletes a change no snapshot actually contains.
  final List<String> coversDeltaIds;

  /// True for selective exports that contain only a subset of the vault.
  /// Restoring one as a full backup would silently wipe everything else,
  /// so restore paths require explicit opt-in (see [partialBackupError]).
  final bool partial;

  /// True for cloud sync documents: attachment, media and note-version
  /// payloads live as separate encrypted content-addressed blobs in Drive's
  /// `blobs/` folder and are downloaded on demand. Local `.fnec` backups keep
  /// blobs embedded ([externalBlobs] false) so they stay self-contained.
  final bool externalBlobs;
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
    if (externalBlobs) 'externalBlobs': true,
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
    'attachmentTexts': attachmentTexts,
    'noteImageTexts': noteImageTexts,
    'syncIdAliases': syncIdAliases,
    'habits': habits,
    'habitEntries': habitEntries,
    'coversDeltaIds': coversDeltaIds,
    if (partial) 'partial': true,
  };

  /// Content hashes referenced by external blobs in this document.
  Set<String> referencedBlobHashes() {
    final hashes = <String>{};
    for (final row in attachments) {
      final sha = row['sha256'];
      if (sha is String && sha.isNotEmpty) {
        hashes.add(sha);
      }
    }
    for (final row in media) {
      final sha = row['sha256'];
      if (sha is String && sha.isNotEmpty) {
        hashes.add(sha);
      }
    }
    for (final row in noteVersions) {
      final sha = row['contentSha256'];
      if (sha is String && sha.isNotEmpty) {
        hashes.add(sha);
      }
    }
    return hashes;
  }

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
      attachmentTexts: list('attachmentTexts'),
      noteImageTexts: list('noteImageTexts'),
      syncIdAliases: list('syncIdAliases'),
      habits: list('habits'),
      habitEntries: list('habitEntries'),
      coversDeltaIds: [
        for (final row in (json['coversDeltaIds'] as List? ?? const []))
          if (row is String) row,
      ],
      partial: json['partial'] == true,
      externalBlobs: json['externalBlobs'] == true,
      documentKind: documentKind,
      legacyDocumentKind: legacyDocumentKind,
    );
  }

  /// Builds a document from a plaintext JSON byte stream element by
  /// element, without ever materializing the full decoded text. The result
  /// is equivalent to `fromJson(jsonDecode(...))` for documents written by
  /// [encodeSnapshotJson]/`snapshotJsonChunkStream`; unknown keys are
  /// ignored and non-map array elements are dropped (same as [fromJson]).
  static Future<SnapshotDocument> fromPlaintextStream(
    Stream<List<int>> plaintext,
  ) async {
    var schemaVersion = 1;
    DateTime? createdAt;
    var deviceId = '';
    var appVersion = '';
    var documentKind = SnapshotDocumentKind.snapshot;
    var legacyDocumentKind = true;
    var partial = false;
    var externalBlobs = false;
    final lists = <String, List<Map<String, dynamic>>>{};
    final covers = <String>[];

    await for (final event in parseSnapshotJsonStream(plaintext)) {
      switch (event) {
        case SnapshotJsonScalar(:final key, :final value):
          switch (key) {
            case 'schemaVersion':
              if (value is int) {
                schemaVersion = value;
              }
            case 'documentKind':
              legacyDocumentKind = false;
              documentKind = switch (value) {
                'delta' => SnapshotDocumentKind.delta,
                'snapshot' => SnapshotDocumentKind.snapshot,
                _ => throw FormatException(AppStrings.tr('Backup inválido.')),
              };
            case 'createdAt':
              if (value is String) {
                createdAt = DateTime.tryParse(value);
              }
            case 'deviceId':
              if (value is String) {
                deviceId = value;
              }
            case 'appVersion':
              if (value is String) {
                appVersion = value;
              }
            case 'partial':
              if (value == true) {
                partial = true;
              }
            case 'externalBlobs':
              if (value == true) {
                externalBlobs = true;
              }
          }
        case SnapshotJsonElement(:final key, :final value):
          if (key == 'coversDeltaIds') {
            if (value is String) {
              covers.add(value);
            }
          } else if (value is Map) {
            (lists[key] ??= []).add(value.cast<String, dynamic>());
          }
        case SnapshotJsonArrayStart():
        case SnapshotJsonArrayEnd():
          break;
      }
    }

    List<Map<String, dynamic>> list(String key) =>
        lists[key] ?? const <Map<String, dynamic>>[];

    return SnapshotDocument(
      schemaVersion: schemaVersion,
      createdAt: createdAt ?? DateTime.now(),
      deviceId: deviceId,
      appVersion: appVersion,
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
      attachmentTexts: list('attachmentTexts'),
      noteImageTexts: list('noteImageTexts'),
      syncIdAliases: list('syncIdAliases'),
      habits: list('habits'),
      habitEntries: list('habitEntries'),
      coversDeltaIds: covers,
      partial: partial,
      externalBlobs: externalBlobs,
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

  static Future<SnapshotDocument> capture(
    AppDatabase database, {
    bool externalBlobs = false,
    bool embedUnsyncedBlobs = false,
  }) async {
    final document = await _capture(
      database,
      delta: false,
      externalBlobs: externalBlobs,
      embedUnsyncedBlobs: embedUnsyncedBlobs,
    );
    return document!;
  }

  static Future<SnapshotDocument?> _capture(
    AppDatabase database, {
    required bool delta,
    DateTime? since,
    Set<int> extraNoteIds = const <int>{},
    bool externalBlobs = false,
    bool embedUnsyncedBlobs = false,
  }) {
    return database.transaction(() async {
      await database.ensureAllSyncIds();
      final deviceId = await database.getOrCreateDeviceId();
      final notebooks = await database.allNotebooks();
      final allNotes = delta ? const <Note>[] : await database.allNotes();
      final noteStates = delta ? await database.noteSyncStates() : null;
      final tags = await database.allTags();
      final noteTags = await database.allNoteTags();
      final settings = delta ? const <Setting>[] : await database.allSettings();
      final syncIds = await database.allSyncIds();
      final tombstones = await database.allTombstones();
      final templates = await database.allTemplates();
      final noteVersions = delta
          ? const <NoteVersion>[]
          : await database.allNoteVersions();
      final reminders = await database.allReminders();
      final habits = await database.allHabits();
      final habitEntries = await database.allHabitEntries();
      final syncIdAliases = await database.allSyncIdAliases();
      final coversDeltaIds = <String>[
        if (!delta) ...(await database.appliedDeltaIds()),
      ]..sort();
      final templateSyncIdByLocalId = <int, String>{
        for (final row in syncIds)
          if (row.entity == 'template') row.localId: row.syncId,
      };

      final notebookIds = {for (final row in notebooks) row.id};
      final liveNoteIds = delta
          ? {
              for (final row in noteStates!)
                if (!row.isTrashed) row.id,
            }
          : {
              for (final row in allNotes)
                if (!row.isTrashed) row.id,
            };
      final allNoteIds = delta
          ? {for (final row in noteStates!) row.id}
          : {for (final row in allNotes) row.id};
      final tagIds = {for (final row in tags) row.id};
      final allReminderIds = {for (final row in reminders) row.id};
      final allTemplateIds = {for (final row in templates) row.id};
      final liveSyncIds = <String>{
        for (final row in syncIds)
          if ((row.entity == 'notebook' && notebookIds.contains(row.localId)) ||
              (row.entity == 'note' && liveNoteIds.contains(row.localId)) ||
              (row.entity == 'tag' && tagIds.contains(row.localId)))
            '${row.entity}:${row.syncId}',
      };
      final liveTombstones = tombstones
          .where((row) => !liveSyncIds.contains('${row.entity}:${row.syncId}'))
          .toList();

      bool isAfterSince(DateTime value) {
        final cutoff = since;
        return cutoff == null || value.isAfter(cutoff);
      }

      var selectedNotes = allNotes;
      var selectedNoteTags = noteTags;
      var selectedReminders = reminders;
      var selectedHabits = habits;
      var selectedHabitEntries = habitEntries;
      var selectedTombstones = liveTombstones;

      if (delta) {
        selectedNotes = await database.notesChangedSince(
          since,
          extraNoteIds: extraNoteIds,
        );
        final changedNoteIds = selectedNotes.map((note) => note.id).toSet();
        final selectedTags = noteTags
            .where((row) => changedNoteIds.contains(row.noteId))
            .toList();
        final changedNotebooks = notebooks.where(
          (row) => isAfterSince(row.updatedAt),
        );
        selectedTombstones = liveTombstones
            .where((row) => isAfterSince(row.deletedAt))
            .toList();
        selectedReminders = reminders.where((row) {
          return isAfterSince(row.updatedAt ?? row.createdAt);
        }).toList();
        selectedHabits = habits
            .where((row) => isAfterSince(row.updatedAt))
            .toList();
        selectedHabitEntries = habitEntries
            .where((row) => isAfterSince(row.updatedAt))
            .toList();
        // Template/tag-only edits must produce a delta too; without this a
        // template edit syncs nowhere and silently reverts on other devices.
        final changedTemplates = templates.where(
          (row) => isAfterSince(row.updatedAt),
        );
        final changedTags = tags.where((row) => isAfterSince(row.updatedAt));
        final changedTemplateTombstones = selectedTombstones.any(
          (row) => row.entity == 'template',
        );
        final changedTagTombstones = selectedTombstones.any(
          (row) => row.entity == 'tag',
        );
        final changedSearchTexts =
            await database.attachmentTextsChangedSince(since) ||
            await database.noteImageTextsChangedSince(since);

        final hasChanges =
            selectedNotes.isNotEmpty ||
            selectedTombstones.isNotEmpty ||
            changedNotebooks.isNotEmpty ||
            selectedReminders.isNotEmpty ||
            selectedHabits.isNotEmpty ||
            selectedHabitEntries.isNotEmpty ||
            changedTemplates.isNotEmpty ||
            changedTags.isNotEmpty ||
            changedTemplateTombstones ||
            changedTagTombstones ||
            changedSearchTexts;
        if (!hasChanges) {
          return null;
        }
        selectedNoteTags = selectedTags;
      }

      final selectedNoteIds = selectedNotes.map((note) => note.id).toSet();
      final noteContents = <int, String>{};
      for (final note in selectedNotes) {
        noteContents[note.id] = await database.dehydrateContentMedia(
          note.content,
        );
      }
      final versionContents = <int, String>{};
      final versionHashes = <int, String>{};
      final versionStorageContents = <int, String>{};
      for (final version in noteVersions) {
        if (version.contentCached) {
          final dehydrated = await database.dehydrateContentMedia(
            version.content,
          );
          versionContents[version.id] = dehydrated;
          versionStorageContents[version.id] = dehydrated;
          final digest = sha256.convert(utf8.encode(dehydrated)).toString();
          versionHashes[version.id] = digest;
          if (version.contentSha256 != digest) {
            await (database.update(database.noteVersions)
                  ..where((row) => row.id.equals(version.id)))
                .write(NoteVersionsCompanion(contentSha256: Value(digest)));
          }
        } else {
          final fallback =
              version.contentSha256 ??
              (version.content.isEmpty
                  ? null
                  : sha256.convert(utf8.encode(version.content)).toString());
          if (fallback != null) {
            versionContents[version.id] = '';
            versionStorageContents[version.id] = '';
            versionHashes[version.id] = fallback;
          }
        }
      }
      final mediaHashes = <String>{
        for (final content in noteContents.values)
          ...mediaReferenceHashesInContent(content),
        for (final content in versionContents.values)
          ...mediaReferenceHashesInContent(content),
      };
      final syncedBlobs = embedUnsyncedBlobs
          ? await database.syncedBlobHashes()
          : const <String>{};
      final attachmentBytesById = <String, Uint8List>{};
      final List<AttachmentMetadata> attachments;
      if (externalBlobs) {
        attachments = delta
            ? (selectedNoteIds.isEmpty
                  ? const <AttachmentMetadata>[]
                  : await database.attachmentsMetadataForNotes(selectedNoteIds))
            : await database.allAttachmentMetadata();
        if (embedUnsyncedBlobs) {
          for (final metadata in attachments) {
            if (syncedBlobs.contains(metadata.sha256)) {
              continue;
            }
            final full = await database.getAttachment(
              metadata.id,
              allowRemoteFetch: false,
            );
            if (full != null && full.cached && full.bytes.isNotEmpty) {
              attachmentBytesById[metadata.id] = full.bytes;
            }
          }
        }
      } else {
        final full = delta
            ? (selectedNoteIds.isEmpty
                  ? const <Attachment>[]
                  : await database.attachmentsForNotes(selectedNoteIds))
            : await database.allAttachments();
        attachments = [
          for (final row in full)
            AttachmentMetadata(
              id: row.id,
              noteId: row.noteId,
              name: row.name,
              mimeType: row.mimeType,
              size: row.size,
              sha256: row.sha256,
              createdAt: row.createdAt,
            ),
        ];
        for (final row in full) {
          attachmentBytesById[row.id] = row.bytes;
        }
      }
      final mediaBlobs = await database.mediaBlobsMetadataForHashes(
        mediaHashes,
      );
      final mediaBytesByHash = <String, Uint8List>{};
      if (!externalBlobs) {
        for (final row in await database.mediaBlobsForHashes(mediaHashes)) {
          mediaBytesByHash[row.sha256] = row.bytes;
        }
      } else if (embedUnsyncedBlobs) {
        final missingHashes = {
          for (final row in mediaBlobs)
            if (!syncedBlobs.contains(row.sha256)) row.sha256,
        };
        for (final row in await database.mediaBlobsForHashes(missingHashes)) {
          mediaBytesByHash[row.sha256] = row.bytes;
        }
      }
      final noteSyncIdByLocalId = <int, String>{
        for (final row in syncIds)
          if (row.entity == 'note') row.localId: row.syncId,
      };
      final selectedAttachmentIds = <String>{
        for (final row in attachments) row.id,
      };
      final attachmentTextRows = delta
          ? (await database.allAttachmentTexts()).where(
              (row) =>
                  selectedAttachmentIds.contains(row.attachmentId) ||
                  isAfterSince(row.updatedAt),
            )
          : await database.allAttachmentTexts();
      final noteImageTextRows = delta
          ? (await database.allNoteImageTexts()).where(
              (row) =>
                  selectedNoteIds.contains(row.noteId) ||
                  isAfterSince(row.updatedAt),
            )
          : await database.allNoteImageTexts();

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
        notes: selectedNotes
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
        noteTags: selectedNoteTags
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
                if (!externalBlobs || attachmentBytesById.containsKey(row.id))
                  'bytes': attachmentBytesById[row.id] ?? Uint8List(0),
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        settings: settings
            .where((row) => !nonPortableSettings.contains(row.key))
            .map((row) => <String, dynamic>{'key': row.key, 'value': row.value})
            .toList(),
        // Export only mappings whose local row still exists; stale rows
        // otherwise accumulate in every snapshot forever.
        syncIds: syncIds
            .where((row) {
              final exists = switch (row.entity) {
                'notebook' => notebookIds.contains(row.localId),
                'note' => allNoteIds.contains(row.localId),
                'tag' => tagIds.contains(row.localId),
                'reminder' => allReminderIds.contains(row.localId),
                'template' => allTemplateIds.contains(row.localId),
                _ => true,
              };
              return exists;
            })
            .map(
              (row) => <String, dynamic>{
                'entity': row.entity,
                'localId': row.localId,
                'syncId': row.syncId,
              },
            )
            .toList(),
        syncIdAliases: syncIdAliases
            .map(
              (row) => <String, dynamic>{
                'entity': row.entity,
                'retiredSyncId': row.retiredSyncId,
                'canonicalSyncId': row.canonicalSyncId,
              },
            )
            .toList(),
        coversDeltaIds: coversDeltaIds,
        tombstones: selectedTombstones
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
                'syncId': templateSyncIdByLocalId[row.id],
                'name': row.name,
                'title': row.title,
                'content': row.content,
                'plainText': row.plainText,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        noteVersions: noteVersions
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'noteId': row.noteId,
                'title': row.title,
                if (!externalBlobs ||
                    (embedUnsyncedBlobs &&
                        versionHashes[row.id] != null &&
                        !syncedBlobs.contains(versionHashes[row.id]) &&
                        versionStorageContents[row.id] != null))
                  'content': versionStorageContents[row.id] ?? row.content,
                if (versionHashes[row.id] != null) ...{
                  'contentSha256': versionHashes[row.id],
                  'contentSize': versionStorageContents[row.id] == null
                      ? null
                      : utf8.encode(versionStorageContents[row.id]!).length,
                },
                'contentCached': row.contentCached,
                'plainText': row.plainText,
                'label': row.label,
                'isCheckpoint': row.isCheckpoint,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        media: mediaBlobs
            .map(
              (row) => <String, dynamic>{
                'sha256': row.sha256,
                'mimeType': row.mimeType,
                'size': row.size,
                if (!externalBlobs || mediaBytesByHash.containsKey(row.sha256))
                  'bytes': mediaBytesByHash[row.sha256] ?? Uint8List(0),
                'createdAt': row.createdAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        attachmentTexts: attachmentTextRows
            .map(
              (row) => <String, dynamic>{
                'attachmentId': row.attachmentId,
                'noteId': row.noteId,
                'content': row.content,
                'status': row.status,
                'source': row.source,
                'pageStarts': row.pageStarts,
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        noteImageTexts: noteImageTextRows
            .map(
              (row) => <String, dynamic>{
                'noteId': row.noteId,
                if (noteSyncIdByLocalId[row.noteId] != null)
                  'noteSyncId': noteSyncIdByLocalId[row.noteId],
                'imageHash': row.imageHash,
                'content': row.content,
                'status': row.status,
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        reminders: selectedReminders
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
        habits: selectedHabits
            .map(
              (row) => <String, dynamic>{
                'id': row.id,
                'title': row.title,
                'kind': row.kind,
                'anchor': row.anchor,
                'minimumAction': row.minimumAction,
                'motivation': row.motivation,
                'ifThenPlan': row.ifThenPlan,
                'reminderMinutes': row.reminderMinutes,
                'weekdays': row.weekdays,
                'weeklyTarget': row.weeklyTarget,
                'sortOrder': row.sortOrder,
                'createdAt': row.createdAt.toUtc().toIso8601String(),
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
                if (row.archivedAt != null)
                  'archivedAt': row.archivedAt!.toUtc().toIso8601String(),
              },
            )
            .toList(),
        habitEntries: selectedHabitEntries
            .map(
              (row) => <String, dynamic>{
                'habitId': row.habitId,
                'day': row.day,
                'done': row.done,
                'updatedAt': row.updatedAt.toUtc().toIso8601String(),
              },
            )
            .toList(),
        externalBlobs: externalBlobs,
        documentKind: delta
            ? SnapshotDocumentKind.delta
            : SnapshotDocumentKind.snapshot,
      );
    });
  }

  /// Captures only one note and its related notebook, tags, reminders,
  /// attachments and inline media metadata for per-note sync.
  ///
  /// The document is a partial delta (never restorable as a full backup) and
  /// references blobs externally so only the small note payload is uploaded.
  static Future<SnapshotDocument> captureNote(
    AppDatabase database,
    int noteId, {
    bool externalBlobs = true,
  }) {
    return database.transaction(() async {
      await database.ensureAllSyncIds();
      final note = await database.getNote(noteId);
      if (note == null) {
        throw StateError(
          AppStrings.tr('A nota não existe mais neste aparelho.'),
        );
      }
      final deviceId = await database.getOrCreateDeviceId();
      final notebook = note.notebookId == null
          ? null
          : (await database.allNotebooks())
                .where((row) => row.id == note.notebookId)
                .firstOrNull;
      final allNoteTags = await database.allNoteTags();
      final noteTagRows = allNoteTags
          .where((row) => row.noteId == noteId)
          .toList();
      final tagIds = {for (final row in noteTagRows) row.tagId};
      final tags = (await database.allTags())
          .where((row) => tagIds.contains(row.id))
          .toList();
      final reminders = await database.remindersForNotes([noteId]);
      final reminderIds = {for (final row in reminders) row.id};
      final allSyncIds = await database.allSyncIds();
      final noteSyncId = allSyncIds
          .where((row) => row.entity == 'note' && row.localId == noteId)
          .map((row) => row.syncId)
          .firstOrNull;
      final syncIds = allSyncIds.where((row) {
        return switch (row.entity) {
          'note' => row.localId == noteId,
          'notebook' => row.localId == notebook?.id,
          'tag' => tagIds.contains(row.localId),
          'reminder' => reminderIds.contains(row.localId),
          _ => false,
        };
      }).toList();
      final content = await database.dehydrateContentMedia(note.content);
      final mediaHashes = mediaReferenceHashesInContent(content);
      final attachmentIds = <String>{};
      final List<Map<String, dynamic>> attachments;
      if (externalBlobs) {
        final metadata = await database.attachmentsMetadataForNotes([noteId]);
        attachments = [
          for (final row in metadata)
            <String, dynamic>{
              'id': row.id,
              'noteId': row.noteId,
              'name': row.name,
              'mimeType': row.mimeType,
              'size': row.size,
              'sha256': row.sha256,
              'createdAt': row.createdAt.toUtc().toIso8601String(),
            },
        ];
        attachmentIds.addAll(metadata.map((row) => row.id));
      } else {
        final full = await database.attachmentsForNotes([noteId]);
        attachments = [
          for (final row in full)
            <String, dynamic>{
              'id': row.id,
              'noteId': row.noteId,
              'name': row.name,
              'mimeType': row.mimeType,
              'size': row.size,
              'sha256': row.sha256,
              'bytes': row.bytes,
              'createdAt': row.createdAt.toUtc().toIso8601String(),
            },
        ];
        attachmentIds.addAll(full.map((row) => row.id));
      }
      final media = externalBlobs
          ? (await database.mediaBlobsMetadataForHashes(mediaHashes))
                .map(
                  (row) => <String, dynamic>{
                    'sha256': row.sha256,
                    'mimeType': row.mimeType,
                    'size': row.size,
                    'createdAt': row.createdAt.toUtc().toIso8601String(),
                  },
                )
                .toList()
          : (await database.mediaBlobsForHashes(mediaHashes))
                .map(
                  (row) => <String, dynamic>{
                    'sha256': row.sha256,
                    'mimeType': row.mimeType,
                    'size': row.size,
                    'bytes': row.bytes,
                    'createdAt': row.createdAt.toUtc().toIso8601String(),
                  },
                )
                .toList();
      final attachmentTexts = (await database.allAttachmentTexts())
          .where((row) => attachmentIds.contains(row.attachmentId))
          .map(
            (row) => <String, dynamic>{
              'attachmentId': row.attachmentId,
              'noteId': row.noteId,
              'content': row.content,
              'status': row.status,
              'source': row.source,
              'pageStarts': row.pageStarts,
              'updatedAt': row.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList();
      final noteImageTexts = (await database.allNoteImageTexts())
          .where((row) => row.noteId == noteId)
          .map(
            (row) => <String, dynamic>{
              'noteId': row.noteId,
              'noteSyncId': ?noteSyncId,
              'imageHash': row.imageHash,
              'content': row.content,
              'status': row.status,
              'updatedAt': row.updatedAt.toUtc().toIso8601String(),
            },
          )
          .toList();
      final allTombstones = await database.allTombstones();
      final noteTombstones = <Map<String, dynamic>>[
        for (final row in allTombstones)
          if (row.entity == 'attachment' || row.entity == 'reminder')
            <String, dynamic>{
              'entity': row.entity,
              'syncId': row.syncId,
              'deletedAt': row.deletedAt.toUtc().toIso8601String(),
            },
      ];
      return SnapshotDocument(
        schemaVersion: currentSchemaVersion,
        createdAt: DateTime.now().toUtc(),
        deviceId: deviceId,
        appVersion: AppConfig.appVersion,
        notebooks: [
          if (notebook != null)
            <String, dynamic>{
              'id': notebook.id,
              'name': notebook.name,
              'color': notebook.color,
              'sortOrder': notebook.sortOrder,
              'createdAt': notebook.createdAt.toUtc().toIso8601String(),
              'updatedAt': notebook.updatedAt.toUtc().toIso8601String(),
            },
        ],
        notes: [
          <String, dynamic>{
            'id': note.id,
            'notebookId': note.notebookId,
            'title': note.title,
            'content': content,
            'plainText': note.plainText,
            'isPinned': note.isPinned,
            'isTrashed': note.isTrashed,
            'createdAt': note.createdAt.toUtc().toIso8601String(),
            'updatedAt': note.updatedAt.toUtc().toIso8601String(),
            'revision': note.revision,
          },
        ],
        tags: [
          for (final row in tags)
            <String, dynamic>{
              'id': row.id,
              'name': row.name,
              'color': row.color,
              'updatedAt': row.updatedAt.toUtc().toIso8601String(),
            },
        ],
        noteTags: [
          for (final row in noteTagRows)
            <String, dynamic>{'noteId': row.noteId, 'tagId': row.tagId},
        ],
        attachments: attachments,
        settings: const [],
        syncIds: [
          for (final row in syncIds)
            <String, dynamic>{
              'entity': row.entity,
              'localId': row.localId,
              'syncId': row.syncId,
            },
        ],
        tombstones: noteTombstones,
        templates: const [],
        noteVersions: const [],
        reminders: [
          for (final row in reminders)
            <String, dynamic>{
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
        ],
        media: media,
        attachmentTexts: attachmentTexts,
        noteImageTexts: noteImageTexts,
        externalBlobs: externalBlobs,
        partial: true,
        documentKind: SnapshotDocumentKind.delta,
      );
    });
  }

  /// Captures only what changed since [since], for incremental sync.
  ///
  /// The resulting document is a partial snapshot: it can be merged by
  /// [SnapshotMergeService] without deleting what is not in it. Blobs and
  /// media are loaded only for selected notes, never for the whole vault.
  static Future<SnapshotDocument?> captureDelta(
    AppDatabase database, {
    DateTime? since,
    Set<int> extraNoteIds = const <int>{},
    bool externalBlobs = false,
  }) {
    return _capture(
      database,
      delta: true,
      since: since,
      extraNoteIds: extraNoteIds,
      externalBlobs: externalBlobs,
    );
  }

  /// Error used when a partial (selective-export) document is about to be
  /// restored as a full backup without explicit user confirmation.
  static FormatException partialBackupError() => FormatException(
    AppStrings.tr(
      'Este arquivo é uma exportação parcial e não contém o cofre inteiro. Restaurá-lo substituirá todos os dados apenas pelas notas exportadas.',
    ),
  );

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

  /// Fails loudly on corrupt rows instead of restoring emptied notes or
  /// silently dropping attachments. Runs before any local mutation; the
  /// caller transaction is a second safety net.
  void validateRestorableRows() {
    FormatException corrupt(String what) => FormatException(
      AppStrings.tr('O backup está corrompido: {what}.', args: {'what': what}),
    );

    for (final row in media) {
      final hash = row['sha256'] as String?;
      final mime = row['mimeType'] as String?;
      final bytes = snapshotBlobBytes(row['bytes']);
      if (hash == null || hash.isEmpty || mime == null) {
        throw corrupt('imagem incorporada inválida');
      }
      if (bytes == null) {
        if (!externalBlobs) {
          throw corrupt('imagem incorporada inválida');
        }
        continue;
      }
      // Media blob IDs are the hash of the image data URI (see
      // inlineImageHash), not of the raw bytes.
      if (mediaDataUriHash(mime, bytes) != hash) {
        throw corrupt('imagem incorporada com hash divergente');
      }
      final size = row['size'];
      if (size is int && size != bytes.length) {
        throw corrupt('imagem incorporada com tamanho divergente');
      }
    }

    final mediaUris = mediaDataUris();
    for (final row in notes) {
      final content = hydrateMediaReferences(
        row['content'] as String? ?? emptyDeltaJson,
        mediaUris,
      );
      if (!isValidDeltaJson(content)) {
        throw corrupt(
          AppStrings.tr(
            'nota {id} com conteúdo inválido',
            args: {'id': '${row['id']}'},
          ),
        );
      }
    }

    for (final row in attachments) {
      final bytes = snapshotBlobBytes(row['bytes']);
      if (bytes == null) {
        if (externalBlobs &&
            row['sha256'] is String &&
            (row['sha256'] as String).isNotEmpty) {
          continue;
        }
        throw corrupt(
          AppStrings.tr(
            'anexo {id} inválido',
            args: {'id': '${row['id'] ?? row['name'] ?? '?'}'},
          ),
        );
      }
      final expectedSha = row['sha256'] as String?;
      if (expectedSha != null &&
          expectedSha.isNotEmpty &&
          sha256.convert(bytes).toString() != expectedSha) {
        throw corrupt(
          AppStrings.tr(
            'anexo {id} com hash divergente',
            args: {'id': '${row['id'] ?? row['name'] ?? '?'}'},
          ),
        );
      }
      final size = row['size'];
      if (size is int && size != bytes.length) {
        throw corrupt(
          AppStrings.tr(
            'anexo {id} com tamanho divergente',
            args: {'id': '${row['id'] ?? row['name'] ?? '?'}'},
          ),
        );
      }
    }

    for (final row in templates) {
      final content = row['content'] as String?;
      if (content == null || !isValidDeltaJson(content)) {
        throw corrupt(
          AppStrings.tr(
            'modelo {name} com conteúdo inválido',
            args: {'name': '${row['name'] ?? '?'}'},
          ),
        );
      }
    }

    for (final row in noteVersions) {
      final rawContent = row['content'] as String?;
      if (rawContent == null && externalBlobs) {
        if (row['contentSha256'] is String &&
            (row['contentSha256'] as String).isNotEmpty) {
          continue;
        }
        throw corrupt(
          AppStrings.tr(
            'versão da nota {id} com conteúdo inválido',
            args: {'id': '${row['noteId'] ?? '?'}'},
          ),
        );
      }
      final content = rawContent == null
          ? null
          : hydrateMediaReferences(rawContent, mediaUris);
      if (content == null || !isValidDeltaJson(content)) {
        throw corrupt(
          AppStrings.tr(
            'versão da nota {id} com conteúdo inválido',
            args: {'id': '${row['noteId'] ?? '?'}'},
          ),
        );
      }
    }
  }

  Future<void> restoreInto(
    AppDatabase database, {
    bool clearRecoveryPoints = false,
    bool allowPartial = false,
  }) async {
    validateForRestore();
    if (partial && !allowPartial) {
      throw partialBackupError();
    }
    validateRestorableRows();

    await database.transaction(() async {
      // Derived search data is rebuilt after the rows are restored. Clear the
      // FTS tables so stale matches from the previous vault cannot survive.
      await SearchIndexService.clearFtsTables(database);
      await database.delete(database.syncTombstones).go();
      await database.delete(database.syncIds).go();
      await database.delete(database.syncIdAliases).go();
      await database.delete(database.appliedDeltas).go();
      await database.delete(database.syncedBlobs).go();
      await database.delete(database.habitEntries).go();
      await database.delete(database.habits).go();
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
        if (hash == null || mime == null) {
          continue;
        }
        if (bytes == null) {
          if (!externalBlobs) {
            continue;
          }
          final size = row['size'] is int ? row['size'] as int : 0;
          await database.storeMediaBlobReference(
            sha256: hash,
            mimeType: mime,
            size: size,
            createdAt: DateTime.tryParse(row['createdAt'] as String? ?? ''),
            cached: false,
          );
          await database.recordSyncedBlob(hash, size);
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
                updatedAt: Value(_date(row['updatedAt'])),
              ),
            );
      }

      for (final row in notes) {
        final id = row['id'] as int;
        final rawContent = row['content'] as String? ?? emptyDeltaJson;
        final content = hydrateMediaReferences(rawContent, mediaUris);
        // Restored content is untrusted until sanitized: links with
        // disallowed schemes are stripped (the row-level validation above
        // already rejected structurally invalid content).
        final safeContent = sanitizeDeltaLinks(
          isValidDeltaJson(content) ? content : emptyDeltaJson,
        );
        await database
            .into(database.notes)
            .insert(
              NotesCompanion(
                id: Value(id),
                notebookId: Value(row['notebookId'] as int?),
                title: Value(row['title'] as String? ?? ''),
                content: Value(safeContent),
                plainText: Value(plainTextFromDeltaJson(safeContent)),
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
        if (bytes == null && !externalBlobs) {
          continue;
        }
        final sha = row['sha256'] as String? ?? '';
        final cached = bytes != null;
        final size = row['size'] as int? ?? bytes?.length ?? 0;
        await database
            .into(database.attachments)
            .insert(
              AttachmentsCompanion(
                id: Value(row['id'] as String),
                noteId: Value(row['noteId'] as int),
                // Names come from the (possibly forged) backup payload;
                // strip path components at ingest so no later saver or
                // share call can traverse out of its folder.
                name: Value(
                  safeAttachmentFileName(row['name'] as String? ?? 'anexo'),
                ),
                mimeType: Value(
                  row['mimeType'] as String? ?? 'application/octet-stream',
                ),
                size: Value(size),
                sha256: Value(sha),
                bytes: Value(bytes ?? Uint8List(0)),
                cached: Value(cached),
                createdAt: Value(_date(row['createdAt'])),
              ),
            );
        if (!cached && sha.isNotEmpty) {
          await database.recordSyncedBlob(sha, size);
        }
      }

      // Recreate pending extraction rows for restored attachments. Metadata
      // only: loading every attachment blob here would be unnecessary.
      for (final attachment in await database.allAttachmentMetadata()) {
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
      final restoredAttachmentIds = {
        for (final attachment in await database.allAttachmentMetadata())
          attachment.id: attachment.noteId,
      };
      for (final row in attachmentTexts) {
        final attachmentId = row['attachmentId'] as String?;
        if (attachmentId == null) {
          continue;
        }
        final noteId =
            row['noteId'] as int? ?? restoredAttachmentIds[attachmentId];
        if (noteId == null) {
          continue;
        }
        await database
            .into(database.attachmentTexts)
            .insertOnConflictUpdate(
              AttachmentTextsCompanion.insert(
                attachmentId: attachmentId,
                noteId: noteId,
                content: Value(row['content'] as String? ?? ''),
                status: Value(row['status'] as String? ?? 'pending'),
                source: Value(row['source'] as String? ?? ''),
                pageStarts: Value(row['pageStarts'] as String? ?? '[]'),
                updatedAt: row['updatedAt'] is String
                    ? Value(_date(row['updatedAt']))
                    : const Value.absent(),
              ),
            );
      }
      final restoredNoteIds = await database.allNoteIds();
      for (final row in noteImageTexts) {
        final noteId = row['noteId'] as int?;
        final imageHash = row['imageHash'] as String?;
        if (noteId == null ||
            imageHash == null ||
            !restoredNoteIds.contains(noteId)) {
          continue;
        }
        await database
            .into(database.noteImageTexts)
            .insertOnConflictUpdate(
              NoteImageTextsCompanion.insert(
                noteId: noteId,
                imageHash: imageHash,
                content: Value(row['content'] as String? ?? ''),
                status: Value(row['status'] as String? ?? 'pending'),
                updatedAt: row['updatedAt'] is String
                    ? Value(_date(row['updatedAt']))
                    : const Value.absent(),
              ),
            );
      }

      for (final row in settings) {
        final key = row['key'] as String?;
        if (key == null) {
          continue;
        }
        if (nonPortableSettings.contains(key)) {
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
      final noteIds = await database.allNoteIds();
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
        if (noteId == null) {
          continue;
        }
        final rawContent = row['content'] as String?;
        final contentSha = row['contentSha256'] as String?;
        if (rawContent == null) {
          if (!externalBlobs || contentSha == null || contentSha.isEmpty) {
            continue;
          }
          await database
              .into(database.noteVersions)
              .insert(
                NoteVersionsCompanion.insert(
                  noteId: noteId,
                  title: row['title'] as String? ?? '',
                  content: '',
                  plainText: row['plainText'] as String? ?? '',
                  contentSha256: Value(contentSha),
                  contentCached: const Value(false),
                  label: Value(row['label'] as String?),
                  isCheckpoint: Value(row['isCheckpoint'] as bool? ?? false),
                  createdAt: Value(_date(row['createdAt'])),
                ),
              );
          await database.recordSyncedBlob(
            contentSha,
            row['contentSize'] is int ? row['contentSize'] as int : 0,
          );
          continue;
        }
        final safeContent = sanitizeDeltaLinks(
          isValidDeltaJson(rawContent) ? rawContent : emptyDeltaJson,
        );
        final storedContent = await database.dehydrateContentMedia(safeContent);
        await database
            .into(database.noteVersions)
            .insert(
              NoteVersionsCompanion.insert(
                noteId: noteId,
                title: row['title'] as String? ?? '',
                content: storedContent,
                plainText: plainTextFromDeltaJson(storedContent),
                contentSha256: Value(
                  contentSha ??
                      sha256.convert(utf8.encode(storedContent)).toString(),
                ),
                contentCached: const Value(true),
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

      final restoredHabitIds = <String>{};
      for (final row in habits) {
        final id = row['id'] as String?;
        if (id == null || id.isEmpty) {
          continue;
        }
        await database
            .into(database.habits)
            .insertOnConflictUpdate(
              HabitsCompanion.insert(
                id: id,
                title: row['title'] as String? ?? '',
                kind: Value(row['kind'] as String? ?? 'build'),
                anchor: Value(row['anchor'] as String? ?? ''),
                minimumAction: Value(row['minimumAction'] as String? ?? ''),
                motivation: Value(row['motivation'] as String? ?? ''),
                ifThenPlan: Value(row['ifThenPlan'] as String? ?? ''),
                reminderMinutes: Value(row['reminderMinutes'] as int?),
                weekdays: Value(row['weekdays'] as int? ?? 127),
                weeklyTarget: Value(
                  normalizeHabitWeeklyTarget(row['weeklyTarget'] as int?),
                ),
                sortOrder: Value(row['sortOrder'] as int? ?? 0),
                createdAt: Value(_date(row['createdAt'])),
                updatedAt: Value(_date(row['updatedAt'])),
                archivedAt: Value(
                  row['archivedAt'] is String ? _date(row['archivedAt']) : null,
                ),
              ),
            );
        restoredHabitIds.add(id);
      }

      for (final row in habitEntries) {
        final habitId = row['habitId'] as String?;
        final day = row['day'] as String?;
        if (habitId == null ||
            day == null ||
            day.isEmpty ||
            !restoredHabitIds.contains(habitId)) {
          continue;
        }
        await database
            .into(database.habitEntries)
            .insertOnConflictUpdate(
              HabitEntriesCompanion.insert(
                habitId: habitId,
                day: day,
                done: Value(row['done'] as bool? ?? false),
                updatedAt: Value(_date(row['updatedAt'])),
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
        final rawContent = row['content'] as String?;
        if (name == null || rawContent == null) {
          continue;
        }
        final content = sanitizeDeltaLinks(rawContent);
        await database
            .into(database.noteTemplates)
            .insert(
              NoteTemplatesCompanion.insert(
                id: row['id'] is int
                    ? Value(row['id'] as int)
                    : const Value.absent(),
                name: name,
                title: Value(row['title'] as String? ?? ''),
                content: content,
                plainText: Value(plainTextFromDeltaJson(content)),
                createdAt: Value(_date(row['createdAt'])),
                updatedAt: Value(
                  row['updatedAt'] is String
                      ? _date(row['updatedAt'])
                      : _date(row['createdAt']),
                ),
              ),
            );
      }

      // Template sync identities are restored after the template rows (the
      // rows keep their backup-time local IDs, so mappings line up).
      final restoredTemplateIds = (await database.allTemplates())
          .map((row) => row.id)
          .toSet();
      for (final row in syncIds) {
        if (row['entity'] != 'template') {
          continue;
        }
        final localId = row['localId'] as int?;
        final syncId = row['syncId'] as String?;
        if (localId == null ||
            syncId == null ||
            !restoredTemplateIds.contains(localId)) {
          continue;
        }
        await database
            .into(database.syncIds)
            .insertOnConflictUpdate(
              SyncIdsCompanion.insert(
                entity: 'template',
                localId: localId,
                syncId: syncId,
              ),
            );
      }

      for (final row in syncIdAliases) {
        final entity = row['entity'] as String?;
        final retired = row['retiredSyncId'] as String?;
        final canonical = row['canonicalSyncId'] as String?;
        if (entity == null || retired == null || canonical == null) {
          continue;
        }
        await database.recordSyncIdAlias(
          entity: entity,
          retiredSyncId: retired,
          canonicalSyncId: canonical,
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
