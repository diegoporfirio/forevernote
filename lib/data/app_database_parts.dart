part of 'app_database.dart';

// Sections of AppDatabase extracted as extensions. Living in the
// same library (part file) keeps access to private members while
// shrinking the main database file; call sites are unchanged
// because extensions apply transparently on AppDatabase receivers.

extension AppDatabaseTemplates on AppDatabase {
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
      final row = await (select(
        noteTemplates,
      )..where((row) => row.id.equals(id))).getSingleOrNull();
      final syncId = await ensureSyncId('template', id);
      await (delete(noteTemplates)..where((row) => row.id.equals(id))).go();
      await recordTombstone(
        'template',
        syncId,
        deletedAt: AppDatabase._deletionTombstoneTime(row?.updatedAt),
      );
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
}

extension AppDatabaseAppliedDeltas on AppDatabase {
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

  /// Records deltas already reflected in a restored snapshot (by Drive file
  /// ID). Names are resolved later from the Drive listing when needed.
  Future<void> recordAppliedDeltaIds(Iterable<String> fileIds) async {
    final ids = fileIds.where((id) => id.isNotEmpty).toSet();
    if (ids.isEmpty) {
      return;
    }
    await batch((batch) {
      batch.insertAll(appliedDeltas, [
        for (final id in ids)
          AppliedDeltasCompanion.insert(fileId: id, fileName: ''),
      ], mode: InsertMode.insertOrIgnore);
    });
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
}

/// Lightweight recovery point row without its compressed snapshot BLOB.
class RecoveryPointMetadata {
  const RecoveryPointMetadata({
    required this.id,
    required this.createdAt,
    required this.reason,
    required this.noteCount,
    required this.attachmentCount,
  });

  final int id;
  final DateTime createdAt;
  final String reason;
  final int noteCount;
  final int attachmentCount;
}

extension AppDatabaseRecoveryPoints on AppDatabase {
  // Recovery points
  // ---------------------------------------------------------------------------

  Stream<List<RecoveryPoint>> watchRecoveryPoints() {
    return (select(recoveryPoints)..orderBy([
          (row) =>
              OrderingTerm(expression: row.createdAt, mode: OrderingMode.desc),
        ]))
        .watch();
  }

  Stream<List<RecoveryPointMetadata>> watchRecoveryPointMetadata() {
    final query = selectOnly(recoveryPoints)
      ..addColumns([
        recoveryPoints.id,
        recoveryPoints.createdAt,
        recoveryPoints.reason,
        recoveryPoints.noteCount,
        recoveryPoints.attachmentCount,
      ])
      ..orderBy([
        OrderingTerm(
          expression: recoveryPoints.createdAt,
          mode: OrderingMode.desc,
        ),
        OrderingTerm(expression: recoveryPoints.id, mode: OrderingMode.desc),
      ]);
    return query.watch().map(
      (rows) => rows
          .map(
            (row) => RecoveryPointMetadata(
              id: row.read(recoveryPoints.id)!,
              createdAt: row.read(recoveryPoints.createdAt)!,
              reason: row.read(recoveryPoints.reason) ?? '',
              noteCount: row.read(recoveryPoints.noteCount) ?? 0,
              attachmentCount: row.read(recoveryPoints.attachmentCount) ?? 0,
            ),
          )
          .toList(),
    );
  }

  Future<List<RecoveryPoint>> allRecoveryPoints() {
    return (select(recoveryPoints)..orderBy([
          (row) =>
              OrderingTerm(expression: row.createdAt, mode: OrderingMode.desc),
        ]))
        .get();
  }

  Future<RecoveryPoint?> getRecoveryPoint(int id) {
    return (select(
      recoveryPoints,
    )..where((row) => row.id.equals(id))).getSingleOrNull();
  }

  Future<RecoveryPoint> addRecoveryPoint({
    required String reason,
    required Uint8List data,
    required int noteCount,
    required int attachmentCount,
    int keep = 5,
  }) async {
    final effectiveKeep = keep < 1 ? 1 : keep;
    return transaction(() async {
      final id = await into(recoveryPoints).insert(
        RecoveryPointsCompanion.insert(
          reason: reason,
          data: data,
          noteCount: Value(noteCount),
          attachmentCount: Value(attachmentCount),
        ),
      );
      final rows =
          await (selectOnly(recoveryPoints)
                ..addColumns([recoveryPoints.id])
                ..orderBy([
                  OrderingTerm(
                    expression: recoveryPoints.createdAt,
                    mode: OrderingMode.desc,
                  ),
                  OrderingTerm(
                    expression: recoveryPoints.id,
                    mode: OrderingMode.desc,
                  ),
                ]))
              .get();
      final keepIds = <int>[];
      for (final row in rows.take(effectiveKeep)) {
        final rowId = row.read(recoveryPoints.id);
        if (rowId != null) {
          keepIds.add(rowId);
        }
      }
      if (keepIds.isNotEmpty) {
        await (delete(
          recoveryPoints,
        )..where((row) => row.id.isNotIn(keepIds))).go();
      }
      return (select(
        recoveryPoints,
      )..where((row) => row.id.equals(id))).getSingle();
    });
  }

  Future<void> deleteRecoveryPoint(int id) {
    return (delete(recoveryPoints)..where((row) => row.id.equals(id))).go();
  }

  // ---------------------------------------------------------------------------
}
