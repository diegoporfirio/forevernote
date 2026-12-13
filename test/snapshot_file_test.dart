import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';

void main() {
  final crypto = VaultCrypto(memoryKib: 1024, iterations: 1, parallelism: 1);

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
      throwsA(anything),
    );
  });
}
