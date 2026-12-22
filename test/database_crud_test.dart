import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/l10n/app_strings.dart';

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  group('AppDatabase', () {
    late AppDatabase db;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    test('CRUD, search, filters, tags, pin, and trash', () async {
      final notebookId = await db.createNotebook('Projetos');
      await db.renameNotebook(notebookId, 'Projetos 2026');
      expect(
        (await db.allNotebooks())
            .firstWhere((row) => row.id == notebookId)
            .name,
        'Projetos 2026',
      );

      final noteId = await db.createNote(
        notebookId: notebookId,
        title: 'Planejamento',
        content: '[{"insert":"linha especial\\n"}]',
      );
      final otherId = await db.createNote(
        title: 'Outra nota',
        content: '[{"insert":"outro conteúdo\\n"}]',
      );

      expect((await db.getNote(noteId))?.plainText, contains('linha especial'));

      final bySearch = await db.watchNotes(query: 'especial').first;
      expect(bySearch.map((note) => note.id), [noteId]);

      final byNotebook = await db.watchNotes(notebookId: notebookId).first;
      expect(byNotebook.map((note) => note.id), [noteId]);

      await db.togglePinned((await db.getNote(noteId))!);
      final pinned = await db.watchNotes(pinnedOnly: true).first;
      expect(pinned.single.id, noteId);

      final tag = await db.ensureTag('trabalho');
      expect((await db.ensureTag('trabalho')).id, tag.id);
      await db.setNoteTags(noteId, [tag.id]);
      final byTag = await db.watchNotes(tagId: tag.id).first;
      expect(byTag.single.id, noteId);
      expect((await db.watchNoteTags(noteId).first).single.name, 'trabalho');

      await db.setTrashed(otherId, true);
      expect(
        (await db.watchNotes().first).map((note) => note.id),
        isNot(contains(otherId)),
      );
      expect((await db.watchNotes(trashed: true).first).single.id, otherId);
      await db.setTrashed(otherId, false);
      expect((await db.getNote(otherId))?.isTrashed, isFalse);

      await db.setNoteNotebook(noteId, null);
      expect((await db.getNote(noteId))?.notebookId, isNull);

      await db.deleteTag(tag.id);
      expect(await db.watchNoteTags(noteId).first, isEmpty);
    });

    test('concurrent ensureTag/ensureNotebook create a single row', () async {
      final tags = await Future.wait([
        for (var index = 0; index < 4; index++) db.ensureTag('Concorrente'),
      ]);
      expect(tags.map((tag) => tag.id).toSet(), hasLength(1));
      expect(
        (await db.allTags()).where((tag) => tag.name == 'Concorrente'),
        hasLength(1),
      );

      final notebookIds = await Future.wait([
        for (var index = 0; index < 4; index++) db.ensureNotebook('Importadas'),
      ]);
      expect(notebookIds.toSet(), hasLength(1));
      expect(
        (await db.allNotebooks()).where((row) => row.name == 'Importadas'),
        hasLength(1),
      );
    });

    test('attachments, settings, and a stable deviceId', () async {
      final noteId = await db.createNote(title: 'Com anexo');
      await db.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'anexo-1',
          noteId: noteId,
          name: 'arquivo.bin',
          mimeType: 'application/octet-stream',
          size: 3,
          sha256: 'sha',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      expect(
        (await db.watchAttachments(noteId).first).single.name,
        'arquivo.bin',
      );
      final metadata = await db.watchAttachmentMetadata(noteId).first;
      expect(metadata.single.name, 'arquivo.bin');
      expect(metadata.single.size, 3);
      expect((await db.allAttachmentMetadata()).single.id, 'anexo-1');
      expect((await db.getAttachment('anexo-1'))?.bytes, [1, 2, 3]);
      await db.deleteAttachment('anexo-1');
      expect(await db.allAttachments(), isEmpty);

      await db.setSetting('tema', 'escuro');
      expect(await db.getSetting('tema'), 'escuro');
      await db.setSetting('tema', 'claro');
      expect(await db.getSetting('tema'), 'claro');

      final first = await db.getOrCreateDeviceId();
      final second = await db.getOrCreateDeviceId();
      expect(second, first);
    });

    test('sync identities, fixed seed, and tombstones', () async {
      await db.ensureAllSyncIds();
      final notebooks = await db.allNotebooks();
      final notes = await db.allNotes();
      final welcomeNotebook = notebooks.firstWhere(
        (row) => row.name == 'Minhas notas',
      );
      final welcomeNote = notes.firstWhere(
        (row) => row.title == 'Bem-vindo ao ForeverNote',
      );
      final mappings = await db.allSyncIds();
      expect(
        mappings.any(
          (row) =>
              row.entity == 'notebook' &&
              row.localId == welcomeNotebook.id &&
              row.syncId == AppDatabase.welcomeNotebookSyncId,
        ),
        isTrue,
      );
      expect(
        mappings.any(
          (row) =>
              row.entity == 'note' &&
              row.localId == welcomeNote.id &&
              row.syncId == AppDatabase.welcomeNoteSyncId,
        ),
        isTrue,
      );

      final noteId = await db.createNote(title: 'Tombstone');
      final syncId = await db.ensureSyncId('note', noteId);
      expect(await db.localIdForSyncId('note', syncId), noteId);
      await db.deleteNotePermanently(noteId);
      expect(await db.localIdForSyncId('note', syncId), isNull);
      expect(
        (await db.allTombstones()).any(
          (row) => row.entity == 'note' && row.syncId == syncId,
        ),
        isTrue,
      );

      final trashNote = await db.createNote(title: 'Lixeira');
      final trashSyncId = await db.ensureSyncId('note', trashNote);
      await db.setTrashed(trashNote, true);
      await db.emptyTrash();
      expect(
        (await db.allTombstones()).any(
          (row) => row.entity == 'note' && row.syncId == trashSyncId,
        ),
        isTrue,
      );

      final notebookId = await db.createNotebook('Caderno excluído');
      final notebookSyncId = await db.ensureSyncId('notebook', notebookId);
      await db.deleteNotebook(notebookId);
      expect(
        (await db.allTombstones()).any(
          (row) => row.entity == 'notebook' && row.syncId == notebookSyncId,
        ),
        isTrue,
      );

      final tag = await db.ensureTag('tag excluída');
      final tagSyncId = await db.ensureSyncId('tag', tag.id);
      await db.deleteTag(tag.id);
      expect(
        (await db.allTombstones()).any(
          (row) => row.entity == 'tag' && row.syncId == tagSyncId,
        ),
        isTrue,
      );
    });

    test(
      'permanent deletion records reminder tombstones and mappings',
      () async {
        final noteId = await db.createNote(title: 'Nota apagada');
        final reminder = await db.createReminder(
          noteId: noteId,
          remindAt: DateTime.utc(2027, 1, 1, 10),
        );
        await db.ensureAllSyncIds();
        final noteSyncId = await db.ensureSyncId('note', noteId);
        final reminderSyncId = await db.ensureSyncId('reminder', reminder.id);

        await db.deleteNotePermanently(noteId);

        expect(await db.getNote(noteId), isNull);
        expect(await db.allReminders(), isEmpty);
        final tombstones = await db.allTombstones();
        expect(
          tombstones.any(
            (row) => row.entity == 'note' && row.syncId == noteSyncId,
          ),
          isTrue,
        );
        expect(
          tombstones.any(
            (row) => row.entity == 'reminder' && row.syncId == reminderSyncId,
          ),
          isTrue,
        );
        final mappings = await db.allSyncIds();
        expect(
          mappings.any((row) => row.entity == 'note' && row.localId == noteId),
          isFalse,
        );
        expect(
          mappings.any(
            (row) => row.entity == 'reminder' && row.localId == reminder.id,
          ),
          isFalse,
        );
      },
    );

    test(
      'empty trash records note and reminder tombstones atomically',
      () async {
        final noteId = await db.createNote(title: 'Lixeira com lembrete');
        final reminder = await db.createReminder(
          noteId: noteId,
          remindAt: DateTime.utc(2027, 1, 1, 11),
        );
        await db.ensureAllSyncIds();
        final noteSyncId = await db.ensureSyncId('note', noteId);
        final reminderSyncId = await db.ensureSyncId('reminder', reminder.id);
        await db.setTrashed(noteId, true);

        await db.emptyTrash();

        expect(await db.getNote(noteId), isNull);
        expect(await db.allReminders(), isEmpty);
        final tombstones = await db.allTombstones();
        expect(
          tombstones.map((row) => '${row.entity}:${row.syncId}'),
          containsAll(['note:$noteSyncId', 'reminder:$reminderSyncId']),
        );
        final mappings = await db.allSyncIds();
        expect(
          mappings.any(
            (row) =>
                (row.entity == 'note' && row.localId == noteId) ||
                (row.entity == 'reminder' && row.localId == reminder.id),
          ),
          isFalse,
        );
      },
    );

    test(
      'failed permanent deletion rolls back note, reminders, and tombstones',
      () async {
        final noteId = await db.createNote(title: 'Rollback');
        final reminder = await db.createReminder(
          noteId: noteId,
          remindAt: DateTime.utc(2027, 1, 1, 12),
        );
        await db.ensureAllSyncIds();
        await db.customStatement('''
        CREATE TRIGGER fail_sync_delete BEFORE DELETE ON sync_ids
        BEGIN
          SELECT RAISE(ABORT, 'blocked');
        END;
      ''');

        await expectLater(
          db.deleteNotePermanently(noteId),
          throwsA(isA<Exception>()),
        );

        expect(await db.getNote(noteId), isNotNull);
        expect(
          (await db.allReminders()).any((row) => row.id == reminder.id),
          isTrue,
        );
        expect(await db.allTombstones(), isEmpty);
        expect(
          (await db.allSyncIds()).any(
            (row) => row.entity == 'note' && row.localId == noteId,
          ),
          isTrue,
        );
        expect(
          (await db.allSyncIds()).any(
            (row) => row.entity == 'reminder' && row.localId == reminder.id,
          ),
          isTrue,
        );
      },
    );

    test(
      'failed empty trash keeps trashed notes and mappings intact',
      () async {
        final noteId = await db.createNote(title: 'Rollback lixeira');
        final reminder = await db.createReminder(
          noteId: noteId,
          remindAt: DateTime.utc(2027, 1, 1, 13),
        );
        await db.ensureAllSyncIds();
        await db.setTrashed(noteId, true);
        await db.customStatement('''
        CREATE TRIGGER fail_sync_delete_trash BEFORE DELETE ON sync_ids
        BEGIN
          SELECT RAISE(ABORT, 'blocked');
        END;
      ''');

        await expectLater(db.emptyTrash(), throwsA(isA<Exception>()));

        expect((await db.getNote(noteId))?.isTrashed, isTrue);
        expect(
          (await db.allReminders()).any((row) => row.id == reminder.id),
          isTrue,
        );
        expect(await db.allTombstones(), isEmpty);
        expect(
          (await db.allSyncIds()).any(
            (row) => row.entity == 'note' && row.localId == noteId,
          ),
          isTrue,
        );
      },
    );
  });
}
