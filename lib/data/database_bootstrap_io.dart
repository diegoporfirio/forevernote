import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../services/backup/snapshot_document.dart';
import 'app_database.dart';
import 'database_key_store.dart';

/// Abre o banco local cifrado com SQLCipher (nativo).
///
/// Bancos antigos em texto claro são migrados automaticamente: o snapshot é
/// capturado, o arquivo é renomeado, o banco cifrado é criado e o snapshot é
/// restaurado. Em caso de falha, o arquivo original é restaurado.
Future<AppDatabase> openAppDatabase() async {
  final directory = await getApplicationDocumentsDirectory();
  final file = File(p.join(directory.path, 'forevernote.sqlite'));
  final hexKey = await const DatabaseKeyStore().getOrCreateHexKey();

  return openDatabaseAt(file, hexKey);
}

/// Abre (ou migra) o banco em um caminho específico. Exposto para testes.
Future<AppDatabase> openDatabaseAt(File file, String hexKey) async {
  await _recoverInterruptedMigration(file);
  if (await file.exists() && await _isPlaintext(file)) {
    return _migratePlaintext(file, hexKey);
  }
  return _openEncrypted(file, hexKey);
}

/// Recupera uma migração que foi interrompida (queda, falta de energia etc.).
///
/// O backup em texto claro só existe enquanto a migração não terminou: no
/// sucesso ele é apagado e, em caso de erro, é renomeado de volta. Portanto,
/// se ele ainda está lá, é a cópia completa mais confiável e volta a ser o
/// banco principal antes de a migração ser refeita.
Future<void> _recoverInterruptedMigration(File file) async {
  final backup = File('${file.path}.plaintext.bak');
  if (!await backup.exists()) {
    return;
  }
  if (await file.exists()) {
    final failed = File('${file.path}.migration-failed');
    if (await failed.exists()) {
      await failed.delete();
    }
    await file.rename(failed.path);
  }
  await _deleteSidecars(file);
  await backup.rename(file.path);
}

Future<AppDatabase> _openEncrypted(File file, String hexKey) async {
  final database = AppDatabase(
    driftDatabase(
      name: 'forevernote',
      native: DriftNativeOptions(
        databasePath: () async => file.path,
        tempDirectoryPath: () async => file.parent.path,
        setup: (connection) {
          connection.execute('PRAGMA key = "x\'$hexKey\'";');
        },
      ),
    ),
  );
  final cipher = await database.customSelect('PRAGMA cipher_version').get();
  if (cipher.isEmpty) {
    await database.close();
    throw StateError('SQLCipher não está disponível neste build.');
  }
  return database;
}

Future<AppDatabase> _migratePlaintext(File file, String hexKey) async {
  final plaintext = AppDatabase(NativeDatabase(file));
  final snapshot = await SnapshotDocument.capture(plaintext);
  await plaintext.close();

  final backup = File('${file.path}.plaintext.bak');
  if (await backup.exists()) {
    await backup.delete();
  }
  await _deleteSidecars(file);
  await file.rename(backup.path);

  AppDatabase? encrypted;
  try {
    encrypted = await _openEncrypted(file, hexKey);
    await snapshot.restoreInto(encrypted);
    await backup.delete();
    return encrypted;
  } catch (error) {
    try {
      await encrypted?.close();
    } catch (_) {
      // Ignora falha ao fechar uma conexão que pode nem ter aberto.
    }
    try {
      await _deleteSidecars(file);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Melhor esforço.
    }
    try {
      await backup.rename(file.path);
    } catch (_) {
      // O arquivo original pode continuar como .plaintext.bak.
    }
    throw StateError(
      'Falha ao migrar o banco para SQLCipher. O arquivo original foi '
      'preservado para uma nova tentativa. Detalhe: $error',
    );
  }
}

Future<bool> _isPlaintext(File file) async {
  final handle = await file.open();
  try {
    final header = await handle.read(16);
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
    if (header.length < sqliteHeader.length) {
      return false;
    }
    for (var index = 0; index < sqliteHeader.length; index++) {
      if (header[index] != sqliteHeader[index]) {
        return false;
      }
    }
    return true;
  } finally {
    await handle.close();
  }
}

Future<void> _deleteSidecars(File file) async {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('${file.path}$suffix');
    if (await sidecar.exists()) {
      try {
        await sidecar.delete();
      } catch (_) {
        // Ignora.
      }
    }
  }
}
