import 'dart:typed_data';

import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import '../security/vault_models.dart';
import '../services/backup/snapshot_document.dart';
import 'app_database.dart';
import 'database_key_derivation.dart';
import 'database_key_gate_web.dart';
import 'vault_database_installer_base.dart';
import 'web_database_name.dart';
import 'web_encrypted_database.dart';

VaultDatabaseInstaller createVaultDatabaseInstaller() =>
    const WebVaultDatabaseInstaller();

/// Installs a restored vault into its own scoped IndexedDB database.
///
/// On the web the database connection is already open and bound to the key of
/// the vault that was unlocked. Writing a restored document from another vault
/// through that connection would store vault B's data inside vault A's
/// database. Instead, the restored document is sealed into vault B's scoped
/// database with B's derived key and the app is reloaded so the bootstrap
/// opens it.
class WebVaultDatabaseInstaller implements VaultDatabaseInstaller {
  const WebVaultDatabaseInstaller();

  @override
  bool get requiresSeparateDatabase => DatabaseKeyGate.instance.isUnlocked;

  @override
  Future<void> installRestoredVault({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
  }) async {
    final key = await deriveWebDatabaseKey(masterKey);
    final sqlite3 = await WasmSqlite3.loadFromUrl(Uri.parse('sqlite3mc.wasm'));
    final target = scopedWebDatabaseName(metadata.vaultId);
    final databases = await IndexedDbFileSystem.databases() ?? const <String>{};
    final existed = databases.contains(target);

    IndexedDbFileSystem? fileSystem;
    CommonDatabase? raw;
    try {
      fileSystem = await IndexedDbFileSystem.open(dbName: target);
      sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);
      raw = openEncryptedWebDatabase(sqlite3, fileSystem, key);
      await verifyEncryptedWebDatabase(raw);
    } catch (_) {
      raw?.close();
      if (fileSystem != null) {
        await fileSystem.close();
      }
      if (!existed) {
        rethrow;
      }
      // The target is the vault being explicitly restored (its scoped
      // database) and it cannot be opened with this vault's key. Replace it;
      // no other vault's database is touched.
      await IndexedDbFileSystem.deleteDatabase(target);
      fileSystem = await IndexedDbFileSystem.open(dbName: target);
      sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);
      raw = openEncryptedWebDatabase(sqlite3, fileSystem, key);
      await verifyEncryptedWebDatabase(raw);
    }

    final openedRaw = raw;
    final openedFs = fileSystem;
    final database = AppDatabase(WasmDatabase.opened(openedRaw));
    try {
      await document.restoreInto(database);
      await database.customSelect('SELECT count(*) FROM sqlite_master').get();
    } finally {
      await database.close();
      await openedFs.flush();
      await openedFs.close();
    }
  }

  @override
  Future<void> reloadApp() async {
    web.window.location.reload();
  }
}
