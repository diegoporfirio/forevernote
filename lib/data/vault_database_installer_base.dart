import 'dart:typed_data';

import '../security/vault_models.dart';
import '../services/backup/snapshot_document.dart';

/// Installs a restored vault when the database currently open cannot be reused
/// (on the web, each vault lives in its own encrypted IndexedDB database).
abstract class VaultDatabaseInstaller {
  /// Whether adopting another vault right now requires writing the restored
  /// document to a separate database instead of the one already open.
  bool get requiresSeparateDatabase;

  /// Whether this platform can install a restored vault into a separate
  /// database at all. Platforms that share one database between vaults
  /// (native) return false and always restore into the current database
  /// once it is open.
  bool get canInstallSeparateDatabase;

  /// Creates the restored vault's own encrypted database and restores
  /// [document] into it. Must not touch the database of any other vault.
  ///
  /// [syncWithCloud] marks the restored snapshot as a cloud bootstrap so the
  /// next sync merges deltas captured after it instead of treating the restore
  /// as a rollback.
  Future<void> installRestoredVault({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    bool syncWithCloud = false,
    bool allowPartial = false,
  });

  /// Restarts the app so providers bind to the newly installed database.
  Future<void> reloadApp();
}
