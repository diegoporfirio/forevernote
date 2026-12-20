import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/app_database.dart';
import '../data/vault_database_installer.dart';
import '../services/maintenance/vault_operation_coordinator.dart';

// -----------------------------------------------------------------------------
// Local database
// -----------------------------------------------------------------------------

final databaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase.defaults();
  ref.onDispose(() {
    database.close();
  });
  return database;
});

/// Installs a restored vault into a separate database when the platform
/// requires it (web) and reloads the app after switching vaults.
final vaultDatabaseInstallerProvider = Provider<VaultDatabaseInstaller>((ref) {
  return createVaultDatabaseInstaller();
});

/// Confirms that the local database really opened.
///
/// On the web the database only opens after the vault is unlocked, so the UI
/// waits for this provider before showing the notes.
final databaseReadyProvider = FutureProvider<void>((ref) async {
  final database = ref.watch(databaseProvider);
  await database.customSelect('SELECT 1').get();
});

/// Local recovery points (internal snapshots before sync/restore).
final recoveryPointsProvider = StreamProvider<List<RecoveryPoint>>((ref) {
  return ref.watch(databaseProvider).watchRecoveryPoints();
});

class OperationFlagController extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool value) => state = value;
}

/// Coordinates sync, backup, restore and delete-all so they never overlap.
final vaultOperationCoordinatorProvider = Provider<VaultOperationCoordinator>((
  ref,
) {
  final coordinator = VaultOperationCoordinator();
  ref.onDispose(coordinator.dispose);
  return coordinator;
});

/// Indicates that a long operation (OAuth, backup, sync) is in progress so the
/// lock on leaving the app does not interrupt the flow.
final operationInProgressProvider =
    NotifierProvider<OperationFlagController, bool>(
      OperationFlagController.new,
    );
