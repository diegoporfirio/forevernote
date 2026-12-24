import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_key_store.dart';
import 'package:forevernote/data/database_maintenance_io.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

class _InMemoryKeyStorage implements SecureKeyStorage {
  String? value = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String next) async {
    value = next;
  }

  @override
  Future<void> delete() async {
    value = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('archiveAndResetLocalDatabase preserves sqlite copy, cleans sidecars, and deletes key', () async {
    SharedPreferences.setMockInitialValues({
      'forevernote.db.key.fallback.v1': 'fallback',
    });
    final directory = await Directory.systemTemp.createTemp('fn-recovery-');
    addTearDown(() => directory.delete(recursive: true));

    final dbFile = File(p.join(directory.path, 'forevernote.sqlite'));
    final walFile = File('${dbFile.path}-wal');
    final shmFile = File('${dbFile.path}-shm');
    await dbFile.writeAsBytes([1, 2, 3, 4]);
    await walFile.writeAsBytes([5, 6]);
    await shmFile.writeAsBytes([7, 8]);

    final storage = _InMemoryKeyStorage();
    final archivedPath = await archiveAndResetLocalDatabase(
      directory: directory,
      keyStore: DatabaseKeyStore(secureStorage: storage),
      now: DateTime.utc(2026, 12, 24, 12, 30, 0),
    );

    expect(archivedPath, isNotNull);
    expect(await dbFile.exists(), isFalse);
    expect(await walFile.exists(), isFalse);
    expect(await shmFile.exists(), isFalse);
    expect(await File(archivedPath!).readAsBytes(), [1, 2, 3, 4]);
    expect(storage.value, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('forevernote.db.key.fallback.v1'), isNull);
  });
}
