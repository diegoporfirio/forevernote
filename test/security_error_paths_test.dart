import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/security/snippet_crypto.dart';

Future<String> _vaultErrorMessage(Future<Object?> Function() action) async {
  try {
    await action();
    fail('Expected VaultUnlockException');
  } on VaultUnlockException catch (error) {
    return error.message;
  }
}

Future<String> _snippetErrorMessage(Future<Object?> Function() action) async {
  try {
    await action();
    fail('Expected SnippetException');
  } on SnippetException catch (error) {
    return error.message;
  }
}

void main() {
  final crypto = VaultCrypto(
    memoryKib: 16 * 1024,
    iterations: 2,
    parallelism: 1,
  );

  test('wrong password errors are uniform and hide the guess', () async {
    final creation = await crypto.createVault(password: 'correct-password');
    final first = await _vaultErrorMessage(
      () => crypto.unlockWithPassword(creation.metadata, 'first-wrong-pass'),
    );
    final second = await _vaultErrorMessage(
      () => crypto.unlockWithPassword(creation.metadata, 'second-wrong-pass'),
    );

    expect(first, second);
    expect(first, 'Incorrect password.');
    expect(first, isNot(contains('first-wrong-pass')));
  });

  test('wrong recovery key errors are uniform and hide the key', () async {
    final creation = await crypto.createVault(password: 'correct-password');
    final firstKey =
        '0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000';
    final secondKey =
        '1111-1111-1111-1111-1111-1111-1111-1111-1111-1111-1111-1111-1111';
    final first = await _vaultErrorMessage(
      () => crypto.unlockWithRecoveryKey(creation.metadata, firstKey),
    );
    final second = await _vaultErrorMessage(
      () => crypto.unlockWithRecoveryKey(creation.metadata, secondKey),
    );

    expect(first, second);
    expect(first, 'Incorrect recovery key.');
    expect(first, isNot(contains('0000-0000')));
  });

  test(
    'sealed payload failures are uniform for wrong key, AAD, and MAC',
    () async {
      final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      final otherKey = Uint8List.fromList(
        List<int>.generate(32, (i) => 100 - i),
      );
      final sealed = await VaultCrypto.seal(
        keyBytes: key,
        clearBytes: utf8.encode('private note body'),
        aad: utf8.encode('forevernote:test:v1'),
      );
      final tampered = Uint8List.fromList(sealed);
      tampered[tampered.length - 1] ^= 0xFF;

      final messages = <String>[
        await _vaultErrorMessage(
          () => VaultCrypto.open(
            keyBytes: otherKey,
            sealedBytes: sealed,
            aad: utf8.encode('forevernote:test:v1'),
          ),
        ),
        await _vaultErrorMessage(
          () => VaultCrypto.open(
            keyBytes: key,
            sealedBytes: sealed,
            aad: utf8.encode('forevernote:test:v2'),
          ),
        ),
        await _vaultErrorMessage(
          () => VaultCrypto.open(
            keyBytes: key,
            sealedBytes: tampered,
            aad: utf8.encode('forevernote:test:v1'),
          ),
        ),
      ];

      expect(messages.toSet(), {
        'Could not decrypt: invalid password or file.',
      });
      expect(messages.join(), isNot(contains('private note body')));
    },
  );

  test('snippet decrypt errors are uniform and hide the plaintext', () async {
    final service = SnippetCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final payload = await service.encrypt(
      text: 'private snippet body',
      password: 'correct-password',
    );
    final tampered = EncryptedSnippetPayload(
      version: payload.version,
      hint: payload.hint,
      salt: payload.salt,
      memoryKib: payload.memoryKib,
      iterations: payload.iterations,
      parallelism: payload.parallelism,
      nonce: payload.nonce,
      cipherText: Uint8List.fromList(payload.cipherText)..[0] ^= 0xFF,
      mac: payload.mac,
    );

    final messages = <String>[
      await _snippetErrorMessage(
        () => service.decrypt(payload: payload, password: 'wrong-one'),
      ),
      await _snippetErrorMessage(
        () => service.decrypt(payload: payload, password: 'wrong-two'),
      ),
      await _snippetErrorMessage(
        () => service.decrypt(payload: tampered, password: 'correct-password'),
      ),
    ];

    expect(messages.toSet(), {
      'Incorrect password or corrupted encrypted text.',
    });
    expect(messages.join(), isNot(contains('private snippet body')));
  });
}
