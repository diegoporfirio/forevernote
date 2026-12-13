import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../data/app_database.dart';
import 'snapshot_document.dart';

/// Cria e restaura pontos de recuperação locais antes de operações que podem
/// substituir muitos dados (sincronização e restauração de backup).
class RecoveryPointService {
  RecoveryPointService(this._db);

  final AppDatabase _db;

  static const int keep = 5;
  static const int maxDecodedBytes = 512 * 1024 * 1024;

  Future<RecoveryPoint> capture(String reason) async {
    final document = await SnapshotDocument.capture(_db);
    final encoded = encodeSnapshotJson(document);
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
