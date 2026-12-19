import '../services/backup/snapshot_document.dart';

/// On the web the backup is installed into its own scoped database by the
/// vault installer; validate schema and declared purpose before adoption.
Future<void> validateRestoreDocument(SnapshotDocument document) async {
  document.validateForRestore();
}
