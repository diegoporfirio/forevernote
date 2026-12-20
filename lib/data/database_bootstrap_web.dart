import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';

import '../security/vault_storage.dart';
import '../services/backup/snapshot_document.dart';
import 'app_database.dart';
import 'database_key_gate_web.dart';
import 'database_key_store.dart';
import 'web_database_bootstrap_policy.dart';
import 'web_database_name.dart';
import 'web_encrypted_database.dart';

const String _legacyDatabaseName = legacyWebDatabaseName;
const String _migratedDatabaseName = migratedWebDatabaseName;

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
      final databases = (await IndexedDbFileSystem.databases() ?? const [])
          .toSet();
      final metadata = await VaultStorage().readMetadata();
      final scopedName = metadata == null
          ? null
          : scopedWebDatabaseName(metadata.vaultId);

      switch (planWebBootstrap(scopedName: scopedName, databases: databases)) {
        case WebBootstrapPlan.openScoped:
          return _openEncrypted(sqlite3, scopedName!, keys);

        case WebBootstrapPlan.openMigrated:
          try {
            final executor = await _openEncrypted(
              sqlite3,
              _migratedDatabaseName,
              keys,
            );
            // Cleanup of a previous migration that failed to delete the
            // plaintext database. Only happens after the encrypted copy opened
            // and only when the legacy database really is plaintext: another
            // vault may have its own encrypted legacy database under this name.
            await _deleteLegacyPlaintextIfSafe(databases);
            return executor;
          } on StateError {
            if (migratedOpenFailureAction(scopedName: scopedName) ==
                MigratedOpenFailureAction.rethrowError) {
              rethrow;
            }
            // The migrated database belongs to another vault (or cannot be
            // opened with this vault's key). Never delete, overwrite, or run a
            // plaintext migration over it; open this vault's own database.
            return _openEncrypted(sqlite3, scopedName!, keys);
          }

        case WebBootstrapPlan.openLegacy:
          final fileSystem = await IndexedDbFileSystem.open(
            dbName: _legacyDatabaseName,
          );
          sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);
          if (await _isPlaintext(fileSystem)) {
            return _migratePlaintext(
              sqlite3,
              fileSystem,
              keys,
              scopedName: scopedName,
            );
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
            return _openEncrypted(sqlite3, scopedName, keys);
          }

        case WebBootstrapPlan.openFresh:
          return _openEncrypted(
            sqlite3,
            scopedName ?? _legacyDatabaseName,
            keys,
          );
      }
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
    final raw = openEncryptedWebDatabase(sqlite3, fs, key);
    try {
      await verifyEncryptedWebDatabase(raw);
      if (keys.rekeyTo != null && key == keys.openKey) {
        await rekeyEncryptedWebDatabase(raw, keys.rekeyTo!);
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

/// Migrates an old plaintext database to a separate encrypted database.
///
/// The original database is only deleted after the encrypted copy has been
/// created, restored, and verified. If anything fails, the plaintext stays
/// intact and only a database created by this migration is removed.
Future<QueryExecutor> _migratePlaintext(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem plaintextFileSystem,
  WebDatabaseKeys keys, {
  required String? scopedName,
}) async {
  final existing = (await IndexedDbFileSystem.databases() ?? const []).toSet();
  final migratedExisted = existing.contains(_migratedDatabaseName);
  if (migratedExisted) {
    // The migrated name is already taken, likely by another vault. Never
    // open, overwrite, or delete it from a plaintext migration; open the
    // current vault's own database instead.
    await plaintextFileSystem.close();
    return _openEncrypted(sqlite3, scopedName ?? _legacyDatabaseName, keys);
  }

  final rawPlain = sqlite3.open(webDatabasePath, vfs: plaintextFileSystem.name);
  final plaintext = AppDatabase(WasmDatabase.opened(rawPlain));
  final snapshot = await SnapshotDocument.capture(plaintext);
  await plaintext.close();
  await plaintextFileSystem.close();

  final encrypted = await IndexedDbFileSystem.open(
    dbName: _migratedDatabaseName,
  );
  sqlite3.registerVirtualFileSystem(encrypted, makeDefault: true);
  final newKey = keys.rekeyTo ?? keys.openKey;
  final raw = openEncryptedWebDatabase(sqlite3, encrypted, newKey);
  try {
    await verifyEncryptedWebDatabase(raw);
    final database = AppDatabase(WasmDatabase.opened(raw));
    await snapshot.restoreInto(database);
    await verifyEncryptedWebDatabase(raw);
    if (keys.rekeyTo != null) {
      await const DatabaseKeyStore().deleteStoredKey();
    }
  } catch (error) {
    raw.close();
    await encrypted.close();
    if (canDeleteMigratedDatabaseOnFailure(existedBefore: migratedExisted)) {
      await IndexedDbFileSystem.deleteDatabase(_migratedDatabaseName);
    }
    throw StateError(
      'Falha ao migrar o banco do navegador para o formato cifrado. '
      'O banco original em texto claro foi preservado. Detalhe: $error',
    );
  }

  // The encrypted copy is ready; deletes the plaintext (best effort).
  await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
  return WasmDatabase.opened(raw);
}

Future<void> _deleteLegacyPlaintextIfSafe(Set<String> databases) async {
  if (!databases.contains(_legacyDatabaseName)) {
    return;
  }
  try {
    final fileSystem = await IndexedDbFileSystem.open(
      dbName: _legacyDatabaseName,
    );
    final plaintext = await _isPlaintext(fileSystem);
    await fileSystem.close();
    if (plaintext) {
      await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
    }
  } catch (_) {
    // Best effort; the encrypted database is already in use.
  }
}

Future<bool> _isPlaintext(IndexedDbFileSystem fileSystem) async {
  if (fileSystem.xAccess(webDatabasePath, 0) == 0) {
    return false;
  }
  final opened = fileSystem.xOpen(
    Sqlite3Filename(webDatabasePath),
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
