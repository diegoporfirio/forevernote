import 'package:sqlite3/wasm.dart';

import 'cipher_pragmas.dart';

// Drift uses /database inside the virtual file system.
const String webDatabasePath = '/database';

final RegExp _hexKeyPattern = RegExp(r'^[0-9a-fA-F]{64}$');

void _assertValidHexKey(String key) {
  if (!_hexKeyPattern.hasMatch(key)) {
    throw ArgumentError('Chave do banco local inválida.');
  }
}

/// Opens the SQLite3MultipleCiphers database with the given hex [key].
///
/// [pragmas] are applied before the key (it cannot be changed afterwards).
CommonDatabase openEncryptedWebDatabase(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem fileSystem,
  String key, {
  List<String> pragmas = pinnedCipherPragmas,
}) {
  _assertValidHexKey(key);
  final raw = sqlite3.open(
    webDatabasePath,
    vfs: 'multipleciphers-${fileSystem.name}',
  );
  // Same pinned codec parameters as native SQLCipher, applied before
  // the key. Unrecognized pragmas are no-ops in SQLite.
  for (final pragma in pragmas) {
    raw.execute(pragma);
  }
  raw.execute("PRAGMA key = '$key';");
  return raw;
}

/// Opens and verifies an existing web database, trying the pinned SQLCipher 4
/// parameters first and falling back to the legacy SQLite3MultipleCiphers
/// defaults used by vaults created before pinning (0.22.9 and earlier).
///
/// Throws the last verification error when neither configuration opens the
/// database with [key] (wrong key or damaged data).
Future<CommonDatabase> openVerifiedEncryptedWebDatabase(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem fileSystem,
  String key,
) {
  return openWithWebCipherFallback((pragmas) async {
    CommonDatabase? raw;
    try {
      raw = openEncryptedWebDatabase(
        sqlite3,
        fileSystem,
        key,
        pragmas: pragmas,
      );
      await verifyEncryptedWebDatabase(raw);
      return raw;
    } catch (_) {
      raw?.close();
      rethrow;
    }
  });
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
  _assertValidHexKey(newKey);
  raw.execute("PRAGMA rekey = '$newKey';");
  raw.select('SELECT count(*) FROM sqlite_master');
}
