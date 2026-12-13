import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

String _hex(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

void main() {
  test('Argon2id matches the reference implementation vector', () async {
    // Argon2id v=19, t=2, m=65536 KiB, p=1, password "password",
    // salt "somesalt", 32-byte output. Cross-checked with the reference
    // Argon2 implementation (argon2-cffi, Type.ID).
    final key =
        await Argon2id(
          memory: 65536,
          iterations: 2,
          parallelism: 1,
          hashLength: 32,
        ).deriveKey(
          secretKey: SecretKey(utf8.encode('password')),
          nonce: utf8.encode('somesalt'),
        );
    expect(
      _hex(await key.extractBytes()),
      '09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7',
    );
  });

  test('AES-256-GCM matches NIST GCM test case 13', () async {
    final box = await AesGcm.with256bits().encrypt(
      const <int>[],
      secretKey: SecretKey(Uint8List(32)),
      nonce: Uint8List(12),
    );
    expect(box.cipherText, isEmpty);
    expect(_hex(box.mac.bytes), '530f8afbc74536b9a963b4f1c4cb738b');
  });

  test('AES-256-GCM matches NIST GCM test case 14', () async {
    final box = await AesGcm.with256bits().encrypt(
      Uint8List(16),
      secretKey: SecretKey(Uint8List(32)),
      nonce: Uint8List(12),
    );
    expect(_hex(box.cipherText), 'cea7403d4d606b6e074ec5d3baf39d18');
    expect(_hex(box.mac.bytes), 'd0d1c8a799996bf0265b98b5d48ab919');

    final clear = await AesGcm.with256bits().decrypt(
      box,
      secretKey: SecretKey(Uint8List(32)),
    );
    expect(clear, Uint8List(16));
  });

  test('AES-256-GCM authenticates associated data', () async {
    final key = SecretKey(Uint8List(32));
    final nonce = Uint8List.fromList(List<int>.generate(12, (index) => index));
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode('conteúdo'),
      secretKey: key,
      nonce: nonce,
      aad: utf8.encode('forevernote:snippet:v1:dica'),
    );

    await expectLater(
      AesGcm.with256bits().decrypt(
        SecretBox(box.cipherText, nonce: box.nonce, mac: box.mac),
        secretKey: key,
        aad: utf8.encode('forevernote:snippet:v1:outra dica'),
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });
}
