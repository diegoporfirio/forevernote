import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../data/database_maintenance.dart';
import '../../security/vault_storage.dart';
import '../backup/google_drive_service.dart';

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
  });

  static const String confirmationWord = 'DELETE';

  final AppDatabase database;
  final GoogleDriveService drive;
  final VaultStorage vaultStorage;

  Future<void> deleteEverything({
    required String confirmation,
    required bool deleteCloud,
  }) async {
    if (confirmation != confirmationWord) {
      throw DeleteAllDataException(
        AppStrings.tr('Digite DELETE para confirmar a exclusão.'),
      );
    }

    // Delete the cloud copy first: if Google Drive fails, local data is kept.
    if (deleteCloud) {
      await drive.deleteAllData();
    }

    await database.clearAllData();
    await vaultStorage.clearMetadata();
    await vaultStorage.clearCachedMasterKey();
    await vaultStorage.setBiometricsEnabled(false);

    // On the web this deletes the encrypted database and reloads the page.
    // On native platforms it is a no-op; the empty database is reused.
    await resetLocalDatabaseAndReload();
  }
}
