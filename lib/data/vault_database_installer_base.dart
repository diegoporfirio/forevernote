import 'dart:typed_data';

import '../security/vault_models.dart';
import '../services/backup/snapshot_document.dart';

/// Installs a restored vault when the database currently open cannot be reused
/// (on the web, each vault lives in its own encrypted IndexedDB database).
abstract class VaultDatabaseInstaller {
  /// Whether adopting another vault right now requires writing the restored
  /// document to a separate database instead of the one already open.
  bool get requiresSeparateDatabase;

  /// Creates the restored vault's own encrypted database and restores
  /// [document] into it. Must not touch the database of any other vault.
  Future<void> installRestoredVault({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
  });

  /// Restarts the app so providers bind to the newly installed database.
  Future<void> reloadApp();
}
