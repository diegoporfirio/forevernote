import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

const _tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

String _imageDelta(String text) => jsonEncode([
  {'insert': '$text\n'},
  {
    'insert': {'image': _tinyPng},
  },
  {'insert': '\n'},
]);

void main() {
  test('saves the previous version before each change', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final id = await database.createNote(
      title: 'Original',
      content: _delta('primeira versão'),
    );
    await database.updateNoteFields(
      id,
      title: 'Editada',
      content: _delta('segunda versão'),
    );

    final versions = await database.allNoteVersions();
    expect(versions, hasLength(1));
    expect(versions.single.noteId, id);
    expect(versions.single.title, 'Original');
    expect(versions.single.plainText, contains('primeira versão'));
  });

  test(
    'lists version summaries without content and loads full rows on demand',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      final id = await database.createNote(
        title: 'Original',
        content: _delta('primeira versão'),
      );
      await database.createNoteCheckpoint(noteId: id, label: 'Marco');
      await database.updateNoteFields(
        id,
        title: 'Editada',
        content: _delta('segunda versão'),
      );

      final summaries = await database.watchNoteVersionSummaries(id).first;
      expect(summaries, hasLength(1));
      final summary = summaries.single;
      expect(summary.title, 'Original');
      expect(summary.plainText, contains('primeira versão'));
      expect(summary.label, 'Marco');
      expect(summary.isCheckpoint, isTrue);

      final full = await database.getNoteVersion(summary.id);
      expect(full, isNotNull);
      expect(full!.content, contains('primeira versão'));

      final targets = await database.noteTitleTargets();
      expect(targets, contains((id: id, title: 'Editada')));
      expect(await database.allNoteIds(), contains(id));
      final dedup = await database.noteImportDedupRows();
      expect(dedup.map((row) => row.title), contains('Editada'));
      expect(
        dedup.singleWhere((row) => row.title == 'Editada').plainText,
        contains('segunda versão'),
      );
    },
  );

  test('does not duplicate a version when nothing changed', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final id = await database.createNote(
      title: 'Sem mudanças',
      content: _delta('texto'),
    );
    await database.updateNoteFields(
      id,
      title: 'Sem mudanças',
      content: _delta('texto'),
    );

    expect(await database.allNoteVersions(), isEmpty);
  });

  test('limits history to 50 versions per note', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final id = await database.createNote(
      title: 'Muitas edições',
      content: _delta('versão 0'),
    );
    for (var index = 1; index <= 55; index++) {
      await database.updateNoteContent(id, _delta('versão $index'));
    }

    final versions = await database.allNoteVersions();
    expect(versions, hasLength(50));
  });

  test('restoring a version saves the current state first', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final id = await database.createNote(
      title: 'Nota',
      content: _delta('antiga'),
    );
    await database.updateNoteContent(id, _delta('atual'));
    final versions = await database.allNoteVersions();
    final previous = versions.single;

    await database.updateNoteFields(
      id,
      title: previous.title,
      content: previous.content,
    );

    final note = await database.getNote(id);
    expect(note?.plainText, contains('antiga'));
    final updatedVersions = await database.allNoteVersions();
    expect(updatedVersions, hasLength(2));
    expect(updatedVersions.first.plainText, contains('atual'));
  });

  test(
    'a v4 snapshot carries the version history to another database',
    () async {
      final source = AppDatabase(NativeDatabase.memory());
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(target.close);

      final id = await source.createNote(
        title: 'Com histórico',
        content: _delta('v1'),
      );
      await source.updateNoteContent(id, _delta('v2'));

      final snapshot = await SnapshotDocument.capture(source);
      expect(snapshot.noteVersions, hasLength(1));
      await snapshot.restoreInto(target);

      final restored = await target.allNoteVersions();
      expect(restored, hasLength(1));
      expect(restored.single.plainText, contains('v1'));
    },
  );

  test(
    'history checkpoints share one media blob instead of duplicating images',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final id = await database.createNote(
        title: 'Com imagem',
        content: _imageDelta('v1'),
      );
      for (var index = 2; index <= 6; index++) {
        await database.updateNoteContent(id, _imageDelta('v$index'));
      }

      final versions = await database.allNoteVersions();
      expect(versions, hasLength(5));
      for (final version in versions) {
        expect(version.content, contains(mediaReferencePrefix));
        expect(version.content, isNot(contains('data:image')));
      }
      final hash = inlineImageHash(_tinyPng);
      final blobs = await database.mediaBlobsForHashes([hash]);
      expect(blobs, hasLength(1));
      expect(blobs.single.bytes, decodeDataUriBytes(_tinyPng));

      final previous = versions.last;
      await database.restoreNoteVersion(previous);
      final restored = await database.getNote(id);
      expect(restored?.content, contains(_tinyPng));
      expect(restored?.content, isNot(contains(mediaReferencePrefix)));
    },
  );

  test('snapshots store media once and hydrate notes on restore', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);
    final id = await source.createNote(
      title: 'Snapshot com mídia',
      content: _imageDelta('v1'),
    );
    await source.updateNoteContent(id, _imageDelta('v2'));

    final snapshot = await SnapshotDocument.capture(source);
    expect(snapshot.schemaVersion, SnapshotDocument.currentSchemaVersion);
    expect(snapshot.media, hasLength(1));
    final snapshotNote = snapshot.notes.singleWhere(
      (row) => row['title'] == 'Snapshot com mídia',
    );
    expect(snapshotNote['content'], contains(mediaReferencePrefix));
    final snapshotVersion = snapshot.noteVersions.singleWhere(
      (row) => row['noteId'] == id,
    );
    expect(snapshotVersion['content'], contains(mediaReferencePrefix));
    final encoded = jsonEncode(snapshot.toJson());
    expect(
      encoded.split(_tinyPng.split(',').last).length - 1,
      1,
      reason: 'image bytes should appear only once in the snapshot',
    );

    await snapshot.restoreInto(target);
    final restored = await target.getNote(id);
    expect(restored?.content, contains(_tinyPng));
    expect(restored?.content, isNot(contains(mediaReferencePrefix)));
    final versions = await target.allNoteVersions();
    expect(versions, hasLength(1));
    expect(versions.single.content, contains(mediaReferencePrefix));
    await target.restoreNoteVersion(versions.single);
    expect((await target.getNote(id))?.content, contains(_tinyPng));
  });

  test(
    'legacy inline snapshots still restore and convert version media',
    () async {
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(target.close);
      final legacy = SnapshotDocument(
        schemaVersion: 6,
        createdAt: DateTime.utc(2026, 1, 1),
        deviceId: 'legado',
        appVersion: '0.22.0',
        notebooks: const [],
        notes: const [
          {
            'id': 1,
            'title': 'Legada',
            'content': '[{"insert":"texto\\n"}]',
            'plainText': 'texto',
          },
        ],
        tags: const [],
        noteTags: const [],
        attachments: const [],
        settings: const [],
        syncIds: const [],
        tombstones: const [],
        noteVersions: const [
          {
            'id': 1,
            'noteId': 1,
            'title': 'Legada',
            'content': '[{"insert":"texto\\n"}]',
            'plainText': 'texto',
            'createdAt': '2026-01-01T00:00:00.000Z',
          },
        ],
      );
      await legacy.restoreInto(target);
      expect((await target.getNote(1))?.title, 'Legada');
      final restoredVersion = (await target.allNoteVersions()).single;
      expect(restoredVersion.content, contains('texto'));
    },
  );

  test('restore sanitizes note versions and recomputes plainText', () async {
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    final snapshot = SnapshotDocument(
      schemaVersion: 7,
      createdAt: DateTime.utc(2026, 1, 1),
      deviceId: 'forjado',
      appVersion: '0.22.12',
      notebooks: const [],
      notes: const [
        {
          'id': 1,
          'title': 'Real',
          'content': '[{"insert":"texto real\\n"}]',
          'plainText': 'texto falso para busca',
        },
      ],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
      noteVersions: const [
        {
          'id': 1,
          'noteId': 1,
          'title': 'Real',
          'content': '[{"insert":"perigo","attributes":{"link":"javascript:alert(1)"}},{"insert":"\\n"}]',
          'plainText': 'texto falso na versão',
          'createdAt': '2026-01-01T00:00:00.000Z',
        },
      ],
    );

    await snapshot.restoreInto(target);

    final note = await target.getNote(1);
    expect(note?.plainText, 'texto real\n');
    expect(note?.plainText, isNot(contains('falso')));
    final version = (await target.allNoteVersions()).single;
    expect(version.content, isNot(contains('javascript:')));
    expect(version.plainText, isNot(contains('falso')));

    final corrupt = SnapshotDocument(
      schemaVersion: 7,
      createdAt: DateTime.utc(2026, 1, 1),
      deviceId: 'forjado',
      appVersion: '0.22.12',
      notebooks: const [],
      notes: const [],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
      noteVersions: const [
        {'noteId': 1, 'title': 'Quebrada', 'content': 'não é delta'},
      ],
    );
    await expectLater(
      corrupt.restoreInto(target),
      throwsA(isA<FormatException>()),
    );
  });

  test('delta media only includes images used by changed notes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    const otherPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
    final firstId = await database.createNote(
      title: 'Primeira',
      content: _imageDelta('mudou'),
    );
    await database.createNote(
      title: 'Segunda',
      content: jsonEncode([
        {'insert': 'estável\n'},
        {
          'insert': {'image': otherPng},
        },
        {'insert': '\n'},
      ]),
    );
    // Capture once so media for both notes exists and timestamps are clear.
    await SnapshotDocument.capture(database);
    final since = DateTime.now();
    await database.updateNoteContent(
      firstId,
      _imageDelta('mudou 2'),
      updatedAt: since.add(const Duration(minutes: 1)),
    );

    final delta = await SnapshotDocument.captureDelta(database, since: since);
    expect(delta, isNotNull);
    expect(delta!.media, hasLength(1));
    expect(delta.media.single['sha256'], inlineImageHash(_tinyPng));
    expect(delta.notes, hasLength(1));
  });

  test(
    'named checkpoints survive pruning and round-trip in snapshots',
    () async {
      final source = AppDatabase(NativeDatabase.memory());
      final target = AppDatabase(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(target.close);
      final id = await source.createNote(
        title: 'Com checkpoints',
        content: _imageDelta('marco'),
      );
      final checkpoint = await source.createNoteCheckpoint(
        noteId: id,
        label: 'Antes da revisão',
      );
      for (var index = 1; index <= 55; index++) {
        await source.updateNoteContent(id, _delta('versão $index'));
      }

      final versions = await source.allNoteVersions();
      expect(versions.where((version) => version.isCheckpoint), hasLength(1));
      final kept = versions.firstWhere((version) => version.isCheckpoint);
      expect(kept.id, checkpoint.id);
      expect(kept.label, 'Antes da revisão');
      expect(versions.where((version) => !version.isCheckpoint), hasLength(50));

      final snapshot = await SnapshotDocument.capture(source);
      final capturedCheckpoint = snapshot.noteVersions.firstWhere(
        (row) => row['isCheckpoint'] == true,
      );
      expect(capturedCheckpoint['label'], 'Antes da revisão');
      await snapshot.restoreInto(target);
      final restored = (await target.allNoteVersions())
          .where((version) => version.isCheckpoint)
          .toList();
      expect(restored, hasLength(1));
      expect(restored.single.label, 'Antes da revisão');
      await target.restoreNoteVersion(restored.single);
      final restoredNote = await target.getNote(id);
      expect(restoredNote?.content, contains(_tinyPng));
      expect(restoredNote?.content, contains('marco'));

      await target.deleteNoteVersions([restored.single.id]);
      expect(
        (await target.allNoteVersions()).where(
          (version) => version.isCheckpoint,
        ),
        isEmpty,
      );
    },
  );
}
