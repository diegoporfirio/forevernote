import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/delta_utils.dart';
import '../../core/habit_schedule.dart';
import '../../core/safe_file_name.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../backup/snapshot_document.dart';
import '../backup/snapshot_json_stream.dart';
import 'note_sync_baselines.dart';

class SnapshotMergeException implements Exception {
  const SnapshotMergeException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SnapshotMergeResult {
  int notesAdded = 0;
  int notesUpdated = 0;
  int notesDeleted = 0;
  int conflicts = 0;
  int searchTextsUpdated = 0;
  int notebooksAdded = 0;
  int notebooksUpdated = 0;
  int tagsAdded = 0;
  int tagsUpdated = 0;
  int templatesAdded = 0;
  int templatesUpdated = 0;
  int templatesDeleted = 0;
  int remindersAdded = 0;
  int remindersUpdated = 0;
  int remindersDeleted = 0;
  int habitsAdded = 0;
  int habitsUpdated = 0;
  int habitEntriesAdded = 0;
  int habitEntriesUpdated = 0;

  int get totalChanges =>
      notesAdded +
      notesUpdated +
      notesDeleted +
      conflicts +
      notebooksAdded +
      notebooksUpdated +
      tagsAdded +
      tagsUpdated +
      templatesAdded +
      templatesUpdated +
      templatesDeleted +
      remindersAdded +
      remindersUpdated +
      remindersDeleted +
      habitsAdded +
      habitsUpdated +
      habitEntriesAdded +
      habitEntriesUpdated;

  bool get changedSomething => totalChanges > 0;

  void add(SnapshotMergeResult other) {
    notesAdded += other.notesAdded;
    notesUpdated += other.notesUpdated;
    notesDeleted += other.notesDeleted;
    conflicts += other.conflicts;
    searchTextsUpdated += other.searchTextsUpdated;
    notebooksAdded += other.notebooksAdded;
    notebooksUpdated += other.notebooksUpdated;
    tagsAdded += other.tagsAdded;
    tagsUpdated += other.tagsUpdated;
    templatesAdded += other.templatesAdded;
    templatesUpdated += other.templatesUpdated;
    templatesDeleted += other.templatesDeleted;
    remindersAdded += other.remindersAdded;
    remindersUpdated += other.remindersUpdated;
    remindersDeleted += other.remindersDeleted;
    habitsAdded += other.habitsAdded;
    habitsUpdated += other.habitsUpdated;
    habitEntriesAdded += other.habitEntriesAdded;
    habitEntriesUpdated += other.habitEntriesUpdated;
  }
}

/// Merges a remote snapshot (v2) into the local database.
///
/// Sync is done by full snapshot: the device downloads the most recent backup,
/// merges it with the local state using stable identities (`syncIds`), and then
/// uploads a new snapshot with the result.
class SnapshotMergeService {
  SnapshotMergeService(this._db);

  final AppDatabase _db;

  Future<SnapshotMergeResult> merge(
    SnapshotDocument remote, {
    DateTime? now,
  }) async {
    if (remote.schemaVersion < 2 ||
        (remote.notes.isNotEmpty && remote.syncIds.isEmpty)) {
      throw SnapshotMergeException(
        AppStrings.tr(
          'O backup remoto é de uma versão anterior e não tem identificadores de sincronização. Crie um novo backup no aparelho que o gerou.',
        ),
      );
    }
    return mergeParsed(ParsedSnapshotData.parse(remote), now: now);
  }

  /// Merges data already parsed from a remote snapshot/delta (see
  /// [ParsedSnapshotData.parse] for in-memory documents and
  /// [ParsedSnapshotData.fromPlaintextStream] for streamed ones).
  Future<SnapshotMergeResult> mergeParsed(
    ParsedSnapshotData remoteData, {
    DateTime? now,
    Set<String> latestWinsNoteSyncIds = const <String>{},
  }) async {
    if (remoteData.schemaVersion < 2 ||
        (remoteData.notes.isNotEmpty && !remoteData.hasSyncIds)) {
      throw SnapshotMergeException(
        AppStrings.tr(
          'O backup remoto é de uma versão anterior e não tem identificadores de sincronização. Crie um novo backup no aparelho que o gerou.',
        ),
      );
    }

    final result = SnapshotMergeResult();
    final moment = now ?? DateTime.now();
    final lastSyncAt = DateTime.tryParse(
      await _db.getSetting('lastSyncAt') ?? '',
    );

    await _db.transaction(() async {
      await _db.ensureAllSyncIds();
      final neededNoteSyncIds = <String>{
        for (final note in remoteData.notes) note.syncId,
        for (final tombstone in remoteData.tombstones)
          if (tombstone.entity == 'note') tombstone.syncId,
        for (final alias in remoteData.syncIdAliases)
          if (alias['entity'] == 'note') ...[
            if (alias['retiredSyncId'] is String)
              alias['retiredSyncId'] as String,
            if (alias['canonicalSyncId'] is String)
              alias['canonicalSyncId'] as String,
          ],
      };
      final local = await _LocalState.load(
        _db,
        neededNoteSyncIds: neededNoteSyncIds,
      );
      // Retired sync IDs travel with the document so both IDs keep resolving
      // to the same local entity on every device.
      for (final row in remoteData.syncIdAliases) {
        final entity = row['entity'] as String?;
        final retired = row['retiredSyncId'] as String?;
        final canonical = row['canonicalSyncId'] as String?;
        if (entity == null || retired == null || canonical == null) {
          continue;
        }
        final key = '$entity:$retired';
        if (!local.aliases.containsKey(key)) {
          await _db.recordSyncIdAlias(
            entity: entity,
            retiredSyncId: retired,
            canonicalSyncId: canonical,
          );
          local.aliases[key] = canonical;
        }
      }
      local.applySyncIdAliases();
      final baselines = await NoteSyncBaselines(_db).loadBaselines();

      // 1. Apply remote tombstones that still beat the local state.
      for (final tombstone in remoteData.tombstones) {
        final applied = await _applyRemoteTombstone(
          tombstone,
          local,
          baselines,
          result,
          latestWinsNoteSyncIds: latestWinsNoteSyncIds,
        );
        if (tombstone.entity == 'note' && applied) {
          baselines.remove(tombstone.syncId);
        }
      }

      // 2. Merge notebooks.
      for (final notebook in remoteData.notebooks) {
        final tombstoneAt =
            local.tombstoneAt('notebook', notebook.syncId) ??
            remoteData.tombstoneAt('notebook', notebook.syncId);
        if (tombstoneAt != null && !notebook.updatedAt.isAfter(tombstoneAt)) {
          continue;
        }

        final localId = local.notebookIdBySyncId[notebook.syncId];
        if (localId == null) {
          final newId = await _db
              .into(_db.notebooks)
              .insert(
                NotebooksCompanion.insert(
                  name: notebook.name,
                  color: Value(notebook.color),
                  sortOrder: Value(notebook.sortOrder),
                  createdAt: Value(notebook.createdAt),
                  updatedAt: Value(notebook.updatedAt),
                ),
              );
          await _writeMapping('notebook', newId, notebook.syncId);
          local.notebookIdBySyncId[notebook.syncId] = newId;
          result.notebooksAdded++;
          continue;
        }

        final localRow = local.notebooks[localId];
        if (localRow == null) {
          continue;
        }
        final isSeedNotebook =
            notebook.syncId == AppDatabase.welcomeNotebookSyncId &&
            (localRow.name == 'Minhas notas' ||
                localRow.name == AppStrings.tr('Minhas notas'));
        final shouldUpdate =
            notebook.updatedAt.isAfter(localRow.updatedAt) ||
            (isSeedNotebook &&
                notebook.name.trim().isNotEmpty &&
                notebook.name != localRow.name);
        if (shouldUpdate) {
          await (_db.update(
            _db.notebooks,
          )..where((row) => row.id.equals(localId))).write(
            NotebooksCompanion(
              name: Value(notebook.name),
              color: Value(notebook.color),
              sortOrder: Value(notebook.sortOrder),
              updatedAt: Value(notebook.updatedAt),
            ),
          );
          result.notebooksUpdated++;
        }
      }

      // 3. Merge tags by sync ID with last-write-wins on updatedAt. When two
      // devices created the same tag name before their first sync, the remote
      // sync ID becomes an alias of the local canonical ID instead of
      // overwriting the local tag's mapping (which orphaned the third device
      // still referencing the overwritten ID).
      for (final tag in remoteData.tags) {
        final canonical =
            local.resolveSyncIdAlias('tag', tag.syncId) ?? tag.syncId;
        final tombstoneAt =
            local.tombstoneAt('tag', tag.syncId) ??
            local.tombstoneAt('tag', canonical);
        if (tombstoneAt != null && !tag.updatedAt.isAfter(tombstoneAt)) {
          continue;
        }
        var localId = local.tagIdBySyncId[canonical];
        if (localId == null) {
          // Two devices may create the same tag name before the first sync.
          // Reuse the existing local tag instead of violating UNIQUE(name),
          // recording the remote ID as an alias of the canonical one.
          final existing = await (_db.select(
            _db.tags,
          )..where((row) => row.name.equals(tag.name))).getSingleOrNull();
          if (existing != null) {
            final existingCanonical =
                local.tagSyncIdByLocalId[existing.id] ?? canonical;
            if (existingCanonical != tag.syncId) {
              await _db.recordSyncIdAlias(
                entity: 'tag',
                retiredSyncId: tag.syncId,
                canonicalSyncId: existingCanonical,
              );
              local.aliases['tag:${tag.syncId}'] = existingCanonical;
            }
            local.tagIdBySyncId[tag.syncId] = existing.id;
            localId = existing.id;
          } else {
            final newId = await _db
                .into(_db.tags)
                .insert(
                  TagsCompanion.insert(
                    name: tag.name,
                    color: Value(tag.color),
                    updatedAt: Value(tag.updatedAt),
                  ),
                );
            await _writeMapping('tag', newId, canonical);
            local.tagIdBySyncId[canonical] = newId;
            local.tagIdBySyncId[tag.syncId] = newId;
            local.tagSyncIdByLocalId[newId] = canonical;
            local.tags[newId] = Tag(
              id: newId,
              name: tag.name,
              color: tag.color,
              updatedAt: tag.updatedAt,
            );
            result.tagsAdded++;
            continue;
          }
        } else {
          local.tagIdBySyncId[tag.syncId] = localId;
        }

        final targetId = localId;
        final localRow = local.tags[targetId];
        if (localRow != null && tag.updatedAt.isAfter(localRow.updatedAt)) {
          // Never rename into another local tag's name (UNIQUE constraint);
          // keep the local name in that case.
          final nameTaken =
              local.tags.values.any(
                (row) => row.id != targetId && row.name == tag.name,
              ) ||
              await (_db.select(_db.tags)..where(
                        (row) =>
                            row.name.equals(tag.name) &
                            row.id.isNotValue(targetId),
                      ))
                      .getSingleOrNull() !=
                  null;
          if (!nameTaken) {
            await (_db.update(
              _db.tags,
            )..where((row) => row.id.equals(targetId))).write(
              TagsCompanion(
                name: Value(tag.name),
                color: Value(tag.color),
                updatedAt: Value(tag.updatedAt),
              ),
            );
            local.tags[targetId] = localRow.copyWith(
              name: tag.name,
              color: Value(tag.color),
              updatedAt: tag.updatedAt,
            );
            result.tagsUpdated++;
          }
        }
      }

      // 4. Merge templates by sync ID with last-write-wins on updatedAt.
      // Documents from older versions carry no template sync ID; those fall
      // back to the historical by-name behavior (local wins).
      for (final row in remoteData.templateRows) {
        final name = row['name'] as String?;
        final rawContent = row['content'] as String?;
        if (name == null || name.isEmpty || rawContent == null) {
          continue;
        }
        final content = sanitizeDeltaLinks(
          remoteData.hydrateContent(rawContent),
        );
        if (!isValidDeltaJson(content)) {
          continue;
        }
        final syncId = row['syncId'] as String?;
        final hasUpdatedAt = row['updatedAt'] is String;
        final updatedAt = hasUpdatedAt
            ? _date(row['updatedAt'])
            : _date(row['createdAt']);

        if (syncId != null) {
          final canonical =
              local.resolveSyncIdAlias('template', syncId) ?? syncId;
          final tombstoneAt =
              local.tombstoneAt('template', syncId) ??
              local.tombstoneAt('template', canonical);
          if (tombstoneAt != null &&
              !(hasUpdatedAt && updatedAt.isAfter(tombstoneAt))) {
            continue;
          }
          final localId = local.templateIdBySyncId[canonical];
          if (localId != null) {
            local.templateIdBySyncId[syncId] = localId;
            final localRow = local.templates[localId];
            if (localRow != null &&
                hasUpdatedAt &&
                updatedAt.isAfter(localRow.updatedAt)) {
              await (_db.update(
                _db.noteTemplates,
              )..where((item) => item.id.equals(localId))).write(
                NoteTemplatesCompanion(
                  name: Value(name),
                  title: Value(row['title'] as String? ?? ''),
                  content: Value(content),
                  plainText: Value(
                    row['plainText'] as String? ??
                        plainTextFromDeltaJson(content),
                  ),
                  updatedAt: Value(updatedAt),
                ),
              );
              local.templates[localId] = localRow.copyWith(
                name: name,
                title: row['title'] as String? ?? '',
                content: content,
                plainText:
                    row['plainText'] as String? ??
                    plainTextFromDeltaJson(content),
                updatedAt: updatedAt,
              );
              result.templatesUpdated++;
            }
            continue;
          }
          final newId = await _db
              .into(_db.noteTemplates)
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
                  updatedAt: Value(updatedAt),
                ),
              );
          await _writeMapping('template', newId, canonical);
          local.templateIdBySyncId[canonical] = newId;
          local.templateIdBySyncId[syncId] = newId;
          local.templateSyncIdByLocalId[newId] = canonical;
          local.templates[newId] = NoteTemplate(
            id: newId,
            name: name,
            title: row['title'] as String? ?? '',
            content: content,
            plainText:
                row['plainText'] as String? ?? plainTextFromDeltaJson(content),
            createdAt: _date(row['createdAt']),
            updatedAt: updatedAt,
          );
          result.templatesAdded++;
          continue;
        }

        // Legacy document without template sync IDs: match by name.
        final byName = local.templates.values
            .where((item) => item.name == name)
            .firstOrNull;
        if (byName != null) {
          continue;
        }
        final newId = await _db
            .into(_db.noteTemplates)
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
                updatedAt: Value(updatedAt),
              ),
            );
        final assigned = await _db.ensureSyncId('template', newId);
        local.templateIdBySyncId[assigned] = newId;
        local.templateSyncIdByLocalId[newId] = assigned;
        local.templates[newId] = NoteTemplate(
          id: newId,
          name: name,
          title: row['title'] as String? ?? '',
          content: content,
          plainText:
              row['plainText'] as String? ?? plainTextFromDeltaJson(content),
          createdAt: _date(row['createdAt']),
          updatedAt: updatedAt,
        );
        result.templatesAdded++;
      }

