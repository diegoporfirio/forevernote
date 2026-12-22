import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'gzip_stream.dart';
import 'snapshot_document.dart';
import 'snapshot_encoding.dart';

/// Creates and restores local recovery points before operations that can
/// replace a lot of data (sync and backup restoration).
class RecoveryPointService {
  RecoveryPointService(
    this._db, {
    this.maxDecodedBytes = defaultMaxDecodedBytes,
  });

  final AppDatabase _db;
  final int maxDecodedBytes;

  static const int keep = 5;
  static const int defaultMaxDecodedBytes = 512 * 1024 * 1024;

  Future<RecoveryPoint> capture(String reason) async {
    final document = await SnapshotDocument.capture(
      _db,
      externalBlobs: true,
      embedUnsyncedBlobs: true,
    );
    final compressed = await gzipSnapshotDocument(
      document,
      maxDecodedBytes: maxDecodedBytes,
      tooLarge: () => FormatException(
        AppStrings.tr(
          'O ponto de recuperação excede o limite de tamanho permitido ({size} bytes).',
          args: {'size': maxDecodedBytes},
        ),
      ),
    );
    return _db.addRecoveryPoint(
      reason: reason,
      data: compressed,
      noteCount: document.noteCount,
      attachmentCount: document.attachmentCount,
      keep: keep,
    );
  }

  Future<SnapshotDocument> decode(RecoveryPoint point) async {
    final decompressed = await gzipDecompressBytes(
      point.data,
      maxOutputSize: maxDecodedBytes,
    );
    return decodeSnapshotJson(decompressed);
  }

  Future<void> restore(RecoveryPoint point) async {
    // Decode before capturing so a corrupted point does not leave an extra
    // recovery point behind on failure.
    final document = await decode(point);
    await capture('Antes de restaurar um ponto de recuperação');
    await document.restoreInto(_db);
    // The recovery point replaces all local data (including the sync
    // bookkeeping, which is not portable), so make it the new sync truth just
    // like a backup restore; otherwise the next sync replays old cloud deltas
    // over it and turns every remote edit into a conflict copy.
    await markRestoredSyncState(_db);
  }
}
