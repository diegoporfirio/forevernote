import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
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

  test(
    'round-trips the vault metadata binding and rejects bad hashes',
    () async {
      final bound = SyncManifest(
        vaultId: 'vault-1',
        sequence: 11,
        updatedAt: DateTime.utc(2026, 1, 1),
        deviceId: 'device-1',
        snapshotCount: 0,
        deltaCount: 0,
        vaultMetadataSha256: 'a' * 64,
        vaultMetadataVersion: 3,
      );
      final bytes = await SyncManifestFile.seal(
        manifest: bound,
        masterKey: masterKey,
      );
      final opened = await SyncManifestFile.parse(bytes).open(masterKey);
      expect(opened.vaultMetadataSha256, 'a' * 64);
      expect(opened.vaultMetadataVersion, 3);

      final badHash = SyncManifest(
        vaultId: 'vault-1',
        sequence: 12,
        updatedAt: DateTime.utc(2026, 1, 1),
        deviceId: 'device-1',
        snapshotCount: 0,
        deltaCount: 0,
        vaultMetadataSha256: 'not-a-sha256',
        vaultMetadataVersion: 3,
      );
      final badBytes = await SyncManifestFile.seal(
        manifest: badHash,
        masterKey: masterKey,
      );
      await expectLater(
        SyncManifestFile.parse(badBytes).open(masterKey),
        throwsA(isA<FormatException>()),
      );

      // Legacy manifests without the binding open with null fields.
      final legacyBytes = await SyncManifestFile.seal(
        manifest: manifest(sequence: 13),
        masterKey: masterKey,
      );
      final legacyOpened = await SyncManifestFile.parse(legacyBytes)
          .open(masterKey);
      expect(legacyOpened.vaultMetadataSha256, isNull);
      expect(legacyOpened.vaultMetadataVersion, isNull);
    },
  );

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

    // Pure counter: the wall clock (here, a far-future one) must not move
    // the sequence — only the highest observed sequence + 1.
    const farFuture = 4102444800000; // 2100-01-01 in epoch milliseconds
    final sequence = SyncIntegrityPolicy.nextSequence(
      remoteSequence: 10,
      localSequence: 20,
    );
    expect(sequence, 21);
    expect(sequence, lessThan(farFuture));
    expect(
      SyncIntegrityPolicy.nextSequence(remoteSequence: 20, localSequence: 10),
      21,
    );
  });

  test('v2 header carries the vaultId and binds it into the AAD', () async {
    final bytes = await SyncManifestFile.seal(
      manifest: manifest(),
      masterKey: masterKey,
    );
    final parsed = SyncManifestFile.parse(bytes);
    expect(parsed.formatVersion, SyncManifestFile.currentVersion);
    expect(parsed.vaultId, 'vault-1');

    // Tampering with the header vaultId changes the AAD, so opening the
    // sealed payload must fail authentication.
    final tampered = Uint8List.fromList(bytes);
    tampered[7] ^= 0x01;
    await expectLater(
      SyncManifestFile.parse(tampered).open(masterKey),
      throwsA(isA<VaultUnlockException>()),
    );
  });

  test('refuses to seal a manifest above the readable size limit', () async {
    final tooBig = SyncManifest(
      vaultId: 'vault-1',
      sequence: 10,
      updatedAt: DateTime.utc(2026, 1, 1),
      deviceId: 'device-1',
      snapshotCount: 0,
      deltaCount: 2000,
      artifacts: [
        for (var i = 0; i < 2000; i++)
          SyncManifestArtifact(
            id: 'delta-$i',
            name: 'delta_$i.fncd',
            kind: SnapshotDocumentKind.delta,
            sha256: 'a' * 64,
            sequence: 10,
          ),
      ],
    );
    await expectLater(
      SyncManifestFile.seal(manifest: tooBig, masterKey: masterKey),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          SyncManifestFile.tooLargeMessage,
        ),
      ),
    );
  });

  test('malformed manifest JSON values fail as FormatException', () {
    final base = <String, dynamic>{
      'vaultId': 'vault-1',
      'sequence': 10,
      'updatedAt': '2026-01-01T00:00:00.000Z',
      'deviceId': 'device-1',
      'snapshotCount': 1,
      'deltaCount': 0,
    };
    expect(
      () => SyncManifest.fromJson({...base, 'formatVersion': '2'}),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => SyncManifest.fromJson({...base, 'updatedAt': 123}),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => SyncManifest.fromJson({...base, 'snapshotCount': 'many'}),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => SyncManifest.fromJson({...base, 'vaultId': ''}),
      throwsA(isA<FormatException>()),
    );
  });

  test('still opens legacy v1 manifests', () async {
    final sealed = await VaultCrypto.seal(
      keyBytes: masterKey,
      clearBytes: Uint8List.fromList(
        utf8.encode(jsonEncode(manifest().toJson())),
      ),
      aad: utf8.encode('forevernote:sync-manifest:v1'),
    );
    final legacyBytes = Uint8List.fromList([
      ...SyncManifestFile.magic,
      SyncManifestFile.legacyVersion,
      ...sealed,
    ]);
    final parsed = SyncManifestFile.parse(legacyBytes);
    expect(parsed.formatVersion, SyncManifestFile.legacyVersion);
    expect(parsed.vaultId, isNull);
    final opened = await parsed.open(masterKey);
    expect(opened.vaultId, 'vault-1');
    expect(opened.sequence, 10);
  });
}