      // 4b. Persist content-addressed media blobs so merged inline images
      // become local blobs instead of staying duplicated as inline Base64 in
      // note content. Hash mismatches abort the merge (rolled back).
      for (final row in remoteData.mediaRows) {
        final hash = row['sha256'] as String?;
        final mime = row['mimeType'] as String?;
        final bytes = snapshotBlobBytes(row['bytes']);
        if (hash == null || hash.isEmpty || mime == null) {
          throw SnapshotMergeException(
            AppStrings.tr('O backup remoto está corrompido: imagem inválida.'),
          );
        }
        if (bytes == null) {
          if (!remoteData.externalBlobs) {
            throw SnapshotMergeException(
              AppStrings.tr(
                'O backup remoto está corrompido: imagem inválida.',
              ),
            );
          }
          final size = row['size'] is int ? row['size'] as int : 0;
          await _db.storeMediaBlobReference(
            sha256: hash,
            mimeType: mime,
            size: size,
            createdAt: row['createdAt'] is String
                ? _date(row['createdAt'])
                : null,
            cached: false,
          );
          await _db.recordSyncedBlob(hash, size);
          continue;
        }
        // Media blob IDs are the hash of the canonical image data URI.
        if (mediaDataUriHash(mime, bytes) != hash) {
          throw SnapshotMergeException(
            AppStrings.tr(
              'O backup remoto está corrompido: imagem com hash divergente.',
            ),
          );
        }
        await _db.storeMediaBlob(
          sha256: hash,
          mimeType: mime,
          bytes: bytes,
          createdAt: row['createdAt'] is String
              ? _date(row['createdAt'])
              : null,
        );
      }

      // 5. Merge notes.
      for (final remoteNote in remoteData.notes) {
        final localId = local.noteIdBySyncId[remoteNote.syncId];
        final localNote = localId == null ? null : local.notes[localId];
        final tombstoneAt =
            local.tombstoneAt('note', remoteNote.syncId) ??
            remoteData.tombstoneAt('note', remoteNote.syncId);

        if (tombstoneAt != null && !remoteNote.updatedAt.isAfter(tombstoneAt)) {
          continue;
        }

        final notebookId = remoteNote.notebookSyncId == null
            ? null
            : local.notebookIdBySyncId[remoteNote.notebookSyncId];
        final tagIds = remoteNote.tagSyncIds
            .map((syncId) => local.tagIdBySyncId[syncId])
            .whereType<int>()
            .toSet();
        final remoteHash = NoteSyncBaselines.hashNoteState(
          title: remoteNote.title,
          content: dehydrateInlineImages(remoteNote.content),
          notebookSyncId: remoteNote.notebookSyncId,
          isPinned: remoteNote.isPinned,
          isTrashed: remoteNote.isTrashed,
          tagSyncIds: remoteNote.tagSyncIds,
          attachmentSignatures: remoteNote.attachments.map(
            (row) => NoteSyncBaselines.attachmentSignature(
              id: row['id'] as String? ?? '',
              sha256: row['sha256'] as String? ?? '',
              name: row['name'] as String? ?? 'anexo',
              size: row['size'] as int? ?? 0,
            ),
          ),
        );

        if (localNote == null || localId == null) {
          final newId = await _insertRemoteNote(
            remoteNote,
            notebookId: notebookId,
            tagIds: tagIds,
            syncId: remoteNote.syncId,
            titleSuffix: '',
            updatedAt: remoteNote.updatedAt,
            attachments: remoteNote.attachments,
            local: local,
          );
          local.noteIdBySyncId[remoteNote.syncId] = newId;
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
          result.notesAdded++;
          continue;
        }

        final localFullHash = local.hashNote(localNote);
        final baseline = baselines[remoteNote.syncId];
        final baselineHash = baseline?.hash;
        final legacyBaseline =
            baselineHash != null && !baselineHash.startsWith('v2:');
        final localHash = legacyBaseline
            ? NoteSyncBaselines.hashNote(localNote.title, localNote.content)
            : localFullHash;
        final remoteComparableHash = legacyBaseline
            ? NoteSyncBaselines.hashNote(remoteNote.title, remoteNote.content)
            : remoteHash;
        final differs = localFullHash != remoteHash;

        if (latestWinsNoteSyncIds.contains(remoteNote.syncId)) {
          final timeCompare = localNote.updatedAt.compareTo(
            remoteNote.updatedAt,
          );
          final revisionCompare = localNote.revision.compareTo(
            remoteNote.revision,
          );
          final hashCompare = localFullHash.compareTo(remoteHash);
          final localWins =
              timeCompare > 0 ||
              (timeCompare == 0 &&
                  (revisionCompare > 0 ||
                      (revisionCompare == 0 && hashCompare > 0)));
          if (localWins ||
              (!differs && timeCompare == 0 && revisionCompare == 0)) {
            if (localWins && localNote.revision <= remoteNote.revision) {
              final nextRevision = remoteNote.revision + 1;
              await (_db.update(_db.notes)
                    ..where((row) => row.id.equals(localId)))
                  .write(NotesCompanion(revision: Value(nextRevision)));
              local.notes[localId] = Note(
                id: localNote.id,
                notebookId: localNote.notebookId,
                title: localNote.title,
                content: localNote.content,
                plainText: localNote.plainText,
                isPinned: localNote.isPinned,
                isTrashed: localNote.isTrashed,
                createdAt: localNote.createdAt,
                updatedAt: localNote.updatedAt,
                revision: nextRevision,
              );
            }
            NoteSyncBaselines.record(
              baselines,
              remoteNote.syncId,
              remoteHash,
              remoteNote.updatedAt,
              revision: remoteNote.revision,
            );
            continue;
          }
          await _db.recordNoteVersion(localId);
          await _prepareLatestWinsAttachments(
            localId,
            remoteNote.attachments,
            remoteNote.updatedAt,
          );
          await _applyRemoteNote(
            localId,
            remoteNote,
            notebookId: notebookId,
            tagIds: tagIds,
            attachments: remoteNote.attachments,
            local: local,
          );
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
          result.notesUpdated++;
          continue;
        }

        // SQLite stores timestamps with second precision. The 2s margin
        // prevents treating a local edit as "already synced" just
        // because it happened in the same second as the last sync. When a
        // baseline exists, actual content divergence is a much better signal
        // than timestamps (which can be equal or skewed between devices).
        final syncFloor = lastSyncAt?.subtract(const Duration(seconds: 2));
        final localChanged = baselineHash != null
            ? localHash != baselineHash
            : (syncFloor == null || localNote.updatedAt.isAfter(syncFloor));
        final remoteChanged = baselineHash != null
            ? remoteComparableHash != baselineHash
            : (syncFloor == null || remoteNote.updatedAt.isAfter(syncFloor));

        // An older remote version replayed after a newer one must never roll
        // the note back. Revisions are independent of wall-clock skew, which
        // is why a legitimate edit with an older timestamp is still applied.
        final baselineRevision = baseline?.revision;
        final staleRemote =
            baselineHash != null &&
            remoteChanged &&
            baselineRevision != null &&
            remoteNote.revision < baselineRevision;
        if (staleRemote) {
          continue;
        }

        if (baselineHash != null && localChanged && !remoteChanged) {
          // Local has unsynced edits and the remote still carries the
          // baseline version. Keep local content; no conflict.
          continue;
        }

        final remoteWins = baselineHash != null
            ? (remoteChanged && !localChanged) ||
                  (remoteChanged == localChanged &&
                      remoteNote.updatedAt.isAfter(localNote.updatedAt))
            : remoteNote.updatedAt.isAfter(localNote.updatedAt);
        final bothChangedDifferently = localChanged && remoteChanged && differs;

        if (remoteWins) {
          await _db.recordNoteVersion(localId);
          if (bothChangedDifferently) {
            if (await _preserveLocalConflictVersion(
              localNote,
              noteId: localId,
              remoteNote: remoteNote,
              titleSuffix: ' (conflito local ${_conflictSuffix(moment)})',
              moment: moment,
              local: local,
            )) {
              result.conflicts++;
            }
          }
          await _applyRemoteNote(
            localId,
            remoteNote,
            notebookId: notebookId,
            tagIds: tagIds,
            attachments: remoteNote.attachments,
            local: local,
          );
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
          result.notesUpdated++;
        } else if (localNote.updatedAt.isAfter(remoteNote.updatedAt)) {
          if (bothChangedDifferently) {
            if (await _preserveRemoteConflictVersion(
              remoteNote,
              noteId: localId,
              localNote: localNote,
              titleSuffix: ' (conflito remoto ${_conflictSuffix(moment)})',
              moment: moment,
              notebookId: notebookId,
              tagIds: tagIds,
              local: local,
            )) {
              result.conflicts++;
            }
          }
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
        } else if (differs) {
          // Equal timestamps with different contents: preserve the remote
          // as a copy and mark the local one as changed so it wins next time.
          if (await _preserveRemoteConflictVersion(
            remoteNote,
            noteId: localId,
            localNote: localNote,
            titleSuffix: ' (conflito ${_conflictSuffix(moment)})',
            moment: moment,
            notebookId: notebookId,
            tagIds: tagIds,
            local: local,
          )) {
            result.conflicts++;
          }
          await (_db.update(_db.notes)..where((row) => row.id.equals(localId)))
              .write(NotesCompanion(updatedAt: Value(moment)));
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
        } else {
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
        }
      }

