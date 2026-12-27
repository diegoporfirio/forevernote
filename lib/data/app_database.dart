import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../core/delta_utils.dart';
import '../l10n/app_strings.dart';
import '../services/search/page_start.dart';
import '../services/search/search_text.dart';
import '../services/search/search_fts_query.dart';
import 'tables.dart';

part 'app_database.g.dart';
part 'app_database_parts.dart';
part 'app_database_blobs.dart';
part 'app_database_habits.dart';

class AttachmentMetadata {
  const AttachmentMetadata({
    required this.id,
    required this.noteId,
    required this.name,
    required this.mimeType,
    required this.size,
    required this.sha256,
    required this.createdAt,
  });

  final String id;
  final int noteId;
  final String name;
  final String mimeType;
  final int size;
  final String sha256;
  final DateTime createdAt;
}

/// Metadata and preview text of a historical note version, without its
/// (potentially large) Delta content.
class NoteVersionSummary {
  const NoteVersionSummary({
    required this.id,
    required this.noteId,
    required this.title,
    required this.plainText,
    required this.label,
    required this.isCheckpoint,
    required this.createdAt,
  });

  final int id;
  final int noteId;
  final String title;
  final String plainText;
  final String? label;
  final bool isCheckpoint;
  final DateTime createdAt;
}

enum NoteSortOrder { updatedDesc, updatedAsc, createdDesc, titleAsc }

