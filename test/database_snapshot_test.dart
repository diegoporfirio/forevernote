import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';

void main() {
  test(
    'clearAllData physically erases deleted content from the file',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'forevernote_clear_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/db.sqlite');
      final database = AppDatabase(NativeDatabase(file));
      addTearDown(database.close);

      await database.createNote(
        title: 'Apagável',
        content: '[{"insert":"MARCADOR-SECRETO-98765 que não pode sobrar no arquivo\\n"}]',
      );
      await database.clearAllData();
      expect(await database.hasAnyUserData(), isFalse);

      // The marker must not survive anywhere in the database file (freelist
      // pages included) after the VACUUM rebuild.
      final bytes = await file.readAsBytes();
      expect(latin1.decode(bytes), isNot(contains('MARCADOR-SECRETO-98765')));
    },
  );

  test('captures and restores notes, tags, notebooks, and attachments', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);

    final notebookId = await source.createNotebook('Projetos');
    final noteId = await source.createNote(
      notebookId: notebookId,
      title: 'Planejamento',
      content: '[{"insert":"Linha um\\n"},{"insert":"Linha dois\\n"}]',
    );
    final tag = await source.ensureTag('trabalho');
    await source.setNoteTags(noteId, [tag.id]);
    final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'anexo-1',
        noteId: noteId,
        name: 'arquivo.bin',
        mimeType: 'application/octet-stream',
        size: bytes.length,
        sha256:
            '74f81fe167d99b4cb41d6d0ccda82278caee9f3e2f25d5e5a3936ff3dcec60d0',
        bytes: bytes,
      ),
    );

    final snapshot = await SnapshotDocument.capture(source);
    expect(snapshot.notes.length, 2); // welcome + planning
    expect(snapshot.notebooks.length, 2);

    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await snapshot.restoreInto(target);

    final notes = await target.allNotes();
    expect(notes.length, 2);
    final restored = notes.firstWhere((note) => note.title == 'Planejamento');
    expect(restored.content, contains('Linha um'));
    final noteTags = await target.watchNoteTags(restored.id).first;
    expect(noteTags.single.name, 'trabalho');
    final attachments = await target.allAttachments();
    expect(attachments.single.name, 'arquivo.bin');
    expect(attachments.single.bytes, bytes);

    final sourceSyncId = (await source.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.localId == noteId,
    );
    final targetSyncId = (await target.allSyncIds()).firstWhere(
      (row) => row.entity == 'note' && row.localId == restored.id,
    );
    expect(targetSyncId.syncId, sourceSyncId.syncId);
  });

  test('restore rejects corrupt note content and divergent attachments', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    final noteId = await source.createNote(
      title: 'Corruptível',
      content: '[{"insert":"ok\\n"}]',
    );
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-ok',
        noteId: noteId,
        name: 'ok.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    final snapshot = await SnapshotDocument.capture(source);

    final badContent = SnapshotDocument.fromJson(
      Map<String, dynamic>.from(snapshot.toJson()),
    );
    badContent.notes.firstWhere(
      (row) => row['title'] == 'Corruptível',
    )['content'] = 'não é json';
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await expectLater(
      badContent.restoreInto(target),
      throwsA(isA<FormatException>()),
    );
    expect(
      (await target.allNotes()).map((row) => row.title),
      isNot(contains('Corruptível')),
    );

    final badAttachment = SnapshotDocument.fromJson(
      Map<String, dynamic>.from(snapshot.toJson()),
    );
    badAttachment.attachments.single['bytes'] = Uint8List.fromList([7, 7, 7]);
    await expectLater(
      badAttachment.restoreInto(target),
      throwsA(isA<FormatException>()),
    );
    expect(await target.allAttachments(), isEmpty);
  });

  test('restore does not import device-local sync settings', () async {
    final source = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    await source.setSetting('syncManifestSequence', '42');
    await source.setSetting('pendingManifestArtifacts', '[{"x":1}]');
    await source.setSetting('deltaRetentionDays', '7');
    await source.setSetting('themeMode', 'dark');
    final snapshot = await SnapshotDocument.capture(source);
    expect(
      snapshot.settings.map((row) => row['key']),
      isNot(contains('syncManifestSequence')),
    );
    expect(
      snapshot.settings.map((row) => row['key']),
      isNot(contains('pendingManifestArtifacts')),
    );
    expect(
      snapshot.settings.map((row) => row['key']),
      isNot(contains('deltaRetentionDays')),
    );
    expect(snapshot.settings.map((row) => row['key']), contains('themeMode'));

    // Even a hand-crafted document carrying those keys cannot overwrite
    // local sync state on restore.
    final crafted = SnapshotDocument.fromJson(
      Map<String, dynamic>.from(snapshot.toJson()),
    );
    crafted.settings.addAll([
      {'key': 'syncManifestSequence', 'value': '999'},
      {'key': 'pendingManifestArtifacts', 'value': '[{"y":2}]'},
      {'key': 'deltaRetentionDays', 'value': '1'},
    ]);
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);
    await target.setSetting('syncManifestSequence', '5');
    await crafted.restoreInto(target);
    expect(await target.getSetting('syncManifestSequence'), isNull);
    expect(await target.getSetting('pendingManifestArtifacts'), isNull);
    expect(await target.getSetting('deltaRetentionDays'), isNull);
    expect(await target.getSetting('themeMode'), 'dark');
  });

  test('restores an old v1 snapshot and generates new identities', () async {
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(target.close);

    final legacy = SnapshotDocument(
      schemaVersion: 1,
      createdAt: DateTime.utc(2025, 1, 1),
      deviceId: 'antigo',
      appVersion: '0.1.0',
      notebooks: const [
        {'id': 10, 'name': 'Legado'},
      ],
      notes: const [
        {
          'id': 20,
          'notebookId': 10,
          'title': 'Nota antiga',
          'content': '[{"insert":"legado\\n"}]',
          'plainText': 'legado\n',
          'isPinned': false,
          'isTrashed': false,
          'createdAt': '2025-01-01T00:00:00.000Z',
          'updatedAt': '2025-01-01T00:00:00.000Z',
          'revision': 1,
        },
      ],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
    );

    await legacy.restoreInto(target);
    final notes = await target.allNotes();
    expect(notes.single.title, 'Nota antiga');
    expect(await target.allSyncIds(), isNotEmpty);
  });

  test('captures only the change delta since the last sync', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await db.createNote(title: 'Antiga', content: '[{"insert":"antiga\\n"}]');
    await Future<void>.delayed(const Duration(seconds: 1));
    final since = DateTime.now();
    await Future<void>.delayed(const Duration(seconds: 1));
    final recentId = await db.createNote(
      title: 'Recente',
      content: '[{"insert":"recente\\n"}]',
    );

    final delta = await SnapshotDocument.captureDelta(db, since: since);
    expect(delta, isNotNull);
    expect(delta!.notes.map((row) => row['title']), contains('Recente'));
    expect(delta.notes.map((row) => row['title']), isNot(contains('Antiga')));

    final noChanges = await SnapshotDocument.captureDelta(
      db,
      since: DateTime.now().add(const Duration(hours: 1)),
    );
    expect(noChanges, isNull);

    await db.deleteNotePermanently(recentId);
    final withTombstone = await SnapshotDocument.captureDelta(db, since: since);
    expect(withTombstone, isNotNull);
    expect(withTombstone!.tombstones, isNotEmpty);
  });
}
