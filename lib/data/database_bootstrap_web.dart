import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';

import '../security/vault_storage.dart';
import '../services/backup/snapshot_document.dart';
import 'app_database.dart';
import 'database_key_gate_web.dart';
import 'database_key_store.dart';
import 'web_database_name.dart';

const String _legacyDatabaseName = legacyWebDatabaseName;
const String _migratedDatabaseName = migratedWebDatabaseName;

// Drift uses /database inside the virtual file system.
const String _databasePath = '/database';

/// Opens the local database on the web with SQLite3MultipleCiphers.
///
/// The key is derived from the vault master key and only exists in memory: the
/// database is only opened after the user unlocks the vault (or restores a
/// backup). There is no plaintext fallback.
Future<AppDatabase> openAppDatabase() async {
  return AppDatabase(
    LazyDatabase(() async {
      final keys = await DatabaseKeyGate.instance.keys;
      final sqlite3 = await WasmSqlite3.loadFromUrl(
        Uri.parse('sqlite3mc.wasm'),
      );
      final databases =
          await IndexedDbFileSystem.databases() ?? const <String>{};
      final metadata = await VaultStorage().readMetadata();
      final scopedName = metadata == null
          ? null
          : scopedWebDatabaseName(metadata.vaultId);

      // Vaults restored into a browser that still holds another vault's
      // database use their own IndexedDB database instead of reusing it.
      if (scopedName != null && databases.contains(scopedName)) {
        return _openEncrypted(sqlite3, scopedName, keys);
      }

      if (databases.contains(_migratedDatabaseName)) {
        try {
          final executor = await _openEncrypted(
            sqlite3,
            _migratedDatabaseName,
            keys,
          );
          // Cleanup of a previous migration that failed to delete the
          // plaintext database. Only happens after the encrypted copy opened.
          if (databases.contains(_legacyDatabaseName)) {
            try {
              await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
            } catch (_) {
              // Best effort; the encrypted database is already in use.
            }
          }
          return executor;
        } on StateError {
          if (scopedName == null) {
            rethrow;
          }
        }
      }

      if (databases.contains(_legacyDatabaseName)) {
        final fileSystem = await IndexedDbFileSystem.open(
          dbName: _legacyDatabaseName,
        );
        sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);
        if (await _isPlaintext(fileSystem)) {
          return _migratePlaintext(sqlite3, fileSystem, keys);
        }
        try {
          return await _openEncrypted(
            sqlite3,
            _legacyDatabaseName,
            keys,
            fileSystem: fileSystem,
          );
        } on StateError {
          if (scopedName == null) {
            rethrow;
          }
          await fileSystem.close();
        }
      }

      return _openEncrypted(sqlite3, scopedName ?? _legacyDatabaseName, keys);
    }),
  );
}

Future<QueryExecutor> _openEncrypted(
  WasmSqlite3 sqlite3,
  String databaseName,
  WebDatabaseKeys keys, {
  IndexedDbFileSystem? fileSystem,
}) async {
  final fs = fileSystem ?? await IndexedDbFileSystem.open(dbName: databaseName);
  if (fileSystem == null) {
    sqlite3.registerVirtualFileSystem(fs, makeDefault: true);
  }

  final candidates = <String>[
    keys.openKey,
    if (keys.rekeyTo != null && keys.rekeyTo != keys.openKey) keys.rekeyTo!,
  ];
  Object? lastError;
  for (final key in candidates) {
    final raw = _openRaw(sqlite3, fs, key);
    try {
      await _verify(raw);
      if (keys.rekeyTo != null && key == keys.openKey) {
        await _rekey(raw, keys.rekeyTo!);
      }
      if (keys.rekeyTo != null) {
        // Rekey complete (or the database was already using the derived key):
        // the old key is no longer needed.
        await const DatabaseKeyStore().deleteStoredKey();
      }
      return WasmDatabase.opened(raw);
    } catch (error) {
      raw.close();
      lastError = error;
    }
  }

  if (fileSystem == null) {
    await fs.close();
  }
  throw StateError(
    'Não foi possível abrir o banco criptografado do navegador. '
    'Nenhum dado foi apagado. Verifique a senha do cofre ou restaure um '
    'backup. Detalhe: $lastError',
  );
}

CommonDatabase _openRaw(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem fileSystem,
  String key,
) {
  final raw = sqlite3.open(
    _databasePath,
    vfs: 'multipleciphers-${fileSystem.name}',
  );
  raw.execute("PRAGMA key = '$key';");
  return raw;
}

Future<void> _verify(CommonDatabase raw) async {
  final cipher = raw.select('PRAGMA cipher');
  if (cipher.isEmpty) {
    throw StateError('SQLite3MultipleCiphers não está disponível no web.');
  }
  raw.select('SELECT count(*) FROM sqlite_master');
}

Future<void> _rekey(CommonDatabase raw, String newKey) async {
  raw.execute("PRAGMA rekey = '$newKey';");
  raw.select('SELECT count(*) FROM sqlite_master');
}

/// Migrates an old plaintext database to a separate encrypted database.
///
/// The original database is only deleted after the encrypted copy has been
/// created, restored, and verified. If anything fails, the plaintext stays
/// intact.
Future<QueryExecutor> _migratePlaintext(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem plaintextFileSystem,
  WebDatabaseKeys keys,
) async {
  final rawPlain = sqlite3.open(_databasePath, vfs: plaintextFileSystem.name);
  final plaintext = AppDatabase(WasmDatabase.opened(rawPlain));
  final snapshot = await SnapshotDocument.capture(plaintext);
  await plaintext.close();
  await plaintextFileSystem.close();

  final encrypted = await IndexedDbFileSystem.open(
    dbName: _migratedDatabaseName,
  );
  sqlite3.registerVirtualFileSystem(encrypted, makeDefault: true);
  final newKey = keys.rekeyTo ?? keys.openKey;
  final raw = _openRaw(sqlite3, encrypted, newKey);
  try {
    await _verify(raw);
    final database = AppDatabase(WasmDatabase.opened(raw));
    await snapshot.restoreInto(database);
    await _verify(raw);
    if (keys.rekeyTo != null) {
      await const DatabaseKeyStore().deleteStoredKey();
    }
  } catch (error) {
    raw.close();
    await encrypted.close();
    await IndexedDbFileSystem.deleteDatabase(_migratedDatabaseName);
    throw StateError(
      'Falha ao migrar o banco do navegador para o formato cifrado. '
      'O banco original em texto claro foi preservado. Detalhe: $error',
    );
  }

  // The encrypted copy is ready; deletes the plaintext (best effort).
  await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
  return WasmDatabase.opened(raw);
}

Future<bool> _isPlaintext(IndexedDbFileSystem fileSystem) async {
  if (fileSystem.xAccess(_databasePath, 0) == 0) {
    return false;
  }
  final opened = fileSystem.xOpen(
    Sqlite3Filename(_databasePath),
    SqlFlag.SQLITE_OPEN_READONLY,
  );
  final file = opened.file;
  final header = Uint8List(16);
  try {
    file.xRead(header, 0);
  } catch (_) {
    return false;
  } finally {
    file.xClose();
  }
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
  for (var index = 0; index < sqliteHeader.length; index++) {
    if (header[index] != sqliteHeader[index]) {
      return false;
    }
  }
  return true;
}
