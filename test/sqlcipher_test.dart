import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/data/database_bootstrap_io.dart';

const _hexKey =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

void main() {
  test('sqlcipher is active', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (database) {
          database.execute("PRAGMA key = 'chave-de-teste';");
        },
      ),
    );
    addTearDown(db.close);
    final version = await db.customSelect('PRAGMA cipher_version').get();
    expect(version, isNotEmpty);
    expect(version.first.data['cipher_version'], isNotNull);
  });

  test(
    'database created with pinned pragmas reopens with the same key',
    () async {
      final directory = await Directory.systemTemp.createTemp('fn-pin-fresh-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/fresh.sqlite');

      final first = await openDatabaseAt(file, _hexKey);
      await first.setSetting('pin-test', 'criado');
      await first.close();

      final reopened = await openDatabaseAt(file, _hexKey);
      addTearDown(reopened.close);
      expect(await reopened.getSetting('pin-test'), 'criado');
    },
  );

  test('database created without pinned pragmas still opens through the '
      'pinned bootstrap', () async {
    final directory = await Directory.systemTemp.createTemp('fn-pin-legacy-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/legacy.sqlite');

    // Simulate a database created by a build that only set the key
    // (library compile-time defaults): the pinned bootstrap must
    // still open it with the very same parameters.
    final legacy = AppDatabase(
      driftDatabase(
        name: 'forevernote',
        native: DriftNativeOptions(
          databasePath: () async => file.path,
          tempDirectoryPath: () async => directory.path,
          setup: (connection) {
            connection.execute('PRAGMA key = "x\'$_hexKey\'";');
          },
        ),
      ),
    );
    await legacy.setSetting('pin-test', 'legado');
    await legacy.close();

    final reopened = await openDatabaseAt(file, _hexKey);
    addTearDown(reopened.close);
    expect(await reopened.getSetting('pin-test'), 'legado');
  });
}
