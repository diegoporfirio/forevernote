import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/security/snippet_crypto.dart';

void main() {
  SnippetCrypto crypto() =>
      SnippetCrypto(memoryKib: 16 * 1024, iterations: 2, parallelism: 1);

  test('encrypts and decrypts with an independent password', () async {
    final service = crypto();
    final first = await service.encrypt(
      text: 'primeiro segredo',
      password: 'senha-um-123',
      hint: 'pessoal',
    );
    final second = await service.encrypt(
      text: 'segundo segredo',
      password: 'senha-dois-456',
    );

    expect(
      await service.decrypt(payload: first, password: 'senha-um-123'),
      'primeiro segredo',
    );
    expect(
      await service.decrypt(payload: second, password: 'senha-dois-456'),
      'segundo segredo',
    );
    expect(
      () => service.decrypt(payload: first, password: 'senha-dois-456'),
      throwsA(isA<SnippetException>()),
    );
    expect(first.hint, 'pessoal');
    expect(base64Encode(first.cipherText), isNot(contains('segredo')));
  });

  test('rejects tampered ciphertext, mac, and hint', () async {
    final service = crypto();
    final payload = await service.encrypt(
      text: 'conteúdo protegido',
      password: 'senha-teste-123',
      hint: 'banco',
    );

    final badCipher = EncryptedSnippetPayload(
      version: payload.version,
      hint: payload.hint,
      salt: payload.salt,
      memoryKib: payload.memoryKib,
      iterations: payload.iterations,
      parallelism: payload.parallelism,
      nonce: payload.nonce,
      cipherText: _flip(payload.cipherText),
      mac: payload.mac,
    );
    expect(
      () => service.decrypt(payload: badCipher, password: 'senha-teste-123'),
      throwsA(isA<SnippetException>()),
    );

    final badMac = EncryptedSnippetPayload(
      version: payload.version,
      hint: payload.hint,
      salt: payload.salt,
      memoryKib: payload.memoryKib,
      iterations: payload.iterations,
      parallelism: payload.parallelism,
      nonce: payload.nonce,
      cipherText: payload.cipherText,
      mac: _flip(payload.mac),
    );
    expect(
      () => service.decrypt(payload: badMac, password: 'senha-teste-123'),
      throwsA(isA<SnippetException>()),
    );

    final badHint = EncryptedSnippetPayload(
      version: payload.version,
      hint: 'outra dica',
      salt: payload.salt,
      memoryKib: payload.memoryKib,
      iterations: payload.iterations,
      parallelism: payload.parallelism,
      nonce: payload.nonce,
      cipherText: payload.cipherText,
      mac: payload.mac,
    );
    expect(
      () => service.decrypt(payload: badHint, password: 'senha-teste-123'),
      throwsA(isA<SnippetException>()),
    );
  });

  test('rejects malformed payloads and empty passwords', () async {
    expect(
      () => EncryptedSnippetPayload.fromJson({'v': 1}),
      throwsA(isA<SnippetException>()),
    );
    expect(
      () => EncryptedSnippetPayload.fromJson({
        'v': 1,
        'hint': '',
        'salt': base64Encode(List<int>.filled(16, 1)),
        'memoryKib': 1,
        'iterations': 1,
        'parallelism': 1,
        'nonce': base64Encode(List<int>.filled(12, 1)),
        'cipherText': base64Encode([1, 2, 3]),
        'mac': base64Encode(List<int>.filled(16, 1)),
      }),
      throwsA(isA<SnippetException>()),
    );
    final service = crypto();
    expect(
      () => service.encrypt(text: 'x', password: ''),
      throwsA(isA<SnippetException>()),
    );
    expect(
      () => service.encrypt(text: '', password: 'senha-123456'),
      throwsA(isA<SnippetException>()),
    );
  });

  test('rejects downgraded KDF parameters in payloads', () async {
    final payload = await crypto().encrypt(
      text: 'segredo',
      password: 'senha-um-123',
    );
    final json = payload.toJson();

    final downgradedMemory = Map<String, dynamic>.from(json)
      ..['memoryKib'] = 512;
    expect(
      () => EncryptedSnippetPayload.fromJson(downgradedMemory),
      throwsA(isA<SnippetException>()),
    );
    final weakIterations = Map<String, dynamic>.from(json)..['iterations'] = 1;
    expect(
      () => EncryptedSnippetPayload.fromJson(weakIterations),
      throwsA(isA<SnippetException>()),
    );
  });

  test('rejects common and overlong snippet passwords', () async {
    final service = crypto();
    await expectLater(
      service.encrypt(text: 'x', password: 'password1234'),
      throwsA(
        isA<SnippetException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('comum'), contains('common')),
        ),
      ),
    );
    await expectLater(
      service.encrypt(text: 'x', password: 'a' * 257),
      throwsA(isA<SnippetException>()),
    );
    expect(
      () => SnippetCrypto(memoryKib: 1024, iterations: 2),
      throwsArgumentError,
    );
  });

  test('rejects text and hints that would become unreadable', () async {
    final service = crypto();
    final oversized = 'a' * (EncryptedSnippetPayload.maxCipherTextBytes + 1);
    await expectLater(
      service.encrypt(text: oversized, password: 'senha-123456'),
      throwsA(
        isA<SnippetException>().having(
          (error) => error.message,
          'message',
          contains('1 MB'),
        ),
      ),
    );

    final longHint = 'h' * (EncryptedSnippetPayload.maxHintLength + 1);
    await expectLater(
      service.encrypt(text: 'texto', password: 'senha-123456', hint: longHint),
      throwsA(
        isA<SnippetException>().having(
          (error) => error.message,
          'message',
          contains('120'),
        ),
      ),
    );

    final trimmedHint = '  ${'h' * EncryptedSnippetPayload.maxHintLength}  ';
    final payload = await service.encrypt(
      text: 'texto',
      password: 'senha-123456',
      hint: trimmedHint,
    );
    expect(payload.hint.length, EncryptedSnippetPayload.maxHintLength);
    expect(
      await service.decrypt(payload: payload, password: 'senha-123456'),
      'texto',
    );
  });

  test('accepts text exactly at the limit', () async {
    final service = crypto();
    final text = 'a' * EncryptedSnippetPayload.maxCipherTextBytes;
    final payload = await service.encrypt(text: text, password: 'senha-123456');
    expect(
      payload.cipherText.length,
      EncryptedSnippetPayload.maxCipherTextBytes,
    );
    expect(
      await service.decrypt(payload: payload, password: 'senha-123456'),
      text,
    );
  });
}

Uint8List _flip(List<int> input) {
  final copy = Uint8List.fromList(input);
  copy[0] ^= 0xFF;
  return copy;
}
