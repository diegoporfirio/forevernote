import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/sync/sync_integrity_policy.dart';
import 'package:forevernote/services/sync/sync_manifest.dart';

void main() {
  final masterKey = Uint8List.fromList(
    List<int>.generate(32, (index) => index + 1),
  );

  SyncManifest manifest({int sequence = 10}) => SyncManifest(
    vaultId: 'vault-1',
    sequence: sequence,
    updatedAt: DateTime.utc(2026, 1, 1),
    deviceId: 'device-1',
    snapshotCount: 2,
    deltaCount: 3,
    latestSnapshotAt: DateTime.utc(2026, 1, 1),
  );

  test('seals and opens an authenticated manifest', () async {
    final bytes = await SyncManifestFile.seal(
      manifest: manifest(),
      masterKey: masterKey,
    );
    final opened = await SyncManifestFile.parse(bytes).open(masterKey);

    expect(opened.vaultId, 'vault-1');
    expect(opened.sequence, 10);
    expect(opened.snapshotCount, 2);
    expect(opened.deltaCount, 3);
  });

  test('rejects tampered manifests and wrong keys', () async {
    final bytes = await SyncManifestFile.seal(
      manifest: manifest(),
      masterKey: masterKey,
    );
    final tampered = Uint8List.fromList(bytes);
    tampered[tampered.length - 1] ^= 0xFF;

    expect(
      () => SyncManifestFile.parse(tampered).open(masterKey),
      throwsA(isA<VaultUnlockException>()),
    );
    expect(
      () =>
          SyncManifestFile.parse(bytes)
              .open(Uint8List.fromList(List<int>.filled(32, 7))),
      throwsA(isA<VaultUnlockException>()),
    );
  });

  test('detects rollback and generates a monotonic sequence', () {
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 9, localSequence: 10),
      isTrue,
    );
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 10, localSequence: 10),
      isFalse,
    );
    expect(
      SyncIntegrityPolicy.isRollback(remoteSequence: 0, localSequence: 10),
      isFalse,
    );

    final now = DateTime.utc(2026, 1, 1);
    final sequence = SyncIntegrityPolicy.nextSequence(
      remoteSequence: 10,
      localSequence: 20,
      now: now,
    );
    expect(sequence, greaterThan(now.millisecondsSinceEpoch));
    expect(sequence, greaterThan(20));
  });
}
