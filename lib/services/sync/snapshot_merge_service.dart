import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../core/delta_utils.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../backup/snapshot_document.dart';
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
  int notebooksAdded = 0;
  int notebooksUpdated = 0;
  int tagsAdded = 0;
  int remindersAdded = 0;
  int remindersUpdated = 0;
  int remindersDeleted = 0;

  int get totalChanges =>
      notesAdded +
      notesUpdated +
      notesDeleted +
      conflicts +
      notebooksAdded +
      notebooksUpdated +
      tagsAdded +
      remindersAdded +
      remindersUpdated +
      remindersDeleted;

  bool get changedSomething => totalChanges > 0;

  void add(SnapshotMergeResult other) {
    notesAdded += other.notesAdded;
    notesUpdated += other.notesUpdated;
    notesDeleted += other.notesDeleted;
    conflicts += other.conflicts;
    notebooksAdded += other.notebooksAdded;
    notebooksUpdated += other.notebooksUpdated;
    tagsAdded += other.tagsAdded;
    remindersAdded += other.remindersAdded;
    remindersUpdated += other.remindersUpdated;
    remindersDeleted += other.remindersDeleted;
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

    final result = SnapshotMergeResult();
    final moment = now ?? DateTime.now();
    final lastSyncAt = DateTime.tryParse(
      await _db.getSetting('lastSyncAt') ?? '',
    );
    final remoteData = _RemoteSnapshotData.parse(remote);

    await _db.transaction(() async {
      await _db.ensureAllSyncIds();
      final local = await _LocalState.load(_db);
      final baselines = await NoteSyncBaselines(_db).loadBaselines();

      // 1. Apply remote tombstones that still beat the local state.
      for (final tombstone in remoteData.tombstones) {
        final applied = await _applyRemoteTombstone(
          tombstone,
          local,
          baselines,
          result,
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

      // 3. Merge tags. Tags have no timestamp of their own; the local name wins.
      for (final tag in remoteData.tags) {
        final tombstoneAt = local.tombstoneAt('tag', tag.syncId);
        if (tombstoneAt != null) {
          continue;
        }
        final localId = local.tagIdBySyncId[tag.syncId];
        if (localId == null) {
          // Two devices may create the same tag name before the first sync.
          // Reuse the existing local tag instead of violating UNIQUE(name).
          final existing = await (_db.select(
            _db.tags,
          )..where((row) => row.name.equals(tag.name))).getSingleOrNull();
          if (existing != null) {
            await _writeMapping('tag', existing.id, tag.syncId);
            local.tagIdBySyncId[tag.syncId] = existing.id;
            local.tagSyncIdByLocalId.putIfAbsent(existing.id, () => tag.syncId);
            continue;
          }
          final newId = await _db
              .into(_db.tags)
              .insert(
                TagsCompanion.insert(name: tag.name, color: Value(tag.color)),
              );
          await _writeMapping('tag', newId, tag.syncId);
          local.tagIdBySyncId[tag.syncId] = newId;
          local.tagSyncIdByLocalId[newId] = tag.syncId;
          result.tagsAdded++;
        }
      }

      // 4. Merge templates by name; local templates win when names are equal.
      final localTemplates = await _db.allTemplates();
      final templateNames = localTemplates.map((row) => row.name).toSet();
      for (final row in remote.templates) {
        final name = row['name'] as String?;
        final rawContent = row['content'] as String?;
        if (name == null || name.isEmpty || rawContent == null) {
          continue;
        }
        final content = remote.hydrateContent(rawContent);
        if (templateNames.contains(name)) {
          continue;
        }
        await _db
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
              ),
            );
        templateNames.add(name);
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
          content: remoteNote.content,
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
            final copyId = await _createConflictCopyFromLocal(
              localNote,
              local,
              suffix: ' (conflito local ${_conflictSuffix(moment)})',
              now: moment,
            );
            await _db.recordNoteConflict(
              noteId: localId,
              otherNoteId: copyId,
              localTitle: localNote.title,
              localContent: localNote.content,
              remoteTitle: remoteNote.title,
              remoteContent: remoteNote.content,
            );
            result.conflicts++;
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
            final copySyncId = const Uuid().v4();
            final copyId = await _insertRemoteNote(
              remoteNote,
              notebookId: notebookId,
              tagIds: tagIds,
              syncId: copySyncId,
              titleSuffix: ' (conflito remoto ${_conflictSuffix(moment)})',
              updatedAt: moment,
              attachments: remoteNote.attachments,
              local: local,
            );
            await _db.recordNoteConflict(
              noteId: localId,
              otherNoteId: copyId,
              localTitle: localNote.title,
              localContent: localNote.content,
              remoteTitle: remoteNote.title,
              remoteContent: remoteNote.content,
            );
            result.conflicts++;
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
          final copySyncId = const Uuid().v4();
          final copyId = await _insertRemoteNote(
            remoteNote,
            notebookId: notebookId,
            tagIds: tagIds,
            syncId: copySyncId,
            titleSuffix: ' (conflito ${_conflictSuffix(moment)})',
            updatedAt: moment,
            attachments: remoteNote.attachments,
            local: local,
          );
          await _db.recordNoteConflict(
            noteId: localId,
            otherNoteId: copyId,
            localTitle: localNote.title,
            localContent: localNote.content,
            remoteTitle: remoteNote.title,
            remoteContent: remoteNote.content,
          );
          await (_db.update(_db.notes)..where((row) => row.id.equals(localId)))
              .write(NotesCompanion(updatedAt: Value(moment)));
          NoteSyncBaselines.record(
            baselines,
            remoteNote.syncId,
            remoteHash,
            remoteNote.updatedAt,
            revision: remoteNote.revision,
          );
          result.conflicts++;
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

      await NoteSyncBaselines(_db).saveBaselines(baselines);
    });

    return result;
  }

  Future<bool> _applyRemoteTombstone(
    _RemoteTombstone tombstone,
    _LocalState local,
    Map<String, NoteSyncBaseline> baselines,
    SnapshotMergeResult result,
  ) async {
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
    _RemoteNote remoteNote, {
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
    return noteId;
  }

  Future<void> _applyRemoteNote(
    int localId,
    _RemoteNote remoteNote, {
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
      }
    }
    final known = {
      for (final row in kept) '${row.sha256}|${row.name}|${row.size}',
    };
    for (final row in attachments) {
      final encoded = row['bytes'] as String?;
      if (encoded == null) {
        continue;
      }
      final remoteId = row['id'];
      if (remoteId is String &&
          remoteId.isNotEmpty &&
          local.tombstoneAt('attachment', remoteId) != null) {
        continue;
      }
      final bytes = base64Decode(encoded);
      final name = row['name'] as String? ?? 'anexo';
      final size = row['size'] as int? ?? bytes.length;
      final sha256 = row['sha256'] as String? ?? '';
      final key = '$sha256|$name|$size';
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
          known.add(key);
          continue;
        }
        id = const Uuid().v4();
      }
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
              sha256: sha256,
              bytes: bytes,
              createdAt: Value(_date(row['createdAt'])),
            ),
          );
      known.add(key);
    }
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
      await _db
          .into(_db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: const Uuid().v4(),
              noteId: newId,
              name: attachment.name,
              mimeType: attachment.mimeType,
              size: attachment.size,
              sha256: attachment.sha256,
              bytes: attachment.bytes,
              createdAt: Value(attachment.createdAt),
            ),
          );
    }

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
    required this.notebookIdBySyncId,
    required this.noteIdBySyncId,
    required this.tagIdBySyncId,
    required this.reminderIdBySyncId,
    required this.notebookSyncIdByLocalId,
    required this.tagSyncIdByLocalId,
    required this.tagIdsByNote,
    required this.attachmentsByNote,
    required this.tombstones,
  });

  final Map<int, Notebook> notebooks;
  final Map<int, Note> notes;
  final Map<int, Tag> tags;
  final Map<int, Reminder> reminders;
  final Map<String, int> notebookIdBySyncId;
  final Map<String, int> noteIdBySyncId;
  final Map<String, int> tagIdBySyncId;
  final Map<String, int> reminderIdBySyncId;
  final Map<int, String> notebookSyncIdByLocalId;
  final Map<int, String> tagSyncIdByLocalId;
  final Map<int, Set<int>> tagIdsByNote;
  final Map<int, List<AttachmentMetadata>> attachmentsByNote;
  final Map<String, DateTime> tombstones;

  static Future<_LocalState> load(AppDatabase db) async {
    final notebooks = {for (final row in await db.allNotebooks()) row.id: row};
    final notes = {for (final row in await db.allNotes()) row.id: row};
    final tags = {for (final row in await db.allTags()) row.id: row};
    final reminders = {for (final row in await db.allReminders()) row.id: row};
    final tagIdsByNote = <int, Set<int>>{};
    for (final row in await db.allNoteTags()) {
      tagIdsByNote.putIfAbsent(row.noteId, () => {}).add(row.tagId);
    }
    final attachmentsByNote = <int, List<AttachmentMetadata>>{};
    for (final row in await db.allAttachmentMetadata()) {
      attachmentsByNote.putIfAbsent(row.noteId, () => []).add(row);
    }
    final mappings = await db.allSyncIds();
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
    final notebookSyncIdByLocalId = <int, String>{};
    final tagSyncIdByLocalId = <int, String>{};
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
      }
    }

    return _LocalState(
      notebooks: notebooks,
      notes: notes,
      tags: tags,
      reminders: reminders,
      notebookIdBySyncId: notebookIdBySyncId,
      noteIdBySyncId: noteIdBySyncId,
      tagIdBySyncId: tagIdBySyncId,
      reminderIdBySyncId: reminderIdBySyncId,
      notebookSyncIdByLocalId: notebookSyncIdByLocalId,
      tagSyncIdByLocalId: tagSyncIdByLocalId,
      tagIdsByNote: tagIdsByNote,
      attachmentsByNote: attachmentsByNote,
      tombstones: tombstones,
    );
  }

  DateTime? tombstoneAt(String entity, String syncId) {
    return tombstones['$entity:$syncId'];
  }

  String hashNote(Note note) {
    return NoteSyncBaselines.hashNoteState(
      title: note.title,
      content: note.content,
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

class _RemoteSnapshotData {
  _RemoteSnapshotData({
    required this.notebooks,
    required this.tags,
    required this.notes,
    required this.tombstones,
    required this.reminders,
  });

  final List<_RemoteNotebook> notebooks;
  final List<_RemoteTag> tags;
  final List<_RemoteNote> notes;
  final List<_RemoteTombstone> tombstones;
  final List<_RemoteReminder> reminders;

  DateTime? tombstoneAt(String entity, String syncId) {
    for (final row in tombstones) {
      if (row.entity == entity && row.syncId == syncId) {
        return row.deletedAt;
      }
    }
    return null;
  }

  static _RemoteSnapshotData parse(SnapshotDocument remote) {
    final mediaUris = remote.mediaDataUris();
    final mappings = <String, Map<int, String>>{};
    for (final row in remote.syncIds) {
      final entity = row['entity'] as String?;
      final localId = row['localId'] as int?;
      final syncId = row['syncId'] as String?;
      if (entity == null || localId == null || syncId == null) {
        continue;
      }
      mappings.putIfAbsent(entity, () => {})[localId] = syncId;
    }

    final notebooks = <_RemoteNotebook>[];
    for (final row in remote.notebooks) {
      final localId = row['id'] as int?;
      final syncId = localId == null ? null : mappings['notebook']?[localId];
      if (syncId == null) {
        continue;
      }
      notebooks.add(
        _RemoteNotebook(
          syncId: syncId,
          name: row['name'] as String? ?? 'Caderno',
          color: row['color'] as String?,
          sortOrder: row['sortOrder'] as int? ?? 0,
          createdAt: SnapshotMergeService._date(row['createdAt']),
          updatedAt: SnapshotMergeService._date(row['updatedAt']),
        ),
      );
    }

    final tags = <_RemoteTag>[];
    for (final row in remote.tags) {
      final localId = row['id'] as int?;
      final syncId = localId == null ? null : mappings['tag']?[localId];
      if (syncId == null) {
        continue;
      }
      tags.add(
        _RemoteTag(
          syncId: syncId,
          name: row['name'] as String? ?? 'tag',
          color: row['color'] as String?,
        ),
      );
    }

    final tagSyncIdByLocalId = {
      for (final row in remote.tags)
        if (row['id'] is int && mappings['tag']?[row['id'] as int] != null)
          row['id'] as int: mappings['tag']![row['id'] as int]!,
    };
    final noteTags = <int, List<String>>{};
    for (final row in remote.noteTags) {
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
    for (final row in remote.attachments) {
      final noteId = row['noteId'] as int?;
      if (noteId == null) {
        continue;
      }
      attachments.putIfAbsent(noteId, () => []).add(row);
    }

    final notes = <_RemoteNote>[];
    for (final row in remote.notes) {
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
        _RemoteNote(
          syncId: syncId,
          title: row['title'] as String? ?? '',
          content: hydrateMediaReferences(
            row['content'] as String? ?? emptyDeltaJson,
            mediaUris,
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

    final reminders = <_RemoteReminder>[];
    for (final row in remote.reminders) {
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
      final createdAt = SnapshotMergeService._date(row['createdAt']);
      reminders.add(
        _RemoteReminder(
          syncId: syncId,
          noteSyncId: noteSyncId,
          remindAt: remindAt,
          message: row['message'] as String? ?? '',
          done: row['done'] as bool? ?? false,
          recurrence: row['recurrence'] as String? ?? 'none',
          createdAt: createdAt,
          updatedAt: row['updatedAt'] is String
              ? SnapshotMergeService._date(row['updatedAt'])
              : createdAt,
        ),
      );
    }

    final tombstones = <_RemoteTombstone>[];
    for (final row in remote.tombstones) {
      final entity = row['entity'] as String?;
      final syncId = row['syncId'] as String?;
      if (entity == null || syncId == null) {
        continue;
      }
      tombstones.add(
        _RemoteTombstone(
          entity: entity,
          syncId: syncId,
          deletedAt: SnapshotMergeService._date(row['deletedAt']),
        ),
      );
    }

    return _RemoteSnapshotData(
      notebooks: notebooks,
      tags: tags,
      notes: notes,
      tombstones: tombstones,
      reminders: reminders,
    );
  }
}

class _RemoteNotebook {
  const _RemoteNotebook({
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

class _RemoteTag {
  const _RemoteTag({
    required this.syncId,
    required this.name,
    required this.color,
  });

  final String syncId;
  final String name;
  final String? color;
}

class _RemoteNote {
  const _RemoteNote({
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

class _RemoteTombstone {
  const _RemoteTombstone({
    required this.entity,
    required this.syncId,
    required this.deletedAt,
  });

  final String entity;
  final String syncId;
  final DateTime deletedAt;
}

class _RemoteReminder {
  const _RemoteReminder({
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
