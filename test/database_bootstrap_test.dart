import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/data/database_bootstrap_io.dart';
import 'package:path/path.dart' as p;

const _key = '1111111111111111111111111111111111111111111111111111111111111111';
const _wrongKey =
    '2222222222222222222222222222222222222222222222222222222222222222';

Future<bool> _hasSqliteHeader(File file) async {
  final handle = await file.open();
  try {
    final header = await handle.read(16);
    return header.length == 16 &&
        String.fromCharCodes(header.sublist(0, 15)) == 'SQLite format 3';
  } finally {
    await handle.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'migrates a plaintext database to SQLCipher without losing data',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'forevernote_db_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File(p.join(directory.path, 'forevernote.sqlite'));

      final plaintext = AppDatabase(NativeDatabase(file));
      final notebookId = await plaintext.createNotebook('Migrado');
      await plaintext.createNote(
        notebookId: notebookId,
        title: 'Nota migrada',
        content: '[{"insert":"conteúdo preservado\\n"}]',
      );
      await plaintext.close();
      expect(await _hasSqliteHeader(file), isTrue);

      final encrypted = await openDatabaseAt(file, _key);
      final cipher = await encrypted
          .customSelect('PRAGMA cipher_version')
          .get();
      expect(cipher, isNotEmpty);
      final notes = await encrypted.allNotes();
      expect(notes.any((note) => note.title == 'Nota migrada'), isTrue);
      await encrypted.close();

      expect(await _hasSqliteHeader(file), isFalse);
      expect(await File('${file.path}.plaintext.bak').exists(), isFalse);

      final reopened = await openDatabaseAt(file, _key);
      expect(
        (await reopened.allNotes()).any((note) => note.title == 'Nota migrada'),
        isTrue,
      );
      await reopened.close();

      await expectLater(
        openDatabaseAt(file, _wrongKey),
        throwsA(isA<Exception>()),
      );
    },
  );

  test(
    'recovers an interrupted migration when the main database is gone',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'forevernote_db_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File(p.join(directory.path, 'forevernote.sqlite'));
      final backup = File('${file.path}.plaintext.bak');

      final plaintext = AppDatabase(NativeDatabase(file));
      await plaintext.createNote(
        title: 'Sobreviveu',
        content: '[{"insert":"dados originais\\n"}]',
      );
      await plaintext.close();
      await file.rename(backup.path);

      final recovered = await openDatabaseAt(file, _key);
      expect(
        (await recovered.allNotes()).any((note) => note.title == 'Sobreviveu'),
        isTrue,
      );
      await recovered.close();
      expect(await backup.exists(), isFalse);
    },
  );

  test(
    'recovers an interrupted migration with an empty encrypted database',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'forevernote_db_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File(p.join(directory.path, 'forevernote.sqlite'));
      final backup = File('${file.path}.plaintext.bak');
      final empty = File(p.join(directory.path, 'empty.sqlite'));

      final plaintext = AppDatabase(NativeDatabase(file));
      await plaintext.createNote(
        title: 'Resgatada',
        content: '[{"insert":"conteúdo\\n"}]',
      );
      await plaintext.close();
      await file.rename(backup.path);

      final emptyDatabase = await openDatabaseAt(empty, _key);
      await emptyDatabase.close();
      await empty.rename(file.path);

      final recovered = await openDatabaseAt(file, _key);
      expect(
        (await recovered.allNotes()).any((note) => note.title == 'Resgatada'),
        isTrue,
      );
      await recovered.close();
      expect(await backup.exists(), isFalse);
    },
  );
}
