import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/sync/note_sync_baselines.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

Future<Note> _noteByTitle(AppDatabase db, String title) async {
  return (await db.allNotes()).firstWhere((note) => note.title == title);
}

void main() {
  test(
    'keeps a local edit without conflict while the remote is at baseline',
    () async {
      final remote = AppDatabase(NativeDatabase.memory());
      final local = AppDatabase(NativeDatabase.memory());
      addTearDown(remote.close);
      addTearDown(local.close);

      await remote.createNote(
        title: 'Nota estável',
        content: _delta('versão sincronizada'),
      );
      await SnapshotMergeService(local)
          .merge(await SnapshotDocument.capture(remote));
      final localNote = await _noteByTitle(local, 'Nota estável');
      await local.updateNoteContent(localNote.id, _delta('editada só aqui'));

      final result = await SnapshotMergeService(local)
          .merge(await SnapshotDocument.capture(remote));

      expect(result.conflicts, 0);
      expect(await local.unresolvedConflictCount(), 0);
      final current = await local.getNote(localNote.id);
      expect(current?.content, contains('editada só aqui'));
    },
  );

  test(
    'applies a remote edit without conflict when only remote changed',
    () async {
      final remote = AppDatabase(NativeDatabase.memory());
      final local = AppDatabase(NativeDatabase.memory());
      addTearDown(remote.close);
      addTearDown(local.close);

      final remoteNoteId = await remote.createNote(
        title: 'Nota remota',
        content: _delta('versão sincronizada'),
      );
      await SnapshotMergeService(local)
          .merge(await SnapshotDocument.capture(remote));
      final localNote = await _noteByTitle(local, 'Nota remota');
      final originalUpdatedAt = (await remote.getNote(remoteNoteId))!.updatedAt;

      // Same timestamp as the local copy: the old heuristic treated equal
      // timestamps with different contents as a conflict.
      await remote.updateNoteContent(
        remoteNoteId,
        _delta('editada só na nuvem'),
        updatedAt: originalUpdatedAt,
      );
      final result = await SnapshotMergeService(local)
          .merge(await SnapshotDocument.capture(remote));

      expect(result.conflicts, 0);
      expect(await local.unresolvedConflictCount(), 0);
      expect(
        (await local.getNote(localNote.id))?.content,
        contains('editada só na nuvem'),
      );
    },
  );

  test('concurrent edits from both sides still create a conflict', () async {
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);

    final remoteNoteId = await remote.createNote(
      title: 'Nota concorrente',
      content: _delta('base'),
    );
    await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));
    await SnapshotMergeService(remote)
        .merge(await SnapshotDocument.capture(local));
    final localNote = await _noteByTitle(local, 'Nota concorrente');

    await remote.updateNoteContent(remoteNoteId, _delta('editada remota'));
    await local.updateNoteContent(localNote.id, _delta('editada local'));

    final result = await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));

    expect(result.conflicts, 1);
    expect(await local.unresolvedConflictCount(), 1);
  });

  test('remote deletion is not a conflict when local is at baseline', () async {
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);

    final remoteNoteId = await remote.createNote(
      title: 'Nota apagada na nuvem',
      content: _delta('conteúdo'),
    );
    await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));
    await remote.deleteNotePermanently(remoteNoteId);

    final result = await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));

    expect(result.conflicts, 0);
    expect(await local.unresolvedConflictCount(), 0);
    final notes = await local.allNotes();
    expect(notes.where((note) => note.title.contains('preservada')), isEmpty);
  });

  test('remembered baseline matches notes with inline images', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);

    final remoteNoteId = await remote.createNote(
      title: 'Nota com imagem',
      content: jsonEncode([
        {'insert': 'foto\n'},
        {
          'insert': {'image': tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));
    // Simulate the upload path: the baseline is remembered from the captured
    // document, whose note content stores dehydrated `fnmedia:` references.
    await NoteSyncBaselines(local)
        .rememberDocument(await SnapshotDocument.capture(local));

    await remote.updateNoteContent(remoteNoteId, _delta('editada'));
    final result = await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));

    expect(result.conflicts, 0);
    expect(await local.unresolvedConflictCount(), 0);
    final note = await _noteByTitle(local, 'Nota com imagem');
    expect(note.plainText, contains('editada'));
  });

  test(
    'sync baselines and own snapshot marker do not travel in backups',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await database.setSetting(NoteSyncBaselines.settingKey, '{"id":"hash"}');
      await database.setSetting(
        NoteSyncBaselines.updatedAtSettingKey,
        '{"id":"2026-01-01T10:00:00.000Z"}',
      );
      await database.setSetting(
        NoteSyncBaselines.revisionSettingKey,
        '{"id":"2"}',
      );
      await database.setSetting('lastOwnSnapshotId', 'own-snapshot');

      final snapshot = await SnapshotDocument.capture(database);
      final keys = snapshot.settings
          .map((row) => row['key'])
          .whereType<String>()
          .toSet();

      expect(keys, isNot(contains(NoteSyncBaselines.settingKey)));
      expect(keys, isNot(contains(NoteSyncBaselines.updatedAtSettingKey)));
      expect(keys, isNot(contains(NoteSyncBaselines.revisionSettingKey)));
      expect(keys, isNot(contains('lastOwnSnapshotId')));
    },
  );
}
