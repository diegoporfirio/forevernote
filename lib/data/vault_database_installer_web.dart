import 'dart:typed_data';

import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import '../security/vault_models.dart';
import '../services/backup/snapshot_document.dart';
import '../services/sync/note_sync_baselines.dart';
import 'app_database.dart';
import 'database_key_derivation.dart';
import 'database_key_store.dart';
import 'vault_database_installer_base.dart';
import 'web_database_name.dart';
import 'web_encrypted_database.dart';

VaultDatabaseInstaller createVaultDatabaseInstaller() =>
    const WebVaultDatabaseInstaller();

/// Installs a restored vault into its own scoped IndexedDB database.
///
/// On the web each vault lives in its own scoped database, so an adopted
/// restore can never be written through the current connection: when a vault
/// is unlocked that connection is bound to vault A's key and writing vault
/// B's document through it would store B's data inside A's database, and
/// while the vault is locked or absent (onboarding) the connection is
/// suspended and its lazy opener waits for database keys that only the
/// adoption itself can supply, so reading it first would spin forever.
/// Instead, the restored document is sealed into vault B's scoped database
/// with B's derived key and the app is reloaded so the bootstrap opens it.
class WebVaultDatabaseInstaller implements VaultDatabaseInstaller {
  const WebVaultDatabaseInstaller();

  @override
  bool get requiresSeparateDatabase => true;

  @override
  bool get canInstallSeparateDatabase => true;

  static int _vfsSequence = 0;

  Future<IndexedDbFileSystem> _openUniqueFs(
    WasmSqlite3 sqlite3,
    String dbName,
  ) async {
    final fs = await IndexedDbFileSystem.open(
      dbName: dbName,
      vfsName: 'fn_install_${++_vfsSequence}',
    );
    sqlite3.registerVirtualFileSystem(fs, makeDefault: true);
    return fs;
  }

  Future<void> _closeUniqueFs(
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
          // Best effort.
        }
      }
    }
  }

  @override
  Future<void> installRestoredVault({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    bool syncWithCloud = false,
    bool allowPartial = false,
  }) async {
    final key = await deriveWebDatabaseKey(masterKey);
    final sqlite3 = await WasmSqlite3.loadFromUrl(Uri.parse('sqlite3mc.wasm'));
    final target = scopedWebDatabaseName(metadata.vaultId);
    final databases = await IndexedDbFileSystem.databases() ?? const <String>{};
    final existed = databases.contains(target);

    IndexedDbFileSystem? fileSystem;
    CommonDatabase? raw;
    try {
      fileSystem = await _openUniqueFs(sqlite3, target);
      raw = await openVerifiedEncryptedWebDatabase(sqlite3, fileSystem, key);
    } catch (_) {
      raw?.close();
      raw = null;
      if (fileSystem != null) {
        await _closeUniqueFs(sqlite3, fileSystem);
        fileSystem = null;
      }
      if (!existed) {
        rethrow;
      }
      final legacyHex = legacyWebKeyHex(
        await const DatabaseKeyStore().readStoredEncoded(),
      );
      var preserved = false;
      if (legacyHex != null && legacyHex != key) {
        try {
          fileSystem = await _openUniqueFs(sqlite3, target);
          raw = await openVerifiedEncryptedWebDatabase(
            sqlite3,
            fileSystem,
            legacyHex,
          );
          await rekeyEncryptedWebDatabase(raw, key);
          await const DatabaseKeyStore().deleteStoredKey();
          preserved = true;
        } catch (_) {
          raw?.close();
          raw = null;
          if (fileSystem != null) {
            await _closeUniqueFs(sqlite3, fileSystem);
            fileSystem = null;
          }
        }
      }
      if (!preserved) {
        await IndexedDbFileSystem.deleteDatabase(target);
        fileSystem = await _openUniqueFs(sqlite3, target);
        raw = await openVerifiedEncryptedWebDatabase(sqlite3, fileSystem, key);
      }
    }

    final openedRaw = raw!;
    final openedFs = fileSystem!;
    final database = AppDatabase(WasmDatabase.opened(openedRaw));
    try {
      await document.restoreInto(
        database,
        allowPartial: allowPartial,
        clearRecoveryPoints: true,
      );
      await markRestoredSyncState(
        database,
        syncWithCloud: syncWithCloud,
        coveredDeltaIds: document.coversDeltaIds,
      );
      if (syncWithCloud) {
        await NoteSyncBaselines(database).recordCurrentState();
      }
      await database.customSelect('SELECT count(*) FROM sqlite_master').get();
    } finally {
      await database.close();
      await _closeUniqueFs(sqlite3, openedFs, flush: true);
    }
  }

  @override
  Future<void> reloadApp() async {
    web.window.location.reload();
  }
}
