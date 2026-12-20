import '../services/backup/snapshot_document.dart';

/// On the web the backup is installed into its own scoped database by the
/// vault installer; validate schema and declared purpose before adoption.
Future<void> validateRestoreDocument(
  SnapshotDocument document, {
  bool allowPartial = false,
}) async {
  document.validateForRestore();
  if (document.partial && !allowPartial) {
    throw SnapshotDocument.partialBackupError();
  }
}
