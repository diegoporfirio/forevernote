import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dart:convert';

import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:path/path.dart' as p;

void main() {
  test(
    'upgrades a v1 database to the current schema and backfills sync ids',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'forevernote_migration_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File(p.join(directory.path, 'legacy.sqlite'));

      // Build the current schema, trim it to the v1 shape, and reset
      // user_version so the real migrator runs from v1 to current.
      final seed = AppDatabase(NativeDatabase(file));
      final legacyNotebookId = await seed.createNotebook('Legado');
      final legacyNoteId = await seed.createNote(
        notebookId: legacyNotebookId,
        title: 'Nota antiga',
        content: '[{"insert":"conteúdo v1\\n"}]',
      );
      await seed.customStatement('PRAGMA foreign_keys = OFF');
      for (final table in const [
        'sync_tombstones',
        'sync_ids',
        'note_conflicts',
        'note_image_texts',
        'attachment_texts',
        'reminders',
        'recovery_points',
        'note_versions',
        'note_templates',
      ]) {
        await seed.customStatement('DROP TABLE IF EXISTS $table');
      }
      await seed.customStatement('PRAGMA user_version = 1');
      await seed.close();

      final upgraded = AppDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);

      final notes = await upgraded.allNotes();
      expect(
        notes.any(
          (note) => note.id == legacyNoteId && note.title == 'Nota antiga',
        ),
        isTrue,
      );

      // Tables introduced after v1 exist and accept writes.
      final reminder = await upgraded.createReminder(
        noteId: legacyNoteId,
        remindAt: DateTime.utc(2027, 1, 1),
        message: 'Lembrete pós-migração',
      );
      expect(await upgraded.allReminders(), hasLength(1));

      // Sync identities were backfilled after all tables were created.
      final syncIds = await upgraded.allSyncIds();
      expect(
        syncIds.any(
          (row) => row.entity == 'note' && row.localId == legacyNoteId,
        ),
        isTrue,
      );
      expect(
        syncIds.any(
          (row) => row.entity == 'notebook' && row.localId == legacyNotebookId,
        ),
        isTrue,
      );
      expect(
        syncIds.any(
          (row) => row.entity == 'reminder' && row.localId == reminder.id,
        ),
        isTrue,
      );

      final version = await upgraded
          .customSelect('PRAGMA user_version')
          .getSingle();
      expect(version.data.values.first, greaterThanOrEqualTo(12));
    },
  );

  test('upgrades a v7 database adding columns to existing tables', () async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_migration_v7_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'legacy_v7.sqlite'));

    final seed = AppDatabase(NativeDatabase(file));
    final noteId = await seed.createNote(
      title: 'Nota v7',
      content: '[{"insert":"conteúdo v7\\n"}]',
    );
    await seed.customStatement('PRAGMA foreign_keys = OFF');
    for (final table in const ['note_conflicts', 'note_image_texts']) {
      await seed.customStatement('DROP TABLE IF EXISTS $table');
    }
    await seed.customStatement(
      'ALTER TABLE attachment_texts DROP COLUMN page_starts',
    );
    await seed.customStatement('ALTER TABLE reminders DROP COLUMN updated_at');
    await seed.customStatement('ALTER TABLE reminders DROP COLUMN recurrence');
    await seed.customStatement('ALTER TABLE note_versions DROP COLUMN label');
    await seed.customStatement(
      'ALTER TABLE note_versions DROP COLUMN is_checkpoint',
    );
    await seed.customStatement('PRAGMA user_version = 7');
    await seed.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    final note = await upgraded.getNote(noteId);
    expect(note?.title, 'Nota v7');
    final reminder = await upgraded.createReminder(
      noteId: noteId,
      remindAt: DateTime.utc(2027, 2, 1),
      message: 'Lembrete v7',
    );
    expect(await upgraded.allReminders(), hasLength(1));
    final attachmentText = await upgraded
        .customSelect('SELECT page_starts FROM attachment_texts LIMIT 1')
        .get();
    expect(attachmentText, isEmpty);
    final storedReminder = (await upgraded.allReminders()).single;
    expect(storedReminder.id, reminder.id);
    expect(storedReminder.updatedAt, isNotNull);
  });

  test('upgrades v11 inline history versions to content-addressed media', () async {
    const tinyPng =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_migration_v11_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'legacy_v11.sqlite'));

    final seed = AppDatabase(NativeDatabase(file));
    final noteId = await seed.createNote(
      title: 'Nota v11',
      content: '[{"insert":"texto\\n"}]',
    );
    final imageContent = jsonEncode([
      {'insert': 'com imagem\n'},
      {
        'insert': {'image': tinyPng},
      },
      {'insert': '\n'},
    ]);
    await seed
        .into(seed.noteVersions)
        .insert(
          NoteVersionsCompanion.insert(
            noteId: noteId,
            title: 'Nota v11',
            content: imageContent,
            plainText: 'com imagem',
          ),
        );
    await seed.customStatement('DROP TABLE media_blobs');
    await seed.customStatement('ALTER TABLE reminders DROP COLUMN recurrence');
    await seed.customStatement('ALTER TABLE note_versions DROP COLUMN label');
    await seed.customStatement(
      'ALTER TABLE note_versions DROP COLUMN is_checkpoint',
    );
    await seed.customStatement('PRAGMA user_version = 11');
    await seed.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final version = (await upgraded.allNoteVersions()).single;
    expect(version.content, contains(mediaReferencePrefix));
    expect(version.content, isNot(contains('data:image')));
    final blobs = await upgraded.mediaBlobsForHashes([
      inlineImageHash(tinyPng),
    ]);
    expect(blobs, hasLength(1));
    expect(blobs.single.bytes, decodeDataUriBytes(tinyPng));
  });
}
