import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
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
}
