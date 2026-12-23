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
int _webVfsSequence = 0;

Future<IndexedDbFileSystem> _openUniqueFileSystem(
  WasmSqlite3 sqlite3,
  String dbName,
) async {
  final vfsName = 'fn_idb_${++_webVfsSequence}';
  final fs = await IndexedDbFileSystem.open(dbName: dbName, vfsName: vfsName);
  sqlite3.registerVirtualFileSystem(fs, makeDefault: true);
  return fs;
}

Future<void> _closeAndUnregisterFileSystem(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem fs, {
  bool flush = false,
}) async {
  try {
    if (flush) {
      await fs.flush();
    }
  } finally {
    try {
      await fs.close();
    } finally {
      try {
        sqlite3.unregisterVirtualFileSystem(fs);
      } catch (_) {
        // Best effort when the VFS was not registered.
      }
    }
  }
}

/// Wraps a [WasmDatabase] so closing the Drift database also flushes and
/// closes the backing [IndexedDbFileSystem] and unregisters its VFS.
class _FlushingWasmDatabase extends QueryExecutor {
  _FlushingWasmDatabase(
    CommonDatabase raw, {
    required this.sqlite3,
    required this.fileSystem,
  }) : _inner = WasmDatabase.opened(raw);

  final QueryExecutor _inner;
  final WasmSqlite3 sqlite3;
  final IndexedDbFileSystem fileSystem;

  @override
  SqlDialect get dialect => _inner.dialect;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) => _inner.ensureOpen(user);

  @override
  TransactionExecutor beginTransaction() => _inner.beginTransaction();

  @override
  QueryExecutor beginExclusive() => _inner.beginExclusive();

  @override
  Future<void> runBatched(BatchedStatements statements) =>
      _inner.runBatched(statements);

  @override
  Future<void> runCustom(String statement, [List<Object?>? args]) =>
      _inner.runCustom(statement, args);

  @override
  Future<int> runDelete(String statement, List<Object?> args) =>
      _inner.runDelete(statement, args);

  @override
  Future<int> runInsert(String statement, List<Object?> args) =>
      _inner.runInsert(statement, args);

  @override
  Future<List<Map<String, Object?>>> runSelect(
    String statement,
    List<Object?> args,
  ) => _inner.runSelect(statement, args);

  @override
  Future<int> runUpdate(String statement, List<Object?> args) =>
      _inner.runUpdate(statement, args);

  @override
  Future<void> close() async {
    try {
      await _inner.close();
    } finally {
      await _closeAndUnregisterFileSystem(sqlite3, fileSystem, flush: true);
    }
  }
}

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
          final fileSystem = await _openUniqueFileSystem(
            sqlite3,
            _legacyDatabaseName,
          );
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
              await _closeAndUnregisterFileSystem(sqlite3, fileSystem);
              rethrow;
            }
            await _closeAndUnregisterFileSystem(sqlite3, fileSystem);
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
  final fs = fileSystem ?? await _openUniqueFileSystem(sqlite3, databaseName);

  final candidates = <String>[
    keys.openKey,
    if (keys.rekeyTo != null && keys.rekeyTo != keys.openKey) keys.rekeyTo!,
  ];
  Object? lastError;
  for (final key in candidates) {
    CommonDatabase? raw;
    try {
      raw = await openVerifiedEncryptedWebDatabase(sqlite3, fs, key);
      if (keys.rekeyTo != null && key == keys.openKey) {
        await rekeyEncryptedWebDatabase(raw, keys.rekeyTo!);
      }
      if (keys.rekeyTo != null) {
        // Rekey complete (or the database was already using the derived key):
        // the old key is no longer needed.
        await const DatabaseKeyStore().deleteStoredKey();
      }
      return _FlushingWasmDatabase(raw, sqlite3: sqlite3, fileSystem: fs);
    } catch (error) {
      raw?.close();
      lastError = error;
    }
  }

  if (fileSystem == null) {
    await _closeAndUnregisterFileSystem(sqlite3, fs);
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
    await _closeAndUnregisterFileSystem(sqlite3, plaintextFileSystem);
    return _openEncrypted(sqlite3, scopedName ?? _legacyDatabaseName, keys);
  }

  final rawPlain = sqlite3.open(webDatabasePath, vfs: plaintextFileSystem.name);
  final plaintext = AppDatabase(WasmDatabase.opened(rawPlain));
  final snapshot = await SnapshotDocument.capture(plaintext);
  await plaintext.close();
  await _closeAndUnregisterFileSystem(sqlite3, plaintextFileSystem);

  final encrypted = await _openUniqueFileSystem(sqlite3, _migratedDatabaseName);
  final newKey = keys.rekeyTo ?? keys.openKey;
  final raw = openEncryptedWebDatabase(sqlite3, encrypted, newKey);
  try {
    await verifyEncryptedWebDatabase(raw);
    final tempDb = AppDatabase(
      WasmDatabase.opened(raw, closeUnderlyingOnClose: false),
    );
    try {
      await snapshot.restoreInto(tempDb);
    } finally {
      await tempDb.close();
    }
    await verifyEncryptedWebDatabase(raw);
    // Flush the encrypted database to IndexedDB BEFORE deleting the plaintext
    // copy so a sudden tab close can never lose data.
    await encrypted.flush();
    if (keys.rekeyTo != null) {
      await const DatabaseKeyStore().deleteStoredKey();
    }
  } catch (error) {
    raw.close();
    await _closeAndUnregisterFileSystem(sqlite3, encrypted);
    if (canDeleteMigratedDatabaseOnFailure(existedBefore: migratedExisted)) {
      await IndexedDbFileSystem.deleteDatabase(_migratedDatabaseName);
    }
    throw StateError(
      'Falha ao migrar o banco do navegador para o formato cifrado. '
      'O banco original em texto claro foi preservado. Detalhe: $error',
    );
  }

  // The encrypted copy is flushed and verified; delete the plaintext copy.
  await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
  return _FlushingWasmDatabase(raw, sqlite3: sqlite3, fileSystem: encrypted);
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
