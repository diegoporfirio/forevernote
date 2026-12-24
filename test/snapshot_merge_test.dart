import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/sync/note_sync_baselines.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

String _delta(String text) {
  return jsonEncode([
    {'insert': '$text\n'},
  ]);
}

class _TrackingMergeDatabase extends AppDatabase {
  _TrackingMergeDatabase(super.executor);

  bool allNotesCalled = false;
  bool allNoteMetadataCalled = false;
  final List<int> fullLoadedNoteIds = [];

  void resetTracking() {
    allNotesCalled = false;
    allNoteMetadataCalled = false;
    fullLoadedNoteIds.clear();
  }

  @override
  Future<List<Note>> allNotes() {
    allNotesCalled = true;
    return super.allNotes();
  }

  @override
  Future<List<Note>> allNoteMetadata() {
    allNoteMetadataCalled = true;
    return super.allNoteMetadata();
  }

  @override
  Future<List<Note>> notesByIds(Iterable<int> ids) {
    fullLoadedNoteIds.addAll(ids);
    return super.notesByIds(ids);
  }
}

Future<Note> _noteByTitle(AppDatabase db, String title) async {
  final notes = await db.allNotes();
  return notes.firstWhere((note) => note.title == title);
}

void main() {
  test('merges notes, notebooks, tags, and attachments between two devices', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final notebookId = await a.createNotebook('Projetos');
    final noteId = await a.createNote(
      notebookId: notebookId,
      title: 'Nota sincronizada',
      content: _delta('conteúdo original'),
    );
    final tag = await a.ensureTag('trabalho');
    await a.setNoteTags(noteId, [tag.id]);
    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'anexo-sync',
        noteId: noteId,
        name: 'doc.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );

    final snapshotA = await SnapshotDocument.capture(a);
    final result = await SnapshotMergeService(b).merge(snapshotA);

    expect(result.notesAdded, 1);
    expect(result.notebooksAdded, 1);
    expect(result.tagsAdded, 1);
    expect(result.conflicts, 0);

    final bNotes = await b.allNotes();
    expect(bNotes.where((note) => note.title == 'Nota sincronizada').length, 1);
    expect(bNotes.length, 2); // welcome + imported
    expect((await b.allNotebooks()).length, 2);
    expect((await b.allTags()).length, 1);
    final bAttachments = await b.allAttachments();
    expect(bAttachments.single.bytes, [1, 2, 3]);
  });

  test('sanitizes untrusted attachment names during merge', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);
    final noteId = await a.createNote(title: 'Nome hostil');
    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'anexo-hostil',
        noteId: noteId,
        name: '../../evil?.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect((await b.allAttachments()).single.name, 'evil_.bin');
  });

  test('delta merge loads full content only for changed notes', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = _TrackingMergeDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);
    final old = DateTime.now().subtract(const Duration(days: 1));
    final noteIds = <int>[];
    for (var index = 0; index < 5; index++) {
      noteIds.add(
        await a.createNote(
          title: 'Nota $index',
          content: _delta('conteúdo $index'),
          createdAt: old,
          updatedAt: old,
        ),
      );
    }
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    b.resetTracking();

    final since = DateTime.now().subtract(const Duration(seconds: 1));
    await a.updateNoteContent(noteIds.first, _delta('mudou só esta'));
    final delta = await SnapshotDocument.captureDelta(a, since: since);
    if (delta == null) {
      fail('expected a delta');
    }
    await SnapshotMergeService(b).merge(delta);

    expect(b.allNotesCalled, isFalse);
    expect(b.allNoteMetadataCalled, isTrue);
    expect(b.fullLoadedNoteIds.length, lessThanOrEqualTo(2));
    expect(
      (await _noteByTitle(b, 'Nota 0')).content,
      contains('mudou só esta'),
    );
  });

  test('creates a conflict copy when both sides edited', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final aNoteId = await a.createNote(
      title: 'Editada nos dois',
      content: _delta('original'),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    final bNote = await _noteByTitle(b, 'Editada nos dois');

    final aNote = await a.getNote(aNoteId);
    expect(aNote, isNotNull);

    final lastSync = DateTime.now()
        .subtract(const Duration(minutes: 1))
        .toUtc()
        .toIso8601String();
    await a.setSetting('lastSyncAt', lastSync);
    await b.setSetting('lastSyncAt', lastSync);

    await a.updateNoteContent(aNoteId, _delta('editado no aparelho A'));
    await b.updateNoteContent(bNote.id, _delta('editado no aparelho B'));

    final snapshotB = await SnapshotDocument.capture(b);
    final result = await SnapshotMergeService(a).merge(snapshotB);

    expect(result.conflicts, 1);
    final notes = await a.allNotes();
    final contents = notes.map((note) => note.content).join('\n');
    expect(contents, contains('editado no aparelho A'));
    expect(contents, contains('editado no aparelho B'));
    expect(notes.any((note) => note.title.contains('conflito')), isTrue);
  });

  test('ignores an older remote version replayed after a newer one', () async {
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);

    final base = DateTime.utc(2026, 1, 1, 10);
    final remoteNoteId = await remote.createNote(
      title: 'Planejamento',
      content: _delta('versão inicial'),
      createdAt: base,
      updatedAt: base,
    );
    await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));

    await remote.updateNoteContent(
      remoteNoteId,
      _delta('versão intermediária'),
      updatedAt: base.add(const Duration(minutes: 1)),
    );
    final olderSnapshot = await SnapshotDocument.capture(remote);
    await remote.updateNoteContent(
      remoteNoteId,
      _delta('versão com tabela'),
      updatedAt: base.add(const Duration(minutes: 2)),
    );
    final newerSnapshot = await SnapshotDocument.capture(remote);

    final newerResult = await SnapshotMergeService(local).merge(newerSnapshot);
    final staleResult = await SnapshotMergeService(local).merge(olderSnapshot);

    expect(newerResult.conflicts, 0);
    expect(staleResult.conflicts, 0);
    expect(await local.unresolvedConflictCount(), 0);
    final note = await _noteByTitle(local, 'Planejamento');
    expect(note.content, contains('versão com tabela'));
    expect(note.content, isNot(contains('versão intermediária')));
    expect(
      (await local.allNotes()).where((row) => row.title.contains('conflito')),
      isEmpty,
    );
  });

  test('a partial remote snapshot does not delete local notes', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    await a.createNote(title: 'Só no aparelho A', content: _delta('local'));
    await b.createNote(title: 'Só no aparelho B', content: _delta('local'));

    final snapshotA = await SnapshotDocument.capture(a);
    await SnapshotMergeService(b).merge(snapshotA);

    final titles = (await b.allNotes()).map((note) => note.title);
    expect(titles, contains('Só no aparelho A'));
    expect(titles, contains('Só no aparelho B'));
  });

  test('does not delete attachments when the remote snapshot omits them', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final noteId = await a.createNote(
      title: 'Com anexo',
      content: _delta('v1'),
    );
    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'anexo-preservado',
        noteId: noteId,
        name: 'doc.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    final bNote = await _noteByTitle(b, 'Com anexo');
    expect(
      (await b.allAttachments()).where((row) => row.noteId == bNote.id),
      hasLength(1),
    );

    await a.updateNoteContent(
      noteId,
      _delta('v2'),
      updatedAt: DateTime.now().add(const Duration(seconds: 2)),
    );
    final base = await SnapshotDocument.capture(a);
    final withoutAttachments = SnapshotDocument(
      schemaVersion: base.schemaVersion,
      createdAt: base.createdAt,
      deviceId: base.deviceId,
      appVersion: base.appVersion,
      notebooks: base.notebooks,
      notes: base.notes,
      tags: base.tags,
      noteTags: base.noteTags,
      attachments: const [],
      settings: base.settings,
      syncIds: base.syncIds,
      tombstones: base.tombstones,
      templates: base.templates,
      noteVersions: base.noteVersions,
    );

    await SnapshotMergeService(b).merge(withoutAttachments);

    final attachments = (await b.allAttachments())
        .where((row) => row.noteId == bNote.id)
        .toList();
    expect(attachments, hasLength(1));
    expect(attachments.single.name, 'doc.bin');
    expect((await b.getNote(bNote.id))?.plainText, contains('v2'));
  });

  test(
    'preserves a local edit made in the same second as the deletion',
    () async {
      final a = AppDatabase(NativeDatabase.memory());
      final b = AppDatabase(NativeDatabase.memory());
      addTearDown(a.close);
      addTearDown(b.close);

      await a.createNote(title: 'Quase apagada', content: _delta('original'));
      await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
      final bNote = await _noteByTitle(b, 'Quase apagada');
      final syncId = await b.ensureSyncId('note', bNote.id);
      final moment = DateTime.now();
      await b.updateNoteContent(
        bNote.id,
        _delta('edição local no mesmo segundo'),
        updatedAt: moment,
      );

      final tombstone = SnapshotDocument(
        schemaVersion: SnapshotDocument.currentSchemaVersion,
        createdAt: moment,
        deviceId: 'a',
        appVersion: 'test',
        notebooks: const [],
        notes: const [],
        tags: const [],
        noteTags: const [],
        attachments: const [],
        settings: const [],
        syncIds: const [],
        tombstones: [
          {
            'entity': 'note',
            'syncId': syncId,
            'deletedAt': moment.toUtc().toIso8601String(),
          },
        ],
      );

      final result = await SnapshotMergeService(b).merge(tombstone);
      expect(result.conflicts, 1);
      final notes = await b.allNotes();
      expect(
        notes.where(
          (note) => note.title.contains('preservada antes da exclusão'),
        ),
        hasLength(1),
      );
      expect(notes.firstWhere((note) => note.id == bNote.id).isTrashed, isTrue);
    },
  );

  test('propagates attachment deletion and does not resurrect it', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final noteId = await a.createNote(
      title: 'Com anexo removível',
      content: _delta('original'),
    );
    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-removivel',
        noteId: noteId,
        name: 'arquivo.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect((await b.allAttachments()).single.id, 'att-removivel');

    final since = DateTime.now().subtract(const Duration(seconds: 2));
    await a.deleteAttachment('att-removivel');
    final delta = await SnapshotDocument.captureDelta(a, since: since);
    expect(delta, isNotNull);
    expect(
      delta!.tombstones.any(
        (row) =>
            row['entity'] == 'attachment' && row['syncId'] == 'att-removivel',
      ),
      isTrue,
    );

    await SnapshotMergeService(b).merge(delta);
    expect(await b.allAttachments(), isEmpty);
    expect(
      (await b.allTombstones()).any(
        (row) => row.entity == 'attachment' && row.syncId == 'att-removivel',
      ),
      isTrue,
    );

    await SnapshotMergeService(a).merge(await SnapshotDocument.capture(b));
    expect(await a.allAttachments(), isEmpty);
  });

  test('merges reminders with edits, completion, and deletion', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final noteA = await a.createNote(
      title: 'Nota com lembrete',
      content: _delta('texto'),
    );
    final reminder = await a.createReminder(
      noteId: noteA,
      remindAt: DateTime.utc(2027, 1, 2, 10),
      message: 'Revisar',
      recurrence: 'daily',
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));

    final noteB = await _noteByTitle(b, 'Nota com lembrete');
    final reminderB = (await b.allReminders()).single;
    expect(reminderB.noteId, noteB.id);
    expect(reminderB.message, 'Revisar');
    expect(reminderB.done, isFalse);
    expect(reminderB.recurrence, 'daily');

    await Future<void>.delayed(const Duration(seconds: 1));
    final since = DateTime.now().subtract(const Duration(seconds: 1));
    await a.updateReminder(
      id: reminder.id,
      remindAt: DateTime.utc(2027, 1, 3, 11),
      message: 'Revisar depois',
      recurrence: 'weekly',
    );
    final delta = await SnapshotDocument.captureDelta(a, since: since);
    expect(delta, isNotNull);
    expect(delta!.reminders.single['message'], 'Revisar depois');
    await SnapshotMergeService(b).merge(delta);
    final updatedB = (await b.allReminders()).single;
    expect(updatedB.message, 'Revisar depois');
    expect(updatedB.recurrence, 'weekly');
    expect(updatedB.remindAt.toUtc(), DateTime.utc(2027, 1, 3, 11));

    await Future<void>.delayed(const Duration(seconds: 1));
    await b.setReminderDone(updatedB.id, true);
    await SnapshotMergeService(a).merge(await SnapshotDocument.capture(b));
    expect((await a.allReminders()).single.done, isTrue);

    await Future<void>.delayed(const Duration(seconds: 1));
    await a.deleteReminder(reminder.id);
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect(await b.allReminders(), isEmpty);
    expect(
      (await b.allTombstones()).any((row) => row.entity == 'reminder'),
      isTrue,
    );

    await SnapshotMergeService(a).merge(await SnapshotDocument.capture(b));
    expect(await a.allReminders(), isEmpty);
  });

  test('applies isolated metadata, tag, and attachment changes', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final originalNotebook = await a.createNotebook('Original');
    final newNotebook = await a.createNotebook('Novo');
    final tag1 = await a.ensureTag('um');
    final tag2 = await a.ensureTag('dois');
    final noteA = await a.createNote(
      notebookId: originalNotebook,
      title: 'Nota com metadados',
      content: _delta('conteúdo estável'),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));

    Future<Note> noteB() => _noteByTitle(b, 'Nota com metadados');

    await a.setNoteNotebook(noteA, newNotebook);
    var result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    final bNotebookId = (await noteB()).notebookId;
    expect(
      (await b.allNotebooks()).firstWhere((row) => row.id == bNotebookId).name,
      'Novo',
    );

    await a.togglePinned((await a.getNote(noteA))!);
    result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    expect((await noteB()).isPinned, isTrue);

    await a.setTrashed(noteA, true);
    result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    expect((await noteB()).isTrashed, isTrue);
    await a.setTrashed(noteA, false);
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect((await noteB()).isTrashed, isFalse);

    await a.setNoteTags(noteA, [tag1.id, tag2.id]);
    result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    final bNoteId = (await noteB()).id;
    final bTags = (await b.watchNoteTags(bNoteId).first)
        .map((tag) => tag.name)
        .toSet();
    expect(bTags, containsAll(['um', 'dois']));

    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-meta',
        noteId: noteA,
        name: 'meta.bin',
        mimeType: 'application/octet-stream',
        size: 2,
        sha256:
            '2fa1b377bf67309f65e5e7bc9d924345ca648dec4e601a398a9cb497dcba3765',
        bytes: Uint8List.fromList([4, 5]),
      ),
    );
    result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    expect(
      (await b.allAttachments())
          .where((row) => row.noteId == bNoteId)
          .map((row) => row.id),
      contains('att-meta'),
    );

    await a.deleteAttachment('att-meta');
    result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    expect(
      (await b.allAttachments()).where((row) => row.noteId == bNoteId),
      isEmpty,
    );
  });

  test('ignores a revision 1 snapshot replayed after revision 2', () async {
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);

    final remoteNoteId = await remote.createNote(
      title: 'Replay rev1',
      content: _delta('versão 1'),
    );
    final v1 = await SnapshotDocument.capture(remote);
    await SnapshotMergeService(local).merge(v1);

    await remote.updateNoteContent(remoteNoteId, _delta('versão 2'));
    final v2 = await SnapshotDocument.capture(remote);
    await SnapshotMergeService(local).merge(v2);
    expect(
      (await _noteByTitle(local, 'Replay rev1')).content,
      contains('versão 2'),
    );

    final replay = await SnapshotMergeService(local).merge(v1);
    expect(replay.conflicts, 0);
    expect(
      (await _noteByTitle(local, 'Replay rev1')).content,
      contains('versão 2'),
    );
    expect(
      (await _noteByTitle(local, 'Replay rev1')).content,
      isNot(contains('versão 1')),
    );
  });

  test('three devices do not resurrect a deleted note and reminders', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    final c = AppDatabase(NativeDatabase.memory());
    final fresh = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);
    addTearDown(c.close);
    addTearDown(fresh.close);

    final noteA = await a.createNote(
      title: 'Apagada em A',
      content: _delta('conteúdo apagado'),
    );
    await a.createReminder(
      noteId: noteA,
      remindAt: DateTime.utc(2027, 2, 1, 9),
      message: 'Lembrete apagado',
    );
    final initial = await SnapshotDocument.capture(a);
    await SnapshotMergeService(b).merge(initial);
    await SnapshotMergeService(c).merge(initial);
    final syncId = await a.ensureSyncId('note', noteA);

    await a.deleteNotePermanently(noteA);
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));

    final bNote = await _noteByTitle(b, 'Apagada em A');
    expect(bNote.isTrashed, isTrue);
    expect(await b.allReminders(), isEmpty);
    final snapshotB = await SnapshotDocument.capture(b);
    expect(
      snapshotB.tombstones.any(
        (row) => row['entity'] == 'note' && row['syncId'] == syncId,
      ),
      isTrue,
    );
    expect(
      snapshotB.tombstones.any((row) => row['entity'] == 'reminder'),
      isTrue,
    );

    await SnapshotMergeService(c).merge(snapshotB);
    final cNote = await _noteByTitle(c, 'Apagada em A');
    expect(cNote.isTrashed, isTrue);
    expect(await c.allReminders(), isEmpty);

    await SnapshotMergeService(fresh).merge(snapshotB);
    expect(
      (await fresh.allNotes()).any((note) => note.title == 'Apagada em A'),
      isFalse,
    );
    expect(await fresh.allReminders(), isEmpty);
    expect(
      (await fresh.allTombstones()).any(
        (row) => row.entity == 'note' && row.syncId == syncId,
      ),
      isTrue,
    );
  });

  test('propagates a remote rename of the seeded welcome notebook', () async {
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(local.close);
    final remote = SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.utc(2020, 1, 1),
      deviceId: 'outro',
      appVersion: '0.22.5',
      notebooks: const [
        {
          'id': 1,
          'name': 'Projeto remoto',
          'sortOrder': 0,
          'createdAt': '2020-01-01T00:00:00.000Z',
          'updatedAt': '2020-01-01T00:00:00.000Z',
        },
      ],
      notes: const [],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [
        {
          'entity': 'notebook',
          'localId': 1,
          'syncId': AppDatabase.welcomeNotebookSyncId,
        },
      ],
      tombstones: const [],
    );

    await SnapshotMergeService(local).merge(remote);
    final welcome = (await local.allNotebooks()).firstWhere(
      (row) => row.id == 1,
    );
    expect(welcome.name, 'Projeto remoto');
  });

  test('reuses an existing local tag with the same name', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final tag = await a.ensureTag('trabalho');
    final noteId = await a.createNote(
      title: 'Nota marcada',
      content: _delta('texto'),
    );
    await a.setNoteTags(noteId, [tag.id]);
    final localTag = await b.ensureTag('trabalho');

    final result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.conflicts, 0);
    final bNote = await _noteByTitle(b, 'Nota marcada');
    final bTags = await b.watchNoteTags(bNote.id).first;
    expect(bTags.map((row) => row.id), contains(localTag.id));
    expect(
      (await b.allTags()).where((row) => row.name == 'trabalho'),
      hasLength(1),
    );
  });

  test(
    'tag sync-id collision aliases instead of overwriting (3 devices)',
    () async {
      final a = AppDatabase(NativeDatabase.memory());
      final b = AppDatabase(NativeDatabase.memory());
      final c = AppDatabase(NativeDatabase.memory());
      addTearDown(a.close);
      addTearDown(b.close);
      addTearDown(c.close);

      // A and B independently create tag 'trabalho' before any sync.
      final tagA = await a.ensureTag('trabalho');
      final noteA = await a.createNote(
        title: 'Nota de A',
        content: _delta('a'),
      );
      await a.setNoteTags(noteA, [tagA.id]);
      final tagB = await b.ensureTag('trabalho');
      await a.ensureAllSyncIds();
      await b.ensureAllSyncIds();
      final syncA = (await a.allSyncIds()).singleWhere(
        (row) => row.entity == 'tag' && row.localId == tagA.id,
      );
      final syncB = (await b.allSyncIds()).singleWhere(
        (row) => row.entity == 'tag' && row.localId == tagB.id,
      );
      expect(syncA.syncId, isNot(syncB.syncId));

      await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));

      // B keeps its canonical ID; A's ID becomes an alias, not an overwrite.
      expect(
        await b.allSyncIdAliases().then(
          (rows) =>
              rows.map((row) => '${row.retiredSyncId}->${row.canonicalSyncId}'),
        ),
        contains('${syncA.syncId}->${syncB.syncId}'),
      );
      expect(
        (await b.allSyncIds()).where((row) => row.entity == 'tag'),
        hasLength(1),
      );
      final bNote = await _noteByTitle(b, 'Nota de A');
      expect(
        (await b.watchNoteTags(bNote.id).first).map((row) => row.id),
        contains(tagB.id),
      );

      // A third device merging B's capture resolves A's retired ID too.
      final captureB = await SnapshotDocument.capture(b);
      expect(captureB.syncIdAliases, isNotEmpty);
      await SnapshotMergeService(c).merge(captureB);
      final cNote = await _noteByTitle(c, 'Nota de A');
      final cTags = await c.watchNoteTags(cNote.id).first;
      expect(cTags.map((row) => row.name), ['trabalho']);
    },
  );

  test('tag rename propagates last-write-wins by updatedAt', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final tag = await a.ensureTag('antes');
    final noteId = await a.createNote(
      title: 'Nota renomeável',
      content: _delta('x'),
    );
    await a.setNoteTags(noteId, [tag.id]);
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect((await b.allTags()).map((row) => row.name), contains('antes'));

    await a.customStatement(
      "UPDATE tags SET name = 'depois', color = '#112233', "
      "updated_at = CAST(strftime('%s', 'now') AS INTEGER) + 60 "
      'WHERE id = ${tag.id}',
    );
    final result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.tagsUpdated, greaterThanOrEqualTo(1));
    expect((await b.allTags()).map((row) => row.name), contains('depois'));
    expect(
      (await b.allTags()).map((row) => row.name),
      isNot(contains('antes')),
    );
  });

  test('newer local tag edit survives a remote tombstone; remote edit resurrects a locally deleted tag', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final tagA = await a.ensureTag('sobrevive');
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    final tagB = (await b.allTags()).singleWhere(
      (row) => row.name == 'sobrevive',
    );
    await b.deleteTag(tagB.id);
    await a.customStatement(
      "UPDATE tags SET name = 'editada', "
      "updated_at = CAST(strftime('%s', 'now') AS INTEGER) + 60 "
      'WHERE id = ${tagA.id}',
    );
    await SnapshotMergeService(a).merge(await SnapshotDocument.capture(b));
    expect((await a.allTags()).map((row) => row.name), contains('editada'));

    // Reverse direction: A deletes its tag, B edits it later (newer than the
    // deletion), and A's next merge resurrects it.
    final tagC = await a.ensureTag('volta');
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    final tagCOnB = (await b.allTags()).singleWhere(
      (row) => row.name == 'volta',
    );
    await a.deleteTag(tagC.id);
    await b.customStatement(
      "UPDATE tags SET name = 'voltou', "
      "updated_at = CAST(strftime('%s', 'now') AS INTEGER) + 120 "
      'WHERE id = ${tagCOnB.id}',
    );
    await SnapshotMergeService(a).merge(await SnapshotDocument.capture(b));
    expect((await a.allTags()).map((row) => row.name), contains('voltou'));
  });

  test('newer local template edit survives a remote tombstone', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final templateId = await a.createTemplate(
      name: 'Modelo vivo',
      title: 'Título',
      content: _delta('v1'),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    final templateOnB = (await b.allTemplates()).singleWhere(
      (row) => row.name == 'Modelo vivo',
    );
    await b.deleteTemplate(templateOnB.id);
    await a.customStatement(
      "UPDATE note_templates SET title = 'Novo', "
      "updated_at = CAST(strftime('%s', 'now') AS INTEGER) + 60 "
      'WHERE id = $templateId',
    );
    await SnapshotMergeService(a).merge(await SnapshotDocument.capture(b));
    final surviving = (await a.allTemplates()).singleWhere(
      (row) => row.name == 'Modelo vivo',
    );
    expect(surviving.title, 'Novo');
  });

  test('template edits propagate and deletions tombstone', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final templateId = await a.createTemplate(
      name: 'Template onda1',
      title: 'Título 1',
      content: _delta('v1'),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect(
      (await b.allTemplates()).where((row) => row.name == 'Template onda1'),
      hasLength(1),
    );

    await a.updateTemplate(
      templateId,
      name: 'Template onda1',
      title: 'Título 2',
      content: _delta('v2'),
    );
    await a.customStatement(
      "UPDATE note_templates SET updated_at = "
      "CAST(strftime('%s', 'now') AS INTEGER) + 60 WHERE id = $templateId",
    );
    final result = await SnapshotMergeService(b)
        .merge(await SnapshotDocument.capture(a));
    expect(result.templatesUpdated, greaterThanOrEqualTo(1));
    final bTemplate = (await b.allTemplates()).singleWhere(
      (row) => row.name == 'Template onda1',
    );
    expect(bTemplate.content, _delta('v2'));

    await a.deleteTemplate(templateId);
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    expect(
      (await b.allTemplates()).where((row) => row.name == 'Template onda1'),
      isEmpty,
    );
    expect(
      (await b.allTombstones()).any((row) => row.entity == 'template'),
      isTrue,
    );
  });

  test('captureDelta is not empty for template-only changes', () async {
    final a = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);

    await Future<void>.delayed(const Duration(seconds: 1));
    final since = DateTime.now();
    await Future<void>.delayed(const Duration(seconds: 1));
    await a.createTemplate(
      name: 'Template delta',
      title: '',
      content: _delta('conteúdo'),
    );
    await Future<void>.delayed(const Duration(seconds: 1));
    final delta = await SnapshotDocument.captureDelta(a, since: since);
    expect(delta, isNotNull);
    expect(
      delta!.templates.map((row) => row['name']),
      contains('Template delta'),
    );
  });

  test('merge rejects an attachment with divergent hash without changes', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final noteId = await a.createNote(
      title: 'Com anexo corrompido',
      content: _delta('x'),
    );
    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-corrupt',
        noteId: noteId,
        name: 'doc.bin',
        mimeType: 'application/octet-stream',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    final document = await SnapshotDocument.capture(a);
    document.attachments.single['bytes'] = Uint8List.fromList([9, 9, 9]);

    await expectLater(
      SnapshotMergeService(b).merge(document),
      throwsA(isA<SnapshotMergeException>()),
    );
    expect(
      (await b.allNotes()).map((row) => row.title),
      isNot(contains('Com anexo corrompido')),
    );
    expect(await b.allAttachments(), isEmpty);
  });

  test('merge queues search extraction for attachments and inline images', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    final noteId = await a.createNote(
      title: 'Mídia e anexo',
      content: jsonEncode([
        {'insert': 'foto\n'},
        {
          'insert': {'image': tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    await a.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-searchable',
        noteId: noteId,
        name: 'nota.txt',
        mimeType: 'text/plain',
        size: 3,
        sha256:
            '039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));

    final bNote = await _noteByTitle(b, 'Mídia e anexo');
    expect((await b.getAttachmentText('att-searchable'))?.status, 'pending');
    final imageRows = await b
        .customSelect(
          'SELECT image_hash FROM note_image_texts WHERE note_id = ${bNote.id}',
        )
        .get();
    expect(imageRows, hasLength(1));
    expect(imageRows.single.data['image_hash'], inlineImageHash(tinyPng));
    expect(
      await b.mediaBlobsForHashes([inlineImageHash(tinyPng)]),
      hasLength(1),
    );
  });

  test('propagates permanent deletion through a tombstone', () async {
    final a = AppDatabase(NativeDatabase.memory());
    final b = AppDatabase(NativeDatabase.memory());
    addTearDown(a.close);
    addTearDown(b.close);

    await a.createNote(title: 'Vai sumir', content: _delta('temporária'));
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));
    final bNote = await _noteByTitle(b, 'Vai sumir');

    await b.deleteNotePermanently(bNote.id);
    final snapshotB = await SnapshotDocument.capture(b);
    await SnapshotMergeService(a).merge(snapshotB);

    final aNotes = await a.allNotes();
    final trashed = aNotes.where((note) => note.title == 'Vai sumir').toList();
    expect(trashed, hasLength(1));
    expect(trashed.single.isTrashed, isTrue);
    expect(trashed.single.plainText, contains('temporária'));
    expect(
      (await a.allTombstones()).any((row) => row.entity == 'note'),
      isTrue,
    );
  });

  test('reuses one conflict copy across pending remote revisions', () async {
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);

    final base = DateTime.utc(2026, 1, 1, 10);
    final remoteId = await remote.createNote(
      title: 'Novembro/Dezembro - 26',
      content: _delta('v0'),
      updatedAt: base,
    );
    await SnapshotMergeService(local)
        .merge(await SnapshotDocument.capture(remote));
    final localNote = await _noteByTitle(local, 'Novembro/Dezembro - 26');
    // Simulates a restored backup whose local edit diverged from the cloud
    // and whose sync baselines were cleared by the restore.
    await local.updateNoteContent(
      localNote.id,
      _delta('versão local'),
      updatedAt: base.add(const Duration(hours: 2)),
    );
    await NoteSyncBaselines(local).saveBaselines({});

    final deltas = <SnapshotDocument>[];
    for (var index = 1; index <= 4; index++) {
      await remote.updateNoteContent(
        remoteId,
        _delta('remota $index'),
        updatedAt: base.add(Duration(minutes: index)),
      );
      final delta = await SnapshotDocument.captureDelta(
        remote,
        since: base.add(Duration(minutes: index - 1)),
      );
      if (delta != null) {
        deltas.add(delta);
      }
    }

    var conflicts = 0;
    for (final delta in deltas) {
      conflicts += (await SnapshotMergeService(local).merge(delta)).conflicts;
    }

    expect(conflicts, 1);
    expect(await local.unresolvedConflictCount(), 1);
    final notes = await local.allNotes();
    final copies = notes.where((note) => note.title.contains('(conflito'));
    expect(copies, hasLength(1));
    expect(copies.single.plainText, contains('remota 4'));
    expect(copies.single.title, contains('conflito remoto'));
    expect(
      (await local.getNote(localNote.id))?.plainText,
      contains('versão local'),
    );
    final conflict = (await local.unresolvedNoteConflicts(localNote.id)).single;
    expect(conflict.localContent, contains('versão local'));
    expect(conflict.remoteContent, contains('remota 4'));
  });

  test(
    'reuses the conflict copy when a later remote revision overtakes local',
    () async {
      final remote = AppDatabase(NativeDatabase.memory());
      final local = AppDatabase(NativeDatabase.memory());
      addTearDown(remote.close);
      addTearDown(local.close);

      final base = DateTime.utc(2026, 1, 1, 10);
      final remoteId = await remote.createNote(
        title: 'Nota disputada',
        content: _delta('v0'),
        updatedAt: base,
      );
      await SnapshotMergeService(local)
          .merge(await SnapshotDocument.capture(remote));
      final localNote = await _noteByTitle(local, 'Nota disputada');
      await local.updateNoteContent(
        localNote.id,
        _delta('local'),
        updatedAt: base.add(const Duration(minutes: 30)),
      );
      await NoteSyncBaselines(local).saveBaselines({});

      await remote.updateNoteContent(
        remoteId,
        _delta('remota antiga'),
        updatedAt: base.add(const Duration(minutes: 10)),
      );
      final older = await SnapshotDocument.captureDelta(remote, since: base);
      expect(older, isNotNull);
      await SnapshotMergeService(local).merge(older!);

      await remote.updateNoteContent(
        remoteId,
        _delta('remota final'),
        updatedAt: base.add(const Duration(hours: 3)),
      );
      final newer = await SnapshotDocument.captureDelta(
        remote,
        since: base.add(const Duration(minutes: 10)),
      );
      expect(newer, isNotNull);
      await SnapshotMergeService(local).merge(newer!);

      final notes = await local.allNotes();
      final copies = notes.where((note) => note.title.contains('(conflito'));
      expect(copies, hasLength(1));
      expect(copies.single.plainText, contains('local'));
      expect(copies.single.title, contains('conflito local'));
      expect(
        (await local.getNote(localNote.id))?.plainText,
        contains('remota final'),
      );
      expect(await local.unresolvedConflictCount(), 1);
    },
  );

  test(
    'preserves a user-edited conflict copy instead of overwriting it',
    () async {
      final remote = AppDatabase(NativeDatabase.memory());
      final local = AppDatabase(NativeDatabase.memory());
      addTearDown(remote.close);
      addTearDown(local.close);

      final base = DateTime.utc(2026, 1, 1, 10);
      final remoteId = await remote.createNote(
        title: 'Nota',
        content: _delta('v0'),
        updatedAt: base,
      );
      await SnapshotMergeService(local)
          .merge(await SnapshotDocument.capture(remote));
      final localNote = await _noteByTitle(local, 'Nota');
      await local.updateNoteContent(
        localNote.id,
        _delta('local'),
        updatedAt: base.add(const Duration(hours: 2)),
      );
      await NoteSyncBaselines(local).saveBaselines({});

      await remote.updateNoteContent(
        remoteId,
        _delta('remota 1'),
        updatedAt: base.add(const Duration(minutes: 1)),
      );
      final first = await SnapshotDocument.captureDelta(remote, since: base);
      await SnapshotMergeService(local).merge(first!);
      final copy = (await local.allNotes()).singleWhere(
        (note) => note.title.contains('(conflito'),
      );
      await local.updateNoteContent(copy.id, _delta('cópia editada por mim'));

      await remote.updateNoteContent(
        remoteId,
        _delta('remota 2'),
        updatedAt: base.add(const Duration(minutes: 2)),
      );
      final second = await SnapshotDocument.captureDelta(
        remote,
        since: base.add(const Duration(minutes: 1)),
      );
      await SnapshotMergeService(local).merge(second!);

      final copies = (await local.allNotes())
          .where((note) => note.title.contains('(conflito'))
          .toList();
      expect(copies, hasLength(2));
      expect(
        copies.any((note) => note.plainText.contains('cópia editada por mim')),
        isTrue,
      );
      expect(copies.any((note) => note.plainText.contains('remota 2')), isTrue);
    },
  );

  test('merges snapshots containing content-addressed media references', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final remote = AppDatabase(NativeDatabase.memory());
    final local = AppDatabase(NativeDatabase.memory());
    addTearDown(remote.close);
    addTearDown(local.close);
    await remote.createNote(
      title: 'Mídia remota',
      content: jsonEncode([
        {'insert': 'imagem\n'},
        {
          'insert': {'image': tinyPng},
        },
        {'insert': '\n'},
      ]),
    );
    final captured = await SnapshotDocument.capture(remote);
    expect(captured.media, hasLength(1));

    await SnapshotMergeService(local).merge(captured);
    final note = (await local.allNotes()).singleWhere(
      (row) => row.title == 'Mídia remota',
    );
    expect(note.content, contains(tinyPng));
    expect(note.content, isNot(contains(mediaReferencePrefix)));
  });

  test(
    'delta carries attachment search text updated after extraction',
    () async {
      final a = AppDatabase(NativeDatabase.memory());
      final b = AppDatabase(NativeDatabase.memory());
      addTearDown(a.close);
      addTearDown(b.close);
      final noteId = await a.createNote(
        title: 'Nota com texto extraído',
        content: _delta('texto'),
      );
      final bytes = Uint8List.fromList([1, 2, 3]);
      final sha = 'a' * 64;
      await a.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'att-text',
          noteId: noteId,
          name: 'doc.txt',
          mimeType: 'text/plain',
          size: bytes.length,
          sha256: sha,
          bytes: bytes,
        ),
      );
      await SnapshotMergeService(b)
          .merge(await SnapshotDocument.capture(a, externalBlobs: true));
      final since = DateTime.now().subtract(const Duration(seconds: 2));
      await a.mergeAttachmentText(
        attachmentId: 'att-text',
        noteId: noteId,
        content: 'texto extraído depois do sync',
        status: 'done',
        source: 'text',
        updatedAt: DateTime.now(),
      );
      final delta = await SnapshotDocument.captureDelta(
        a,
        since: since,
        externalBlobs: true,
      );
      expect(delta, isNotNull);
      expect(
        delta!.attachmentTexts.single['content'],
        'texto extraído depois do sync',
      );
      final result = await SnapshotMergeService(b).merge(delta);
      expect(result.searchTextsUpdated, 1);
      final syncedText = await b.getAttachmentText('att-text');
      expect(syncedText?.content, 'texto extraído depois do sync');
      expect(syncedText?.status, 'done');
    },
  );

  test('remote empty failed/unsupported search text does not block local extraction', () async {
    final webDevice = AppDatabase(NativeDatabase.memory());
    final desktopDevice = AppDatabase(NativeDatabase.memory());
    addTearDown(webDevice.close);
    addTearDown(desktopDevice.close);

    final noteId = await webDevice.createNote(
      title: 'PDF da web',
      content: _delta('anexo'),
    );
    final bytes = Uint8List.fromList([1, 2, 3]);
    await webDevice.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-from-web',
        noteId: noteId,
        name: 'contrato.pdf',
        mimeType: 'application/pdf',
        size: bytes.length,
        sha256: sha256.convert(bytes).toString(),
        bytes: bytes,
      ),
    );
    await webDevice.upsertAttachmentText(
      attachmentId: 'pdf-from-web',
      noteId: noteId,
      text: '',
      status: 'failed',
      source: 'pdf',
    );

    final snapshot = await SnapshotDocument.capture(webDevice);
    await SnapshotMergeService(desktopDevice).merge(snapshot);

    // The desktop device must keep the row pending (not failed) so its own
    // PDF/OCR engine extracts the text automatically.
    final localRow = await desktopDevice.getAttachmentText('pdf-from-web');
    expect(localRow?.status ?? 'pending', 'pending');
  });
}
