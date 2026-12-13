import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import 'database_key_store.dart';

/// Deletes the browser's local database and reloads the page.
///
/// Used only on the error screen, when the database exists but cannot be opened
/// (for example, a different vault). Backups on Google Drive are not
/// affected.
Future<void> resetLocalDatabaseAndReload() async {
  await IndexedDbFileSystem.deleteDatabase('forevernote');
  await IndexedDbFileSystem.deleteDatabase('forevernote.encrypted');
  await const DatabaseKeyStore().deleteStoredKey();
  web.window.location.reload();
}
