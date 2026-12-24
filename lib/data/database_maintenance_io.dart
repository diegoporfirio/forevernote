import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'database_key_store.dart';

/// On native platforms `DeleteAllDataService` reuses the cleared database
/// instead of deleting files out from under an open Drift connection.
Future<void> resetLocalDatabaseAndReload() async {}

/// Archives an unreadable local SQLite file (preserving it as a recovery copy)
/// and removes the stored database key so the app can open cleanly and let the
/// user restore an encrypted backup.
Future<String?> archiveAndResetLocalDatabase({
  Directory? directory,
  DatabaseKeyStore keyStore = const DatabaseKeyStore(),
  DateTime? now,
}) async {
  final targetDir = directory ?? await getApplicationDocumentsDirectory();
  final file = File(p.join(targetDir.path, 'forevernote.sqlite'));
  final timestamp = (now ?? DateTime.now())
      .toUtc()
      .toIso8601String()
      .replaceAll(':', '-');

  String? archivedPath;
  if (await file.exists()) {
    final backupPath = '${file.path}.recovery-$timestamp';
    await file.rename(backupPath);
    archivedPath = backupPath;
  }
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('${file.path}$suffix');
    if (await sidecar.exists()) {
      try {
        await sidecar.delete();
      } catch (_) {
        // Best effort sidecar cleanup.
      }
    }
  }
  await keyStore.deleteStoredKey();
  return archivedPath;
}
