import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/backup/snapshot_document.dart';
import 'app_database.dart';
import 'cipher_pragmas.dart';
import 'database_key_store.dart';

/// Opens the encrypted local database with SQLCipher (native).
///
/// Old plaintext databases are migrated automatically: the snapshot is
/// captured, the file is renamed, the encrypted database is created, and the
/// snapshot is restored. On failure, the original file is restored.
Future<AppDatabase> openAppDatabase() async {
  final directory = await getApplicationDocumentsDirectory();
  final file = File(p.join(directory.path, 'forevernote.sqlite'));
  final hexKey = await _resolveHexKey(file);

  return openDatabaseAt(file, hexKey);
}

/// Picks the database key for [file] without ever generating a fresh key
/// over an existing encrypted database.
///
/// A fresh install (or a legacy plaintext database about to be migrated)
/// may create a key. But when an encrypted, non-empty database already
/// exists, a missing stored key means the local key was lost (Keystore
/// cleared, device restored from an OS backup without secure storage,
/// ...): generating a new key would only fail later with a generic error,
/// so [DatabaseKeyStore.requireStoredHexKey] fails with the real cause.
Future<String> _resolveHexKey(File file) async {
  const store = DatabaseKeyStore();
  if (await file.exists() &&
      await file.length() > 0 &&
      !await _isPlaintext(file)) {
    return store.requireStoredHexKey();
  }
  return store.getOrCreateHexKey();
}

/// Opens (or migrates) the database at a specific path. Exposed for tests.
Future<AppDatabase> openDatabaseAt(File file, String hexKey) async {
  await _recoverInterruptedMigration(file);
  if (await file.exists() && await _isPlaintext(file)) {
    return _migratePlaintext(file, hexKey);
  }
  return _openEncrypted(file, hexKey);
}

/// Recovers a migration that was interrupted (crash, power loss, etc.).
///
/// The plaintext backup only exists while the migration has not finished: on
/// success it is deleted, and on error it is renamed back. Therefore, if it is
/// still there, it is the most reliable complete copy and becomes the main
/// database again before the migration is redone.
Future<void> _recoverInterruptedMigration(File file) async {
  final backup = File('${file.path}.plaintext.bak');
  if (!await backup.exists()) {
    return;
  }
  if (await file.exists()) {
    final failed = File('${file.path}.migration-failed');
    if (await failed.exists()) {
      await failed.delete();
    }
    await file.rename(failed.path);
  }
  await _deleteSidecars(file);
  await backup.rename(file.path);
}

Future<AppDatabase> _openEncrypted(File file, String hexKey) async {
  final database = AppDatabase(
    driftDatabase(
      name: 'forevernote',
      native: DriftNativeOptions(
        databasePath: () async => file.path,
        tempDirectoryPath: () async => file.parent.path,
        setup: (connection) {
          // Pin the codec parameters before the key so existing
          // databases open with the parameters they were created with,
          // regardless of library compile-time defaults.
          applyPinnedCipherPragmas(connection.execute);
          connection.execute('PRAGMA key = "x\'$hexKey\'";');
          // WAL allows readers and writers to proceed concurrently, which
          // matters for Drift streams while autosave/OCR write. Drift does
          // not enable WAL on its own.
          connection.execute('PRAGMA journal_mode = WAL;');
        },
      ),
    ),
  );
  final cipher = await database.customSelect('PRAGMA cipher_version').get();
  if (cipher.isEmpty) {
    await database.close();
    throw StateError('SQLCipher não está disponível neste build.');
  }
  // Force a real read through the codec right at open time (mirrors the web
  // bootstrap check): with a wrong or lost key the failure must surface
  // here with the actual cause, not deep inside the first user query.
  try {
    await database
        .customSelect('SELECT count(*) AS entries FROM sqlite_master')
        .get();
  } catch (_) {
    await database.close();
    throw StateError(
      'Não foi possível ler o banco local com a chave salva. O banco pode estar corrompido ou a chave foi perdida; restaure um backup (.fnec).',
    );
  }
  return database;
}

Future<AppDatabase> _migratePlaintext(File file, String hexKey) async {
  final plaintext = AppDatabase(NativeDatabase(file));
  final snapshot = await SnapshotDocument.capture(plaintext);
  await plaintext.close();

  final backup = File('${file.path}.plaintext.bak');
  if (await backup.exists()) {
    await backup.delete();
  }
  await _deleteSidecars(file);
  await file.rename(backup.path);

  AppDatabase? encrypted;
  try {
    encrypted = await _openEncrypted(file, hexKey);
    await snapshot.restoreInto(encrypted);
    await backup.delete();
    return encrypted;
  } catch (error) {
    try {
      await encrypted?.close();
    } catch (_) {
      // Ignore failure to close a connection that may not even have opened.
    }
    try {
      await _deleteSidecars(file);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Best effort.
    }
    try {
      await backup.rename(file.path);
    } catch (_) {
      // The original file may remain as .plaintext.bak.
    }
    throw StateError(
      'Falha ao migrar o banco para SQLCipher. O arquivo original foi '
      'preservado para uma nova tentativa. Detalhe: $error',
    );
  }
}

Future<bool> _isPlaintext(File file) async {
  final handle = await file.open();
  try {
    final header = await handle.read(16);
    const sqliteHeader = [
      0x53,
      0x51,
      0x4C,
      0x69,
      0x74,
      0x65,
      0x20,
      0x66,
      0x6F,
      0x72,
      0x6D,
      0x61,
      0x74,
      0x20,
      0x33,
      0x00,
    ];
    if (header.length < sqliteHeader.length) {
      return false;
    }
    for (var index = 0; index < sqliteHeader.length; index++) {
      if (header[index] != sqliteHeader[index]) {
        return false;
      }
    }
    return true;
  } finally {
    await handle.close();
  }
}

Future<void> _deleteSidecars(File file) async {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('${file.path}$suffix');
    if (await sidecar.exists()) {
      try {
        await sidecar.delete();
      } catch (_) {
        // Ignore.
      }
    }
  }
}
