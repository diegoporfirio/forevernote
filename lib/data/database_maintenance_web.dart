import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import 'database_key_store.dart';
import 'web_database_name.dart';

/// Deletes the browser's local database and reloads the page.
///
/// Used only on the error screen, when the database exists but cannot be opened
/// (for example, a different vault). Backups on Google Drive are not
/// affected.
Future<void> resetLocalDatabaseAndReload() async {
  final databases = await IndexedDbFileSystem.databases() ?? const <String>{};
  for (final name in databases) {
    if (isForeverNoteWebDatabase(name)) {
      await IndexedDbFileSystem.deleteDatabase(name);
    }
  }
  await const DatabaseKeyStore().deleteStoredKey();
  web.window.location.reload();
}

Future<String?> archiveAndResetLocalDatabase() async {
  await resetLocalDatabaseAndReload();
  return null;
}
