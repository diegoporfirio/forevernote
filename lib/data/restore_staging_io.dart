import 'package:drift/native.dart';

import '../services/backup/snapshot_document.dart';
import 'app_database.dart';

/// Restores the whole document into a throwaway database before touching the
/// real one, so schema, constraint and row errors abort before any mutation.
Future<void> validateRestoreDocument(
  SnapshotDocument document, {
  bool allowPartial = false,
}) async {
  document.validateForRestore();
  final staging = AppDatabase(NativeDatabase.memory());
  try {
    await document.restoreInto(
      staging,
      clearRecoveryPoints: true,
      allowPartial: allowPartial,
    );
  } finally {
    await staging.close();
  }
}