      // 5b. Merge extracted search text (attachment text/OCR and inline
      // image OCR) so search works without downloading the original blobs.
      for (final row in remoteData.attachmentTextRows) {
        final attachmentId = row['attachmentId'] as String?;
        if (attachmentId == null || attachmentId.isEmpty) {
          continue;
        }
        final attachment = await (_db.select(
          _db.attachments,
        )..where((item) => item.id.equals(attachmentId))).getSingleOrNull();
        if (attachment == null) {
          continue;
        }
        final localRow =
            await (_db.select(_db.attachmentTexts)
                  ..where((item) => item.attachmentId.equals(attachmentId)))
                .getSingleOrNull();
        final remoteStatus = row['status'] as String? ?? 'pending';
        final remoteContent = row['content'] as String? ?? '';
        final remoteUpdatedAt = row['updatedAt'] is String
            ? _date(row['updatedAt'])
            : null;
        // Never let an empty failure/unsupported result from a less capable
        // device (such as the web build without PDFium) prevent this device
        // from extracting text locally.
        if (remoteStatus != 'done' && remoteContent.isEmpty) {
          continue;
        }
        final shouldApply =
            localRow == null ||
            (remoteStatus == 'done' && localRow.status != 'done') ||
            (remoteStatus == localRow.status &&
                (remoteContent.isNotEmpty || localRow.content.isEmpty) &&
                (remoteUpdatedAt == null ||
                    !remoteUpdatedAt.isBefore(localRow.updatedAt)));
        if (!shouldApply) {
          continue;
        }
        await _db.mergeAttachmentText(
          attachmentId: attachmentId,
          noteId: attachment.noteId,
          content: remoteContent,
          status: remoteStatus,
          source: row['source'] as String? ?? '',
          pageStarts: row['pageStarts'] as String? ?? '[]',
          updatedAt: remoteUpdatedAt,
        );
        result.searchTextsUpdated++;
      }
      for (final row in remoteData.noteImageTextRows) {
        final imageHash = row['imageHash'] as String?;
        if (imageHash == null || imageHash.isEmpty) {
          continue;
        }
        final noteSyncId = row['noteSyncId'] as String?;
        final noteId =
            (noteSyncId == null ? null : local.noteIdBySyncId[noteSyncId]) ??
            (row['noteSyncId'] == null ? row['noteId'] as int? : null);
        if (noteId == null) {
          continue;
        }
        final localRow =
            await (_db.select(_db.noteImageTexts)..where(
                  (item) =>
                      item.noteId.equals(noteId) &
                      item.imageHash.equals(imageHash),
                ))
                .getSingleOrNull();
        final remoteStatus = row['status'] as String? ?? 'pending';
        final remoteContent = row['content'] as String? ?? '';
        final remoteUpdatedAt = row['updatedAt'] is String
            ? _date(row['updatedAt'])
            : null;
        if (remoteStatus != 'done' && remoteContent.isEmpty) {
          continue;
        }
        final shouldApply =
            localRow == null ||
            (remoteStatus == 'done' && localRow.status != 'done') ||
            (remoteStatus == localRow.status &&
                (remoteContent.isNotEmpty || localRow.content.isEmpty) &&
                (remoteUpdatedAt == null ||
                    !remoteUpdatedAt.isBefore(localRow.updatedAt)));
        if (!shouldApply) {
          continue;
        }
        await _db.upsertNoteImageTextRow(
          noteId: noteId,
          imageHash: imageHash,
          content: remoteContent,
          status: remoteStatus,
          updatedAt: remoteUpdatedAt,
        );
        result.searchTextsUpdated++;
      }

      // 6. Merge reminders (last write wins by updatedAt).
      for (final remoteReminder in remoteData.reminders) {
        final tombstoneAt = local.tombstoneAt(
          'reminder',
          remoteReminder.syncId,
        );
        if (tombstoneAt != null &&
            !remoteReminder.updatedAt.isAfter(tombstoneAt)) {
          continue;
        }
        final noteSyncId = remoteReminder.noteSyncId;
        final localNoteId = noteSyncId == null
            ? null
            : local.noteIdBySyncId[noteSyncId];
        if (localNoteId == null) {
          continue;
        }
        final localId = local.reminderIdBySyncId[remoteReminder.syncId];
        final localReminder = localId == null ? null : local.reminders[localId];
        if (localReminder == null) {
          final newId = await _db
              .into(_db.reminders)
              .insert(
                RemindersCompanion.insert(
                  noteId: localNoteId,
                  remindAt: remoteReminder.remindAt,
                  message: Value(remoteReminder.message),
                  done: Value(remoteReminder.done),
                  recurrence: Value(remoteReminder.recurrence),
                  createdAt: Value(remoteReminder.createdAt),
                  updatedAt: Value(remoteReminder.updatedAt),
                ),
              );
          await _writeMapping('reminder', newId, remoteReminder.syncId);
          local.reminderIdBySyncId[remoteReminder.syncId] = newId;
          local.reminders[newId] = (await (_db.select(
            _db.reminders,
          )..where((row) => row.id.equals(newId))).getSingle());
          result.remindersAdded++;
          continue;
        }
        final localUpdatedAt =
            localReminder.updatedAt ?? localReminder.createdAt;
        if (remoteReminder.updatedAt.isAfter(localUpdatedAt)) {
          final existingId = localId!;
          await (_db.update(
            _db.reminders,
          )..where((row) => row.id.equals(existingId))).write(
            RemindersCompanion(
              noteId: Value(localNoteId),
              remindAt: Value(remoteReminder.remindAt),
              message: Value(remoteReminder.message),
              done: Value(remoteReminder.done),
              recurrence: Value(remoteReminder.recurrence),
              createdAt: Value(remoteReminder.createdAt),
              updatedAt: Value(remoteReminder.updatedAt),
            ),
          );
          local.reminders[existingId] = (await (_db.select(
            _db.reminders,
          )..where((row) => row.id.equals(existingId))).getSingle());
          result.remindersUpdated++;
        }
      }

      // 7. Merge habits (last write wins by updatedAt). IDs are UUIDs shared
      // across devices, so no sync ID mapping is needed.
      final habitIds = {for (final row in await _db.allHabits()) row.id};
      for (final remoteHabit in remoteData.habits) {
        final localHabit = await _db.getHabit(remoteHabit.id);
        final companion = HabitsCompanion.insert(
          id: remoteHabit.id,
          title: remoteHabit.title,
          kind: Value(remoteHabit.kind),
          anchor: Value(remoteHabit.anchor),
          minimumAction: Value(remoteHabit.minimumAction),
          motivation: Value(remoteHabit.motivation),
          ifThenPlan: Value(remoteHabit.ifThenPlan),
          reminderMinutes: Value(remoteHabit.reminderMinutes),
          weekdays: Value(remoteHabit.weekdays),
          weeklyTarget: Value(remoteHabit.weeklyTarget),
          sortOrder: Value(remoteHabit.sortOrder),
          createdAt: Value(remoteHabit.createdAt),
          updatedAt: Value(remoteHabit.updatedAt),
          archivedAt: Value(remoteHabit.archivedAt),
        );
        if (localHabit == null) {
          await _db.into(_db.habits).insert(companion);
          habitIds.add(remoteHabit.id);
          result.habitsAdded++;
        } else if (remoteHabit.updatedAt.isAfter(localHabit.updatedAt)) {
          await _db.into(_db.habits).insertOnConflictUpdate(companion);
          result.habitsUpdated++;
        }
      }

      // 8. Merge habit entries (last write wins per habit/day).
      final entryByKey = <String, HabitEntry>{
        for (final row in await _db.allHabitEntries())
          '${row.habitId}|${row.day}': row,
      };
      for (final remoteEntry in remoteData.habitEntries) {
        if (!habitIds.contains(remoteEntry.habitId)) {
          continue;
        }
        final key = '${remoteEntry.habitId}|${remoteEntry.day}';
        final existing = entryByKey[key];
        if (existing != null &&
            !remoteEntry.updatedAt.isAfter(existing.updatedAt)) {
          continue;
        }
        final companion = HabitEntriesCompanion.insert(
          habitId: remoteEntry.habitId,
          day: remoteEntry.day,
          done: Value(remoteEntry.done),
          updatedAt: Value(remoteEntry.updatedAt),
        );
        await _db.into(_db.habitEntries).insertOnConflictUpdate(companion);
        entryByKey[key] = HabitEntry(
          habitId: remoteEntry.habitId,
          day: remoteEntry.day,
          done: remoteEntry.done,
          updatedAt: remoteEntry.updatedAt,
        );
        if (existing == null) {
          result.habitEntriesAdded++;
        } else {
          result.habitEntriesUpdated++;
        }
      }

