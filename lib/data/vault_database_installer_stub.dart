import 'dart:typed_data';

import '../security/vault_models.dart';
import '../services/backup/snapshot_document.dart';
import 'vault_database_installer_base.dart';

VaultDatabaseInstaller createVaultDatabaseInstaller() =>
    const NativeVaultDatabaseInstaller();

/// Native platforms keep a single device database encrypted with the OS-stored
/// key, so cross-vault restoration writes to the database already open.
class NativeVaultDatabaseInstaller implements VaultDatabaseInstaller {
  const NativeVaultDatabaseInstaller();

  @override
  bool get requiresSeparateDatabase => false;

  @override
  bool get canInstallSeparateDatabase => false;

  @override
  Future<void> installRestoredVault({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    bool syncWithCloud = false,
    bool allowPartial = false,
  }) {
    throw UnsupportedError(
      'Native vault restores are written into the current database.',
    );
  }

  @override
  Future<void> reloadApp() async {}
}
