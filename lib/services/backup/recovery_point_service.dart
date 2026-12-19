import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'snapshot_document.dart';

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
    final document = await SnapshotDocument.capture(_db);
    final encoded = encodeSnapshotJson(document);
    if (encoded.length > maxDecodedBytes) {
      throw FormatException(
        AppStrings.tr(
          'O ponto de recuperação excede o limite de tamanho permitido ({size} bytes).',
          args: {'size': maxDecodedBytes},
        ),
      );
    }
    final compressed = GZipEncoder().encodeBytes(encoded);
    return _db.addRecoveryPoint(
      reason: reason,
      data: Uint8List.fromList(compressed),
      noteCount: document.noteCount,
      attachmentCount: document.attachmentCount,
      keep: keep,
    );
  }

  Future<SnapshotDocument> decode(RecoveryPoint point) async {
    final decompressed = GZipDecoder().decodeBytes(
      point.data,
      verify: true,
      maxOutputSize: maxDecodedBytes,
    );
    return decodeSnapshotJson(decompressed);
  }

  Future<void> restore(RecoveryPoint point) async {
    await capture('Antes de restaurar um ponto de recuperação');
    final document = await decode(point);
    await document.restoreInto(_db);
  }
}