      await NoteSyncBaselines(_db).saveBaselines(baselines);
    });

    return result;
  }

  Future<bool> _applyRemoteTombstone(
    RemoteTombstone tombstone,
    _LocalState local,
    Map<String, NoteSyncBaseline> baselines,
    SnapshotMergeResult result, {
    Set<String> latestWinsNoteSyncIds = const <String>{},
  }) async {
    switch (tombstone.entity) {
      case 'note':
        final localId = local.noteIdBySyncId[tombstone.syncId];
        if (localId == null) {
          await _db.recordTombstone(
            'note',
            tombstone.syncId,
            deletedAt: tombstone.deletedAt,
          );
          local.tombstones['note:${tombstone.syncId}'] = tombstone.deletedAt;
          return false;
        }
        final note = local.notes[localId];
        if (note == null) {
          return false;
        }
        final deletedAt = tombstone.deletedAt;
        // Replaying a tombstone for a note already in the local trash must be
        // idempotent: never duplicate conflict copies after the baseline was
        // already cleared on the first deletion.
        if (note.isTrashed) {
          final existingDeletedAt =
              local.tombstones['note:${tombstone.syncId}'];
          if (existingDeletedAt == null ||
              deletedAt.isAfter(existingDeletedAt)) {
            await _db.recordTombstone(
              'note',
              tombstone.syncId,
              deletedAt: deletedAt,
            );
            local.tombstones['note:${tombstone.syncId}'] = deletedAt;
          }
          return false;
        }
        if (latestWinsNoteSyncIds.contains(tombstone.syncId)) {
          if (note.updatedAt.isAfter(deletedAt)) {
            // The local edit is newer than the remote deletion: keep the
            // local version without creating a conflict copy.
            return false;
          }
          await _db.recordNoteVersion(localId);
          await (_db.update(_db.notes)..where((row) => row.id.equals(localId)))
              .write(const NotesCompanion(isTrashed: Value(true)));
          await _db.recordTombstone(
            'note',
            tombstone.syncId,
            deletedAt: tombstone.deletedAt,
          );
          local.tombstones['note:${tombstone.syncId}'] = tombstone.deletedAt;
          local.notes[localId] = Note(
            id: note.id,
            notebookId: note.notebookId,
            title: note.title,
            content: note.content,
            plainText: note.plainText,
            isPinned: note.isPinned,
            isTrashed: true,
            createdAt: note.createdAt,
            updatedAt: note.updatedAt,
            revision: note.revision,
          );
          result.notesDeleted++;
          return true;
        }
        if (note.updatedAt.isAfter(deletedAt.add(const Duration(seconds: 2)))) {
          return false;
        }
        // Deletion and edit in the same second: preserve the local edit as
        // a copy before moving the original to the trash. With a sync
        // baseline, only a real local change is preserved.
        final baseline = baselines[tombstone.syncId];
        final baselineHash = baseline?.hash;
        final localChanged = baselineHash == null
            ? null
            : (baselineHash.startsWith('v2:')
                      ? local.hashNote(note)
                      : NoteSyncBaselines.hashNote(note.title, note.content)) !=
                  baselineHash;
        final preserveLocal =
            localChanged ??
            !note.updatedAt.isBefore(
              deletedAt.subtract(const Duration(seconds: 2)),
            );
        if (preserveLocal) {
          await _createConflictCopyFromLocal(
            note,
            local,
            suffix: ' (preservada antes da exclusão)',
            now: DateTime.now(),
          );
          result.conflicts++;
        }
        // Does not delete the content: moves it to the local trash. Thus a
        // deletion from another device does not destroy data that can still be
        // restored, and the tombstone prevents the note from resurrecting on its own.
        await _db.recordNoteVersion(localId);
        await (_db.update(_db.notes)..where((row) => row.id.equals(localId)))
            .write(const NotesCompanion(isTrashed: Value(true)));
        await _db.recordTombstone(
          'note',
          tombstone.syncId,
          deletedAt: tombstone.deletedAt,
        );
        local.tombstones['note:${tombstone.syncId}'] = tombstone.deletedAt;
        local.notes[localId] = Note(
          id: note.id,
          notebookId: note.notebookId,
          title: note.title,
          content: note.content,
          plainText: note.plainText,
          isPinned: note.isPinned,
          isTrashed: true,
          createdAt: note.createdAt,
          updatedAt: note.updatedAt,
          revision: note.revision,
        );
        result.notesDeleted++;
        return true;
      case 'notebook':
        final localId = local.notebookIdBySyncId[tombstone.syncId];
        if (localId == null) {
          await _db.recordTombstone(
            'notebook',
            tombstone.syncId,
            deletedAt: tombstone.deletedAt,
          );
          local.tombstones['notebook:${tombstone.syncId}'] =
              tombstone.deletedAt;
          return false;
        }
        final notebook = local.notebooks[localId];
        if (notebook != null &&
            notebook.updatedAt.isAfter(tombstone.deletedAt)) {
          return false;
        }
        await (_db.delete(
          _db.notebooks,
        )..where((row) => row.id.equals(localId))).go();
        await _db.deleteSyncMapping('notebook', localId);
        await _db.recordTombstone(
          'notebook',
          tombstone.syncId,
          deletedAt: tombstone.deletedAt,
        );
        local.tombstones['notebook:${tombstone.syncId}'] = tombstone.deletedAt;
        local.notebookIdBySyncId.remove(tombstone.syncId);
        local.notebookSyncIdByLocalId.remove(localId);
        local.notebooks.remove(localId);
        for (final entry in local.notes.entries) {
          if (entry.value.notebookId == localId) {
            local.notes[entry.key] = Note(
              id: entry.value.id,
              notebookId: null,
              title: entry.value.title,
              content: entry.value.content,
              plainText: entry.value.plainText,
              isPinned: entry.value.isPinned,
              isTrashed: entry.value.isTrashed,
              createdAt: entry.value.createdAt,
              updatedAt: entry.value.updatedAt,
              revision: entry.value.revision,
            );
          }
        }
        return true;
      case 'tag':
        final localId = local.tagIdBySyncId[tombstone.syncId];
        if (localId == null) {
          await _db.recordTombstone(
            'tag',
            tombstone.syncId,
            deletedAt: tombstone.deletedAt,
          );
          local.tombstones['tag:${tombstone.syncId}'] = tombstone.deletedAt;
          return false;
        }
        final localTag = local.tags[localId];
        if (localTag != null &&
            localTag.updatedAt.isAfter(tombstone.deletedAt)) {
          return false;
        }
        await (_db.delete(
          _db.tags,
        )..where((row) => row.id.equals(localId))).go();
        await _db.deleteSyncMapping('tag', localId);
        await _db.recordTombstone(
          'tag',
          tombstone.syncId,
          deletedAt: tombstone.deletedAt,
        );
        local.tombstones['tag:${tombstone.syncId}'] = tombstone.deletedAt;
        local.tagIdBySyncId.remove(tombstone.syncId);
        local.tagSyncIdByLocalId.remove(localId);
        for (final tags in local.tagIdsByNote.values) {
          tags.remove(localId);
        }
        return true;
      case 'template':
        final localId = local.templateIdBySyncId[tombstone.syncId];
        if (localId == null) {
          await _db.recordTombstone(
            'template',
            tombstone.syncId,
            deletedAt: tombstone.deletedAt,
          );
          local.tombstones['template:${tombstone.syncId}'] =
              tombstone.deletedAt;
          return false;
        }
        final localTemplate = local.templates[localId];
        if (localTemplate != null &&
            localTemplate.updatedAt.isAfter(tombstone.deletedAt)) {
          return false;
        }
        await (_db.delete(
          _db.noteTemplates,
        )..where((row) => row.id.equals(localId))).go();
        await _db.deleteSyncMapping('template', localId);
        await _db.recordTombstone(
          'template',
          tombstone.syncId,
          deletedAt: tombstone.deletedAt,
        );
        local.tombstones['template:${tombstone.syncId}'] = tombstone.deletedAt;
        local.templateIdBySyncId.remove(tombstone.syncId);
        local.templateSyncIdByLocalId.remove(localId);
        local.templates.remove(localId);
        result.templatesDeleted++;
        return true;
      case 'attachment':
        await (_db.delete(
          _db.attachments,
        )..where((row) => row.id.equals(tombstone.syncId))).go();
        await _db.recordTombstone(
          'attachment',
          tombstone.syncId,
          deletedAt: tombstone.deletedAt,
        );
        local.tombstones['attachment:${tombstone.syncId}'] =
            tombstone.deletedAt;
        for (final attachments in local.attachmentsByNote.values) {
          attachments.removeWhere((row) => row.id == tombstone.syncId);
        }
        return true;
      case 'reminder':
        final localId = local.reminderIdBySyncId[tombstone.syncId];
        if (localId != null) {
          final reminder = local.reminders[localId];
          if (reminder != null) {
            final updatedAt = reminder.updatedAt ?? reminder.createdAt;
            if (updatedAt.isAfter(
              tombstone.deletedAt.add(const Duration(seconds: 2)),
            )) {
              return false;
            }
          }
          await (_db.delete(
            _db.reminders,
          )..where((row) => row.id.equals(localId))).go();
          await _db.deleteSyncMapping('reminder', localId);
          local.reminders.remove(localId);
          local.reminderIdBySyncId.remove(tombstone.syncId);
          result.remindersDeleted++;
        }
        await _db.recordTombstone(
          'reminder',
          tombstone.syncId,
          deletedAt: tombstone.deletedAt,
        );
        local.tombstones['reminder:${tombstone.syncId}'] = tombstone.deletedAt;
        return true;
    }
    return false;
  }

  Future<int> _insertRemoteNote(
    RemoteNote remoteNote, {
    required int? notebookId,
    required Set<int> tagIds,
    required String syncId,
    required String titleSuffix,
    required DateTime updatedAt,
    required List<Map<String, dynamic>> attachments,
    required _LocalState local,
  }) async {
    final content = remoteNote.content;
    final title =
        '${remoteNote.title}${titleSuffix.trim().isEmpty ? '' : titleSuffix}';
    final noteId = await _db
        .into(_db.notes)
        .insert(
          NotesCompanion.insert(
            notebookId: Value(notebookId),
            title: Value(title),
            content: content,
            plainText: Value(
              remoteNote.plainText.isNotEmpty
                  ? remoteNote.plainText
                  : plainTextFromDeltaJson(content),
            ),
            isPinned: Value(remoteNote.isPinned),
            isTrashed: Value(remoteNote.isTrashed),
            createdAt: Value(remoteNote.createdAt),
            updatedAt: Value(updatedAt),
            revision: Value(remoteNote.revision),
          ),
        );
    await _writeMapping('note', noteId, syncId);
    await _replaceAttachments(noteId, attachments, local);
    await _db.setNoteTags(noteId, tagIds);
    await _queueInlineImages(noteId, content);
    return noteId;
  }

  /// Queues inline images of merged content for OCR/search instead of
  /// waiting for the next app-start backfill.
  Future<void> _queueInlineImages(int noteId, String content) async {
    final hashes = inlineImageHashes(content);
    await _db.deleteObsoleteNoteImageTexts(noteId, hashes);
    for (final hash in hashes) {
      await _db
          .into(_db.noteImageTexts)
          .insert(
            NoteImageTextsCompanion.insert(noteId: noteId, imageHash: hash),
            mode: InsertMode.insertOrIgnore,
          );
    }
  }

  Future<void> _applyRemoteNote(
    int localId,
    RemoteNote remoteNote, {
    required int? notebookId,
    required Set<int> tagIds,
    required List<Map<String, dynamic>> attachments,
    required _LocalState local,
  }) async {
    await (_db.update(_db.notes)..where((row) => row.id.equals(localId))).write(
      NotesCompanion(
        notebookId: Value(notebookId),
        title: Value(remoteNote.title),
        content: Value(remoteNote.content),
        plainText: Value(
          remoteNote.plainText.isNotEmpty
              ? remoteNote.plainText
              : plainTextFromDeltaJson(remoteNote.content),
        ),
        isPinned: Value(remoteNote.isPinned),
        isTrashed: Value(remoteNote.isTrashed),
        updatedAt: Value(remoteNote.updatedAt),
        revision: Value(remoteNote.revision),
      ),
    );
    await _replaceAttachments(localId, attachments, local);
    await _db.setNoteTags(localId, tagIds);
    await _queueInlineImages(localId, remoteNote.content);
  }

  /// Latest-wins scoped sync replaces the note's attachment set exactly:
  /// attachments missing from the winning remote note are removed (and
  /// tombstoned), while reused IDs with changed metadata are refreshed.
  Future<void> _prepareLatestWinsAttachments(
    int noteId,
    List<Map<String, dynamic>> remoteAttachments,
    DateTime when,
  ) async {
    final remoteById = <String, Map<String, dynamic>>{};
    for (final row in remoteAttachments) {
      final id = row['id'];
      if (id is String && id.isNotEmpty) {
        remoteById[id] = row;
      }
    }
    final existing = await _db.attachmentsMetadataForNote(noteId);
    for (final row in existing) {
      final remote = remoteById[row.id];
      var changed = remote == null;
      if (remote != null) {
        final sha = remote['sha256'] as String? ?? '';
        final name = safeAttachmentFileName(
          remote['name'] as String? ?? 'anexo',
        );
        final size = remote['size'] is int ? remote['size'] as int : 0;
        changed = sha != row.sha256 || name != row.name || size != row.size;
      }
      if (!changed) {
        continue;
      }
      await (_db.delete(
        _db.attachmentTexts,
      )..where((item) => item.attachmentId.equals(row.id))).go();
      await (_db.delete(
        _db.attachments,
      )..where((item) => item.id.equals(row.id))).go();
      if (remote == null) {
        await _db.recordTombstone('attachment', row.id, deletedAt: when);
      }
    }
  }

  Future<void> _replaceAttachments(
    int noteId,
    List<Map<String, dynamic>> attachments,
    _LocalState local,
  ) async {
    // Attachments are never removed just because a partial snapshot omits
    // them. An explicit attachment tombstone (recorded when the user deletes
    // an attachment) is the only thing that propagates a deletion.
    final existing = await _db.attachmentsMetadataForNote(noteId);
    final kept = <AttachmentMetadata>[];
    for (final row in existing) {
      if (local.tombstoneAt('attachment', row.id) != null) {
        await (_db.delete(
          _db.attachments,
        )..where((item) => item.id.equals(row.id))).go();
      } else {
        kept.add(row);
        // Backfill the pending extraction row: attachments merged by older
        // versions have none and stayed unsearchable until a restart.
        await _db
            .into(_db.attachmentTexts)
            .insert(
              AttachmentTextsCompanion.insert(
                attachmentId: row.id,
                noteId: noteId,
              ),
              mode: InsertMode.insertOrIgnore,
            );
      }
    }
    final known = {
      for (final row in kept) '${row.sha256}|${row.name}|${row.size}',
    };
    for (final row in attachments) {
      final bytes = snapshotBlobBytes(row['bytes']);
      final rowSha256 = row['sha256'] as String? ?? '';
      final expectedSha = row['sha256'] as String?;
      if (bytes == null) {
        if (rowSha256.isEmpty) {
          throw SnapshotMergeException(
            AppStrings.tr(
              'O backup remoto está corrompido: anexo {id} inválido.',
              args: {'id': '${row['id'] ?? row['name'] ?? '?'}'},
            ),
          );
        }
      } else {
        if (expectedSha != null &&
            expectedSha.isNotEmpty &&
            sha256.convert(bytes).toString() != expectedSha) {
          throw SnapshotMergeException(
            AppStrings.tr(
              'O backup remoto está corrompido: anexo {id} com hash divergente.',
              args: {'id': '${row['id'] ?? row['name'] ?? '?'}'},
            ),
          );
        }
        final expectedSize = row['size'];
        if (expectedSize is int && expectedSize != bytes.length) {
          throw SnapshotMergeException(
            AppStrings.tr(
              'O backup remoto está corrompido: anexo {id} com tamanho divergente.',
              args: {'id': '${row['id'] ?? row['name'] ?? '?'}'},
            ),
          );
        }
      }
      final remoteId = row['id'];
      if (remoteId is String &&
          remoteId.isNotEmpty &&
          local.tombstoneAt('attachment', remoteId) != null) {
        continue;
      }
      final name = safeAttachmentFileName(row['name'] as String? ?? 'anexo');
      final size = row['size'] as int? ?? bytes?.length ?? 0;
      final key = '$rowSha256|$name|$size';
      if (known.contains(key)) {
        continue;
      }
      var id = remoteId is String && remoteId.isNotEmpty
          ? remoteId
          : const Uuid().v4();
      final collision = await (_db.select(
        _db.attachments,
      )..where((item) => item.id.equals(id))).getSingleOrNull();
      if (collision != null) {
        if (collision.noteId == noteId) {
          if (bytes != null &&
              collision.sha256 == rowSha256 &&
              !collision.cached) {
            await _db.cacheAttachmentBytes(id, bytes);
          }
          known.add(key);
          continue;
        }
        id = const Uuid().v4();
      }
      final cached = bytes != null;
      await _db
          .into(_db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: id,
              noteId: noteId,
              name: name,
              mimeType:
                  row['mimeType'] as String? ?? 'application/octet-stream',
              size: size,
              sha256: rowSha256,
              bytes: bytes ?? Uint8List(0),
              cached: Value(cached),
              createdAt: Value(_date(row['createdAt'])),
            ),
          );
      if (!cached && rowSha256.isNotEmpty) {
        await _db.recordSyncedBlob(rowSha256, size);
      }
      await _db
          .into(_db.attachmentTexts)
          .insert(
            AttachmentTextsCompanion.insert(attachmentId: id, noteId: noteId),
            mode: InsertMode.insertOrIgnore,
          );
      known.add(key);
    }
  }

  /// Finds an unresolved conflict of [noteId] whose copy note still exists
  /// untouched, so a newer remote revision can replace that copy instead of
  /// piling up one copy per pending delta/snapshot.
  Future<({NoteConflict conflict, Note copy})?> _findReusableConflictCopy(
    int noteId,
  ) async {
    final conflicts = await _db.unresolvedNoteConflicts(noteId);
    for (final conflict in conflicts.reversed) {
      final otherId = conflict.otherNoteId;
      if (otherId == null || otherId == noteId) {
        continue;
      }
      final copy = await _db.getNote(otherId);
      if (copy == null || copy.isTrashed) {
        continue;
      }
      if (!copy.title.contains('(conflito ')) {
        continue;
      }
      if (copy.content != conflict.localContent &&
          copy.content != conflict.remoteContent) {
        continue;
      }
      return (conflict: conflict, copy: copy);
    }
    return null;
  }

  Future<bool> _preserveLocalConflictVersion(
    Note localNote, {
    required int noteId,
    required RemoteNote remoteNote,
    required String titleSuffix,
    required DateTime moment,
    required _LocalState local,
  }) async {
    final tagIds = local.tagIdsByNote[localNote.id] ?? const <int>{};
    final reusable = await _findReusableConflictCopy(noteId);
    if (reusable != null) {
      final attachments = await _localAttachmentRows(localNote.id);
      await _updateConflictCopy(
        reusable.copy.id,
        title: '${localNote.title}$titleSuffix',
        content: localNote.content,
        isPinned: localNote.isPinned,
        isTrashed: localNote.isTrashed,
        notebookId: localNote.notebookId,
        tagIds: tagIds,
        attachments: attachments,
        updatedAt: moment,
        local: local,
      );
      await _db.updateNoteConflict(
        id: reusable.conflict.id,
        otherNoteId: reusable.copy.id,
        localTitle: localNote.title,
        localContent: localNote.content,
        remoteTitle: remoteNote.title,
        remoteContent: remoteNote.content,
      );
      return false;
    }
    final copyId = await _createConflictCopyFromLocal(
      localNote,
      local,
      suffix: titleSuffix,
      now: moment,
    );
    await _db.recordNoteConflict(
      noteId: noteId,
      otherNoteId: copyId,
      localTitle: localNote.title,
      localContent: localNote.content,
      remoteTitle: remoteNote.title,
      remoteContent: remoteNote.content,
    );
    return true;
  }

  Future<bool> _preserveRemoteConflictVersion(
    RemoteNote remoteNote, {
    required int noteId,
    required Note localNote,
    required String titleSuffix,
    required DateTime moment,
    required int? notebookId,
    required Set<int> tagIds,
    required _LocalState local,
  }) async {
    final reusable = await _findReusableConflictCopy(noteId);
    if (reusable != null) {
      await _updateConflictCopy(
        reusable.copy.id,
        title: '${remoteNote.title}$titleSuffix',
        content: remoteNote.content,
        isPinned: remoteNote.isPinned,
        isTrashed: remoteNote.isTrashed,
        notebookId: notebookId,
        tagIds: tagIds,
        attachments: _freshAttachmentRows(remoteNote.attachments),
        updatedAt: moment,
        local: local,
      );
      await _db.updateNoteConflict(
        id: reusable.conflict.id,
        otherNoteId: reusable.copy.id,
        localTitle: localNote.title,
        localContent: localNote.content,
        remoteTitle: remoteNote.title,
        remoteContent: remoteNote.content,
      );
      return false;
    }
    final copyId = await _insertRemoteNote(
      remoteNote,
      notebookId: notebookId,
      tagIds: tagIds,
      syncId: const Uuid().v4(),
      titleSuffix: titleSuffix,
      updatedAt: moment,
      attachments: remoteNote.attachments,
      local: local,
    );
    await _db.recordNoteConflict(
      noteId: noteId,
      otherNoteId: copyId,
      localTitle: localNote.title,
      localContent: localNote.content,
      remoteTitle: remoteNote.title,
      remoteContent: remoteNote.content,
    );
    return true;
  }

  Future<void> _updateConflictCopy(
    int copyId, {
    required String title,
    required String content,
    required bool isPinned,
    required bool isTrashed,
    required int? notebookId,
    required Set<int> tagIds,
    required List<Map<String, dynamic>> attachments,
    required DateTime updatedAt,
    required _LocalState local,
  }) async {
    final existing = await _db.getNote(copyId);
    if (existing == null) {
      return;
    }
    await (_db.update(_db.notes)..where((row) => row.id.equals(copyId))).write(
      NotesCompanion(
        notebookId: Value(notebookId),
        title: Value(title),
        content: Value(content),
        plainText: Value(plainTextFromDeltaJson(content)),
        isPinned: Value(isPinned),
        isTrashed: Value(isTrashed),
        updatedAt: Value(updatedAt),
        revision: Value(existing.revision + 1),
      ),
    );
    final previousAttachments = await (_db.select(
      _db.attachments,
    )..where((row) => row.noteId.equals(copyId))).get();
    for (final attachment in previousAttachments) {
      await _db.recordTombstone(
        'attachment',
        attachment.id,
        deletedAt: updatedAt,
      );
      await (_db.delete(
        _db.attachments,
      )..where((row) => row.id.equals(attachment.id))).go();
    }
    await (_db.delete(
      _db.attachmentTexts,
    )..where((row) => row.noteId.equals(copyId))).go();
    await _replaceAttachments(copyId, attachments, local);
    await _db.setNoteTags(copyId, tagIds);
    await _queueInlineImages(copyId, content);
  }

  Future<List<Map<String, dynamic>>> _localAttachmentRows(int noteId) async {
    final rows = await _db.attachmentsForNotes([noteId]);
    return [
      for (final row in rows)
        <String, dynamic>{
          'id': const Uuid().v4(),
          'name': row.name,
          'mimeType': row.mimeType,
          'size': row.size,
          'sha256': row.sha256,
          if (row.cached) 'bytes': row.bytes,
          'createdAt': row.createdAt.toUtc().toIso8601String(),
        },
    ];
  }

  /// Conflict copies own independent attachment IDs so replacing their
  /// contents never collides with the original note's attachments or with
  /// tombstones recorded for the copy's previous attachments.
  static List<Map<String, dynamic>> _freshAttachmentRows(
    List<Map<String, dynamic>> attachments,
  ) {
    return [
      for (final row in attachments)
        <String, dynamic>{...row, 'id': const Uuid().v4()},
    ];
  }

  Future<int> _createConflictCopyFromLocal(
    Note localNote,
    _LocalState local, {
    required String suffix,
    required DateTime now,
  }) async {
    final newId = await _db
        .into(_db.notes)
        .insert(
          NotesCompanion.insert(
            notebookId: Value(localNote.notebookId),
            title: Value('${localNote.title}$suffix'),
            content: localNote.content,
            plainText: Value(localNote.plainText),
            isPinned: Value(localNote.isPinned),
            isTrashed: Value(localNote.isTrashed),
            createdAt: Value(localNote.createdAt),
            updatedAt: Value(now),
            revision: Value(localNote.revision),
          ),
        );
    await _writeMapping('note', newId, const Uuid().v4());

    final localAttachments = await (_db.select(
      _db.attachments,
    )..where((row) => row.noteId.equals(localNote.id))).get();
    for (final attachment in localAttachments) {
      final copyId = const Uuid().v4();
      await _db
          .into(_db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: copyId,
              noteId: newId,
              name: attachment.name,
              mimeType: attachment.mimeType,
              size: attachment.size,
              sha256: attachment.sha256,
              bytes: attachment.bytes,
              cached: Value(attachment.cached),
              createdAt: Value(attachment.createdAt),
            ),
          );
      await _db
          .into(_db.attachmentTexts)
          .insert(
            AttachmentTextsCompanion.insert(
              attachmentId: copyId,
              noteId: newId,
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
    await _queueInlineImages(newId, localNote.content);

    final tagIds = (await _db.watchNoteTags(localNote.id).first)
        .map((tag) => tag.id)
        .toSet();
    if (tagIds.isNotEmpty) {
      await _db.setNoteTags(newId, tagIds);
    }
    return newId;
  }

  Future<void> _writeMapping(String entity, int localId, String syncId) {
    return _db
        .into(_db.syncIds)
        .insertOnConflictUpdate(
          SyncIdsCompanion.insert(
            entity: entity,
            localId: localId,
            syncId: syncId,
          ),
        );
  }

  static String _conflictSuffix(DateTime date) {
    return DateFormat('dd/MM HH:mm').format(date);
  }

  static DateTime _date(Object? value) {
    if (value is String) {
      return DateTime.tryParse(value)?.toLocal() ?? DateTime.now();
    }
    return DateTime.now();
  }
}

class _LocalState {
  _LocalState({
    required this.notebooks,
    required this.notes,
    required this.tags,
    required this.reminders,
    required this.templates,
    required this.notebookIdBySyncId,
    required this.noteIdBySyncId,
    required this.tagIdBySyncId,
    required this.reminderIdBySyncId,
    required this.templateIdBySyncId,
    required this.notebookSyncIdByLocalId,
    required this.tagSyncIdByLocalId,
    required this.templateSyncIdByLocalId,
    required this.tagIdsByNote,
    required this.attachmentsByNote,
    required this.tombstones,
    required this.aliases,
  });

  final Map<int, Notebook> notebooks;
  final Map<int, Note> notes;
  final Map<int, Tag> tags;
  final Map<int, Reminder> reminders;
  final Map<int, NoteTemplate> templates;
  final Map<String, int> notebookIdBySyncId;
  final Map<String, int> noteIdBySyncId;
  final Map<String, int> tagIdBySyncId;
  final Map<String, int> reminderIdBySyncId;
  final Map<String, int> templateIdBySyncId;
  final Map<int, String> notebookSyncIdByLocalId;
  final Map<int, String> tagSyncIdByLocalId;
  final Map<int, String> templateSyncIdByLocalId;
  final Map<int, Set<int>> tagIdsByNote;
  final Map<int, List<AttachmentMetadata>> attachmentsByNote;
  final Map<String, DateTime> tombstones;

  /// Retired sync ID -> canonical sync ID, keyed by `entity:retiredSyncId`.
  final Map<String, String> aliases;

  /// Follows the alias chain for [syncId]; returns the canonical ID, or null
  /// when [syncId] is not a retired alias.
  String? resolveSyncIdAlias(String entity, String syncId) {
    var current = syncId;
    final seen = <String>{};
    while (seen.add(current)) {
      final next = aliases['$entity:$current'];
      if (next == null) {
        return current == syncId ? null : current;
      }
      current = next;
    }
    return null;
  }

  /// Makes every retired alias resolve in the syncId -> localId maps without
  /// overwriting direct mappings.
  void applySyncIdAliases() {
    for (final entry in aliases.entries) {
      final separator = entry.key.indexOf(':');
      if (separator <= 0) {
        continue;
      }
      final entity = entry.key.substring(0, separator);
      final retired = entry.key.substring(separator + 1);
      final canonical = resolveSyncIdAlias(entity, retired);
      if (canonical == null) {
        continue;
      }
      final localId = switch (entity) {
        'tag' => tagIdBySyncId[canonical],
        'template' => templateIdBySyncId[canonical],
        'notebook' => notebookIdBySyncId[canonical],
        'note' => noteIdBySyncId[canonical],
        'reminder' => reminderIdBySyncId[canonical],
        _ => null,
      };
      if (localId == null) {
        continue;
      }
      switch (entity) {
        case 'tag':
          tagIdBySyncId.putIfAbsent(retired, () => localId);
        case 'template':
          templateIdBySyncId.putIfAbsent(retired, () => localId);
        case 'notebook':
          notebookIdBySyncId.putIfAbsent(retired, () => localId);
        case 'note':
          noteIdBySyncId.putIfAbsent(retired, () => localId);
        case 'reminder':
          reminderIdBySyncId.putIfAbsent(retired, () => localId);
      }
    }
  }

  static Future<_LocalState> load(
    AppDatabase db, {
    Set<String> neededNoteSyncIds = const <String>{},
  }) async {
    final notebooks = {for (final row in await db.allNotebooks()) row.id: row};
    final mappings = await db.allSyncIds();
    final aliasRows = await db.allSyncIdAliases();
    final noteMappingCount = mappings
        .where((row) => row.entity == 'note')
        .length;
    final Map<int, Note> notes;
    if (neededNoteSyncIds.isEmpty ||
        neededNoteSyncIds.length * 2 >= noteMappingCount) {
      notes = {for (final row in await db.allNotes()) row.id: row};
    } else {
      // Delta merge: load note content only for notes present in the remote
      // document. Other notes keep metadata/preview for bookmark/notebook
      // updates, avoiding loading every full body on each sync.
      final neededLocalNoteIds = <int>{
        for (final row in mappings)
          if (row.entity == 'note' && neededNoteSyncIds.contains(row.syncId))
            row.localId,
      };
      for (final alias in aliasRows) {
        if (alias.entity != 'note') {
          continue;
        }
        if (neededNoteSyncIds.contains(alias.retiredSyncId) ||
            neededNoteSyncIds.contains(alias.canonicalSyncId)) {
          final canonicalId = mappings
              .where(
                (row) =>
                    row.entity == 'note' && row.syncId == alias.canonicalSyncId,
              )
              .map((row) => row.localId)
              .firstOrNull;
          if (canonicalId != null) {
            neededLocalNoteIds.add(canonicalId);
          }
        }
      }
      notes = {for (final row in await db.allNoteMetadata()) row.id: row};
      if (neededLocalNoteIds.isNotEmpty) {
        for (final row in await db.notesByIds(neededLocalNoteIds)) {
          notes[row.id] = row;
        }
      }
    }
    final tags = {for (final row in await db.allTags()) row.id: row};
    final reminders = {for (final row in await db.allReminders()) row.id: row};
    final templates = {for (final row in await db.allTemplates()) row.id: row};
    final tagIdsByNote = <int, Set<int>>{};
    for (final row in await db.allNoteTags()) {
      tagIdsByNote.putIfAbsent(row.noteId, () => {}).add(row.tagId);
    }
    final attachmentsByNote = <int, List<AttachmentMetadata>>{};
    for (final row in await db.allAttachmentMetadata()) {
      attachmentsByNote.putIfAbsent(row.noteId, () => []).add(row);
    }
    final tombstones = <String, DateTime>{};
    for (final row in await db.allTombstones()) {
      final key = '${row.entity}:${row.syncId}';
      final current = tombstones[key];
      if (current == null || row.deletedAt.isAfter(current)) {
        tombstones[key] = row.deletedAt;
      }
    }

    final notebookIdBySyncId = <String, int>{};
    final noteIdBySyncId = <String, int>{};
    final tagIdBySyncId = <String, int>{};
    final reminderIdBySyncId = <String, int>{};
    final templateIdBySyncId = <String, int>{};
    final notebookSyncIdByLocalId = <int, String>{};
    final tagSyncIdByLocalId = <int, String>{};
    final templateSyncIdByLocalId = <int, String>{};
    for (final row in mappings) {
      switch (row.entity) {
        case 'notebook':
          if (notebooks.containsKey(row.localId)) {
            notebookIdBySyncId[row.syncId] = row.localId;
            notebookSyncIdByLocalId[row.localId] = row.syncId;
          }
        case 'note':
          if (notes.containsKey(row.localId)) {
            noteIdBySyncId[row.syncId] = row.localId;
          }
        case 'tag':
          if (tags.containsKey(row.localId)) {
            tagIdBySyncId[row.syncId] = row.localId;
            tagSyncIdByLocalId[row.localId] = row.syncId;
          }
        case 'reminder':
          if (reminders.containsKey(row.localId)) {
            reminderIdBySyncId[row.syncId] = row.localId;
          }
        case 'template':
          if (templates.containsKey(row.localId)) {
            templateIdBySyncId[row.syncId] = row.localId;
            templateSyncIdByLocalId[row.localId] = row.syncId;
          }
      }
    }

    final aliases = <String, String>{};
    for (final row in aliasRows) {
      aliases.putIfAbsent(
        '${row.entity}:${row.retiredSyncId}',
        () => row.canonicalSyncId,
      );
    }

    final state = _LocalState(
      notebooks: notebooks,
      notes: notes,
      tags: tags,
      reminders: reminders,
      templates: templates,
      notebookIdBySyncId: notebookIdBySyncId,
      noteIdBySyncId: noteIdBySyncId,
      tagIdBySyncId: tagIdBySyncId,
      reminderIdBySyncId: reminderIdBySyncId,
      templateIdBySyncId: templateIdBySyncId,
      notebookSyncIdByLocalId: notebookSyncIdByLocalId,
      tagSyncIdByLocalId: tagSyncIdByLocalId,
      templateSyncIdByLocalId: templateSyncIdByLocalId,
      tagIdsByNote: tagIdsByNote,
      attachmentsByNote: attachmentsByNote,
      tombstones: tombstones,
      aliases: aliases,
    );
    state.applySyncIdAliases();
    return state;
  }

  DateTime? tombstoneAt(String entity, String syncId) {
    return tombstones['$entity:$syncId'];
  }

  String hashNote(Note note) {
    return NoteSyncBaselines.hashNoteState(
      title: note.title,
      content: dehydrateInlineImages(note.content),
      notebookSyncId: note.notebookId == null
          ? null
          : notebookSyncIdByLocalId[note.notebookId!],
      isPinned: note.isPinned,
      isTrashed: note.isTrashed,
      tagSyncIds: (tagIdsByNote[note.id] ?? const <int>{})
          .map((id) => tagSyncIdByLocalId[id])
          .whereType<String>(),
      attachmentSignatures:
          (attachmentsByNote[note.id] ?? const <AttachmentMetadata>[]).map(
            (attachment) => NoteSyncBaselines.attachmentSignature(
              id: attachment.id,
              sha256: attachment.sha256,
              name: attachment.name,
              size: attachment.size,
            ),
          ),
    );
  }
}

/// A remote snapshot/delta resolved into typed rows, ready to merge.
/// Produced either from a decoded [SnapshotDocument] ([parse]) or directly
/// from a plaintext stream ([fromPlaintextStream]) without materializing
/// the document tree.
class ParsedSnapshotData {
  ParsedSnapshotData({
    required this.notebooks,
    required this.tags,
    required this.notes,
    required this.tombstones,
    required this.reminders,
    required this.templateRows,
    required this.mediaRows,
    required this.attachmentTextRows,
    required this.noteImageTextRows,
    required this.syncIdAliases,
    required this.mediaBytesByHash,
    required this.mediaMimeByHash,
    required this.schemaVersion,
    required this.deviceId,
    required this.createdAt,
    required this.coversDeltaIds,
    required this.legacyDocumentKind,
    required this.externalBlobs,
    required this.documentKind,
    required this.hasSyncIds,
    this.habits = const [],
    this.habitEntries = const [],
  });

  final List<RemoteNotebook> notebooks;
  final List<RemoteTag> tags;
  final List<RemoteNote> notes;
  final List<RemoteTombstone> tombstones;
  final List<RemoteReminder> reminders;
  final List<RemoteHabit> habits;
  final List<RemoteHabitEntry> habitEntries;
  final List<Map<String, dynamic>> templateRows;
  final List<Map<String, dynamic>> mediaRows;
  final List<Map<String, dynamic>> attachmentTextRows;
  final List<Map<String, dynamic>> noteImageTextRows;
  final List<Map<String, dynamic>> syncIdAliases;
  final Map<String, Uint8List> mediaBytesByHash;
  final Map<String, String> mediaMimeByHash;
  final int schemaVersion;
  final String deviceId;
  final DateTime createdAt;
  final List<String> coversDeltaIds;
  final bool legacyDocumentKind;
  final bool externalBlobs;
  final SnapshotDocumentKind documentKind;
  final bool hasSyncIds;

  /// Hydrates `fnmedia:` references using only the media the content
  /// actually references (no whole-vault data-URI materialization).
  String hydrateContent(String content) {
    final hashes = mediaReferenceHashesInContent(content);
    if (hashes.isEmpty) {
      return content;
    }
    final uris = <String, String>{};
    for (final hash in hashes) {
      final bytes = mediaBytesByHash[hash];
      final mime = mediaMimeByHash[hash];
      if (bytes != null && mime != null) {
        uris[hash] = buildImageDataUri(mime, bytes);
      }
    }
    return hydrateMediaReferences(content, uris);
  }

  DateTime? tombstoneAt(String entity, String syncId) {
    for (final row in tombstones) {
      if (row.entity == entity && row.syncId == syncId) {
        return row.deletedAt;
      }
    }
    return null;
  }

  static ParsedSnapshotData parse(SnapshotDocument remote) {
    return resolve(
      notebooksRows: remote.notebooks,
      notesRows: remote.notes,
      tagsRows: remote.tags,
      noteTagsRows: remote.noteTags,
      attachmentsRows: remote.attachments,
      syncIdsRows: remote.syncIds,
      tombstonesRows: remote.tombstones,
      templatesRows: remote.templates,
      remindersRows: remote.reminders,
      habitsRows: remote.habits,
      habitEntriesRows: remote.habitEntries,
      mediaRows: remote.media,
      attachmentTextRows: remote.attachmentTexts,
      noteImageTextRows: remote.noteImageTexts,
      syncIdAliasesRows: remote.syncIdAliases,
      schemaVersion: remote.schemaVersion,
      deviceId: remote.deviceId,
      createdAt: remote.createdAt,
      coversDeltaIds: remote.coversDeltaIds,
      legacyDocumentKind: remote.legacyDocumentKind,
      externalBlobs: remote.externalBlobs,
      documentKind: remote.documentKind,
    );
  }

  /// Resolves raw document rows into typed merge data. Shared by the
  /// in-memory [parse] path and the streaming [fromPlaintextStream] path so
  /// both produce identical results.
  static ParsedSnapshotData resolve({
    required List<Map<String, dynamic>> notebooksRows,
    required List<Map<String, dynamic>> notesRows,
    required List<Map<String, dynamic>> tagsRows,
    required List<Map<String, dynamic>> noteTagsRows,
    required List<Map<String, dynamic>> attachmentsRows,
    required List<Map<String, dynamic>> syncIdsRows,
    required List<Map<String, dynamic>> tombstonesRows,
    required List<Map<String, dynamic>> templatesRows,
    required List<Map<String, dynamic>> remindersRows,
    List<Map<String, dynamic>> habitsRows = const [],
    List<Map<String, dynamic>> habitEntriesRows = const [],
    required List<Map<String, dynamic>> mediaRows,
    List<Map<String, dynamic>> attachmentTextRows = const [],
    List<Map<String, dynamic>> noteImageTextRows = const [],
    required List<Map<String, dynamic>> syncIdAliasesRows,
    required int schemaVersion,
    required String deviceId,
    required DateTime createdAt,
    required List<String> coversDeltaIds,
    required bool legacyDocumentKind,
    bool externalBlobs = false,
    required SnapshotDocumentKind documentKind,
  }) {
    final mediaBytesByHash = <String, Uint8List>{};
    final mediaMimeByHash = <String, String>{};
    for (final row in mediaRows) {
      final hash = row['sha256'] as String?;
      final mime = row['mimeType'] as String?;
      final bytes = snapshotBlobBytes(row['bytes']);
      if (hash != null && mime != null && bytes != null) {
        mediaBytesByHash[hash] = bytes;
        mediaMimeByHash[hash] = mime;
      }
    }
    String hydrate(String content) {
      final hashes = mediaReferenceHashesInContent(content);
      if (hashes.isEmpty) {
        return content;
      }
      final uris = <String, String>{};
      for (final hash in hashes) {
        final bytes = mediaBytesByHash[hash];
        final mime = mediaMimeByHash[hash];
        if (bytes != null && mime != null) {
          uris[hash] = buildImageDataUri(mime, bytes);
        }
      }
      return hydrateMediaReferences(content, uris);
    }

    final mappings = <String, Map<int, String>>{};
    for (final row in syncIdsRows) {
      final entity = row['entity'] as String?;
      final localId = row['localId'] as int?;
      final syncId = row['syncId'] as String?;
      if (entity == null || localId == null || syncId == null) {
        continue;
      }
      mappings.putIfAbsent(entity, () => {})[localId] = syncId;
    }

    final notebooks = <RemoteNotebook>[];
    for (final row in notebooksRows) {
      final localId = row['id'] as int?;
      final syncId = localId == null ? null : mappings['notebook']?[localId];
      if (syncId == null) {
        continue;
      }
      notebooks.add(
        RemoteNotebook(
          syncId: syncId,
          name: row['name'] as String? ?? 'Caderno',
          color: row['color'] as String?,
          sortOrder: row['sortOrder'] as int? ?? 0,
          createdAt: SnapshotMergeService._date(row['createdAt']),
          updatedAt: SnapshotMergeService._date(row['updatedAt']),
        ),
      );
    }

    final tags = <RemoteTag>[];
    for (final row in tagsRows) {
      final localId = row['id'] as int?;
      final syncId = localId == null ? null : mappings['tag']?[localId];
      if (syncId == null) {
        continue;
      }
      tags.add(
        RemoteTag(
          syncId: syncId,
          name: row['name'] as String? ?? 'tag',
          color: row['color'] as String?,
          updatedAt: row['updatedAt'] is String
              ? SnapshotMergeService._date(row['updatedAt'])
              : DateTime.fromMillisecondsSinceEpoch(0),
        ),
      );
    }

    final tagSyncIdByLocalId = {
      for (final row in tagsRows)
        if (row['id'] is int && mappings['tag']?[row['id'] as int] != null)
          row['id'] as int: mappings['tag']![row['id'] as int]!,
    };
    final noteTags = <int, List<String>>{};
    for (final row in noteTagsRows) {
      final noteId = row['noteId'] as int?;
      final tagId = row['tagId'] as int?;
      if (noteId == null || tagId == null) {
        continue;
      }
      final syncId = tagSyncIdByLocalId[tagId];
      if (syncId == null) {
        continue;
      }
      noteTags.putIfAbsent(noteId, () => []).add(syncId);
    }

    final attachments = <int, List<Map<String, dynamic>>>{};
    for (final row in attachmentsRows) {
      final noteId = row['noteId'] as int?;
      if (noteId == null) {
        continue;
      }
      attachments.putIfAbsent(noteId, () => []).add(row);
    }

    final notes = <RemoteNote>[];
    for (final row in notesRows) {
      final localId = row['id'] as int?;
      final syncId = localId == null ? null : mappings['note']?[localId];
      if (syncId == null) {
        continue;
      }
      String? notebookSyncId;
      final notebookLocalId = row['notebookId'];
      if (notebookLocalId is int) {
        notebookSyncId = mappings['notebook']?[notebookLocalId];
      }
      notes.add(
        RemoteNote(
          syncId: syncId,
          title: row['title'] as String? ?? '',
          content: sanitizeDeltaLinks(
            hydrate(row['content'] as String? ?? emptyDeltaJson),
          ),
          plainText: row['plainText'] as String? ?? '',
          isPinned: row['isPinned'] as bool? ?? false,
          isTrashed: row['isTrashed'] as bool? ?? false,
          createdAt: SnapshotMergeService._date(row['createdAt']),
          updatedAt: SnapshotMergeService._date(row['updatedAt']),
          revision: row['revision'] as int? ?? 1,
          notebookSyncId: notebookSyncId,
          tagSyncIds: noteTags[localId] ?? const [],
          attachments: attachments[localId] ?? const [],
        ),
      );
    }

    final reminders = <RemoteReminder>[];
    for (final row in remindersRows) {
      final localId = row['id'] as int?;
      final syncId = localId == null ? null : mappings['reminder']?[localId];
      if (syncId == null) {
        continue;
      }
      final noteLocalId = row['noteId'] as int?;
      final noteSyncId = noteLocalId == null
          ? null
          : mappings['note']?[noteLocalId];
      final remindAt = SnapshotMergeService._date(row['remindAt']);
      final createdAtValue = SnapshotMergeService._date(row['createdAt']);
      reminders.add(
        RemoteReminder(
          syncId: syncId,
          noteSyncId: noteSyncId,
          remindAt: remindAt,
          message: row['message'] as String? ?? '',
          done: row['done'] as bool? ?? false,
          recurrence: row['recurrence'] as String? ?? 'none',
          createdAt: createdAtValue,
          updatedAt: row['updatedAt'] is String
              ? SnapshotMergeService._date(row['updatedAt'])
              : createdAtValue,
        ),
      );
    }

    final habits = <RemoteHabit>[];
    for (final row in habitsRows) {
      final id = row['id'] as String?;
      if (id == null || id.isEmpty) {
        continue;
      }
      final createdAt = SnapshotMergeService._date(row['createdAt']);
      habits.add(
        RemoteHabit(
          id: id,
          title: row['title'] as String? ?? '',
          kind: row['kind'] as String? ?? 'build',
          anchor: row['anchor'] as String? ?? '',
          minimumAction: row['minimumAction'] as String? ?? '',
          motivation: row['motivation'] as String? ?? '',
          ifThenPlan: row['ifThenPlan'] as String? ?? '',
          reminderMinutes: row['reminderMinutes'] as int?,
          weekdays: row['weekdays'] as int? ?? 127,
          weeklyTarget: normalizeHabitWeeklyTarget(row['weeklyTarget'] as int?),
          sortOrder: row['sortOrder'] as int? ?? 0,
          createdAt: createdAt,
          updatedAt: row['updatedAt'] is String
              ? SnapshotMergeService._date(row['updatedAt'])
              : createdAt,
          archivedAt: row['archivedAt'] is String
              ? SnapshotMergeService._date(row['archivedAt'])
              : null,
        ),
      );
    }

    final habitEntries = <RemoteHabitEntry>[];
    for (final row in habitEntriesRows) {
      final habitId = row['habitId'] as String?;
      final day = row['day'] as String?;
      if (habitId == null || day == null || day.isEmpty) {
        continue;
      }
      habitEntries.add(
        RemoteHabitEntry(
          habitId: habitId,
          day: day,
          done: row['done'] as bool? ?? false,
          updatedAt: SnapshotMergeService._date(row['updatedAt']),
        ),
      );
    }

    final tombstones = <RemoteTombstone>[];
    for (final row in tombstonesRows) {
      final entity = row['entity'] as String?;
      final syncId = row['syncId'] as String?;
      if (entity == null || syncId == null) {
        continue;
      }
      tombstones.add(
        RemoteTombstone(
          entity: entity,
          syncId: syncId,
          deletedAt: SnapshotMergeService._date(row['deletedAt']),
        ),
      );
    }

    return ParsedSnapshotData(
      notebooks: notebooks,
      tags: tags,
      notes: notes,
      tombstones: tombstones,
      reminders: reminders,
      habits: habits,
      habitEntries: habitEntries,
      templateRows: templatesRows,
      mediaRows: mediaRows,
      attachmentTextRows: attachmentTextRows,
      noteImageTextRows: noteImageTextRows,
      syncIdAliases: syncIdAliasesRows,
      mediaBytesByHash: mediaBytesByHash,
      mediaMimeByHash: mediaMimeByHash,
      schemaVersion: schemaVersion,
      deviceId: deviceId,
      createdAt: createdAt,
      coversDeltaIds: coversDeltaIds,
      legacyDocumentKind: legacyDocumentKind,
      externalBlobs: externalBlobs,
      documentKind: documentKind,
      hasSyncIds: syncIdsRows.isNotEmpty,
    );
  }

  /// Parses a snapshot/delta plaintext stream element by element into
  /// merge-ready data, without materializing the decoded document tree.
  /// Attachment/media blobs are decoded from Base64 as their rows arrive
  /// so the encoded strings can be released immediately.
  static Future<ParsedSnapshotData> fromPlaintextStream(
    Stream<List<int>> plaintext,
  ) async {
    final notebooksRows = <Map<String, dynamic>>[];
    final notesRows = <Map<String, dynamic>>[];
    final tagsRows = <Map<String, dynamic>>[];
    final noteTagsRows = <Map<String, dynamic>>[];
    final attachmentsRows = <Map<String, dynamic>>[];
    final syncIdsRows = <Map<String, dynamic>>[];
    final tombstonesRows = <Map<String, dynamic>>[];
    final templatesRows = <Map<String, dynamic>>[];
    final remindersRows = <Map<String, dynamic>>[];
    final habitsRows = <Map<String, dynamic>>[];
    final habitEntriesRows = <Map<String, dynamic>>[];
    final mediaRows = <Map<String, dynamic>>[];
    final attachmentTextRows = <Map<String, dynamic>>[];
    final noteImageTextRows = <Map<String, dynamic>>[];
    final syncIdAliasesRows = <Map<String, dynamic>>[];
    final unknownRows = <Map<String, dynamic>>[];

    List<Map<String, dynamic>> bufferFor(String key) => switch (key) {
      'notebooks' => notebooksRows,
      'notes' => notesRows,
      'tags' => tagsRows,
      'noteTags' => noteTagsRows,
      'attachments' => attachmentsRows,
      'syncIds' => syncIdsRows,
      'tombstones' => tombstonesRows,
      'templates' => templatesRows,
      'reminders' => remindersRows,
      'habits' => habitsRows,
      'habitEntries' => habitEntriesRows,
      'media' => mediaRows,
      'attachmentTexts' => attachmentTextRows,
      'noteImageTexts' => noteImageTextRows,
      'syncIdAliases' => syncIdAliasesRows,
      _ => unknownRows,
    };

    var schemaVersion = 1;
    DateTime? createdAt;
    var deviceId = '';
    var documentKind = SnapshotDocumentKind.snapshot;
    var legacyDocumentKind = true;
    var externalBlobs = false;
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
            continue;
          }
          if (value is! Map) {
            continue;
          }
          final row = value.cast<String, dynamic>();
          if (key == 'attachments' || key == 'media') {
            final decoded = snapshotBlobBytes(row['bytes']);
            if (decoded != null) {
              row['bytes'] = decoded;
            }
          }
          bufferFor(key).add(row);
        case SnapshotJsonArrayStart():
        case SnapshotJsonArrayEnd():
          break;
      }
    }

    return resolve(
      notebooksRows: notebooksRows,
      notesRows: notesRows,
      tagsRows: tagsRows,
      noteTagsRows: noteTagsRows,
      attachmentsRows: attachmentsRows,
      syncIdsRows: syncIdsRows,
      tombstonesRows: tombstonesRows,
      templatesRows: templatesRows,
      remindersRows: remindersRows,
      habitsRows: habitsRows,
      habitEntriesRows: habitEntriesRows,
      mediaRows: mediaRows,
      attachmentTextRows: attachmentTextRows,
      noteImageTextRows: noteImageTextRows,
      syncIdAliasesRows: syncIdAliasesRows,
      schemaVersion: schemaVersion,
      deviceId: deviceId,
      createdAt: createdAt ?? DateTime.now(),
      coversDeltaIds: covers,
      legacyDocumentKind: legacyDocumentKind,
      externalBlobs: externalBlobs,
      documentKind: documentKind,
    );
  }
}

