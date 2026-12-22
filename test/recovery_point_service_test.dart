import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/recovery_point_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  test('captures, decodes, and restores a recovery point', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);

    final id = await database.createNote(
      title: 'Importante',
      content: _delta('conteúdo que não pode sumir'),
    );
    final point = await service.capture('Antes de sincronizar');
    expect(point.noteCount, greaterThan(0));

    await database.deleteNotePermanently(id);
    expect(
      (await database.allNotes()).any((note) => note.title == 'Importante'),
      isFalse,
    );

    await service.restore(point);

    final restored = (await database.allNotes())
        .where((note) => note.title == 'Importante')
        .toList();
    expect(restored, hasLength(1));
    expect(restored.single.plainText, contains('não pode sumir'));

    final points = await database.allRecoveryPoints();
    expect(points.length, 2);
    expect(
      points.any(
        (row) => row.reason == 'Antes de restaurar um ponto de recuperação',
      ),
      isTrue,
    );
  });

  test(
    'restoring a point marks the restored state as the sync truth',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final service = RecoveryPointService(database);

      await database.createNote(title: 'Nota', content: _delta('texto'));
      final point = await service.capture('Antes de sincronizar');
      await database.setSetting('lastSyncAt', '2025-01-01T00:00:00.000Z');
      await database.setSetting(
        'lastCloudSnapshotAt',
        '2025-01-01T00:00:00.000Z',
      );
      await database.setSetting('syncRestoreWatermarkAt', '');
      await database.setSetting('deviceId', 'aparelho-antigo');

      await service.restore(point);

      expect(await database.getSetting('deviceId'), isNull);
      expect(await database.getSetting('syncRestoreWatermarkAt'), isNotNull);
      expect(
        DateTime.parse((await database.getSetting('lastSyncAt'))!),
        isA<DateTime>(),
      );
      expect(await database.getSetting('lastCloudSnapshotAt'), '');
    },
  );

  test('keeps at most five points and deletes the oldest ones', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    for (var index = 0; index < 7; index++) {
      await database.addRecoveryPoint(
        reason: 'Ponto $index',
        data: Uint8List.fromList([index]),
        noteCount: index,
        attachmentCount: 0,
      );
    }

    final points = await database.allRecoveryPoints();
    expect(points, hasLength(5));
    expect(points.map((row) => row.reason), contains('Ponto 6'));
    expect(points.map((row) => row.reason), isNot(contains('Ponto 0')));
  });

  test('validates the size limit before inserting or pruning points', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    for (var index = 0; index < 5; index++) {
      await database.addRecoveryPoint(
        reason: 'Ponto $index',
        data: Uint8List.fromList([index]),
        noteCount: 0,
        attachmentCount: 0,
        keep: 5,
      );
    }
    final document = await SnapshotDocument.capture(
      database,
      externalBlobs: true,
      embedUnsyncedBlobs: true,
    );
    final encodedLength = encodeSnapshotJson(document).length;
    final tooSmall = RecoveryPointService(
      database,
      maxDecodedBytes: encodedLength - 1,
    );
    await expectLater(
      tooSmall.capture('Grande demais'),
      throwsA(isA<FormatException>()),
    );
    final points = await database.allRecoveryPoints();
    expect(points, hasLength(5));
    expect(points.map((row) => row.reason), contains('Ponto 0'));

    final exact = RecoveryPointService(
      database,
      maxDecodedBytes: encodedLength,
    );
    final point = await exact.capture('No limite');
    expect(await exact.decode(point), isNotNull);
    await expectLater(tooSmall.decode(point), throwsA(isA<FormatException>()));
  });

  test('a corrupted point fails before capturing another point', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);
    final point = await database.addRecoveryPoint(
      reason: 'Corrompido',
      data: Uint8List.fromList([1, 2, 3]),
      noteCount: 0,
      attachmentCount: 0,
    );
    await expectLater(service.restore(point), throwsA(isA<FormatException>()));
    final points = await database.allRecoveryPoints();
    expect(points, hasLength(1));
    expect(points.single.reason, 'Corrompido');
  });

  test('points survive a backup restore', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);

    await database.createNote(title: 'Nota', content: _delta('texto'));
    final point = await service.capture('Antes de restaurar backup');
    final document = await service.decode(point);

    await document.restoreInto(database);

    final points = await database.allRecoveryPoints();
    expect(points, hasLength(1));
    expect(points.single.reason, 'Antes de restaurar backup');
  });

  test('recovery points embed unsynced local blobs and reference synced ones lazily', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);
    final noteId = await source.createNote(
      title: 'Com anexos',
      content: _delta('texto'),
    );
    final localBytes = Uint8List.fromList([1, 2, 3]);
    final localSha = sha256.convert(localBytes).toString();
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-local-only',
        noteId: noteId,
        name: 'local.bin',
        mimeType: 'application/octet-stream',
        size: localBytes.length,
        sha256: localSha,
        bytes: localBytes,
      ),
    );
    final syncedBytes = Uint8List.fromList([7, 8, 9, 10]);
    final syncedSha = sha256.convert(syncedBytes).toString();
    await source.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-synced',
        noteId: noteId,
        name: 'synced.bin',
        mimeType: 'application/octet-stream',
        size: syncedBytes.length,
        sha256: syncedSha,
        bytes: syncedBytes,
      ),
    );
    await source.recordSyncedBlob(syncedSha, syncedBytes.length);

    final service = RecoveryPointService(source);
    final point = await service.capture('Antes de sincronizar');
    final decoded = await service.decode(point);
    final localRow = decoded.attachments.singleWhere(
      (row) => row['id'] == 'att-local-only',
    );
    final syncedRow = decoded.attachments.singleWhere(
      (row) => row['id'] == 'att-synced',
    );
    expect(snapshotBlobBytes(localRow['bytes']), localBytes);
    expect(syncedRow.containsKey('bytes'), isFalse);

    target.remoteBlobLoader = (sha) async =>
        sha == syncedSha ? syncedBytes : null;
    await decoded.restoreInto(target);
    final restoredLocal = await target.getAttachment(
      'att-local-only',
      allowRemoteFetch: false,
    );
    expect(restoredLocal?.cached, isTrue);
    expect(restoredLocal?.bytes, localBytes);
    final restoredSynced = await target.getAttachment(
      'att-synced',
      allowRemoteFetch: false,
    );
    expect(restoredSynced?.cached, isFalse);
    expect(restoredSynced?.bytes, isEmpty);
    expect(await target.isBlobSynced(syncedSha), isTrue);
    final fetched = await target.getAttachment('att-synced');
    expect(fetched?.bytes, syncedBytes);
  });
}
