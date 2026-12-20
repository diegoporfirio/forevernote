import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:uuid/uuid.dart';

import '../core/delta_utils.dart';
import '../l10n/app_strings.dart';
import '../services/search/page_start.dart';
import '../services/search/search_text.dart';
import '../services/search/search_fts_query.dart';
import 'tables.dart';

part 'app_database.g.dart';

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
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  AppDatabase.defaults()
    : super(
        driftDatabase(
          name: 'forevernote',
          web: DriftWebOptions(
            sqlite3Wasm: Uri.parse('sqlite3.wasm'),
            driftWorker: Uri.parse('drift_worker.js'),
          ),
        ),
      );

  static const String welcomeNotebookSyncId =
      '00000000-0000-4000-8000-000000000001';
  static const String welcomeNoteSyncId =
      '00000000-0000-4000-8000-000000000002';

  @override
  int get schemaVersion => 15;

  /// Set by [SearchIndexService] after FTS5 is verified on this database.
  bool ftsAvailable = false;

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
    if (!_localTableUpdates.isClosed) {
      await _localTableUpdates.close();
    }
    await super.close();
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) async {
      await migrator.createAll();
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
  // Note templates
  // ---------------------------------------------------------------------------

  Stream<List<NoteTemplate>> watchTemplates() {
    return (select(
      noteTemplates,
    )..orderBy([(row) => OrderingTerm(expression: row.name)])).watch();
  }

  Future<List<NoteTemplate>> allTemplates() => select(noteTemplates).get();

  Future<int> createTemplate({
    required String name,
    required String title,
    required String content,
  }) {
    return transaction(() async {
      final id = await into(noteTemplates).insert(
        NoteTemplatesCompanion.insert(
          name: name.trim(),
          title: Value(title),
          content: content,
          plainText: Value(plainTextFromDeltaJson(content)),
          updatedAt: Value(DateTime.now()),
        ),
      );
      await ensureSyncId('template', id);
      return id;
    });
  }

  Future<void> updateTemplate(
    int id, {
    required String name,
    required String title,
    required String content,
  }) {
    return (update(noteTemplates)..where((row) => row.id.equals(id))).write(
      NoteTemplatesCompanion(
        name: Value(name.trim()),
        title: Value(title),
        content: Value(content),
        plainText: Value(plainTextFromDeltaJson(content)),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteTemplate(int id) async {
    await transaction(() async {
      final syncId = await ensureSyncId('template', id);
      await (delete(noteTemplates)..where((row) => row.id.equals(id))).go();
      await recordTombstone('template', syncId);
      await deleteSyncMapping('template', id);
    });
  }

  Future<void> ensureDefaultTemplates() async {
    final existing = await (select(noteTemplates)..limit(1)).get();
    if (existing.isNotEmpty) {
      return;
    }
    for (final template in _defaultTemplates()) {
      await createTemplate(
        name: template.$1,
        title: template.$2,
        content: template.$3,
      );
    }
  }

  static List<(String, String, String)> _defaultTemplates() {
    String delta(List<Map<String, dynamic>> ops) => jsonEncode(ops);
    return [
      (
        AppStrings.tr('Reunião'),
        AppStrings.tr('Reunião'),
        delta([
          {'insert': AppStrings.tr('Data: ')},
          {'insert': '\n'},
          {'insert': AppStrings.tr('Participantes: ')},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('Pauta')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n'},
          {'insert': '- '},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('Decisões')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('Próximos passos')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n'},
        ]),
      ),
      (
        AppStrings.tr('Diário'),
        AppStrings.tr('Diário de hoje'),
        delta([
          {'insert': AppStrings.tr('Como foi o dia?')},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('O que deu certo')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('O que pode melhorar')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('Gratidão')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n'},
        ]),
      ),
      (
        AppStrings.tr('Ideia'),
        AppStrings.tr('Nova ideia'),
        delta([
          {'insert': AppStrings.tr('Qual é a ideia?')},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('Por que importa')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n\n'},
          {'insert': AppStrings.tr('Próximo passo')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': '- '},
          {'insert': '\n'},
        ]),
      ),
      (
        AppStrings.tr('Checklist'),
        AppStrings.tr('Checklist'),
        delta([
          {'insert': AppStrings.tr('Para fazer')},
          {
            'insert': '\n',
            'attributes': {'header': 2},
          },
          {'insert': AppStrings.tr('Primeiro item')},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
          {'insert': AppStrings.tr('Segundo item')},
          {
            'insert': '\n',
            'attributes': {'list': 'unchecked'},
          },
        ]),
      ),
    ];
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
    final notebookRows = await allNotebooks();
    final noteRows = await allNotes();
    final tagRows = await allTags();
    final reminderRows = await allReminders();
    final templateRows = await allTemplates();
    await _ensureEntitySyncIds('notebook', notebookRows.map((row) => row.id));
    await _ensureEntitySyncIds('note', noteRows.map((row) => row.id));
    await _ensureEntitySyncIds('tag', tagRows.map((row) => row.id));
    await _ensureEntitySyncIds('reminder', reminderRows.map((row) => row.id));
    await _ensureEntitySyncIds('template', templateRows.map((row) => row.id));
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
  // Applied sync deltas (by Drive file ID) and sync ID aliases
  // ---------------------------------------------------------------------------

  Future<List<AppliedDelta>> allAppliedDeltas() => select(appliedDeltas).get();

  Future<Set<String>> appliedDeltaIds() async {
    final rows = await select(appliedDeltas).get();
    return rows.map((row) => row.fileId).toSet();
  }

  Future<void> recordAppliedDelta({
    required String fileId,
    required String fileName,
  }) {
    return into(appliedDeltas).insertOnConflictUpdate(
      AppliedDeltasCompanion.insert(
        fileId: fileId,
        fileName: fileName,
        appliedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> deleteAppliedDeltas(Iterable<String> fileIds) async {
    final ids = fileIds.toSet();
    if (ids.isEmpty) {
      return;
    }
    await (delete(appliedDeltas)..where((row) => row.fileId.isIn(ids))).go();
  }

  Future<void> clearAppliedDeltas() => delete(appliedDeltas).go();

  Future<List<SyncIdAliase>> allSyncIdAliases() => select(syncIdAliases).get();

  /// First alias wins: once a retired ID resolves to a canonical ID, later
  /// merges must not silently re-point it.
  Future<void> recordSyncIdAlias({
    required String entity,
    required String retiredSyncId,
    required String canonicalSyncId,
  }) {
    return into(syncIdAliases).insert(
      SyncIdAliasesCompanion.insert(
        entity: entity,
        retiredSyncId: retiredSyncId,
        canonicalSyncId: canonicalSyncId,
      ),
      mode: InsertMode.insertOrIgnore,
    );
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

  Future<int> ensureNotebook(String rawName) async {
    final name = rawName.trim().isEmpty ? 'Importadas' : rawName.trim();
    final existing = await (select(
      notebooks,
    )..where((t) => t.name.equals(name))).getSingleOrNull();
    if (existing != null) {
      return existing.id;
    }
    return createNotebook(name);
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
    final statement = select(notes);
    if (notebookId != null) {
      statement.where((t) => t.notebookId.equals(notebookId));
    } else if (noNotebook) {
      statement.where((t) => t.notebookId.isNull());
    }
    if (tagId != null) {
      final taggedNotes = selectOnly(noteTags)
        ..addColumns([noteTags.noteId])
        ..where(noteTags.tagId.equals(tagId));
      statement.where((t) => t.id.isInQuery(taggedNotes));
    } else if (noTag) {
      final taggedNotes = selectOnly(noteTags)..addColumns([noteTags.noteId]);
      statement.where((t) => t.id.isNotInQuery(taggedNotes));
    }
    if (hasAttachments) {
      final withAttachments = selectOnly(attachments)
        ..addColumns([attachments.noteId]);
      statement.where((t) => t.id.isInQuery(withAttachments));
    }
    if (overdueReminder) {
      final overdue = selectOnly(reminders)
        ..addColumns([reminders.noteId])
        ..where(
          reminders.done.equals(false) &
              reminders.remindAt.isSmallerOrEqualValue(DateTime.now()),
        );
      statement.where((t) => t.id.isInQuery(overdue));
    }
    if (updatedWithinDays != null && updatedWithinDays > 0) {
      final cutoff = DateTime.now().subtract(Duration(days: updatedWithinDays));
      statement.where((t) => t.updatedAt.isBiggerOrEqualValue(cutoff));
    }
    statement.where((t) => t.isTrashed.equals(trashed));
    if (pinnedOnly) {
      statement.where((t) => t.isPinned.equals(true));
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
        statement.where(
          (t) =>
              t.title.like(likePattern, escapeChar: '\\') |
              t.plainText.like(likePattern, escapeChar: '\\') |
              t.id.isInQuery(matchingAttachments) |
              t.id.isInQuery(matchingImages),
        );
      }
    }
    statement.orderBy([
      (t) => OrderingTerm(expression: t.isPinned, mode: OrderingMode.desc),
      ...switch (sort) {
        NoteSortOrder.updatedDesc => [
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.desc),
        ],
        NoteSortOrder.updatedAsc => [
          (t) => OrderingTerm(expression: t.updatedAt, mode: OrderingMode.asc),
        ],
        NoteSortOrder.createdDesc => [
          (t) => OrderingTerm(expression: t.createdAt, mode: OrderingMode.desc),
        ],
        NoteSortOrder.titleAsc => [
          (t) => OrderingTerm(expression: t.title, mode: OrderingMode.asc),
        ],
      },
    ]);
    return statement.watch();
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
        'SELECT n.* FROM notes n WHERE ${conditions.join(' AND ')} '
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
    ).watch().map((rows) => rows.map((row) => notes.map(row.data)).toList());
  }

  Future<SearchMatch?> findSearchMatch(int noteId, String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final note = await getNote(noteId);
    if (note == null) {
      return null;
    }
    final titleMatch = buildSearchMatch(
      text: note.title,
      query: trimmed,
      source: SearchMatchSource.note,
    );
    if (titleMatch != null) {
      return titleMatch;
    }
    final bodyMatch = buildSearchMatch(
      text: note.plainText,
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
    final statement = select(notes)
      ..where(
        (row) =>
            row.isTrashed.equals(false) &
            row.plainText.like(pattern, escapeChar: r'\'),
      );
    if (excludeNoteId != null) {
      statement.where((row) => row.id.isNotValue(excludeNoteId));
    }
    statement.orderBy([
      (row) => OrderingTerm(expression: row.updatedAt, mode: OrderingMode.desc),
    ]);
    return statement.watch();
  }

  Future<Note?> getNote(int id) {
    return (select(notes)..where((t) => t.id.equals(id))).getSingleOrNull();
  }

  Future<List<Note>> allNotes() => select(notes).get();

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

  Future<void> updateNoteContent(
    int id,
    String content, {
    DateTime? updatedAt,
  }) async {
    await updateNoteFields(id, content: content, updatedAt: updatedAt);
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
        await recordNoteVersion(id);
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
  // Recovery points
  // ---------------------------------------------------------------------------

  Stream<List<RecoveryPoint>> watchRecoveryPoints() {
    return (select(recoveryPoints)..orderBy([
          (row) =>
              OrderingTerm(expression: row.createdAt, mode: OrderingMode.desc),
        ]))
        .watch();
  }

  Future<List<RecoveryPoint>> allRecoveryPoints() {
    return (select(recoveryPoints)..orderBy([
          (row) =>
              OrderingTerm(expression: row.createdAt, mode: OrderingMode.desc),
        ]))
        .get();
  }

  Future<RecoveryPoint> addRecoveryPoint({
    required String reason,
    required Uint8List data,
    required int noteCount,
    required int attachmentCount,
    int keep = 5,
  }) async {
    final id = await into(recoveryPoints).insert(
      RecoveryPointsCompanion.insert(
        reason: reason,
        data: data,
        noteCount: Value(noteCount),
        attachmentCount: Value(attachmentCount),
      ),
    );
    final rows =
        await (select(recoveryPoints)..orderBy([
              (row) => OrderingTerm(
                expression: row.createdAt,
                mode: OrderingMode.desc,
              ),
              (row) =>
                  OrderingTerm(expression: row.id, mode: OrderingMode.desc),
            ]))
            .get();
    for (final old in rows.skip(keep)) {
      await (delete(
        recoveryPoints,
      )..where((row) => row.id.equals(old.id))).go();
    }
    return (select(
      recoveryPoints,
    )..where((row) => row.id.equals(id))).getSingle();
  }

  Future<void> deleteRecoveryPoint(int id) {
    return (delete(recoveryPoints)..where((row) => row.id.equals(id))).go();
  }

  // ---------------------------------------------------------------------------
  // Version history
  // ---------------------------------------------------------------------------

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

  Future<void> recordNoteVersion(int noteId) async {
    final note = await getNote(noteId);
    if (note == null) {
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
    final storedContent = await dehydrateContentMedia(note.content);
    if (latest != null &&
        latest.title == note.title &&
        latest.content == storedContent) {
      return;
    }
    await into(noteVersions).insert(
      NoteVersionsCompanion.insert(
        noteId: noteId,
        title: note.title,
        content: storedContent,
        plainText: note.plainText,
      ),
    );
    final versions =
        await (select(noteVersions)
              ..where((row) => row.noteId.equals(noteId))
              ..orderBy([
                (row) => OrderingTerm(
                  expression: row.createdAt,
                  mode: OrderingMode.desc,
                ),
                (row) =>
                    OrderingTerm(expression: row.id, mode: OrderingMode.desc),
              ]))
            .get();
    var regularKept = 0;
    for (final old in versions) {
      if (old.isCheckpoint) {
        continue;
      }
      regularKept++;
      if (regularKept > 50) {
        await (delete(
          noteVersions,
        )..where((row) => row.id.equals(old.id))).go();
      }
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
        label: Value(trimmed),
        isCheckpoint: const Value(true),
      ),
    );
    return (select(
      noteVersions,
    )..where((row) => row.id.equals(id))).getSingle();
  }

  Future<void> restoreNoteVersion(NoteVersion version) async {
    final hydrated = await hydrateContentMedia(version.content);
    await updateNoteFields(
      version.noteId,
      title: version.title,
      content: hydrated,
    );
  }

  // ---------------------------------------------------------------------------
  // Content-addressed media
  // ---------------------------------------------------------------------------

  Future<String> storeMediaDataUri(String dataUri) async {
    final hash = inlineImageHash(dataUri);
    final existing = await (select(
      mediaBlobs,
    )..where((row) => row.sha256.equals(hash))).getSingleOrNull();
    if (existing != null) {
      return hash;
    }
    final mimeType = dataUriMimeType(dataUri);
    final bytes = decodeDataUriBytes(dataUri);
    if (mimeType == null || bytes == null) {
      throw const FormatException('Imagem embutida inválida.');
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
        createdAt: createdAt == null ? const Value.absent() : Value(createdAt),
      ),
    );
  }

  Future<String?> getMediaDataUri(String sha256) async {
    final row = await (select(
      mediaBlobs,
    )..where((item) => item.sha256.equals(sha256))).getSingleOrNull();
    if (row == null) {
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
  Future<String> hydrateContentMedia(String content) async {
    final hashes = mediaReferenceHashesInContent(content);
    if (hashes.isEmpty) {
      return content;
    }
    final rows = await mediaBlobsForHashes(hashes);
    final dataUris = <String, String>{
      for (final row in rows)
        row.sha256: buildImageDataUri(row.mimeType, row.bytes),
    };
    return hydrateMediaReferences(content, dataUris);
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

  Future<Tag> ensureTag(String rawName) async {
    final name = rawName.trim();
    final existing = await (select(
      tags,
    )..where((t) => t.name.equals(name))).getSingleOrNull();
    if (existing != null) {
      return existing;
    }
    final id = await into(tags).insert(
      TagsCompanion.insert(name: name, updatedAt: Value(DateTime.now())),
    );
    return (select(tags)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<void> deleteTag(int id) async {
    await transaction(() async {
      final syncId = await ensureSyncId('tag', id);
      await (delete(tags)..where((t) => t.id.equals(id))).go();
      await recordTombstone('tag', syncId);
      await deleteSyncMapping('tag', id);
    });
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

  Future<Attachment?> getAttachment(String id) {
    return (select(
      attachments,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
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

  Future<List<Attachment>> attachmentsNeedingText() async {
    final rows =
        await (selectOnly(attachmentTexts)
              ..addColumns([attachmentTexts.attachmentId])
              ..where(attachmentTexts.status.equals('pending')))
            .get();
    final ids = rows
        .map((row) => row.read(attachmentTexts.attachmentId))
        .whereType<String>()
        .toSet();
    if (ids.isEmpty) {
      return const <Attachment>[];
    }
    return (select(attachments)..where((row) => row.id.isIn(ids))).get();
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
        (SELECT COUNT(*) FROM note_conflicts) AS total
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
