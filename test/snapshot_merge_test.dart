import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/sync/snapshot_merge_service.dart';

String _delta(String text) {
  return jsonEncode([
    {'insert': '$text\n'},
  ]);
}

Future<Note> _noteByTitle(AppDatabase db, String title) async {
  final notes = await db.allNotes();
  return notes.firstWhere((note) => note.title == title);
}

void main() {
  test(
    'merges notes, notebooks, tags, and attachments between two devices',
    () async {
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
          sha256: 'abc',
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
      expect(
        bNotes.where((note) => note.title == 'Nota sincronizada').length,
        1,
      );
      expect(bNotes.length, 2); // welcome + imported
      expect((await b.allNotebooks()).length, 2);
      expect((await b.allTags()).length, 1);
      final bAttachments = await b.allAttachments();
      expect(bAttachments.single.bytes, [1, 2, 3]);
    },
  );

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

  test(
    'does not delete attachments when the remote snapshot omits them',
    () async {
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
          sha256: 'abc',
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
    },
  );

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
        sha256: 'sha-att',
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
    );
    await SnapshotMergeService(b).merge(await SnapshotDocument.capture(a));

    final noteB = await _noteByTitle(b, 'Nota com lembrete');
    final reminderB = (await b.allReminders()).single;
    expect(reminderB.noteId, noteB.id);
    expect(reminderB.message, 'Revisar');
    expect(reminderB.done, isFalse);

    await Future<void>.delayed(const Duration(seconds: 1));
    final since = DateTime.now().subtract(const Duration(seconds: 1));
    await a.updateReminder(
      id: reminder.id,
      remindAt: DateTime.utc(2027, 1, 3, 11),
      message: 'Revisar depois',
    );
    final delta = await SnapshotDocument.captureDelta(a, since: since);
    expect(delta, isNotNull);
    expect(delta!.reminders.single['message'], 'Revisar depois');
    await SnapshotMergeService(b).merge(delta);
    final updatedB = (await b.allReminders()).single;
    expect(updatedB.message, 'Revisar depois');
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
}
