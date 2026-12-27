import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../core/delta_utils.dart';
import '../../core/habit_schedule.dart';
import '../../core/safe_file_name.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../search/search_index_service.dart';
import 'snapshot_document.dart';
import 'snapshot_json_stream.dart';

FormatException _corrupt(String what) => FormatException(
  AppStrings.tr('O backup está corrompido: {what}.', args: {'what': what}),
);

DateTime _date(Object? value) {
  if (value is String) {
    return DateTime.tryParse(value)?.toLocal() ?? DateTime.now();
  }
  return DateTime.now();
}

/// Restores a snapshot from a plaintext JSON stream (the decrypted,
/// decompressed `.fnec` payload) without materializing the whole document.
///
/// Rows are inserted section by section inside a single transaction, so a
/// corrupt element anywhere rolls the restore back atomically. Sync IDs
/// and aliases are buffered (they are small) and applied at the end, once
/// every entity exists; notes are inserted in their dehydrated
/// (`fnmedia:`) form and hydrated in a post-pass after the media section
/// has been stored, matching [SnapshotDocument.restoreInto]'s end state.
Future<({int notes, int attachments, List<String> coversDeltaIds})>
restoreSnapshotFromPlaintextStream(
  AppDatabase database,
  Stream<List<int>> plaintext, {
  bool clearRecoveryPoints = false,
  bool allowPartial = false,
}) async {
  var schemaVersion = 1;
  var notesInserted = 0;
  var attachmentsInserted = 0;
  var externalBlobs = false;
  final bufferedSyncIds = <Map<String, dynamic>>[];
  final bufferedAliases = <Map<String, dynamic>>[];
  final notesToHydrate = <int>[];
  final coversDeltaIds = <String>[];

  Map<String, dynamic> rowOf(SnapshotJsonElement element) {
    final value = element.value;
    if (value is! Map) {
      throw _corrupt('linha inválida em ${element.key}');
    }
    return value.cast<String, dynamic>();
  }

  return database.transaction(() async {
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

    await for (final event in parseSnapshotJsonStream(plaintext)) {
      switch (event) {
        case SnapshotJsonScalar(:final key, :final value):
          switch (key) {
            case 'schemaVersion':
              if (value is int) {
                schemaVersion = value;
                if (schemaVersion > SnapshotDocument.currentSchemaVersion) {
                  throw FormatException(
                    AppStrings.tr(
                      'Este backup foi criado por uma versão mais nova do ForeverNote.',
                    ),
                  );
                }
              }
            case 'partial':
              if (value == true && !allowPartial) {
                // Rolls back via the surrounding transaction.
                throw SnapshotDocument.partialBackupError();
              }
            case 'externalBlobs':
              if (value == true) {
                externalBlobs = true;
              }
            case 'documentKind':
              if (value == 'delta') {
                throw FormatException(
                  AppStrings.tr(
                    'Este arquivo é um delta de sincronização e não pode ser restaurado como backup completo.',
                  ),
                );
              }
              if (value is String && value != 'snapshot') {
                throw FormatException(AppStrings.tr('Backup inválido.'));
              }
          }
        case SnapshotJsonArrayStart():
          break;
        case SnapshotJsonArrayEnd():
          break;
        case SnapshotJsonElement(:final key, :final value):
          if (key == 'coversDeltaIds') {
            if (value is String) {
              coversDeltaIds.add(value);
            }
            continue;
          }
          final row = rowOf(event);
          switch (key) {
            case 'notebooks':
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
            case 'notes':
              final id = row['id'] as int;
              final rawValue = row['content'];
              final String rawContent;
              if (rawValue == null) {
                rawContent = emptyDeltaJson;
              } else if (rawValue is String) {
                rawContent = rawValue;
              } else {
                throw _corrupt(
                  AppStrings.tr(
                    'nota {id} com conteúdo inválido',
                    args: {'id': '$id'},
                  ),
                );
              }
              if (!isValidDeltaJson(rawContent)) {
                throw _corrupt(
                  AppStrings.tr(
                    'nota {id} com conteúdo inválido',
                    args: {'id': '$id'},
                  ),
                );
              }
              final content = sanitizeDeltaLinks(rawContent);
              await database
                  .into(database.notes)
                  .insert(
                    NotesCompanion(
                      id: Value(id),
                      notebookId: Value(row['notebookId'] as int?),
                      title: Value(row['title'] as String? ?? ''),
                      content: Value(content),
                      plainText: Value(plainTextFromDeltaJson(content)),
                      isPinned: Value(row['isPinned'] as bool? ?? false),
                      isTrashed: Value(row['isTrashed'] as bool? ?? false),
                      createdAt: Value(_date(row['createdAt'])),
                      updatedAt: Value(_date(row['updatedAt'])),
                      revision: Value(row['revision'] as int? ?? 1),
                    ),
                  );
              notesInserted++;
              if (content.contains(mediaReferencePrefix)) {
                notesToHydrate.add(id);
              }
              for (final hash in inlineImageHashes(content)) {
                await database
                    .into(database.noteImageTexts)
                    .insert(
                      NoteImageTextsCompanion.insert(
                        noteId: id,
                        imageHash: hash,
                      ),
                      mode: InsertMode.insertOrIgnore,
                    );
              }
            case 'tags':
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
            case 'noteTags':
              await database
                  .into(database.noteTags)
                  .insert(
                    NoteTagsCompanion(
                      noteId: Value(row['noteId'] as int),
                      tagId: Value(row['tagId'] as int),
                    ),
                  );
            case 'attachments':
              final bytes = snapshotBlobBytes(row['bytes']);
              final label = '${row['id'] ?? row['name'] ?? '?'}';
              if (bytes == null && !externalBlobs) {
                throw _corrupt(
                  AppStrings.tr('anexo {id} inválido', args: {'id': label}),
                );
              }
              final expectedSha = row['sha256'] as String?;
              if (bytes != null) {
                if (expectedSha != null &&
                    expectedSha.isNotEmpty &&
                    sha256.convert(bytes).toString() != expectedSha) {
                  throw _corrupt(
                    AppStrings.tr(
                      'anexo {id} com hash divergente',
                      args: {'id': label},
                    ),
                  );
                }
                final size = row['size'];
                if (size is int && size != bytes.length) {
                  throw _corrupt(
                    AppStrings.tr(
                      'anexo {id} com tamanho divergente',
                      args: {'id': label},
                    ),
                  );
                }
              } else if (expectedSha == null || expectedSha.isEmpty) {
                throw _corrupt(
                  AppStrings.tr('anexo {id} inválido', args: {'id': label}),
                );
              }
              final sha = expectedSha ?? '';
              final cached = bytes != null;
              final size = row['size'] as int? ?? bytes?.length ?? 0;
              await database
                  .into(database.attachments)
                  .insert(
                    AttachmentsCompanion(
                      id: Value(row['id'] as String),
                      noteId: Value(row['noteId'] as int),
                      // Names come from the (possibly forged) backup
                      // payload; strip path components at ingest.
                      name: Value(
                        safeAttachmentFileName(
                          row['name'] as String? ?? 'anexo',
                        ),
                      ),
                      mimeType: Value(
                        row['mimeType'] as String? ??
                            'application/octet-stream',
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
              attachmentsInserted++;
            case 'settings':
              final key = row['key'] as String?;
              if (key == null || nonPortableSettings.contains(key)) {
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
            case 'syncIds':
              bufferedSyncIds.add(row);
            case 'syncIdAliases':
              bufferedAliases.add(row);
            case 'tombstones':
              final entity = row['entity'] as String?;
              final syncId = row['syncId'] as String?;
              if (entity == null || syncId == null) {
                continue;
              }
              await database
                  .into(database.syncTombstones)
                  .insertOnConflictUpdate(
                    SyncTombstonesCompanion.insert(
                      entity: entity,
                      syncId: syncId,
                      deletedAt:
                          DateTime.tryParse(
                            row['deletedAt'] as String? ?? '',
                          ) ??
                          DateTime.now(),
                    ),
                  );
            case 'templates':
              final name = row['name'] as String?;
              final rawContent = row['content'] as String?;
              if (name == null ||
                  rawContent == null ||
                  !isValidDeltaJson(rawContent)) {
                throw _corrupt(
                  AppStrings.tr(
                    'modelo {name} com conteúdo inválido',
                    args: {'name': '${row['name'] ?? '?'}'},
                  ),
                );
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
            case 'noteVersions':
              final noteId = row['noteId'] as int?;
              final content = row['content'] as String?;
              final contentSha = row['contentSha256'] as String?;
              if (noteId == null) {
                continue;
              }
              final noteExists = await database.getNote(noteId);
              if (noteExists == null) {
                continue;
              }
              if (content == null) {
                if (!externalBlobs ||
                    contentSha == null ||
                    contentSha.isEmpty) {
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
                        isCheckpoint: Value(
                          row['isCheckpoint'] as bool? ?? false,
                        ),
                        createdAt: Value(_date(row['createdAt'])),
                      ),
                    );
                await database.recordSyncedBlob(
                  contentSha,
                  row['contentSize'] is int ? row['contentSize'] as int : 0,
                );
                continue;
              }
              if (!isValidDeltaJson(content)) {
                throw _corrupt(
                  AppStrings.tr(
                    'versão da nota {id} com conteúdo inválido',
                    args: {'id': '$noteId'},
                  ),
                );
              }
              final storedContent = await database.dehydrateContentMedia(
                sanitizeDeltaLinks(content),
              );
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
                            sha256
                                .convert(utf8.encode(storedContent))
                                .toString(),
                      ),
                      contentCached: const Value(true),
                      label: Value(row['label'] as String?),
                      isCheckpoint: Value(
                        row['isCheckpoint'] as bool? ?? false,
                      ),
                      createdAt: Value(_date(row['createdAt'])),
                    ),
                  );
            case 'reminders':
              final noteId = row['noteId'] as int?;
              final remindAt = row['remindAt'] as String?;
              if (noteId == null || remindAt == null) {
                continue;
              }
              final createdAt = _date(row['createdAt']);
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
                      updatedAt: Value(
                        row['updatedAt'] is String
                            ? _date(row['updatedAt'])
                            : createdAt,
                      ),
                    ),
                  );
            case 'habits':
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
                      minimumAction: Value(
                        row['minimumAction'] as String? ?? '',
                      ),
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
                        row['archivedAt'] is String
                            ? _date(row['archivedAt'])
                            : null,
                      ),
                    ),
                  );
            case 'habitEntries':
              final habitId = row['habitId'] as String?;
              final day = row['day'] as String?;
              if (habitId == null || day == null || day.isEmpty) {
                continue;
              }
              final habitExists =
                  await (database.select(database.habits)
                        ..where((item) => item.id.equals(habitId)))
                      .getSingleOrNull() !=
                  null;
              if (!habitExists) {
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
            case 'media':
              final hash = row['sha256'] as String?;
              final mime = row['mimeType'] as String?;
              final bytes = snapshotBlobBytes(row['bytes']);
              if (hash == null || hash.isEmpty || mime == null) {
                throw _corrupt(AppStrings.tr('imagem incorporada inválida'));
              }
              if (bytes == null) {
                if (!externalBlobs) {
                  throw _corrupt(AppStrings.tr('imagem incorporada inválida'));
                }
                final size = row['size'] is int ? row['size'] as int : 0;
                await database.storeMediaBlobReference(
                  sha256: hash,
                  mimeType: mime,
                  size: size,
                  createdAt: row['createdAt'] is String
                      ? _date(row['createdAt'])
                      : null,
                  cached: false,
                );
                await database.recordSyncedBlob(hash, size);
                continue;
              }
              if (mediaDataUriHash(mime, bytes) != hash) {
                throw _corrupt(
                  AppStrings.tr('imagem incorporada com hash divergente'),
                );
              }
              final size = row['size'];
              if (size is int && size != bytes.length) {
                throw _corrupt(
                  AppStrings.tr('imagem incorporada com tamanho divergente'),
                );
              }
              await database.storeMediaBlob(
                sha256: hash,
                mimeType: mime,
                bytes: bytes,
                createdAt: row['createdAt'] is String
                    ? _date(row['createdAt'])
                    : null,
              );
            case 'attachmentTexts':
              final attachmentId = row['attachmentId'] as String?;
              if (attachmentId == null) {
                continue;
              }
              final attachment =
                  await (database.select(database.attachments)
                        ..where((item) => item.id.equals(attachmentId)))
                      .getSingleOrNull();
              if (attachment == null) {
                continue;
              }
              await database
                  .into(database.attachmentTexts)
                  .insertOnConflictUpdate(
                    AttachmentTextsCompanion.insert(
                      attachmentId: attachmentId,
                      noteId: attachment.noteId,
                      content: Value(row['content'] as String? ?? ''),
                      status: Value(row['status'] as String? ?? 'pending'),
                      source: Value(row['source'] as String? ?? ''),
                      pageStarts: Value(row['pageStarts'] as String? ?? '[]'),
                      updatedAt: row['updatedAt'] is String
                          ? Value(_date(row['updatedAt']))
                          : const Value.absent(),
                    ),
                  );
            case 'noteImageTexts':
              final noteId = row['noteId'] as int?;
              final imageHash = row['imageHash'] as String?;
              if (noteId == null || imageHash == null) {
                continue;
              }
              final noteExists = await database.getNote(noteId);
              if (noteExists == null) {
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
            default:
              // Unknown section (newer document): ignored for forward
              // compatibility; elements were still consumed by the parser.
              break;
          }
      }
    }

    // Media blobs are stored by now: hydrate note contents that referenced
    // them in dehydrated form, matching restoreInto's end state.
    for (final noteId in notesToHydrate) {
      final note = await database.getNote(noteId);
      if (note == null) {
        continue;
      }
      final uris = <String, String>{};
      for (final hash in inlineImageHashes(note.content)) {
        final uri = await database.getMediaDataUri(hash);
        if (uri != null) {
          uris[hash] = uri;
        }
      }
      if (uris.isEmpty) {
        continue;
      }
      final hydrated = hydrateMediaReferences(note.content, uris);
      if (hydrated != note.content) {
        await (database.update(database.notes)
              ..where((row) => row.id.equals(noteId)))
            .write(NotesCompanion(content: Value(hydrated)));
      }
    }

    // Pending extraction rows for restored attachments (metadata only, so
    // this stays cheap regardless of attachment sizes).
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

    // Sync identities apply last, once every entity table is populated.
    final notebookIds = (await database.allNotebooks())
        .map((row) => row.id)
        .toSet();
    final noteIds = await database.allNoteIds();
    final tagIds = (await database.allTags()).map((row) => row.id).toSet();
    final reminderIds = (await database.allReminders())
        .map((row) => row.id)
        .toSet();
    final templateIds = (await database.allTemplates())
        .map((row) => row.id)
        .toSet();
    for (final row in bufferedSyncIds) {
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
        'reminder' => reminderIds.contains(localId),
        'template' => templateIds.contains(localId),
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
    for (final row in bufferedAliases) {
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

    await database.assignSeedSyncIdsIfPossible();
    await database.ensureAllSyncIds();
    return (
      notes: notesInserted,
      attachments: attachmentsInserted,
      coversDeltaIds: coversDeltaIds,
    );
  });
}