class RemoteNotebook {
  const RemoteNotebook({
    required this.syncId,
    required this.name,
    required this.color,
    required this.sortOrder,
    required this.createdAt,
    required this.updatedAt,
  });

  final String syncId;
  final String name;
  final String? color;
  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;
}

class RemoteTag {
  const RemoteTag({
    required this.syncId,
    required this.name,
    required this.color,
    required this.updatedAt,
  });

  final String syncId;
  final String name;
  final String? color;
  final DateTime updatedAt;
}

class RemoteNote {
  const RemoteNote({
    required this.syncId,
    required this.title,
    required this.content,
    required this.plainText,
    required this.isPinned,
    required this.isTrashed,
    required this.createdAt,
    required this.updatedAt,
    required this.revision,
    required this.notebookSyncId,
    required this.tagSyncIds,
    required this.attachments,
  });

  final String syncId;
  final String title;
  final String content;
  final String plainText;
  final bool isPinned;
  final bool isTrashed;
  final DateTime createdAt;
  final DateTime updatedAt;
  final int revision;
  final String? notebookSyncId;
  final List<String> tagSyncIds;
  final List<Map<String, dynamic>> attachments;
}

class RemoteTombstone {
  const RemoteTombstone({
    required this.entity,
    required this.syncId,
    required this.deletedAt,
  });