@DriftDatabase(
  tables: [
    Notebooks,
    Notes,
    Tags,
    NoteTags,
    Attachments,
    Settings,
    SyncIds,
    SyncTombstones,
    AppliedDeltas,
    SyncIdAliases,
    NoteTemplates,
    NoteVersions,
    RecoveryPoints,
    Reminders,
    MediaBlobs,
    AttachmentTexts,
    NoteImageTexts,
    NoteConflicts,
    SyncedBlobs,
    Habits,
    HabitEntries,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  static const String welcomeNotebookSyncId =
      '00000000-0000-4000-8000-000000000001';
  static const String welcomeNoteSyncId =
      '00000000-0000-4000-8000-000000000002';

  @override
  int get schemaVersion => 20;

  /// Set by [SearchIndexService] after FTS5 is verified on this database.
  bool ftsAvailable = false;

  /// Optional on-demand resolver for content-addressed blobs stored encrypted
  /// on Google Drive. Configured by the backup controller; returns the raw
  /// plaintext bytes for [sha256], or null when unavailable/offline.
  Future<Uint8List?> Function(String sha256)? remoteBlobLoader;

  bool _closed = false;

  /// True after [close] was called (for example while the vault is locked or
  /// absent and the lifecycle suspended the connection). Callers that perform
  /// best-effort bookkeeping can skip database writes instead of touching a
  /// suspended executor.
  bool get isClosed => _closed;

  final StreamController<Set<TableUpdate>> _localTableUpdates =
      StreamController<Set<TableUpdate>>.broadcast();
  static final Object _internalWriteZoneKey = Object();

  /// Table updates caused by user/local changes, excluding writes performed
  /// inside [runInternalWrite] (sync merge, restore, settings bookkeeping...).
  Stream<Set<TableUpdate>> localTableUpdates() => _localTableUpdates.stream;

  /// Runs [action] in a zone whose database writes are not reported as local
  /// changes. Dart zones preserve the marker across awaits, so UI writes made
  /// concurrently from another zone still count as local changes.
  R runInternalWrite<R>(R Function() action) {
    return runZoned(action, zoneValues: {_internalWriteZoneKey: true});
  }

  @override
  void notifyUpdates(Set<TableUpdate> updates) {
    super.notifyUpdates(updates);
    if (Zone.current[_internalWriteZoneKey] != true &&
        !_localTableUpdates.isClosed) {
      _localTableUpdates.add(updates);
    }
  }

  @override
  Future<void> close() async {
    _closed = true;
    if (!_localTableUpdates.isClosed) {
      await _localTableUpdates.close();
    }
    await super.close();
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
      await _createIndexes();
      await _seed();
      await ensureDefaultTemplates();
    },
    onUpgrade: (migrator, from, to) async {
      if (from < 2) {
        await migrator.createTable(syncIds);
        await migrator.createTable(syncTombstones);
      }
      if (from < 3) {
        await migrator.createTable(noteTemplates);
        await ensureDefaultTemplates();
      }
      if (from < 4) {
        await migrator.createTable(noteVersions);
      }
      if (from < 5) {
        await migrator.createTable(recoveryPoints);
      }
      if (from < 6) {
        await migrator.createTable(reminders);
      }
      if (from < 7) {
        await migrator.createTable(attachmentTexts);
      }
      if (from < 8) {
        await migrator.createTable(noteImageTexts);
      }
      if (from < 9) {
        await migrator.createTable(noteConflicts);
      }
      // Tables created during this upgrade already use the current schema
      // (including columns added later), so only older databases that already
      // had these tables need the ALTER TABLE steps.
      if (from >= 7 && from < 10) {
        await migrator.addColumn(attachmentTexts, attachmentTexts.pageStarts);
      }
      if (from >= 6 && from < 11) {
        await migrator.addColumn(reminders, reminders.updatedAt);
      }
      if (from >= 4 && from < 13) {
        await migrator.addColumn(noteVersions, noteVersions.label);
        await migrator.addColumn(noteVersions, noteVersions.isCheckpoint);
      }
      if (from < 12) {
        await migrator.createTable(mediaBlobs);
        final versions = await select(noteVersions).get();
        for (final version in versions) {
          final dehydrated = await dehydrateContentMedia(version.content);
          if (dehydrated != version.content) {
            await (update(noteVersions)
                  ..where((row) => row.id.equals(version.id)))
                .write(NoteVersionsCompanion(content: Value(dehydrated)));
          }
        }
      }
      if (from >= 6 && from < 14) {
        await migrator.addColumn(reminders, reminders.recurrence);
      }
      if (from < 15) {
        // Idempotent so a migration interrupted halfway can be retried from
        // the same starting version without duplicate-table/column errors.
        if (!await _tableExists('applied_deltas')) {
          await migrator.createTable(appliedDeltas);
        }
        if (!await _tableExists('sync_id_aliases')) {
          await migrator.createTable(syncIdAliases);
        }
        // SQLite cannot ADD COLUMN with Drift's CURRENT_TIMESTAMP default,
        // so add the columns with a constant placeholder and backfill real
        // timestamps (Drift stores DateTime as unix epoch seconds).
        if (!await _columnExists('tags', 'updated_at')) {
          await customStatement(
            'ALTER TABLE tags ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
          );
          await customStatement(
            "UPDATE tags SET updated_at = CAST(strftime('%s', 'now') AS INTEGER)",
          );
        }
        if (!await _columnExists('note_templates', 'updated_at')) {
          await customStatement(
            'ALTER TABLE note_templates ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0',
          );
          await customStatement(
            'UPDATE note_templates SET updated_at = created_at',
          );
        }
        // Collapse duplicate (entity, sync_id) mappings deterministically
        // (keep the lowest rowid) before adding the unique index.
        await customStatement(
          'DELETE FROM sync_ids WHERE rowid NOT IN ('
          'SELECT MIN(rowid) FROM sync_ids GROUP BY entity, sync_id)',
        );
        await customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_ids_entity_sync_id '
          'ON sync_ids (entity, sync_id)',
        );
      }
      if (from < 16) {
        await _canonicalizeMediaHashes();
      }
      if (from < 17) {
        await _createIndexes();
      }
      if (from < 18) {
        if (!await _tableExists('synced_blobs')) {
          await migrator.createTable(syncedBlobs);
        }
        if (!await _columnExists('attachments', 'cached')) {
          await customStatement(
            'ALTER TABLE attachments ADD COLUMN cached INTEGER NOT NULL DEFAULT 1',
          );
        }
        if (!await _columnExists('attachments', 'last_accessed_at')) {
          await customStatement(
            'ALTER TABLE attachments ADD COLUMN last_accessed_at INTEGER',
          );
        }
        if (!await _columnExists('media_blobs', 'cached')) {
          await customStatement(
            'ALTER TABLE media_blobs ADD COLUMN cached INTEGER NOT NULL DEFAULT 1',
          );
        }
        if (!await _columnExists('media_blobs', 'last_accessed_at')) {
          await customStatement(
            'ALTER TABLE media_blobs ADD COLUMN last_accessed_at INTEGER',
          );
        }
        if (!await _columnExists('note_versions', 'content_sha256')) {
          await customStatement(
            'ALTER TABLE note_versions ADD COLUMN content_sha256 TEXT',
          );
        }
        if (!await _columnExists('note_versions', 'content_cached')) {
          await customStatement(
            'ALTER TABLE note_versions ADD COLUMN content_cached INTEGER NOT NULL DEFAULT 1',
          );
        }
        if (!await _columnExists('note_versions', 'last_accessed_at')) {
          await customStatement(
            'ALTER TABLE note_versions ADD COLUMN last_accessed_at INTEGER',
          );
        }
      }
      if (from < 19) {
        await migrator.createTable(habits);
        await migrator.createTable(habitEntries);
      }
      if (from < 20) {
        // Newer databases created habits with the current schema above, so
        // only older tables need the nullable quota column.
        if (!await _columnExists('habits', 'weekly_target')) {
          await customStatement(
            'ALTER TABLE habits ADD COLUMN weekly_target INTEGER',
          );
        }
      }
      // Sync identities are backfilled only after every table and column
      // exists: ensureAllSyncIds also reads tables added in later migrations
      // (such as reminders in v6), which would fail on a v1 -> current upgrade.
      if (from < 2) {
        await assignSeedSyncIdsIfPossible();
        await ensureAllSyncIds();
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      // Deleted content must be zeroed in place instead of lingering in
      // freelist pages (matters for the delete-all physical erasure below).
      await customStatement('PRAGMA secure_delete = ON');
      // Fresh installs never run the upgrade path above; make sure the
      // (entity, sync_id) uniqueness invariant holds there as well.
      await customStatement(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_ids_entity_sync_id '
        'ON sync_ids (entity, sync_id)',
      );
    },
  );

  /// Secondary indexes for hot filters/sorts/joins. Idempotent so upgrades
  /// and fresh installs converge on the same schema.
  Future<void> _createIndexes() async {
    for (final statement in const [
      'CREATE INDEX IF NOT EXISTS idx_notes_trashed_pinned_updated '
          'ON notes (is_trashed, is_pinned, updated_at DESC)',
      'CREATE INDEX IF NOT EXISTS idx_notes_notebook_trashed '
          'ON notes (notebook_id, is_trashed)',
      'CREATE INDEX IF NOT EXISTS idx_notes_updated ON notes (updated_at)',
      'CREATE INDEX IF NOT EXISTS idx_notes_title ON notes (title)',
      'CREATE INDEX IF NOT EXISTS idx_note_tags_tag_note '
          'ON note_tags (tag_id, note_id)',
      'CREATE INDEX IF NOT EXISTS idx_attachments_note '
          'ON attachments (note_id)',
      'CREATE INDEX IF NOT EXISTS idx_attachment_texts_note '
          'ON attachment_texts (note_id)',
      'CREATE INDEX IF NOT EXISTS idx_attachment_texts_status '
          'ON attachment_texts (status)',
      'CREATE INDEX IF NOT EXISTS idx_note_versions_note '
          'ON note_versions (note_id, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_note_versions_prune '
          'ON note_versions (note_id, is_checkpoint, created_at)',
      'CREATE INDEX IF NOT EXISTS idx_reminders_note '
          'ON reminders (note_id)',
      'CREATE INDEX IF NOT EXISTS idx_reminders_done_at '
          'ON reminders (done, remind_at)',
      'CREATE INDEX IF NOT EXISTS idx_note_conflicts_note '
          'ON note_conflicts (note_id, resolved_at)',
      'CREATE INDEX IF NOT EXISTS idx_recovery_points_created '
          'ON recovery_points (created_at)',
      'CREATE INDEX IF NOT EXISTS idx_note_image_texts_status '
          'ON note_image_texts (status)',
      'CREATE INDEX IF NOT EXISTS idx_sync_ids_entity_sync_id '
          'ON sync_ids (entity, sync_id)',
      'CREATE INDEX IF NOT EXISTS idx_habits_archived_sort '
          'ON habits (archived_at, sort_order)',
      'CREATE INDEX IF NOT EXISTS idx_habit_entries_day '
          'ON habit_entries (day)',
    ]) {
      await customStatement(statement);
    }
  }

  /// v16: media blob IDs used to be SHA-256 of the raw data URI string. A
  /// non-canonical URI (whitespace/padding variants) produced a hash that the
  /// restore validation (hash of the canonical data URI) rejected. Re-key any
  /// legacy blob by its canonical hash and rewrite version references.
  Future<void> _canonicalizeMediaHashes() async {
    final blobs = await select(mediaBlobs).get();
    final renames = <String, String>{};
    for (final blob in blobs) {
      final canonical = mediaDataUriHash(blob.mimeType, blob.bytes);
      if (canonical == blob.sha256) {
        continue;
      }
      renames[blob.sha256] = canonical;
      await into(mediaBlobs).insert(
        MediaBlobsCompanion.insert(
          sha256: canonical,
          mimeType: blob.mimeType,
          size: blob.size,
          bytes: blob.bytes,
          createdAt: Value(blob.createdAt),
        ),
        mode: InsertMode.insertOrIgnore,
      );
      await (delete(
        mediaBlobs,
      )..where((row) => row.sha256.equals(blob.sha256))).go();
    }
    if (renames.isEmpty) {
      return;
    }
    final versionRows = await select(noteVersions).get();
    for (final version in versionRows) {
      final updated = replaceMediaReferenceHashes(version.content, renames);
      if (updated != version.content) {
        await (update(noteVersions)..where((row) => row.id.equals(version.id)))
            .write(NoteVersionsCompanion(content: Value(updated)));
      }
    }
    final noteRows = await select(notes).get();
    for (final note in noteRows) {
      final updated = replaceMediaReferenceHashes(note.content, renames);
      if (updated != note.content) {
        await (update(notes)..where((row) => row.id.equals(note.id))).write(
          NotesCompanion(content: Value(updated)),
        );
      }
    }
    // Inline OCR rows for legacy hashes are rebuilt on the next index sweep.
    for (final oldHash in renames.keys) {
      await (delete(
        noteImageTexts,
      )..where((row) => row.imageHash.equals(oldHash))).go();
    }
  }

  Future<bool> _tableExists(String name) async {
    final row = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
      variables: [Variable.withString(name)],
    ).getSingleOrNull();
    return row != null;
  }

  Future<bool> _columnExists(String table, String column) async {
    final rows = await customSelect("PRAGMA table_info('$table')").get();
    return rows.any((row) => row.data['name'] == column);
  }

  Future<void> _seed() async {
    final welcomeTitle = AppStrings.tr('Bem-vindo ao ForeverNote');
    final notebookId = await into(notebooks)
        .insert(NotebooksCompanion.insert(name: AppStrings.tr('Minhas notas')));
    await into(syncIds).insert(
      SyncIdsCompanion.insert(
        entity: 'notebook',
        localId: notebookId,
        syncId: welcomeNotebookSyncId,
      ),
      mode: InsertMode.insertOrIgnore,
    );
    final content = jsonEncode(<Map<String, dynamic>>[
      {
        'insert': '$welcomeTitle\n',
        'attributes': {'header': 1},
      },
      {
        'insert':
            '${AppStrings.tr('Este é o seu espaço para guardar ideias, planos e memórias. Tudo fica no seu aparelho e os backups no Google Drive são criptografados antes de sair daqui.')}\n\n',
      },
      {
        'insert': '${AppStrings.tr('Comece por aqui')}\n',
        'attributes': {'header': 2},
      },
      {
        'insert':
            '${AppStrings.tr('• Crie uma nota nova no botão acima\n• Organize em cadernos e tags\n• Use a busca para encontrar qualquer coisa\n• Faça um backup criptografado em Configurações → Backup')}\n',
      },
    ]);
    final noteId = await into(notes).insert(
      NotesCompanion.insert(
        notebookId: Value(notebookId),
        title: Value(welcomeTitle),
        content: content,
        plainText: Value(plainTextFromDeltaJson(content)),
      ),
    );
    await into(syncIds).insert(
      SyncIdsCompanion.insert(
        entity: 'note',
        localId: noteId,
        syncId: welcomeNoteSyncId,
      ),
      mode: InsertMode.insertOrIgnore,
    );
  }

  // ---------------------------------------------------------------------------
  // Sync identities and tombstones
  // ---------------------------------------------------------------------------

  /// Keeps the welcome notes/notebooks with the same identity on all
  /// devices, avoiding duplicates on the first sync of old installations.
  Future<void> assignSeedSyncIdsIfPossible() async {
    final notebookNames = {'Minhas notas', AppStrings.tr('Minhas notas')};
    final welcomeNotebooks = await (select(
      notebooks,
    )..where((row) => row.name.isIn(notebookNames))).get();
    final welcomeNotebook = welcomeNotebooks.firstOrNull;
    if (welcomeNotebook != null) {
      final existing =
          await (select(syncIds)..where(
                (row) =>
                    row.entity.equals('notebook') &
                    row.localId.equals(welcomeNotebook.id),
              ))
              .getSingleOrNull();
      if (existing == null) {
        await into(syncIds).insert(
          SyncIdsCompanion.insert(
            entity: 'notebook',
            localId: welcomeNotebook.id,
            syncId: welcomeNotebookSyncId,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    }

    final noteTitles = {
      'Bem-vindo ao ForeverNote',
      AppStrings.tr('Bem-vindo ao ForeverNote'),
    };
    final welcomeNotes = await (select(
      notes,
    )..where((row) => row.title.isIn(noteTitles))).get();
    final welcomeNote = welcomeNotes.firstOrNull;
    if (welcomeNote != null) {
      final existing =
          await (select(syncIds)..where(
                (row) =>
                    row.entity.equals('note') &
                    row.localId.equals(welcomeNote.id),
              ))
              .getSingleOrNull();
      if (existing == null) {
        await into(syncIds).insert(
          SyncIdsCompanion.insert(
            entity: 'note',
            localId: welcomeNote.id,
            syncId: welcomeNoteSyncId,
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
    }
  }

  Future<void> ensureAllSyncIds() async {
    final notebookIds =
        (await (selectOnly(notebooks)..addColumns([notebooks.id])).get())
            .map((row) => row.read(notebooks.id))
            .whereType<int>();
    final noteIds = (await (selectOnly(notes)..addColumns([notes.id])).get())
        .map((row) => row.read(notes.id))
        .whereType<int>();
    final tagIds = (await (selectOnly(tags)..addColumns([tags.id])).get())
        .map((row) => row.read(tags.id))
        .whereType<int>();
    final reminderIds =
        (await (selectOnly(reminders)..addColumns([reminders.id])).get())
            .map((row) => row.read(reminders.id))
            .whereType<int>();
    final templateIds =
        (await (selectOnly(
              noteTemplates,
            )..addColumns([noteTemplates.id])).get())
            .map((row) => row.read(noteTemplates.id))
            .whereType<int>();
    await _ensureEntitySyncIds('notebook', notebookIds);
    await _ensureEntitySyncIds('note', noteIds);
    await _ensureEntitySyncIds('tag', tagIds);
    await _ensureEntitySyncIds('reminder', reminderIds);
    await _ensureEntitySyncIds('template', templateIds);
  }

  Future<void> _ensureEntitySyncIds(
    String entity,
    Iterable<int> localIds,
  ) async {
    final existing = await (select(
      syncIds,
    )..where((row) => row.entity.equals(entity))).get();
    final known = {for (final row in existing) row.localId};
    final missing = localIds.where((id) => !known.contains(id)).toList();
    if (missing.isEmpty) {
      return;
    }
    const uuid = Uuid();
    await batch((batch) {
      batch.insertAll(
        syncIds,
        missing
            .map(
              (localId) => SyncIdsCompanion.insert(
                entity: entity,
                localId: localId,
                syncId: uuid.v4(),
              ),
            )
            .toList(),
        mode: InsertMode.insertOrIgnore,
      );
    });
  }

  Future<String> ensureSyncId(String entity, int localId) async {
    final existing =
        await (select(syncIds)..where(
              (row) => row.entity.equals(entity) & row.localId.equals(localId),
            ))
            .getSingleOrNull();
    if (existing != null) {
      return existing.syncId;
    }
    final syncId = const Uuid().v4();
    // insertOrIgnore + re-read: a concurrent capture/merge may have created
    // the mapping first; the winner's sync ID is the one to return.
    await into(syncIds).insert(
      SyncIdsCompanion.insert(entity: entity, localId: localId, syncId: syncId),
      mode: InsertMode.insertOrIgnore,
    );
    final created =
        await (select(syncIds)..where(
              (row) => row.entity.equals(entity) & row.localId.equals(localId),
            ))
            .getSingleOrNull();
    return created?.syncId ?? syncId;
  }

  Future<int?> localIdForSyncId(String entity, String syncId) async {
    final row =
        await (select(syncIds)..where(
              (item) => item.entity.equals(entity) & item.syncId.equals(syncId),
            ))
            .getSingleOrNull();
    return row?.localId;
  }

  Future<List<SyncId>> allSyncIds() => select(syncIds).get();

  Future<List<SyncTombstone>> allTombstones() => select(syncTombstones).get();

  Future<void> recordTombstone(
    String entity,
    String syncId, {
    DateTime? deletedAt,
  }) async {
    final existing =
        await (select(syncTombstones)..where(
              (row) => row.entity.equals(entity) & row.syncId.equals(syncId),
            ))
            .getSingleOrNull();
    final when = deletedAt ?? DateTime.now();
    if (existing != null && existing.deletedAt.isAfter(when)) {
      return;
    }
    await into(syncTombstones).insertOnConflictUpdate(
      SyncTombstonesCompanion.insert(
        entity: entity,
        syncId: syncId,
        deletedAt: when,
      ),
    );
  }

  Future<void> deleteSyncMapping(String entity, int localId) {
    return (delete(syncIds)..where(
          (row) => row.entity.equals(entity) & row.localId.equals(localId),
        ))
        .go();
  }

  // ---------------------------------------------------------------------------
  // Notebooks
  // ---------------------------------------------------------------------------

  Stream<List<Notebook>> watchNotebooks() {
    return (select(notebooks)..orderBy([
          (t) => OrderingTerm(expression: t.sortOrder),
          (t) => OrderingTerm(expression: t.name),
        ]))
        .watch();
  }

  Future<List<Notebook>> allNotebooks() => select(notebooks).get();

  Future<int> ensureNotebook(String rawName) {
    final name = rawName.trim().isEmpty ? 'Importadas' : rawName.trim();
    return transaction(() async {
      final existing = await (select(
        notebooks,
      )..where((t) => t.name.equals(name))).getSingleOrNull();
      if (existing != null) {
        return existing.id;
      }
      return createNotebook(name);
    });
  }

  Future<int> createNotebook(String name, {String? color}) {
    return into(
      notebooks,
    ).insert(NotebooksCompanion.insert(name: name.trim(), color: Value(color)));
  }

  Future<void> renameNotebook(int id, String name) {
    return (update(notebooks)..where((t) => t.id.equals(id))).write(
      NotebooksCompanion(
        name: Value(name.trim()),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteNotebook(int id) async {
    await transaction(() async {
      final syncId = await ensureSyncId('notebook', id);
      await (delete(notebooks)..where((t) => t.id.equals(id))).go();
      await recordTombstone('notebook', syncId);
      await deleteSyncMapping('notebook', id);
    });
  }

  // ---------------------------------------------------------------------------
  // Notes
  // ---------------------------------------------------------------------------

  String _escapeLikePattern(String value) => value
      .replaceAll('\\', '\\\\')
      .replaceAll('%', '\\%')
      .replaceAll('_', '\\_');

  Note _projectedNote(TypedResult row) {
    return Note(
      id: row.read(notes.id)!,
      notebookId: row.read(notes.notebookId),
      title: row.read(notes.title) ?? '',
      content: '',
      plainText: row.read(notes.plainText) ?? '',
      isPinned: row.read(notes.isPinned) ?? false,
      isTrashed: row.read(notes.isTrashed) ?? false,
      createdAt: row.read(notes.createdAt)!,
      updatedAt: row.read(notes.updatedAt)!,
      revision: row.read(notes.revision) ?? 1,
    );
  }

  Note _projectedRawNote(QueryRow row) {
    final data = row.data;
    // Drift's generated mapping handles DateTime/bool columns stored as
    // integers by SQLite; manual mapping uses the same type helpers.
    final int id = typeMapping.read(DriftSqlType.int, data['id'])!;
    final int? notebookId = typeMapping.read(
      DriftSqlType.int,
      data['notebook_id'],
    );
    final String title =
        typeMapping.read(DriftSqlType.string, data['title']) ?? '';
    final String plainText =
        typeMapping.read(DriftSqlType.string, data['plain_text']) ?? '';
    final bool isPinned =
        typeMapping.read(DriftSqlType.bool, data['is_pinned']) ?? false;
    final bool isTrashed =
        typeMapping.read(DriftSqlType.bool, data['is_trashed']) ?? false;
    final DateTime createdAt =
        typeMapping.read(DriftSqlType.dateTime, data['created_at']) ??
        DateTime.fromMillisecondsSinceEpoch(0);
    final DateTime updatedAt =
        typeMapping.read(DriftSqlType.dateTime, data['updated_at']) ??
        createdAt;
    final int revision =
        typeMapping.read(DriftSqlType.int, data['revision']) ?? 1;
    return Note(
      id: id,
      notebookId: notebookId,
      title: title,
      content: '',
      plainText: plainText,
      isPinned: isPinned,
      isTrashed: isTrashed,
      createdAt: createdAt,
      updatedAt: updatedAt,
      revision: revision,
    );
  }

  /// Lists note metadata/preview text without loading full Delta content
  /// (which may contain large Base64 inline images).
  Stream<List<Note>> watchNotes({
    int? notebookId,
    int? tagId,
    bool noNotebook = false,
    bool noTag = false,
    bool hasAttachments = false,
    bool overdueReminder = false,
    int? updatedWithinDays,
    NoteSortOrder sort = NoteSortOrder.updatedDesc,
    bool trashed = false,
    bool pinnedOnly = false,
    String query = '',
  }) {
    final conditions = <Expression<bool>>[notes.isTrashed.equals(trashed)];
    if (notebookId != null) {
      conditions.add(notes.notebookId.equals(notebookId));
    } else if (noNotebook) {
      conditions.add(notes.notebookId.isNull());
    }
    if (tagId != null) {
      final taggedNotes = selectOnly(noteTags)
        ..addColumns([noteTags.noteId])
        ..where(noteTags.tagId.equals(tagId));
      conditions.add(notes.id.isInQuery(taggedNotes));
    } else if (noTag) {
      final taggedNotes = selectOnly(noteTags)..addColumns([noteTags.noteId]);
      conditions.add(notes.id.isNotInQuery(taggedNotes));
    }
    if (hasAttachments) {
      final withAttachments = selectOnly(attachments)
        ..addColumns([attachments.noteId]);
      conditions.add(notes.id.isInQuery(withAttachments));
    }
    if (overdueReminder) {
      final overdue = selectOnly(reminders)
        ..addColumns([reminders.noteId])
        ..where(
          reminders.done.equals(false) &
              reminders.remindAt.isSmallerOrEqualValue(DateTime.now()),
        );
      conditions.add(notes.id.isInQuery(overdue));
    }
    if (updatedWithinDays != null && updatedWithinDays > 0) {
      final cutoff = DateTime.now().subtract(Duration(days: updatedWithinDays));
      conditions.add(notes.updatedAt.isBiggerOrEqualValue(cutoff));
    }
    if (pinnedOnly) {
      conditions.add(notes.isPinned.equals(true));
    }
    final trimmed = query.trim();
    if (trimmed.isNotEmpty) {
      if (ftsAvailable) {
        final match = SearchFtsQuery.build(trimmed);
        if (match != null) {
          return _watchNotesWithFts(
            match: match,
            notebookId: notebookId,
            tagId: tagId,
            noNotebook: noNotebook,
            noTag: noTag,
            hasAttachments: hasAttachments,
            overdueReminder: overdueReminder,
            updatedWithinDays: updatedWithinDays,
            sort: sort,
            trashed: trashed,
            pinnedOnly: pinnedOnly,
          );
        }
      }
      final likeTerms = SearchFtsQuery.likeTerms(trimmed);
      for (final term in likeTerms.isEmpty ? [trimmed] : likeTerms) {
        final likePattern = '%${_escapeLikePattern(term)}%';
        final matchingAttachments = selectOnly(attachmentTexts)
          ..addColumns([attachmentTexts.noteId])
          ..where(attachmentTexts.content.like(likePattern, escapeChar: '\\'));
        final matchingImages = selectOnly(noteImageTexts)
          ..addColumns([noteImageTexts.noteId])
          ..where(noteImageTexts.content.like(likePattern, escapeChar: '\\'));
        conditions.add(
          notes.title.like(likePattern, escapeChar: '\\') |
              notes.plainText.like(likePattern, escapeChar: '\\') |
              notes.id.isInQuery(matchingAttachments) |
              notes.id.isInQuery(matchingImages),
        );
      }
    }
    final queryBuilder = selectOnly(notes)
      ..addColumns([
        notes.id,
        notes.notebookId,
        notes.title,
        notes.plainText,
        notes.isPinned,
        notes.isTrashed,
        notes.createdAt,
        notes.updatedAt,
        notes.revision,
      ]);
    for (final condition in conditions) {
      queryBuilder.where(condition);
    }
    queryBuilder.orderBy([
      OrderingTerm(expression: notes.isPinned, mode: OrderingMode.desc),
      switch (sort) {
        NoteSortOrder.updatedDesc => OrderingTerm(
          expression: notes.updatedAt,
          mode: OrderingMode.desc,
        ),
        NoteSortOrder.updatedAsc => OrderingTerm(
          expression: notes.updatedAt,
          mode: OrderingMode.asc,
        ),
        NoteSortOrder.createdDesc => OrderingTerm(
          expression: notes.createdAt,
          mode: OrderingMode.desc,
        ),
        NoteSortOrder.titleAsc => OrderingTerm(
          expression: notes.title,
          mode: OrderingMode.asc,
        ),
      },
    ]);
    return queryBuilder.watch().map(
      (rows) => rows.map(_projectedNote).toList(),
    );
  }

  Stream<List<Note>> _watchNotesWithFts({
    required String match,
    required int? notebookId,
    required int? tagId,
    required bool noNotebook,
    required bool noTag,
    required bool hasAttachments,
    required bool overdueReminder,
    required int? updatedWithinDays,
    required NoteSortOrder sort,
    required bool trashed,
    required bool pinnedOnly,
  }) {
    final conditions = <String>['n.is_trashed = ?'];
    final variables = <Variable>[Variable.withBool(trashed)];
    if (notebookId != null) {
      conditions.add('n.notebook_id = ?');
      variables.add(Variable.withInt(notebookId));
    } else if (noNotebook) {
      conditions.add('n.notebook_id IS NULL');
    }
    if (tagId != null) {
      conditions.add(
        'n.id IN (SELECT note_id FROM note_tags WHERE tag_id = ?)',
      );
      variables.add(Variable.withInt(tagId));
    } else if (noTag) {
      conditions.add('n.id NOT IN (SELECT note_id FROM note_tags)');
    }
    if (hasAttachments) {
      conditions.add('n.id IN (SELECT note_id FROM attachments)');
    }
    if (overdueReminder) {
      conditions.add(
        'n.id IN (SELECT note_id FROM reminders WHERE done = 0 AND remind_at <= ?)',
      );
      variables.add(Variable.withDateTime(DateTime.now()));
    }
    if (updatedWithinDays != null && updatedWithinDays > 0) {
      conditions.add('n.updated_at >= ?');
      variables.add(
        Variable.withDateTime(
          DateTime.now().subtract(Duration(days: updatedWithinDays)),
        ),
      );
    }
    if (pinnedOnly) {
      conditions.add('n.is_pinned = 1');
    }
    conditions.add(
      '(n.id IN (SELECT note_id FROM note_search WHERE note_search MATCH ?) '
      'OR n.id IN (SELECT note_id FROM attachment_search '
      'WHERE attachment_search MATCH ?) '
      'OR n.id IN (SELECT note_id FROM image_search '
      'WHERE image_search MATCH ?))',
    );
    variables
      ..add(Variable.withString(match))
      ..add(Variable.withString(match))
      ..add(Variable.withString(match));
    final order = switch (sort) {
      NoteSortOrder.updatedDesc => 'n.updated_at DESC',
      NoteSortOrder.updatedAsc => 'n.updated_at ASC',
      NoteSortOrder.createdDesc => 'n.created_at DESC',
      NoteSortOrder.titleAsc => 'n.title ASC',
    };
    final sql =
        'SELECT n.id, n.notebook_id, n.title, n.plain_text, n.is_pinned, '
        'n.is_trashed, n.created_at, n.updated_at, n.revision '
        'FROM notes n WHERE ${conditions.join(' AND ')} '
        'ORDER BY n.is_pinned DESC, $order';
    return customSelect(
      sql,
      variables: variables,
      readsFrom: {
        notes,
        attachmentTexts,
        noteImageTexts,
        attachments,
        reminders,
        noteTags,
      },
    ).watch().map((rows) => rows.map(_projectedRawNote).toList());
  }

  Future<SearchMatch?> findSearchMatch(int noteId, String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final noteRow =
        await (selectOnly(notes)
              ..addColumns([notes.title, notes.plainText])
              ..where(notes.id.equals(noteId)))
            .getSingleOrNull();
    if (noteRow == null) {
      return null;
    }
    final title = noteRow.read(notes.title) ?? '';
    final plainText = noteRow.read(notes.plainText) ?? '';
    final titleMatch = buildSearchMatch(
      text: title,
      query: trimmed,
      source: SearchMatchSource.note,
    );
    if (titleMatch != null) {
      return titleMatch;
    }
    final bodyMatch = buildSearchMatch(
      text: plainText,
      query: trimmed,
      source: SearchMatchSource.note,
    );
    if (bodyMatch != null) {
      return bodyMatch;
    }

    final attachments = await customSelect(
      'SELECT a.name, a.mime_type, t.attachment_id, t.content, t.page_starts '
      'FROM attachment_texts t '
      'JOIN attachments a ON a.id = t.attachment_id '
      "WHERE t.note_id = ? AND t.content <> ''",
      variables: [Variable.withInt(noteId)],
    ).get();
    for (final row in attachments) {
      final mime = row.read<String>('mime_type');
      final match = buildSearchMatch(
        text: row.read<String>('content'),
        query: trimmed,
        source: mime == 'application/pdf'
            ? SearchMatchSource.pdf
            : mime.startsWith('image/')
            ? SearchMatchSource.image
            : SearchMatchSource.attachment,
        label: row.read<String>('name'),
        attachmentId: row.read<String>('attachment_id'),
      );
      if (match != null) {
        if (match.source == SearchMatchSource.pdf) {
          final starts = _parsePageStarts(row.read<String>('page_starts'));
          if (starts.isNotEmpty) {
            return match.copyWith(
              page: pageForOffset(starts, match.sourceOffset ?? 0),
            );
          }
        }
        return match;
      }
    }

    final images = await customSelect(
      'SELECT content FROM note_image_texts '
      "WHERE note_id = ? AND content <> ''",
      variables: [Variable.withInt(noteId)],
    ).get();
    for (final row in images) {
      final match = buildSearchMatch(
        text: row.read<String>('content'),
        query: trimmed,
        source: SearchMatchSource.image,
      );
      if (match != null) {
        return match;
      }
    }
    return null;
  }

  List<PageStart> _parsePageStarts(String raw) {
    try {
      return parsePageStarts(jsonDecode(raw));
    } catch (_) {
      return const [];
    }
  }

  Stream<Note?> watchNote(int id) {
    return (select(notes)..where((t) => t.id.equals(id))).watchSingleOrNull();
  }

  /// Finds active notes whose visible text mentions `[[title]]`.
  Stream<List<Note>> watchBacklinks(String title, {int? excludeNoteId}) {
    final trimmed = title.trim();
    if (trimmed.isEmpty) {
      return Stream<List<Note>>.value(const <Note>[]);
    }
    final escaped = trimmed
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final pattern = '%[[$escaped]]%';
    final query = selectOnly(notes)
      ..addColumns([
        notes.id,
        notes.notebookId,
        notes.title,
        notes.plainText,
        notes.isPinned,
        notes.isTrashed,
        notes.createdAt,
        notes.updatedAt,
        notes.revision,
      ])
      ..where(
        notes.isTrashed.equals(false) &
            notes.plainText.like(pattern, escapeChar: r'\'),
      );
    if (excludeNoteId != null) {
      query.where(notes.id.isNotValue(excludeNoteId));
    }
    query.orderBy([
      OrderingTerm(expression: notes.updatedAt, mode: OrderingMode.desc),
    ]);
    return query.watch().map((rows) => rows.map(_projectedNote).toList());
  }

  Future<Note?> getNote(int id) {
    return (select(notes)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<List<Note>> allNotes() => select(notes).get();

  /// Note metadata/preview projection without loading full Delta content.
  Future<List<Note>> allNoteMetadata() {
    final query = selectOnly(notes)
      ..addColumns([
        notes.id,
        notes.notebookId,
        notes.title,
        notes.plainText,
        notes.isPinned,
        notes.isTrashed,
        notes.createdAt,
        notes.updatedAt,
        notes.revision,
      ]);
    return query.get().then((rows) => rows.map(_projectedNote).toList());
  }

  /// Live count of non-trashed notes for the home dashboard.
  Stream<int> watchActiveNoteCount() {
    return customSelect(
      'SELECT COUNT(*) AS total FROM notes WHERE is_trashed = 0',
      readsFrom: {notes},
    ).watchSingle().map((row) => row.read<int>('total'));
  }

  /// Most recently updated active notes for the home dashboard (metadata only).
  Stream<List<Note>> watchRecentNotes({int limit = 4}) {
    final query = selectOnly(notes)
      ..addColumns([
        notes.id,
        notes.notebookId,
        notes.title,
        notes.plainText,
        notes.isPinned,
        notes.isTrashed,
        notes.createdAt,
        notes.updatedAt,
        notes.revision,
      ])
      ..where(notes.isTrashed.equals(false))
      ..orderBy([
        OrderingTerm(expression: notes.updatedAt, mode: OrderingMode.desc),
        OrderingTerm(expression: notes.id, mode: OrderingMode.desc),
      ])
      ..limit(limit);
    return query.watch().map((rows) => rows.map(_projectedNote).toList());
  }

  /// Active notes whose Delta content may contain open checklist items. The
  /// SQL filter avoids loading every note body on the home dashboard.
  Stream<List<Note>> watchNotesWithOpenChecklists() {
    final query = select(notes)
      ..where(
        (row) => row.isTrashed.equals(false) & row.content.like('%unchecked%'),
      )
      ..orderBy([
        (row) =>
            OrderingTerm(expression: row.updatedAt, mode: OrderingMode.desc),
        (row) => OrderingTerm(expression: row.id, mode: OrderingMode.desc),
      ]);
    return query.watch();
  }

  /// Full rows for notes updated after [since] (or all notes when [since] is
  /// null), including [extraNoteIds] regardless of timestamp.
  Future<List<Note>> notesChangedSince(
    DateTime? since, {
    Set<int> extraNoteIds = const <int>{},
  }) {
    if (since == null) {
      return allNotes();
    }
    final query = select(notes);
    if (extraNoteIds.isEmpty) {
      query.where((row) => row.updatedAt.isBiggerThanValue(since));
    } else {
      query.where(
        (row) =>
            row.updatedAt.isBiggerThanValue(since) | row.id.isIn(extraNoteIds),
      );
    }
    return query.get();
  }

  /// Minimal note projection for tombstone/sync-mapping filtering without
  /// loading note content.
  Future<List<({int id, bool isTrashed})>> noteSyncStates() async {
    final rows = await (selectOnly(
      notes,
    )..addColumns([notes.id, notes.isTrashed])).get();
    return [
      for (final row in rows)
        if (row.read(notes.id) != null)
          (
            id: row.read(notes.id)!,
            isTrashed: row.read(notes.isTrashed) ?? false,
          ),
    ];
  }

  Future<Set<int>> allNoteIds() async {
    final rows = await (selectOnly(notes)..addColumns([notes.id])).get();
    return {
      for (final row in rows)
        if (row.read(notes.id) != null) row.read(notes.id)!,
    };
  }

  /// Lightweight rows used to detect duplicate notes during import without
  /// loading full Delta content for every existing note.
  Future<List<({String title, DateTime createdAt, String plainText})>>
  noteImportDedupRows() async {
    final rows = await (selectOnly(
      notes,
    )..addColumns([notes.title, notes.createdAt, notes.plainText])).get();
    return [
      for (final row in rows)
        (
          title: row.read(notes.title) ?? '',
          createdAt:
              row.read(notes.createdAt) ??
              DateTime.fromMillisecondsSinceEpoch(0),
          plainText: row.read(notes.plainText) ?? '',
        ),
    ];
  }

  /// Titles/ids for internal-link resolution without loading note bodies.
  Future<List<({int id, String title})>> noteTitleTargets() async {
    final rows = await (selectOnly(
      notes,
    )..addColumns([notes.id, notes.title])).get();
    return [
      for (final row in rows)
        if (row.read(notes.id) != null)
          (id: row.read(notes.id)!, title: row.read(notes.title) ?? ''),
    ];
  }

  Future<int> createNote({
    int? notebookId,
    String title = '',
    String content = emptyDeltaJson,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    final now = DateTime.now();
    return into(notes).insert(
      NotesCompanion.insert(
        notebookId: Value(notebookId),
        title: Value(title),
        content: content,
        plainText: Value(plainTextFromDeltaJson(content)),
        createdAt: Value(createdAt ?? now),
        updatedAt: Value(updatedAt ?? now),
      ),
    );
  }

  /// Creates a full copy of [noteId] with a new title.
  ///
  /// Copies content, notebook, pinned state, tags, attachments (with fresh
  /// attachment IDs and remapped inline embeds), extracted attachment text and
  /// inline-image OCR rows. Reminders and version history are intentionally
  /// not copied. The duplicate is always active (never trashed).
  Future<int?> duplicateNote(int noteId, {String? title}) async {
    return transaction(() async {
      final source = await getNote(noteId);
      if (source == null) {
        return null;
      }
      final now = DateTime.now();
      final trimmedTitle = source.title.trim();
      final requestedTitle = title?.trim();
      final duplicateTitle = requestedTitle != null && requestedTitle.isNotEmpty
          ? requestedTitle
          : AppStrings.tr(
              trimmedTitle.isEmpty ? 'Cópia' : '{title} (cópia)',
              args: {'title': trimmedTitle},
            );

      final sourceAttachments =
          await (select(attachments)
                ..where((row) => row.noteId.equals(noteId))
                ..orderBy([(row) => OrderingTerm(expression: row.createdAt)]))
              .get();
      final attachmentIdMap = <String, String>{
        for (final row in sourceAttachments) row.id: const Uuid().v4(),
      };
      final content = remapAttachmentEmbedIds(source.content, attachmentIdMap);
      final newId = await into(notes).insert(
        NotesCompanion.insert(
          notebookId: Value(source.notebookId),
          title: Value(duplicateTitle),
          content: content,
          plainText: Value(plainTextFromDeltaJson(content)),
          isPinned: Value(source.isPinned),
          isTrashed: const Value(false),
          createdAt: Value(now),
          updatedAt: Value(now),
          revision: const Value(1),
        ),
      );
      await ensureSyncId('note', newId);

      final sourceTags = await (select(
        noteTags,
      )..where((row) => row.noteId.equals(noteId))).get();
      if (sourceTags.isNotEmpty) {
        await batch((batch) {
          batch.insertAll(noteTags, [
            for (final tag in sourceTags)
              NoteTagsCompanion.insert(noteId: newId, tagId: tag.tagId),
          ]);
        });
      }

      for (final attachment in sourceAttachments) {
        final copyId = attachmentIdMap[attachment.id]!;
        await into(attachments).insert(
          AttachmentsCompanion.insert(
            id: copyId,
            noteId: newId,
            name: attachment.name,
            mimeType: attachment.mimeType,
            size: attachment.size,
            sha256: attachment.sha256,
            bytes: attachment.bytes,
            cached: Value(attachment.cached),
            lastAccessedAt: Value(attachment.lastAccessedAt),
            createdAt: Value(attachment.createdAt),
          ),
        );
        final extracted =
            await (select(attachmentTexts)
                  ..where((row) => row.attachmentId.equals(attachment.id)))
                .getSingleOrNull();
        await into(attachmentTexts).insert(
          AttachmentTextsCompanion.insert(
            attachmentId: copyId,
            noteId: newId,
            content: Value(extracted?.content ?? ''),
            status: Value(extracted?.status ?? 'pending'),
            source: Value(extracted?.source ?? ''),
            pageStarts: Value(extracted?.pageStarts ?? '[]'),
            updatedAt: Value(extracted?.updatedAt ?? now),
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }

      final sourceImageTexts = await (select(
        noteImageTexts,
      )..where((row) => row.noteId.equals(noteId))).get();
      final copiedHashes = <String>{};
      for (final row in sourceImageTexts) {
        copiedHashes.add(row.imageHash);
        await into(noteImageTexts).insert(
          NoteImageTextsCompanion.insert(
            noteId: newId,
            imageHash: row.imageHash,
            content: Value(row.content),
            status: Value(row.status),
            updatedAt: Value(row.updatedAt),
          ),
          mode: InsertMode.insertOrIgnore,
        );
      }
      for (final hash in inlineImageHashes(content)) {
        if (copiedHashes.contains(hash)) {
          continue;
        }
        await into(noteImageTexts).insert(
          NoteImageTextsCompanion.insert(noteId: newId, imageHash: hash),
          mode: InsertMode.insertOrIgnore,
        );
      }
      await _refreshImageSearchForNote(newId);
      return newId;
    });
  }

  Future<void> _refreshImageSearchForNote(int noteId) async {
    if (!ftsAvailable) {
      return;
    }
    try {
      await customStatement('DELETE FROM image_search WHERE note_id = ?', [
        noteId,
      ]);
      final rows =
          await (select(noteImageTexts)..where(
                (row) =>
                    row.noteId.equals(noteId) &
                    row.status.equals('done') &
                    row.content.isNotValue(''),
              ))
              .get();
      final body = rows
          .map((row) => row.content.trim())
          .where((text) => text.isNotEmpty)
          .join('\n');
      if (body.isNotEmpty) {
        await customStatement(
          'INSERT INTO image_search(note_id, body) VALUES (?, ?)',
          [noteId, body],
        );
      }
    } catch (_) {
      // FTS is optional; the LIKE fallback still works.
    }
  }

  Future<void> updateNoteContent(
    int id,
    String content, {
    DateTime? updatedAt,
  }) async {
    await updateNoteFields(id, content: content, updatedAt: updatedAt);
  }

  /// Updates only the note revision without touching its content/timestamp.
  Future<void> setNoteRevision(int id, int revision) {
    return (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(revision: Value(revision)),
    );
  }

  Future<void> updateNoteTitle(int id, String title) async {
    await updateNoteFields(id, title: title);
  }

  Future<void> updateNoteFields(
    int id, {
    String? title,
    String? content,
    DateTime? updatedAt,
    bool recordVersion = true,
  }) async {
    // Read, version snapshot and write must be one transaction: otherwise a
    // concurrent write between them can lose an update or record a version
    // that does not match either side of the change.
    await transaction(() async {
      final current = await getNote(id);
      if (current == null) {
        return;
      }
      final newTitle = title ?? current.title;
      final newContent = content ?? current.content;
      if (newTitle == current.title && newContent == current.content) {
        return;
      }
      if (recordVersion) {
        await recordNoteVersion(id, note: current);
      }
      await (update(notes)..where((t) => t.id.equals(id))).write(
        NotesCompanion(
          title: Value(newTitle),
          content: Value(newContent),
          plainText: Value(plainTextFromDeltaJson(newContent)),
          updatedAt: Value(updatedAt ?? DateTime.now()),
          revision: Value(current.revision + 1),
        ),
      );
    });
  }

  // ---------------------------------------------------------------------------
  // Version history
  // ---------------------------------------------------------------------------

  /// Lists historical versions without loading their content blobs; the
  /// history dialog previews metadata and loads a version only when restoring.
  Stream<List<NoteVersionSummary>> watchNoteVersionSummaries(int noteId) {
    final query = selectOnly(noteVersions)
      ..addColumns([
        noteVersions.id,
        noteVersions.noteId,
        noteVersions.title,
        noteVersions.plainText,
        noteVersions.label,
        noteVersions.isCheckpoint,
        noteVersions.createdAt,
      ])
      ..where(noteVersions.noteId.equals(noteId))
      ..orderBy([
        OrderingTerm(
          expression: noteVersions.isCheckpoint,
          mode: OrderingMode.desc,
        ),
        OrderingTerm(
          expression: noteVersions.createdAt,
          mode: OrderingMode.desc,
        ),
        OrderingTerm(expression: noteVersions.id, mode: OrderingMode.desc),
      ]);
    return query.watch().map(
      (rows) => [
        for (final row in rows)
          NoteVersionSummary(
            id: row.read(noteVersions.id)!,
            noteId: row.read(noteVersions.noteId)!,
            title: row.read(noteVersions.title) ?? '',
            plainText: row.read(noteVersions.plainText) ?? '',
            label: row.read(noteVersions.label),
            isCheckpoint: row.read(noteVersions.isCheckpoint) ?? false,
            createdAt: row.read(noteVersions.createdAt)!,
          ),
      ],
    );
  }

  Future<NoteVersion?> getNoteVersion(
    int id, {
    bool allowRemoteFetch = true,
  }) async {
    final row = await (select(
      noteVersions,
    )..where((item) => item.id.equals(id))).getSingleOrNull();
    if (row == null || row.contentCached) {
      return row;
    }
    final sha = row.contentSha256;
    if (!allowRemoteFetch || sha == null || sha.isEmpty) {
      return row;
    }
    final bytes = await _fetchRemoteBlob(sha);
    if (bytes == null) {
      return row;
    }
    final String content;
    try {
      content = utf8.decode(bytes);
    } on FormatException {
      return row;
    }
    await runInternalWrite(() async {
      await cacheNoteVersionContent(id, content);
      await enforceBlobCacheLimit();
    });
    return row.copyWith(
      content: content,
      contentCached: true,
      lastAccessedAt: Value(DateTime.now()),
    );
  }

  Stream<List<NoteVersion>> watchNoteVersions(int noteId) {
    return (select(noteVersions)
          ..where((row) => row.noteId.equals(noteId))
          ..orderBy([
            (row) => OrderingTerm(
              expression: row.isCheckpoint,
              mode: OrderingMode.desc,
            ),
            (row) => OrderingTerm(
              expression: row.createdAt,
              mode: OrderingMode.desc,
            ),
            (row) => OrderingTerm(expression: row.id, mode: OrderingMode.desc),
          ]))
        .watch();
  }

  Future<List<NoteVersion>> allNoteVersions() {
    return (select(noteVersions)..orderBy([
          (row) => OrderingTerm(
            expression: row.isCheckpoint,
            mode: OrderingMode.desc,
          ),
          (row) =>
              OrderingTerm(expression: row.createdAt, mode: OrderingMode.desc),
          (row) => OrderingTerm(expression: row.id, mode: OrderingMode.desc),
        ]))
        .get();
  }

  Future<void> deleteNoteVersions(Iterable<int> ids) async {
    final values = ids.toSet().toList();
    if (values.isEmpty) {
      return;
    }
    await (delete(noteVersions)..where((row) => row.id.isIn(values))).go();
  }

  Future<void> recordNoteVersion(int noteId, {Note? note}) async {
    final current = note ?? await getNote(noteId);
    if (current == null) {
      return;
    }
    final latest =
        await (select(noteVersions)
              ..where((row) => row.noteId.equals(noteId))
              ..orderBy([
                (row) => OrderingTerm(
                  expression: row.createdAt,
                  mode: OrderingMode.desc,
                ),
                (row) =>
                    OrderingTerm(expression: row.id, mode: OrderingMode.desc),
              ])
              ..limit(1))
            .getSingleOrNull();
    final storedContent = await dehydrateContentMedia(current.content);
    if (latest != null &&
        latest.title == current.title &&
        latest.content == storedContent) {
      return;
    }
    await into(noteVersions).insert(
      NoteVersionsCompanion.insert(
        noteId: noteId,
        title: current.title,
        content: storedContent,
        plainText: current.plainText,
        contentSha256: Value(
          sha256.convert(utf8.encode(storedContent)).toString(),
        ),
      ),
    );
    // Prune by metadata only: loading every historical copy with its full
    // content on every debounced save was a major typing-path cost.
    final versions =
        await (selectOnly(noteVersions)
              ..addColumns([noteVersions.id, noteVersions.isCheckpoint])
              ..where(noteVersions.noteId.equals(noteId))
              ..orderBy([
                OrderingTerm(
                  expression: noteVersions.createdAt,
                  mode: OrderingMode.desc,
                ),
                OrderingTerm(
                  expression: noteVersions.id,
                  mode: OrderingMode.desc,
                ),
              ]))
            .get();
    var regularKept = 0;
    final toDelete = <int>[];
    for (final old in versions) {
      if (old.read(noteVersions.isCheckpoint) == true) {
        continue;
      }
      regularKept++;
      if (regularKept > 50) {
        final id = old.read(noteVersions.id);
        if (id != null) {
          toDelete.add(id);
        }
      }
    }
    if (toDelete.isNotEmpty) {
      await (delete(noteVersions)..where((row) => row.id.isIn(toDelete))).go();
    }
  }

  /// Creates a named checkpoint for the note's current content.
  Future<NoteVersion> createNoteCheckpoint({
    required int noteId,
    required String label,
  }) async {
    final note = await getNote(noteId);
    if (note == null) {
      throw StateError(AppStrings.tr('Nota não encontrada.'));
    }
    final trimmed = label.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(label, 'label', 'must not be empty');
    }
    final storedContent = await dehydrateContentMedia(note.content);
    final id = await into(noteVersions).insert(
      NoteVersionsCompanion.insert(
        noteId: noteId,
        title: note.title,
        content: storedContent,
        plainText: note.plainText,
        contentSha256: Value(
          sha256.convert(utf8.encode(storedContent)).toString(),
        ),
        label: Value(trimmed),
        isCheckpoint: const Value(true),
      ),
    );
    return (select(
      noteVersions,
    )..where((row) => row.id.equals(id))).getSingle();
  }

  Future<void> restoreNoteVersion(NoteVersion version) async {
    final full = version.contentCached
        ? version
        : await getNoteVersion(version.id) ?? version;
    final hydrated = await hydrateContentMedia(full.content);
    await updateNoteFields(full.noteId, title: full.title, content: hydrated);
  }

  // ---------------------------------------------------------------------------
  // Content-addressed media
  // ---------------------------------------------------------------------------

  Future<String> storeMediaDataUri(String dataUri) async {
    final mimeType = dataUriMimeType(dataUri);
    final bytes = decodeDataUriBytes(dataUri);
    if (mimeType == null || bytes == null) {
      throw const FormatException('Imagem embutida inválida.');
    }
    // Identity is the canonical data URI so non-canonical inputs (whitespace,
    // padding variants) still dedupe and match what restores validate.
    final hash = mediaDataUriHash(mimeType, bytes);
    final existing = await (select(
      mediaBlobs,
    )..where((row) => row.sha256.equals(hash))).getSingleOrNull();
    if (existing != null) {
      return hash;
    }
    await into(mediaBlobs).insert(
      MediaBlobsCompanion.insert(
        sha256: hash,
        mimeType: mimeType,
        size: bytes.length,
        bytes: bytes,
      ),
      mode: InsertMode.insertOrIgnore,
    );
    return hash;
  }

  Future<void> storeMediaBlob({
    required String sha256,
    required String mimeType,
    required Uint8List bytes,
    DateTime? createdAt,
  }) {
    return into(mediaBlobs).insertOnConflictUpdate(
      MediaBlobsCompanion.insert(
        sha256: sha256,
        mimeType: mimeType,
        size: bytes.length,
        bytes: bytes,
        cached: const Value(true),
        lastAccessedAt: Value(DateTime.now()),
        createdAt: createdAt == null ? const Value.absent() : Value(createdAt),
      ),
    );
  }

  Future<void> storeMediaDataUriIfMissing(
    String sha256,
    String mimeType,
    Uint8List bytes,
  ) {
    return into(mediaBlobs).insertOnConflictUpdate(
      MediaBlobsCompanion.insert(
        sha256: sha256,
        mimeType: mimeType,
        size: bytes.length,
        bytes: bytes,
        cached: const Value(true),
        lastAccessedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<String?> getMediaDataUri(String sha256) async {
    final row = await (select(
      mediaBlobs,
    )..where((item) => item.sha256.equals(sha256))).getSingleOrNull();
    if (row == null || !row.cached || row.bytes.isEmpty) {
      return null;
    }
    return buildImageDataUri(row.mimeType, row.bytes);
  }

  Future<List<MediaBlob>> mediaBlobsForHashes(Iterable<String> hashes) async {
    final values = hashes.toSet().toList();
    if (values.isEmpty) {
      return const <MediaBlob>[];
    }
    return (select(mediaBlobs)..where((row) => row.sha256.isIn(values))).get();
  }

  Future<List<MediaBlob>> allMediaBlobs() => select(mediaBlobs).get();

  Future<void> deleteMediaBlobs(Iterable<String> hashes) async {
    final values = hashes.toSet().toList();
    if (values.isEmpty) {
      return;
    }
    await (delete(mediaBlobs)..where((row) => row.sha256.isIn(values))).go();
  }

  /// Rewrites embedded `data:image/...;base64` embeds to `fnmedia:<hash>`
  /// references, storing each blob once in [mediaBlobs].
  Future<String> dehydrateContentMedia(String content) async {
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
              final hash = await storeMediaDataUri(image);
              final nextInsert = Map<String, dynamic>.from(insert)
                ..['image'] = mediaReference(hash);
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

  /// Replaces `fnmedia:<hash>` embeds with their stored data URIs.
  Future<String> hydrateContentMedia(
    String content, {
    bool allowRemoteFetch = true,
  }) async {
    final hashes = mediaReferenceHashesInContent(content);
    if (hashes.isEmpty) {
      return content;
    }
    var rows = await mediaBlobsForHashes(hashes);
    if (allowRemoteFetch) {
      for (final row in rows) {
        if (row.cached && (row.bytes.isNotEmpty || row.size == 0)) {
          continue;
        }
        final payload = await _fetchRemoteBlob(row.sha256);
        if (payload == null) {
          continue;
        }
        final String uri;
        try {
          uri = utf8.decode(payload);
        } on FormatException {
          continue;
        }
        final raw = decodeDataUriBytes(uri);
        if (raw == null) {
          continue;
        }
        await runInternalWrite(() async {
          await cacheMediaBlobBytes(row.sha256, raw);
          await enforceBlobCacheLimit();
        });
      }
      rows = await mediaBlobsForHashes(hashes);
    }
    final dataUris = <String, String>{
      for (final row in rows)
        if (row.cached && (row.bytes.isNotEmpty || row.size == 0))
          row.sha256: buildImageDataUri(row.mimeType, row.bytes),
    };
    return hydrateMediaReferences(content, dataUris);
  }

  /// Fetches a content-addressed blob from the configured remote loader and
  /// verifies its SHA-256 and expected size before it is trusted/cached.
  Future<Uint8List?> _fetchRemoteBlob(String sha256Hex) async {
    final loader = remoteBlobLoader;
    if (loader == null) {
      return null;
    }
    try {
      final bytes = await loader(sha256Hex);
      if (bytes == null) {
        return null;
      }
      if (sha256.convert(bytes).toString() != sha256Hex) {
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> setNoteNotebook(int id, int? notebookId) {
    return (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(
        notebookId: Value(notebookId),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> togglePinned(Note note) {
    return (update(notes)..where((t) => t.id.equals(note.id))).write(
      NotesCompanion(
        isPinned: Value(!note.isPinned),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> setPinned(int id, bool pinned) {
    return (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(isPinned: Value(pinned), updatedAt: Value(DateTime.now())),
    );
  }

  Future<void> setTrashed(int id, bool trashed) {
    return (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(
        isTrashed: Value(trashed),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> _recordDeletionSideEffects(int noteId) async {
    final noteSyncId = await ensureSyncId('note', noteId);
    final remindersForNote = await (select(
      reminders,
    )..where((row) => row.noteId.equals(noteId))).get();
    for (final reminder in remindersForNote) {
      final reminderSyncId = await ensureSyncId('reminder', reminder.id);
      await recordTombstone('reminder', reminderSyncId);
      await deleteSyncMapping('reminder', reminder.id);
    }
    await recordTombstone('note', noteSyncId);
    await deleteSyncMapping('note', noteId);
  }

  Future<void> deleteNotePermanently(int id) async {
    await transaction(() async {
      final exists = await (select(
        notes,
      )..where((row) => row.id.equals(id))).getSingleOrNull();
      if (exists == null) {
        return;
      }
      await _recordDeletionSideEffects(id);
      await (delete(notes)..where((t) => t.id.equals(id))).go();
    });
  }

  Future<void> emptyTrash() async {
    await transaction(() async {
      final trashed = await (select(
        notes,
      )..where((t) => t.isTrashed.equals(true))).get();
      if (trashed.isEmpty) {
        return;
      }
      for (final note in trashed) {
        await _recordDeletionSideEffects(note.id);
      }
      await (delete(notes)..where((t) => t.isTrashed.equals(true))).go();
    });
  }

  /// Permanently deletes trashed notes whose last update is older than [cutoff].
  Future<int> purgeTrashOlderThan(DateTime cutoff) async {
    return transaction(() async {
      final rows =
          await (select(notes)..where(
                (row) =>
                    row.isTrashed.equals(true) &
                    row.updatedAt.isSmallerThanValue(cutoff),
              ))
              .get();
      for (final note in rows) {
        await _recordDeletionSideEffects(note.id);
        await (delete(notes)..where((row) => row.id.equals(note.id))).go();
      }
      return rows.length;
    });
  }

  // ---------------------------------------------------------------------------
  // Tags
  // ---------------------------------------------------------------------------

  Stream<List<Tag>> watchTags() {
    return (select(
      tags,
    )..orderBy([(t) => OrderingTerm(expression: t.name)])).watch();
  }

  Future<List<Tag>> allTags() => select(tags).get();

  Future<Tag> ensureTag(String rawName) {
    final name = rawName.trim();
    // Serialized lookup+insert: concurrent callers for the same new tag must
    // not race into the UNIQUE(name) constraint.
    return transaction(() async {
      final existing = await (select(
        tags,
      )..where((t) => t.name.equals(name))).getSingleOrNull();
      if (existing != null) {
        return existing;
      }
      await into(tags).insert(
        TagsCompanion.insert(name: name, updatedAt: Value(DateTime.now())),
        mode: InsertMode.insertOrIgnore,
      );
      return (select(tags)..where((t) => t.name.equals(name))).getSingle();
    });
  }

  Future<void> deleteTag(int id) async {
    await transaction(() async {
      final row = await (select(
        tags,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      final syncId = await ensureSyncId('tag', id);
      await (delete(tags)..where((t) => t.id.equals(id))).go();
      await recordTombstone(
        'tag',
        syncId,
        deletedAt: _deletionTombstoneTime(row?.updatedAt),
      );
      await deleteSyncMapping('tag', id);
    });
  }

  /// Deleting right after a clock-skewed future edit must still beat that
  /// edit's updatedAt on other devices.
  static DateTime _deletionTombstoneTime(DateTime? updatedAt) {
    final now = DateTime.now();
    return updatedAt != null && updatedAt.isAfter(now) ? updatedAt : now;
  }

  Stream<List<Tag>> watchNoteTags(int noteId) {
    final query =
        select(noteTags)
            .join([innerJoin(tags, tags.id.equalsExp(noteTags.tagId))])
          ..where(noteTags.noteId.equals(noteId))
          ..orderBy([OrderingTerm(expression: tags.name)]);
    return query.watch().map(
      (rows) => rows.map((row) => row.readTable(tags)).toList(),
    );
  }

  Future<List<NoteTag>> allNoteTags() => select(noteTags).get();

  Future<List<int>> noteTagsFor(int noteId) async {
    final rows = await (select(
      noteTags,
    )..where((row) => row.noteId.equals(noteId))).get();
    return rows.map((row) => row.tagId).toList();
  }

  Future<void> setNoteTags(
    int noteId,
    Iterable<int> tagIds, {
    bool touchNote = true,
  }) async {
    await transaction(() async {
      await (delete(noteTags)..where((t) => t.noteId.equals(noteId))).go();
      final unique = tagIds.toSet();
      if (unique.isNotEmpty) {
        await batch((batch) {
          batch.insertAll(
            noteTags,
            unique
                .map(
                  (tagId) =>
                      NoteTagsCompanion.insert(noteId: noteId, tagId: tagId),
                )
                .toList(),
          );
        });
      }
      if (touchNote) {
        await this.touchNote(noteId);
      }
    });
  }

  Future<void> touchNote(int id) {
    return (update(notes)..where((t) => t.id.equals(id))).write(
      NotesCompanion(updatedAt: Value(DateTime.now())),
    );
  }

  // ---------------------------------------------------------------------------
  // Attachments
  // ---------------------------------------------------------------------------

  Stream<List<Attachment>> watchAttachments(int noteId) {
    return (select(attachments)
          ..where((t) => t.noteId.equals(noteId))
          ..orderBy([(t) => OrderingTerm(expression: t.createdAt)]))
        .watch();
  }

  /// Streams attachment chips without loading the binary blobs.
  Stream<List<AttachmentMetadata>> watchAttachmentMetadata(int noteId) {
    final query = selectOnly(attachments)
      ..addColumns([
        attachments.id,
        attachments.noteId,
        attachments.name,
        attachments.mimeType,
        attachments.size,
        attachments.sha256,
        attachments.createdAt,
      ])
      ..where(attachments.noteId.equals(noteId))
      ..orderBy([OrderingTerm(expression: attachments.createdAt)]);
    return query.watch().map(
      (rows) => rows.map(_readAttachmentMetadata).toList(),
    );
  }

  Future<List<AttachmentMetadata>> allAttachmentMetadata() async {
    final query = selectOnly(attachments)
      ..addColumns([
        attachments.id,
        attachments.noteId,
        attachments.name,
        attachments.mimeType,
        attachments.size,
        attachments.sha256,
        attachments.createdAt,
      ])
      ..orderBy([OrderingTerm(expression: attachments.createdAt)]);
    return (await query.get()).map(_readAttachmentMetadata).toList();
  }

  Future<List<AttachmentMetadata>> attachmentsMetadataForNote(
    int noteId,
  ) async {
    final query = selectOnly(attachments)
      ..addColumns([
        attachments.id,
        attachments.noteId,
        attachments.name,
        attachments.mimeType,
        attachments.size,
        attachments.sha256,
        attachments.createdAt,
      ])
      ..where(attachments.noteId.equals(noteId))
      ..orderBy([OrderingTerm(expression: attachments.createdAt)]);
    return (await query.get()).map(_readAttachmentMetadata).toList();
  }

  AttachmentMetadata _readAttachmentMetadata(TypedResult row) {
    return AttachmentMetadata(
      id: row.read(attachments.id)!,
      noteId: row.read(attachments.noteId)!,
      name: row.read(attachments.name)!,
      mimeType: row.read(attachments.mimeType)!,
      size: row.read(attachments.size)!,
      sha256: row.read(attachments.sha256)!,
      createdAt: row.read(attachments.createdAt)!,
    );
  }

  Future<List<Attachment>> allAttachments() => select(attachments).get();

  Future<List<Note>> notesByIds(Iterable<int> ids) async {
    final values = ids.toSet().toList();
    if (values.isEmpty) {
      return const <Note>[];
    }
    return (select(notes)..where((row) => row.id.isIn(values))).get();
  }

  Future<List<NoteVersion>> noteVersionsForNotes(Iterable<int> noteIds) async {
    final values = noteIds.toSet().toList();
    if (values.isEmpty) {
      return const <NoteVersion>[];
    }
    return (select(
      noteVersions,
    )..where((row) => row.noteId.isIn(values))).get();
  }

  Future<List<Attachment>> attachmentsForNotes(Iterable<int> noteIds) async {
    final values = noteIds.toSet().toList();
    if (values.isEmpty) {
      return const <Attachment>[];
    }
    return (select(attachments)..where((row) => row.noteId.isIn(values))).get();
  }

  Future<List<Reminder>> remindersForNotes(Iterable<int> noteIds) async {
    final values = noteIds.toSet().toList();
    if (values.isEmpty) {
      return const <Reminder>[];
    }
    return (select(reminders)..where((row) => row.noteId.isIn(values))).get();
  }

  Future<Attachment?> getAttachment(
    String id, {
    bool allowRemoteFetch = true,
  }) async {
    var row = await (select(
      attachments,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) {
      return null;
    }
    if (row.cached && (row.bytes.isNotEmpty || row.size == 0)) {
      return row;
    }
    if (!allowRemoteFetch || row.sha256.isEmpty) {
      return row;
    }
    final bytes = await _fetchRemoteBlob(row.sha256);
    if (bytes == null) {
      return row;
    }
    await runInternalWrite(() async {
      await cacheAttachmentBytes(id, bytes);
      await enforceBlobCacheLimit();
    });
    row = await (select(
      attachments,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    return row;
  }

  Future<void> insertAttachment(
    AttachmentsCompanion attachment, {
    bool touchNote = true,
  }) async {
    await transaction(() async {
      await into(attachments).insert(attachment);
      await into(attachmentTexts).insert(
        AttachmentTextsCompanion.insert(
          attachmentId: attachment.id.value,
          noteId: attachment.noteId.value,
        ),
        mode: InsertMode.insertOrIgnore,
      );
      if (touchNote) {
        await this.touchNote(attachment.noteId.value);
      }
    });
  }

  Future<AttachmentText?> getAttachmentText(String attachmentId) {
    return (select(
      attachmentTexts,
    )..where((row) => row.attachmentId.equals(attachmentId))).getSingleOrNull();
  }

  Future<List<AttachmentText>> allAttachmentTexts() {
    return select(attachmentTexts).get();
  }

  Future<void> upsertAttachmentText({
    required String attachmentId,
    required int noteId,
    required String text,
    required String status,
    required String source,
    String pageStarts = '[]',
  }) {
    return into(attachmentTexts).insertOnConflictUpdate(
      AttachmentTextsCompanion.insert(
        attachmentId: attachmentId,
        noteId: noteId,
        content: Value(text),
        status: Value(status),
        source: Value(source),
        pageStarts: Value(pageStarts),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  /// Only notes whose content embeds inline image references, projected to
  /// id/content so startup does not load full content of text-only notes.
  Future<List<(int, String)>> notesContainingInlineImages() async {
    final rows =
        await (selectOnly(notes)
              ..addColumns([notes.id, notes.content])
              ..where(
                notes.content.like('%data:image/%') |
                    notes.content.like('%fnmedia:%'),
              ))
            .get();
    return [
      for (final row in rows)
        if (row.read(notes.id) != null)
          (row.read(notes.id)!, row.read(notes.content) ?? ''),
    ];
  }

  Future<List<String>> pendingAttachmentIds() async {
    final rows =
        await (selectOnly(attachmentTexts)
              ..addColumns([attachmentTexts.attachmentId])
              ..where(attachmentTexts.status.equals('pending')))
            .get();
    return rows
        .map((row) => row.read(attachmentTexts.attachmentId))
        .whereType<String>()
        .toSet()
        .toList();
  }

  Future<void> restoreAttachment(Attachment attachment) async {
    await transaction(() async {
      await into(attachments).insertOnConflictUpdate(
        AttachmentsCompanion.insert(
          id: attachment.id,
          noteId: attachment.noteId,
          name: attachment.name,
          mimeType: attachment.mimeType,
          size: attachment.size,
          sha256: attachment.sha256,
          bytes: attachment.bytes,
          cached: const Value(true),
          lastAccessedAt: Value(DateTime.now()),
          createdAt: Value(attachment.createdAt),
        ),
      );
      await into(attachmentTexts).insert(
        AttachmentTextsCompanion.insert(
          attachmentId: attachment.id,
          noteId: attachment.noteId,
        ),
        mode: InsertMode.insertOrIgnore,
      );
      await (delete(syncTombstones)..where(
            (row) =>
                row.entity.equals('attachment') &
                row.syncId.equals(attachment.id),
          ))
          .go();
      await touchNote(attachment.noteId);
    });
  }

  Future<void> deleteAttachment(String id) async {
    final attachment = await (select(
      attachments,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (attachment == null) {
      return;
    }
    await transaction(() async {
      // Tombstones let the deletion of an attachment propagate to other
      // devices without treating a missing attachment in a partial snapshot
      // as a deletion.
      await recordTombstone('attachment', id);
      await (delete(attachments)..where((t) => t.id.equals(id))).go();
      await touchNote(attachment.noteId);
    });
  }

  /// Deletes every user row while keeping the schema and migrations intact.
  ///
  /// Used by the "delete all data" flow after the cloud backups have been
  /// removed. The local database key is intentionally kept on native platforms
  /// so a new vault can reuse the empty database, but the emptied file is
  /// physically compacted: with `secure_delete` on, deleted pages are zeroed
  /// and `VACUUM` rebuilds the file, so erased note content does not remain
  /// recoverable from freelist/WAL pages afterwards.
  Future<void> clearAllData() async {
    await transaction(() async {
      await delete(attachments).go();
      await delete(noteVersions).go();
      await delete(mediaBlobs).go();
      await delete(noteTags).go();
      await delete(notes).go();
      await delete(notebooks).go();
      await delete(tags).go();
      await delete(noteTemplates).go();
      await delete(syncIds).go();
      await delete(syncIdAliases).go();
      await delete(appliedDeltas).go();
      await delete(syncTombstones).go();
      await delete(settings).go();
      await delete(recoveryPoints).go();
      await delete(reminders).go();
      await delete(attachmentTexts).go();
      await delete(noteImageTexts).go();
      await delete(noteConflicts).go();
      await delete(syncedBlobs).go();
      await delete(habitEntries).go();
      await delete(habits).go();
      for (final table in const [
        'note_search',
        'attachment_search',
        'image_search',
      ]) {
        try {
          await customStatement('DELETE FROM $table');
        } catch (_) {
          // FTS is optional; the table may not exist.
        }
      }
    });
    // VACUUM cannot run inside a transaction. Checkpoint first so the WAL
    // is folded into the main file, then rebuild it without free pages.
    try {
      await customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
    } catch (_) {
      // In-memory and some web executors have no WAL to checkpoint.
    }
    await customStatement('VACUUM');
  }

  /// Returns true if any user table still contains rows after a delete-all.
  Future<bool> hasAnyUserData() async {
    final row = await customSelect('''
      SELECT
        (SELECT COUNT(*) FROM notebooks) +
        (SELECT COUNT(*) FROM notes) +
        (SELECT COUNT(*) FROM tags) +
        (SELECT COUNT(*) FROM note_tags) +
        (SELECT COUNT(*) FROM attachments) +
        (SELECT COUNT(*) FROM settings) +
        (SELECT COUNT(*) FROM media_blobs) +
        (SELECT COUNT(*) FROM sync_ids) +
        (SELECT COUNT(*) FROM sync_id_aliases) +
        (SELECT COUNT(*) FROM applied_deltas) +
        (SELECT COUNT(*) FROM sync_tombstones) +
        (SELECT COUNT(*) FROM note_templates) +
        (SELECT COUNT(*) FROM note_versions) +
        (SELECT COUNT(*) FROM recovery_points) +
        (SELECT COUNT(*) FROM reminders) +
        (SELECT COUNT(*) FROM attachment_texts) +
        (SELECT COUNT(*) FROM note_image_texts) +
        (SELECT COUNT(*) FROM note_conflicts) +
        (SELECT COUNT(*) FROM habits) +
        (SELECT COUNT(*) FROM habit_entries) AS total
    ''').getSingle();
    return row.read<int>('total') > 0;
  }

  Future<int> recordNoteConflict({
    required int noteId,
    int? otherNoteId,
    required String localTitle,
    required String localContent,
    required String remoteTitle,
    required String remoteContent,
  }) {
    return into(noteConflicts).insert(
      NoteConflictsCompanion.insert(
        noteId: noteId,
        otherNoteId: Value(otherNoteId),
        localTitle: localTitle,
        localContent: localContent,
        remoteTitle: remoteTitle,
        remoteContent: remoteContent,
      ),
    );
  }

  Future<void> updateNoteConflict({
    required int id,
    int? otherNoteId,
    required String localTitle,
    required String localContent,
    required String remoteTitle,
    required String remoteContent,
  }) {
    return (update(noteConflicts)..where((row) => row.id.equals(id))).write(
      NoteConflictsCompanion(
        otherNoteId: Value(otherNoteId),
        localTitle: Value(localTitle),
        localContent: Value(localContent),
        remoteTitle: Value(remoteTitle),
        remoteContent: Value(remoteContent),
      ),
    );
  }

  Stream<List<NoteConflict>> watchNoteConflicts(int noteId) {
    return (select(noteConflicts)
          ..where((row) => row.noteId.equals(noteId) & row.resolvedAt.isNull()))
        .watch();
  }

  Future<List<NoteConflict>> unresolvedNoteConflicts(int noteId) {
    return (select(noteConflicts)
          ..where((row) => row.noteId.equals(noteId) & row.resolvedAt.isNull()))
        .get();
  }

  Future<List<NoteConflict>> allNoteConflicts() => select(noteConflicts).get();

  Future<void> deleteNoteConflict(int id) {
    return (delete(noteConflicts)..where((row) => row.id.equals(id))).go();
  }

  Future<int> unresolvedConflictCount() async {
    final row = await customSelect(
      'SELECT COUNT(*) AS total FROM note_conflicts WHERE resolved_at IS NULL',
    ).getSingle();
    return row.read<int>('total');
  }

  Stream<int> watchUnresolvedConflictCount() {
    return customSelect(
      'SELECT COUNT(*) AS total FROM note_conflicts WHERE resolved_at IS NULL',
      readsFrom: {noteConflicts},
    ).watchSingle().map((row) => row.read<int>('total'));
  }

  Future<void> resolveNoteConflict(int conflictId) {
    return (update(noteConflicts)..where((row) => row.id.equals(conflictId)))
        .write(NoteConflictsCompanion(resolvedAt: Value(DateTime.now())));
  }

  Future<void> restoreNoteConflict({
    required int conflictId,
    required bool local,
  }) async {
    final conflict = await (select(
      noteConflicts,
    )..where((row) => row.id.equals(conflictId))).getSingle();
    await updateNoteFields(
      conflict.noteId,
      title: local ? conflict.localTitle : conflict.remoteTitle,
      content: local ? conflict.localContent : conflict.remoteContent,
    );
    await resolveNoteConflict(conflictId);
  }

  Future<List<NoteImageText>> allNoteImageTexts() {
    return select(noteImageTexts).get();
  }

  Future<List<NoteImageText>> pendingNoteImageTexts() {
    return (select(
      noteImageTexts,
    )..where((row) => row.status.equals('pending'))).get();
  }

  Future<void> upsertNoteImageText({
    required int noteId,
    required String imageHash,
    required String content,
    required String status,
  }) {
    return into(noteImageTexts).insertOnConflictUpdate(
      NoteImageTextsCompanion.insert(
        noteId: noteId,
        imageHash: imageHash,
        content: Value(content),
        status: Value(status),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteNoteImageText(int noteId, String imageHash) {
    return (delete(noteImageTexts)..where(
          (row) => row.noteId.equals(noteId) & row.imageHash.equals(imageHash),
        ))
        .go();
  }

  // ---------------------------------------------------------------------------
  // Reminders
  // ---------------------------------------------------------------------------

  Stream<List<Reminder>> watchReminders(int noteId) {
    return (select(reminders)
          ..where((row) => row.noteId.equals(noteId))
          ..orderBy([(row) => OrderingTerm(expression: row.remindAt)]))
        .watch();
  }

  Future<List<Reminder>> allReminders() => select(reminders).get();

  Stream<List<Reminder>> watchAllReminders() {
    return (select(
      reminders,
    )..orderBy([(row) => OrderingTerm(expression: row.remindAt)])).watch();
  }

  Future<List<Reminder>> pendingReminders() {
    return (select(reminders)
          ..where((row) => row.done.equals(false))
          ..orderBy([(row) => OrderingTerm(expression: row.remindAt)]))
        .get();
  }

  Future<List<Reminder>> dueReminders(DateTime now) {
    return (select(reminders)
          ..where(
            (row) =>
                row.done.equals(false) &
                row.remindAt.isSmallerOrEqualValue(now),
          )
          ..orderBy([(row) => OrderingTerm(expression: row.remindAt)]))
        .get();
  }

  Future<Reminder> createReminder({
    required int noteId,
    required DateTime remindAt,
    String message = '',
    String recurrence = 'none',
  }) async {
    final now = DateTime.now();
    return transaction(() async {
      final id = await into(reminders).insert(
        RemindersCompanion.insert(
          noteId: noteId,
          remindAt: remindAt,
          message: Value(message),
          recurrence: Value(recurrence),
          updatedAt: Value(now),
        ),
      );
      await ensureSyncId('reminder', id);
      return (select(reminders)..where((row) => row.id.equals(id))).getSingle();
    });
  }

  Future<void> updateReminder({
    required int id,
    required DateTime remindAt,
    required String message,
    String? recurrence,
  }) {
    return (update(reminders)..where((row) => row.id.equals(id))).write(
      RemindersCompanion(
        remindAt: Value(remindAt),
        message: Value(message),
        done: const Value(false),
        recurrence: recurrence == null
            ? const Value.absent()
            : Value(recurrence),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> setReminderDone(int id, bool done) {
    return (update(reminders)..where((row) => row.id.equals(id))).write(
      RemindersCompanion(done: Value(done), updatedAt: Value(DateTime.now())),
    );
  }

  Future<void> deleteReminder(int id) async {
    final existing = await (select(
      reminders,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
    if (existing == null) {
      return;
    }
    final syncId = await ensureSyncId('reminder', id);
    await transaction(() async {
      await (delete(reminders)..where((row) => row.id.equals(id))).go();
      await recordTombstone('reminder', syncId);
      await deleteSyncMapping('reminder', id);
    });
  }

  // ---------------------------------------------------------------------------
  // Settings
  // ---------------------------------------------------------------------------

  Future<String?> getSetting(String key) async {
    final row = await (select(
      settings,
    )..where((t) => t.key.equals(key))).getSingleOrNull();
    return row?.value;
  }

  Stream<String?> watchSetting(String key) {
    return (select(settings)..where((t) => t.key.equals(key)))
        .watchSingleOrNull()
        .map((row) => row?.value);
  }

  Future<void> setSetting(String key, String value) {
    return into(
      settings,
    ).insertOnConflictUpdate(SettingsCompanion.insert(key: key, value: value));
  }

  Future<List<Setting>> allSettings() => select(settings).get();

  Future<String> getOrCreateDeviceId() async {
    const key = 'deviceId';
    final existing = await getSetting(key);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final id = const Uuid().v4();
    await setSetting(key, id);
    return id;
  }
}
