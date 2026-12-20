import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';

void main() {
  final crypto = VaultCrypto(
    memoryKib: 16 * 1024,
    iterations: 2,
    parallelism: 1,
  );

  test('seals, reads metadata, and restores a snapshot', () async {
    final creation = await crypto.createVault(password: 'senha-do-teste');
    final document = SnapshotDocument(
      schemaVersion: SnapshotDocument.currentSchemaVersion,
      createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      deviceId: 'device-test',
      appVersion: '0.1.0',
      notebooks: const [
        {'id': 1, 'name': 'Minhas notas'},
      ],
      notes: const [
        {
          'id': 1,
          'notebookId': 1,
          'title': 'Olá',
          'content': '[{"insert":"Olá\\n"}]',
        },
      ],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [
        {'entity': 'note', 'localId': 1, 'syncId': 'sync-note-1'},
      ],
      tombstones: const [
        {
          'entity': 'note',
          'syncId': 'sync-deleted',
          'deletedAt': '2026-01-02T03:04:05.000Z',
        },
      ],
    );

    final bytes = await SnapshotFile.seal(
      document: document,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final parsed = SnapshotFile.parse(bytes);
    expect(parsed.metadata.vaultId, creation.metadata.vaultId);

    final restored = await parsed.decrypt(creation.masterKey);
    expect(restored.notes.length, 1);
    expect(restored.notes.first['title'], 'Olá');
    expect(restored.syncIds.single['syncId'], 'sync-note-1');
    expect(restored.tombstones.single['syncId'], 'sync-deleted');

    final tampered = Uint8List.fromList(bytes);
    tampered[tampered.length - 5] ^= 0x01;
    expect(
      () => SnapshotFile.parse(tampered).decrypt(creation.masterKey),
      throwsA(isA<VaultUnlockException>()),
    );
  });

  test(
    'binds snapshot and delta purposes to the authenticated header',
    () async {
      final creation = await crypto.createVault(password: 'senha-tipos');
      SnapshotDocument empty(SnapshotDocumentKind kind) => SnapshotDocument(
        schemaVersion: SnapshotDocument.currentSchemaVersion,
        createdAt: DateTime.utc(2026, 1, 2),
        deviceId: 'device-test',
        appVersion: '0.22.5',
        notebooks: const [],
        notes: const [],
        tags: const [],
        noteTags: const [],
        attachments: const [],
        settings: const [],
        syncIds: const [],
        tombstones: const [],
        documentKind: kind,
      );

      final snapshotBytes = await SnapshotFile.seal(
        document: empty(SnapshotDocumentKind.snapshot),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      final deltaBytes = await SnapshotFile.seal(
        document: empty(SnapshotDocumentKind.delta),
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      final snapshot = SnapshotFile.parse(snapshotBytes);
      final delta = SnapshotFile.parse(deltaBytes);
      expect(snapshot.kind, SnapshotDocumentKind.snapshot);
      expect(delta.kind, SnapshotDocumentKind.delta);

      expect(
        () => delta.decrypt(
          creation.masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => snapshot.decrypt(
          creation.masterKey,
          expectedKind: SnapshotDocumentKind.delta,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        (await snapshot.decrypt(
          creation.masterKey,
          expectedKind: SnapshotDocumentKind.snapshot,
        )).documentKind,
        SnapshotDocumentKind.snapshot,
      );
      expect(
        (await delta.decrypt(
          creation.masterKey,
          expectedKind: SnapshotDocumentKind.delta,
        )).documentKind,
        SnapshotDocumentKind.delta,
      );
    },
  );

  test(
    'snapshot seal and open enforce the same injectable size limit',
    () async {
      final creation = await crypto.createVault(password: 'senha-limite');
      final document = SnapshotDocument(
        schemaVersion: SnapshotDocument.currentSchemaVersion,
        createdAt: DateTime.utc(2026, 1, 2),
        deviceId: 'device-limit',
        appVersion: '0.22.5',
        notebooks: const [],
        notes: const [],
        tags: const [],
        noteTags: const [],
        attachments: const [],
        settings: const [],
        syncIds: const [],
        tombstones: const [],
      );
      final encodedLength = encodeSnapshotJson(document).length;

      await expectLater(
        SnapshotFile.seal(
          document: document,
          metadata: creation.metadata,
          masterKey: creation.masterKey,
          maxDecodedBytes: encodedLength - 1,
        ),
        throwsA(isA<FormatException>()),
      );
      final atLimit = await SnapshotFile.seal(
        document: document,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
        maxDecodedBytes: encodedLength,
      );
      final aboveLimit = await SnapshotFile.seal(
        document: document,
        metadata: creation.metadata,
        masterKey: creation.masterKey,
        maxDecodedBytes: encodedLength + 1,
      );
      expect(
        (await SnapshotFile.parse(
          atLimit,
          maxDecodedBytes: encodedLength,
        ).decrypt(creation.masterKey)).notes,
        isEmpty,
      );
      expect(
        (await SnapshotFile.parse(
          aboveLimit,
          maxDecodedBytes: encodedLength + 1,
        ).decrypt(creation.masterKey)).notes,
        isEmpty,
      );
      await expectLater(
        SnapshotFile.parse(
          atLimit,
          maxDecodedBytes: encodedLength - 1,
        ).decrypt(creation.masterKey),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('decrypts a legacy snapshot without document kind', () async {
    final creation = await crypto.createVault(password: 'senha-legado');
    final legacy = SnapshotDocument(
      schemaVersion: 1,
      createdAt: DateTime.utc(2025, 1, 1),
      deviceId: 'antigo',
      appVersion: '0.22.4',
      notebooks: const [],
      notes: const [],
      tags: const [],
      noteTags: const [],
      attachments: const [],
      settings: const [],
      syncIds: const [],
      tombstones: const [],
      legacyDocumentKind: true,
    );
    final json = legacy.toJson()..remove('documentKind');
    final clear = Uint8List.fromList(utf8.encode(jsonEncode(json)));
    final compressed = GZipEncoder().encodeBytes(clear);
    final header = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'kind': 'forevernote-snapshot',
          'version': 1,
          'metadata': creation.metadata.toJson(),
        }),
      ),
    );
    final headerHash = sha256.convert(header).bytes;
    final sealed = await VaultCrypto.seal(
      keyBytes: creation.masterKey,
      clearBytes: compressed,
      aad: utf8.encode('forevernote:snapshot:v1:${base64Encode(headerHash)}'),
    );
    final length = ByteData(4)..setUint32(0, header.length, Endian.big);
    final bytes = Uint8List.fromList([
      ...SnapshotFile.magic,
      1,
      ...length.buffer.asUint8List(),
      ...header,
      ...sealed,
    ]);
    final parsed = SnapshotFile.parse(bytes);
    final document = await parsed.decrypt(
      creation.masterKey,
      expectedKind: SnapshotDocumentKind.snapshot,
    );
    expect(parsed.kind, SnapshotDocumentKind.snapshot);
    expect(document.legacyDocumentKind, isTrue);
    expect(document.documentKind, SnapshotDocumentKind.snapshot);
  });
}
