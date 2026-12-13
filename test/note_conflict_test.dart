import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  test('records and restores a conflict between two devices', () async {
    final local = AppDatabase(NativeDatabase.memory());
    final remote = AppDatabase(NativeDatabase.memory());
    addTearDown(local.close);
    addTearDown(remote.close);

    final base = DateTime.now().toUtc();
    final localNoteId = await local.createNote(
      title: 'Nota compartilhada',
      content: _delta('versão local'),
      updatedAt: base,
    );
    final remoteNoteId = await remote.createNote(
      title: 'Nota compartilhada',
      content: _delta('versão remota'),
      updatedAt: base.add(const Duration(minutes: 1)),
    );
    final syncId = await local.ensureSyncId('note', localNoteId);
    await remote
        .into(remote.syncIds)
        .insertOnConflictUpdate(
          SyncIdsCompanion.insert(
            entity: 'note',
            localId: remoteNoteId,
            syncId: syncId,
          ),
        );
    await local.setSetting(
      'lastSyncAt',
      base.subtract(const Duration(hours: 1)).toIso8601String(),
    );

    final remoteDocument = await SnapshotDocument.capture(remote);
    final result = await SnapshotMergeService(local).merge(remoteDocument);

    expect(result.conflicts, greaterThanOrEqualTo(1));
    expect(await local.unresolvedConflictCount(), 1);
    final conflicts = await local.unresolvedNoteConflicts(localNoteId);
    expect(conflicts, hasLength(1));
    final conflict = conflicts.single;
    expect(conflict.localContent, contains('versão local'));
    expect(conflict.remoteContent, contains('versão remota'));
    expect(conflict.otherNoteId, isNot(equals(null)));

    final merged = await local.getNote(localNoteId);
    expect(merged?.content, contains('versão remota'));
    final copy = await local.getNote(conflict.otherNoteId!);
    expect(copy?.content, contains('versão local'));

    await local.restoreNoteConflict(conflictId: conflict.id, local: true);
    final restored = await local.getNote(localNoteId);
    expect(restored?.content, contains('versão local'));
    expect(await local.unresolvedConflictCount(), 0);
    expect((await local.getNote(conflict.otherNoteId!)) != null, isTrue);
  });

  test('resolves a conflict without changing the current note', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota',
      content: _delta('atual'),
    );
    final conflictId = await database.recordNoteConflict(
      noteId: noteId,
      localTitle: 'Nota',
      localContent: _delta('local'),
      remoteTitle: 'Nota',
      remoteContent: _delta('remota'),
    );

    expect(await database.unresolvedConflictCount(), 1);
    expect(await database.watchUnresolvedConflictCount().first, 1);
    await database.resolveNoteConflict(conflictId);
    expect(await database.watchUnresolvedConflictCount().first, 0);
    expect(await database.unresolvedConflictCount(), 0);
    expect((await database.getNote(noteId))?.content, contains('atual'));
  });
}
