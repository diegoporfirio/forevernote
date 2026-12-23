import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../data/database_maintenance.dart';
import '../../security/vault_storage.dart';
import '../backup/google_drive_service.dart';
import '../reminders/reminder_scheduler.dart';
import 'vault_operation_coordinator.dart';

class DeleteAllDataException implements Exception {
  const DeleteAllDataException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Permanently deletes local data and, optionally, the Google Drive folder.
class DeleteAllDataService {
  DeleteAllDataService({
    required this.database,
    required this.drive,
    required this.vaultStorage,
    required this.coordinator,
    required this.reminderScheduler,
  });

  static const String confirmationWord = 'DELETE';

  final AppDatabase database;
  final GoogleDriveService drive;
  final VaultStorage vaultStorage;
  final VaultOperationCoordinator coordinator;
  final ReminderScheduler reminderScheduler;

  Future<void> deleteEverything({
    required String confirmation,
    required bool deleteCloud,
  }) async {
    if (confirmation != confirmationWord) {
      throw DeleteAllDataException(
        AppStrings.tr('Digite DELETE para confirmar a exclusão.'),
      );
    }

    await coordinator.runDeleteAll(() async {
      // Delete the cloud copy first: if Google Drive fails, local data is kept.
      if (deleteCloud) {
        await drive.deleteAllData();
        await drive.verifyAllDataDeleted();
        await drive.disconnect();
      } else {
        // Even a local-only wipe must sign out the local Google Drive session
        // so refresh tokens / saved sessions do not remain for the next user.
        try {
          await drive.disconnect();
        } catch (_) {
          // Best effort when Drive is not configured or offline.
        }
      }

      // Cancel scheduled notifications before removing their rows so deleted
      // reminders cannot still fire later.
      await reminderScheduler.cancelAll();

      await database.clearAllData();
      if (await database.hasAnyUserData()) {
        throw DeleteAllDataException(
          AppStrings.tr(
            'Não foi possível confirmar que todos os dados locais foram apagados.',
          ),
        );
      }
      await vaultStorage.clearMetadata();
      await vaultStorage.clearCachedMasterKey();
      await vaultStorage.setBiometricsEnabled(false);

      // On the web this deletes the encrypted database and reloads the page.
      // On native platforms it is a no-op; the empty database is reused.
      await resetLocalDatabaseAndReload();
    });
  }
}
