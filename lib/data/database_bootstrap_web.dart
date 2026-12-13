import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';

import '../services/backup/snapshot_document.dart';
import 'app_database.dart';
import 'database_key_gate_web.dart';
import 'database_key_store.dart';

const String _legacyDatabaseName = 'forevernote';

/// Banco criado pela migração de um banco antigo em texto claro.
///
/// Fica com um nome separado para que o banco original só seja apagado depois
/// que a cópia cifrada estiver restaurada e verificada.
const String _migratedDatabaseName = 'forevernote.encrypted';

// O drift usa /database dentro do file system virtual.
const String _databasePath = '/database';

/// Abre o banco local no web com SQLite3MultipleCiphers.
///
/// A chave é derivada da chave mestra do cofre e só existe em memória: o banco
/// só é aberto depois que o usuário desbloqueia o cofre (ou restaura um
/// backup). Não há fallback para texto claro.
Future<AppDatabase> openAppDatabase() async {
  return AppDatabase(
    LazyDatabase(() async {
      final keys = await DatabaseKeyGate.instance.keys;
      final sqlite3 = await WasmSqlite3.loadFromUrl(
        Uri.parse('sqlite3mc.wasm'),
      );
      final databases =
          await IndexedDbFileSystem.databases() ?? const <String>{};

      if (databases.contains(_migratedDatabaseName)) {
        final executor = await _openEncrypted(
          sqlite3,
          _migratedDatabaseName,
          keys,
        );
        // Limpeza de uma migração anterior que não conseguiu apagar o banco
        // em texto claro. Só acontece depois que a cópia cifrada abriu.
        if (databases.contains(_legacyDatabaseName)) {
          try {
            await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
          } catch (_) {
            // Melhor esforço; o banco cifrado já está em uso.
          }
        }
        return executor;
      }

      if (databases.contains(_legacyDatabaseName)) {
        final fileSystem = await IndexedDbFileSystem.open(
          dbName: _legacyDatabaseName,
        );
        sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);
        if (await _isPlaintext(fileSystem)) {
          return _migratePlaintext(sqlite3, fileSystem, keys);
        }
        return _openEncrypted(
          sqlite3,
          _legacyDatabaseName,
          keys,
          fileSystem: fileSystem,
        );
      }

      return _openEncrypted(sqlite3, _legacyDatabaseName, keys);
    }),
  );
}

Future<QueryExecutor> _openEncrypted(
  WasmSqlite3 sqlite3,
  String databaseName,
  WebDatabaseKeys keys, {
  IndexedDbFileSystem? fileSystem,
}) async {
  final fs = fileSystem ?? await IndexedDbFileSystem.open(dbName: databaseName);
  if (fileSystem == null) {
    sqlite3.registerVirtualFileSystem(fs, makeDefault: true);
  }

  final candidates = <String>[
    keys.openKey,
    if (keys.rekeyTo != null && keys.rekeyTo != keys.openKey) keys.rekeyTo!,
  ];
  Object? lastError;
  for (final key in candidates) {
    final raw = _openRaw(sqlite3, fs, key);
    try {
      await _verify(raw);
      if (keys.rekeyTo != null && key == keys.openKey) {
        await _rekey(raw, keys.rekeyTo!);
      }
      if (keys.rekeyTo != null) {
        // Rekey concluído (ou o banco já estava na chave derivada): a chave
        // antiga não é mais necessária.
        await const DatabaseKeyStore().deleteStoredKey();
      }
      return WasmDatabase.opened(raw);
    } catch (error) {
      raw.close();
      lastError = error;
    }
  }

  if (fileSystem == null) {
    await fs.close();
  }
  throw StateError(
    'Não foi possível abrir o banco criptografado do navegador. '
    'Nenhum dado foi apagado. Verifique a senha do cofre ou restaure um '
    'backup. Detalhe: $lastError',
  );
}

CommonDatabase _openRaw(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem fileSystem,
  String key,
) {
  final raw = sqlite3.open(
    _databasePath,
    vfs: 'multipleciphers-${fileSystem.name}',
  );
  raw.execute("PRAGMA key = '$key';");
  return raw;
}

Future<void> _verify(CommonDatabase raw) async {
  final cipher = raw.select('PRAGMA cipher');
  if (cipher.isEmpty) {
    throw StateError('SQLite3MultipleCiphers não está disponível no web.');
  }
  raw.select('SELECT count(*) FROM sqlite_master');
}

Future<void> _rekey(CommonDatabase raw, String newKey) async {
  raw.execute("PRAGMA rekey = '$newKey';");
  raw.select('SELECT count(*) FROM sqlite_master');
}

/// Migra um banco antigo em texto claro para um banco cifrado separado.
///
/// O banco original só é apagado depois que a cópia cifrada foi criada,
/// restaurada e verificada. Se algo falhar, o texto claro continua intacto.
Future<QueryExecutor> _migratePlaintext(
  WasmSqlite3 sqlite3,
  IndexedDbFileSystem plaintextFileSystem,
  WebDatabaseKeys keys,
) async {
  final rawPlain = sqlite3.open(_databasePath, vfs: plaintextFileSystem.name);
  final plaintext = AppDatabase(WasmDatabase.opened(rawPlain));
  final snapshot = await SnapshotDocument.capture(plaintext);
  await plaintext.close();
  await plaintextFileSystem.close();

  final encrypted = await IndexedDbFileSystem.open(
    dbName: _migratedDatabaseName,
  );
  sqlite3.registerVirtualFileSystem(encrypted, makeDefault: true);
  final newKey = keys.rekeyTo ?? keys.openKey;
  final raw = _openRaw(sqlite3, encrypted, newKey);
  try {
    await _verify(raw);
    final database = AppDatabase(WasmDatabase.opened(raw));
    await snapshot.restoreInto(database);
    await _verify(raw);
    if (keys.rekeyTo != null) {
      await const DatabaseKeyStore().deleteStoredKey();
    }
  } catch (error) {
    raw.close();
    await encrypted.close();
    await IndexedDbFileSystem.deleteDatabase(_migratedDatabaseName);
    throw StateError(
      'Falha ao migrar o banco do navegador para o formato cifrado. '
      'O banco original em texto claro foi preservado. Detalhe: $error',
    );
  }

  // A cópia cifrada está pronta; apaga o texto claro (melhor esforço).
  await IndexedDbFileSystem.deleteDatabase(_legacyDatabaseName);
  return WasmDatabase.opened(raw);
}

Future<bool> _isPlaintext(IndexedDbFileSystem fileSystem) async {
  if (fileSystem.xAccess(_databasePath, 0) == 0) {
    return false;
  }
  final opened = fileSystem.xOpen(
    Sqlite3Filename(_databasePath),
    SqlFlag.SQLITE_OPEN_READONLY,
  );
  final file = opened.file;
  final header = Uint8List(16);
  try {
    file.xRead(header, 0);
  } catch (_) {
    return false;
  } finally {
    file.xClose();
  }
  const sqliteHeader = [
    0x53,
    0x51,
    0x4C,
    0x69,
    0x74,
    0x65,
    0x20,
    0x66,
    0x6F,
    0x72,
    0x6D,
    0x61,
    0x74,
    0x20,
    0x33,
    0x00,
  ];
  for (var index = 0; index < sqliteHeader.length; index++) {
    if (header[index] != sqliteHeader[index]) {
      return false;
    }
  }
  return true;
}
