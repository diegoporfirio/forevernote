import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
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
    await seed.customStatement('DROP INDEX IF EXISTS idx_note_versions_prune');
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
    await seed.customStatement('DROP INDEX IF EXISTS idx_note_versions_prune');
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

  test('upgrades a v14 database collapsing duplicate sync ids', () async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_migration_v14_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'legacy_v14.sqlite'));

    final seed = AppDatabase(NativeDatabase(file));
    final tagId = await seed.ensureTag('legado').then((tag) => tag.id);
    final templateId = await seed.createTemplate(
      name: 'Modelo legado',
      title: '',
      content: '[{"insert":"x\\n"}]',
    );
    await seed.customStatement('PRAGMA foreign_keys = OFF');
    await seed.customStatement(
      'DROP INDEX IF EXISTS idx_sync_ids_entity_sync_id',
    );
    await seed.customStatement('DROP TABLE applied_deltas');
    await seed.customStatement('DROP TABLE sync_id_aliases');
    await seed.customStatement('ALTER TABLE tags DROP COLUMN updated_at');
    await seed.customStatement(
      'ALTER TABLE note_templates DROP COLUMN updated_at',
    );
    // Legacy duplicates: the same (entity, sync_id) mapped to two rows.
    await seed.customStatement(
      "INSERT INTO sync_ids (entity, local_id, sync_id) "
      "VALUES ('tag', $tagId, 'dup-sync-id'), "
      "('tag', ${tagId + 100}, 'dup-sync-id')",
    );
    await seed.customStatement('PRAGMA user_version = 14');
    await seed.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);

    final version = await upgraded
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(version.data.values.first, 20);

    final duplicates = await upgraded
        .customSelect(
          "SELECT COUNT(*) AS n FROM sync_ids "
          "WHERE entity = 'tag' AND sync_id = 'dup-sync-id'",
        )
        .getSingle();
    expect(duplicates.data['n'], 1);

    // The unique index now rejects a fresh duplicate mapping.
    await expectLater(
      upgraded.customStatement(
        "INSERT INTO sync_ids (entity, local_id, sync_id) "
        "VALUES ('tag', ${tagId + 200}, 'dup-sync-id')",
      ),
      throwsA(isA<Object>()),
    );

    final tag = (await upgraded.allTags()).single;
    expect(tag.updatedAt, isNotNull);
    final template = (await upgraded.allTemplates()).firstWhere(
      (row) => row.id == templateId,
    );
    expect(template.updatedAt, template.createdAt);

    // New tables exist and accept writes.
    await upgraded.customStatement(
      "INSERT INTO applied_deltas (file_id, file_name, applied_at) "
      "VALUES ('drive-1', 'dev_1.fnec', CURRENT_TIMESTAMP)",
    );
    await upgraded.customStatement(
      "INSERT INTO sync_id_aliases (entity, retired_sync_id, canonical_sync_id) "
      "VALUES ('tag', 'old-id', 'new-id')",
    );
  });

  test('upgrades v15 media hashes to canonical data URIs', () async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_migration_v15_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'legacy_v15.sqlite'));

    final seed = AppDatabase(NativeDatabase(file));
    final noteId = await seed.createNote(
      title: 'Nota v15',
      content: '[{"insert":"texto\\n"}]',
    );
    const rawUri = 'data:image/png;base64,iVBORw0KGgo=\n';
    final bytes = decodeDataUriBytes(rawUri)!;
    final oldHash = sha256.convert(utf8.encode(rawUri)).toString();
    final canonicalHash = mediaDataUriHash('image/png', bytes);
    expect(canonicalHash, isNot(oldHash));
    await seed
        .into(seed.mediaBlobs)
        .insert(
          MediaBlobsCompanion.insert(
            sha256: oldHash,
            mimeType: 'image/png',
            size: bytes.length,
            bytes: bytes,
          ),
        );
    await seed
        .into(seed.noteVersions)
        .insert(
          NoteVersionsCompanion.insert(
            noteId: noteId,
            title: 'Nota v15',
            content: jsonEncode([
              {
                'insert': {'image': 'fnmedia:$oldHash'},
              },
              {'insert': '\n'},
            ]),
            plainText: '',
          ),
        );
    await seed
        .into(seed.noteImageTexts)
        .insert(
          NoteImageTextsCompanion.insert(
            noteId: noteId,
            imageHash: oldHash,
            status: const Value('done'),
            content: const Value('legado'),
          ),
        );
    await seed.customStatement('PRAGMA user_version = 15');
    await seed.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final versionRow = await upgraded
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(versionRow.data.values.first, 20);
    final blobs = await upgraded.allMediaBlobs();
    expect(blobs, hasLength(1));
    expect(blobs.single.sha256, canonicalHash);
    expect(blobs.single.bytes, orderedEquals(bytes));
    final version = (await upgraded.allNoteVersions()).single;
    expect(version.content, contains(mediaReference(canonicalHash)));
    expect(version.content, isNot(contains(oldHash)));
    expect(await upgraded.allNoteImageTexts(), isEmpty);
  });

  test('upgrades v18 databases with empty habits tables', () async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_migration_v18_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'legacy_v18.sqlite'));

    final seed = AppDatabase(NativeDatabase(file));
    final noteId = await seed.createNote(
      title: 'Nota v18',
      content: '[{"insert":"texto\\n"}]',
    );
    await seed.customStatement('DROP TABLE habit_entries');
    await seed.customStatement('DROP TABLE habits');
    await seed.customStatement('PRAGMA user_version = 18');
    await seed.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final versionRow = await upgraded
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(versionRow.data.values.first, 20);
    expect((await upgraded.getNote(noteId))?.title, 'Nota v18');
    expect(await upgraded.allHabits(), isEmpty);
    expect(await upgraded.allHabitEntries(), isEmpty);

    final habitId = await upgraded.createHabit(title: 'Beber água');
    await upgraded.setHabitEntry(
      habitId: habitId,
      day: '2026-12-27',
      done: true,
    );
    final habit = await upgraded.getHabit(habitId);
    expect(habit?.title, 'Beber água');
    expect((await upgraded.getHabitEntry(habitId, '2026-12-27'))?.done, isTrue);
  });

  test('upgrades v19 habits to the nullable weekly quota column', () async {
    final directory = await Directory.systemTemp.createTemp(
      'forevernote_migration_v19_',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'legacy_v19.sqlite'));

    final seed = AppDatabase(NativeDatabase(file));
    final habitId = await seed.createHabit(
      title: 'Beber água',
      weekdays: 0x15,
      now: DateTime(2026, 12, 20, 8),
    );
    await seed.setHabitEntry(habitId: habitId, day: '2026-12-20', done: true);
    await seed.customStatement('ALTER TABLE habits DROP COLUMN weekly_target');
    await seed.customStatement('PRAGMA user_version = 19');
    await seed.close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final versionRow = await upgraded
        .customSelect('PRAGMA user_version')
        .getSingle();
    expect(versionRow.data.values.first, 20);
    final migrated = (await upgraded.getHabit(habitId))!;
    expect(migrated.title, 'Beber água');
    expect(migrated.weekdays, 0x15);
    expect(migrated.weeklyTarget, isNull);
    expect((await upgraded.getHabitEntry(habitId, '2026-12-20'))?.done, isTrue);

    final weeklyId = await upgraded.createHabit(title: 'Ler', weeklyTarget: 3);
    expect((await upgraded.getHabit(weeklyId))?.weeklyTarget, 3);
  });
}
