import 'package:sqlite3/wasm.dart';

import 'cipher_pragmas.dart';

// Drift uses /database inside the virtual file system.
const String webDatabasePath = '/database';

/// Opens the SQLite3MultipleCiphers database with the given hex [key].
CommonDatabase openEncryptedWebDatabase(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem fileSystem,
  String key,
) {
  final raw = sqlite3.open(
    webDatabasePath,
    vfs: 'multipleciphers-${fileSystem.name}',
  );
  // Same pinned codec parameters as native SQLCipher, applied before
  // the key. Unrecognized pragmas are no-ops in SQLite.
  applyPinnedCipherPragmas(raw.execute);
  raw.execute("PRAGMA key = '$key';");
  return raw;
}

Future<void> verifyEncryptedWebDatabase(CommonDatabase raw) async {
  final cipher = raw.select('PRAGMA cipher');
  if (cipher.isEmpty) {
    throw StateError('SQLite3MultipleCiphers não está disponível no web.');
  }
  raw.select('SELECT count(*) FROM sqlite_master');
}

Future<void> rekeyEncryptedWebDatabase(
  CommonDatabase raw,
  String newKey,
) async {
  raw.execute("PRAGMA rekey = '$newKey';");
  raw.select('SELECT count(*) FROM sqlite_master');
}
