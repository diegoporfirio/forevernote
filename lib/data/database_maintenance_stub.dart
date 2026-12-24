/// On native platforms there is no button to delete the local database on the
/// error screen; recovery is done by restoring a backup or reinstalling the app.
Future<void> resetLocalDatabaseAndReload() async {}

Future<String?> archiveAndResetLocalDatabase() async => null;
