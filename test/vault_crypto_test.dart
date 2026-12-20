import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';

void main() {
  final crypto = VaultCrypto(memoryKib: 1024, iterations: 1, parallelism: 1);

  group('VaultCrypto', () {
    test(
      'creates and unlocks with a password and with a recovery key',
      () async {
        const password = 'senha-super-secreta';
        final creation = await crypto.createVault(password: password);

        final byPassword = await crypto.unlockWithPassword(
          creation.metadata,
          password,
        );
        expect(byPassword, creation.masterKey);

        final byRecovery = await crypto.unlockWithRecoveryKey(
          creation.metadata,
          creation.recoveryKey,
        );
        expect(byRecovery, creation.masterKey);
      },
    );

    test('rejects a wrong password and recovery key', () async {
      final creation = await crypto.createVault(password: 'senha-certa');

      expect(
        () => crypto.unlockWithPassword(creation.metadata, 'senha-errada'),
        throwsA(isA<VaultUnlockException>()),
      );
      expect(
        () => crypto.unlockWithRecoveryKey(
          creation.metadata,
          '0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000',
        ),
        throwsA(isA<VaultUnlockException>()),
      );
    });

    test('re-wraps the password without changing the master key', () async {
      final creation = await crypto.createVault(password: 'senha-antiga');
      final updated = await crypto.rewrapPassword(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
        newPassword: 'senha-nova',
      );
      expect(updated.vaultId, creation.metadata.vaultId);
      expect(updated.metadataVersion, creation.metadata.metadataVersion + 1);
      expect(
        updated.passwordKey.cipherText,
        isNot(creation.metadata.passwordKey.cipherText),
      );

      final unlocked = await crypto.unlockWithPassword(updated, 'senha-nova');
      expect(unlocked, creation.masterKey);
      expect(
        () => crypto.unlockWithPassword(updated, 'senha-antiga'),
        throwsA(isA<VaultUnlockException>()),
      );
    });

    test(
      'metadataVersion defaults to 1 for legacy JSON and bumps on rewrap',
      () async {
        final creation = await crypto.createVault(password: 'senha-versao');
        expect(creation.metadata.metadataVersion, 1);

        final (_, recovery) = await crypto.rewrapRecovery(
          metadata: creation.metadata,
          masterKey: creation.masterKey,
        );
        expect(recovery, isNotEmpty);

        final json = creation.metadata.toJson();
        expect(json['metadataVersion'], 1);
        final roundTripped = VaultMetadata.fromJson(
          Map<String, dynamic>.from(json),
        );
        expect(roundTripped.metadataVersion, 1);

        // Legacy metadata written before the field existed parses as 1.
        final legacyJson = Map<String, dynamic>.from(json)
          ..remove('metadataVersion');
        final legacy = VaultMetadata.fromJson(legacyJson);
        expect(legacy.metadataVersion, 1);

        final invalidJson = Map<String, dynamic>.from(json);
        invalidJson['metadataVersion'] = 0;
        expect(
          () => VaultMetadata.fromJson(invalidJson),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test('seals and opens bytes with AAD and detects tampering', () async {
      final creation = await crypto.createVault(password: 'senha');
      final clear = Uint8List.fromList([1, 2, 3, 4, 5]);
      final sealed = await VaultCrypto.seal(
        keyBytes: creation.masterKey,
        clearBytes: clear,
        aad: [9, 9, 9],
      );
      final opened = await VaultCrypto.open(
        keyBytes: creation.masterKey,
        sealedBytes: sealed,
        aad: [9, 9, 9],
      );
      expect(opened, clear);

      final tampered = Uint8List.fromList(sealed);
      tampered[tampered.length - 1] ^= 0xFF;
      expect(
        () => VaultCrypto.open(
          keyBytes: creation.masterKey,
          sealedBytes: tampered,
          aad: [9, 9, 9],
        ),
        throwsA(isA<VaultUnlockException>()),
      );
    });
  });
}