  final String entity;
  final String syncId;
  final DateTime deletedAt;
}

class RemoteReminder {
  const RemoteReminder({
    required this.syncId,
    required this.noteSyncId,
    required this.remindAt,
    required this.message,
    required this.done,
    required this.recurrence,
    required this.createdAt,
    required this.updatedAt,
  });

  final String syncId;
  final String? noteSyncId;
  final DateTime remindAt;
  final String message;
  final bool done;
  final String recurrence;
  final DateTime createdAt;
  final DateTime updatedAt;
}

class RemoteHabit {
  const RemoteHabit({
    required this.id,
    required this.title,
    required this.kind,
    required this.anchor,
    required this.minimumAction,
    required this.motivation,
    required this.ifThenPlan,
    required this.reminderMinutes,
    required this.weekdays,
    required this.weeklyTarget,
    required this.sortOrder,
    required this.createdAt,
    required this.updatedAt,
    required this.archivedAt,
  });

  final String id;
  final String title;
  final String kind;
  final String anchor;
  final String minimumAction;
  final String motivation;
  final String ifThenPlan;
  final int? reminderMinutes;
  final int weekdays;
  final int? weeklyTarget;
  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? archivedAt;
}

class RemoteHabitEntry {
  const RemoteHabitEntry({
    required this.habitId,
    required this.day,
    required this.done,
    required this.updatedAt,
  });

  final String habitId;
  final String day;
  final bool done;
  final DateTime updatedAt;
}
