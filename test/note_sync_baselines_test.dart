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

  test('hashNoteState is order-independent and covers metadata', () {
    final base = NoteSyncBaselines.hashNoteState(
      title: 'T',
      content: 'C',
      tagSyncIds: const ['b', 'a'],
      attachmentSignatures: const ['2', '1'],
      notebookSyncId: 'n',
      isPinned: true,
      isTrashed: false,
    );
    final reordered = NoteSyncBaselines.hashNoteState(
      title: 'T',
      content: 'C',
      tagSyncIds: const ['a', 'b'],
      attachmentSignatures: const ['1', '2'],
      notebookSyncId: 'n',
      isPinned: true,
      isTrashed: false,
    );
    expect(base, startsWith('v2:'));
    expect(reordered, base);
    expect(
      NoteSyncBaselines.hashNoteState(title: 'T', content: 'C'),
      isNot(base),
    );
    expect(
      NoteSyncBaselines.attachmentSignature(
        id: 'i',
        sha256: 's',
        name: 'n',
        size: 2,
      ),
      'i|s|n|2',
    );
  });

  test(
    'baselines round-trip, tolerate corrupt settings and track revisions',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final baselines = NoteSyncBaselines(database);
      final updated = DateTime.utc(2026, 1, 2, 3, 4, 5);
      await baselines.saveBaselines({
        's1': NoteSyncBaseline(hash: 'v2:a', updatedAt: updated, revision: 3),
        's2': const NoteSyncBaseline(hash: 'v2:b', revision: null),
      });
      final loaded = await baselines.loadBaselines();
      expect(loaded['s1']?.revision, 3);
      expect(loaded['s1']?.updatedAt, updated);
      expect(loaded['s2']?.updatedAt, isNull);
      expect((await baselines.load())['s1'], 'v2:a');

      // Corrupt JSON is ignored instead of crashing sync.
      await database.setSetting(NoteSyncBaselines.settingKey, '{bad');
      expect(await baselines.loadBaselines(), isEmpty);

      final map = <String, NoteSyncBaseline>{};
      NoteSyncBaselines.record(map, 'x', 'v2:hash', updated, revision: 2);
      NoteSyncBaselines.record(
        map,
        'x',
        'v2:hash',
        updated.add(const Duration(days: 1)),
        revision: 1,
      );
      expect(map['x']?.revision, 2);
      NoteSyncBaselines.record(map, 'x', 'v2:hash2', updated, revision: 4);
      expect(map['x']?.hash, 'v2:hash2');
      expect(map['x']?.revision, 4);
    },
  );

  test('fillMissing seeds old notes, skips recent ones and removes stale baselines', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final old = DateTime.now().subtract(const Duration(days: 1));
    final recent = DateTime.now();
    final oldId = await database.createNote(
      title: 'Antiga',
      content: _delta('old'),
      updatedAt: old,
    );
    final recentId = await database.createNote(
      title: 'Recente',
      content: _delta('new'),
      updatedAt: recent,
    );
    await database.ensureAllSyncIds();
    await NoteSyncBaselines(database).saveBaselines({
      'stale-sync-id': const NoteSyncBaseline(hash: 'v2:stale'),
    });

    await NoteSyncBaselines(database)
        .fillMissing(stableBefore: recent.subtract(const Duration(minutes: 1)));
    final loaded = await NoteSyncBaselines(database).loadBaselines();
    expect(loaded.containsKey('stale-sync-id'), isFalse);
    final oldSync = (await database.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.localId == oldId,
    );
    final recentSync = (await database.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.localId == recentId,
    );
    expect(loaded[oldSync.syncId], isNotNull);
    expect(loaded[recentSync.syncId], isNull);
  });

  test(
    'locallyChangedNoteIds detects edits even with older timestamps',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final past = DateTime.now().subtract(const Duration(days: 2));
      final noteId = await database.createNote(
        title: 'Nota antiga',
        content: _delta('v1'),
        updatedAt: past,
      );
      await database.ensureAllSyncIds();
      final syncId = (await database.allSyncIds()).firstWhere(
        (row) => row.entity == 'note' && row.localId == noteId,
      );
      final baselines = NoteSyncBaselines(database);
      await baselines.rememberDocument(
        await SnapshotDocument.capture(database),
      );
      expect(await baselines.locallyChangedNoteIds(), isEmpty);

      await database.updateNoteContent(noteId, _delta('v2'), updatedAt: past);
      expect(await baselines.locallyChangedNoteIds(), {noteId});

      // A legacy title/content baseline still detects divergence.
      final legacyHash = NoteSyncBaselines.hashNote(
        'Nota antiga',
        _delta('v2'),
      );
      await baselines.save({syncId.syncId: legacyHash});
      expect(await baselines.locallyChangedNoteIds(), isEmpty);
      await database.updateNoteContent(noteId, _delta('v3'), updatedAt: past);
      expect(await baselines.locallyChangedNoteIds(), {noteId});
    },
  );
}
