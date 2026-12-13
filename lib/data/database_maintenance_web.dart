import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import 'database_key_store.dart';

/// Apaga o banco local do navegador e recarrega a página.
///
/// Usado apenas na tela de erro, quando o banco existe mas não pode ser aberto
/// (por exemplo, um cofre diferente). Os backups no Google Drive não são
/// afetados.
Future<void> resetLocalDatabaseAndReload() async {
  await IndexedDbFileSystem.deleteDatabase('forevernote');
  await IndexedDbFileSystem.deleteDatabase('forevernote.encrypted');
  await const DatabaseKeyStore().deleteStoredKey();
  web.window.location.reload();
}
