import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/chunked_aead.dart';
import 'package:forevernote/security/vault_models.dart';

class _CollectingSink implements Sink<List<int>> {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  @override
  void add(List<int> data) => _builder.add(data);

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

Future<Uint8List> _encrypt(
  Stream<List<int>> input, {
  required Uint8List key,
  required List<int> aad,
  int chunkSize = 8,
}) async {
  final sink = _CollectingSink();
  await ChunkedAead.encryptStream(
    input: input,
    keyBytes: key,
    baseAad: aad,
    output: sink,
    chunkSize: chunkSize,
  );
  return sink.takeBytes();
}

Future<Uint8List> _decrypt(
  List<int> sealed, {
  required Uint8List key,
  required List<int> aad,
  int chunkSize = 8,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in ChunkedAead.decryptStream(
    input: Stream<List<int>>.value(sealed),
    keyBytes: key,
    baseAad: aad,
    chunkSize: chunkSize,
  )) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

void main() {
  final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
  final otherKey = Uint8List.fromList(List<int>.generate(32, (i) => 255 - i));
  final aad = 'forevernote:test:v2'.codeUnits;

  test('streams multiple chunks with a derived nonce per frame', () async {
    final clear = Uint8List.fromList(List<int>.generate(29, (i) => i));
    final sealed = await _encrypt(
      Stream<List<int>>.fromIterable([
        clear.sublist(0, 5),
        const <int>[],
        clear.sublist(5, 21),
        clear.sublist(21),
      ]),
      key: key,
      aad: aad,
      chunkSize: 8,
    );

    // Base nonces are generated internally and differ per encryption.
    final sealedAgain = await _encrypt(
      Stream<List<int>>.value(clear),
      key: key,
      aad: aad,
      chunkSize: 8,
    );
    expect(sealed.sublist(0, 12), isNot(sealedAgain.sublist(0, 12)));
    // nonce + 3 full non-final frames + 1 final frame.
    expect(sealed.length, 12 + 3 * (4 + 8 + 16) + (4 + 5 + 16));
    expect(await _decrypt(sealed, key: key, aad: aad, chunkSize: 8), clear);
  });

  test('handles empty payloads and exact chunk boundaries', () async {
    final emptySealed = await _encrypt(
      const Stream<List<int>>.empty(),
      key: key,
      aad: aad,
      chunkSize: 8,
    );
    expect(emptySealed.length, 12 + 4 + 16);
    expect(
      await _decrypt(emptySealed, key: key, aad: aad, chunkSize: 8),
      isEmpty,
    );

    final exact = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
    final exactSealed = await _encrypt(
      Stream<List<int>>.value(exact),
      key: key,
      aad: aad,
      chunkSize: 8,
    );
    expect(
      await _decrypt(exactSealed, key: key, aad: aad, chunkSize: 8),
      exact,
    );
  });

  test('rejects wrong keys, AAD, and tampered ciphertext uniformly', () async {
    final clear = Uint8List.fromList(List<int>.generate(24, (i) => i));
    final sealed = await _encrypt(
      Stream<List<int>>.value(clear),
      key: key,
      aad: aad,
      chunkSize: 8,
    );

    Future<String> authFailure(Future<Uint8List> Function() action) async {
      try {
        await action();
      } on VaultUnlockException catch (error) {
        return error.message;
      }
      fail('Expected a VaultUnlockException');
    }

    final messages = <String>[
      await authFailure(
        () => _decrypt(sealed, key: otherKey, aad: aad, chunkSize: 8),
      ),
      await authFailure(
        () => _decrypt(sealed, key: key, aad: 'other'.codeUnits, chunkSize: 8),
      ),
    ];

    final tampered = Uint8List.fromList(sealed);
    tampered[12 + 4 + 3] ^= 0xFF;
    messages.add(
      await authFailure(
        () => _decrypt(tampered, key: key, aad: aad, chunkSize: 8),
      ),
    );
    expect(messages.toSet(), hasLength(1));
    expect(messages.first, isNotEmpty);
  });

  test(
    'rejects truncated, reordered, shortened, and appended streams',
    () async {
      final clear = Uint8List.fromList(List<int>.generate(29, (i) => i));
      final sealed = await _encrypt(
        Stream<List<int>>.value(clear),
        key: key,
        aad: aad,
        chunkSize: 8,
      );

      Future<void> expectFailure(List<int> bytes) async {
        await expectLater(
          _decrypt(bytes, key: key, aad: aad, chunkSize: 8),
          throwsA(anyOf(isA<VaultUnlockException>(), isA<FormatException>())),
        );
      }

      await expectFailure(sealed.sublist(0, sealed.length - 3));
      await expectFailure([...sealed, 0]);

      final frameSize = 4 + 8 + 16;
      final reordered = Uint8List.fromList(sealed);
      reordered.setRange(
        12,
        12 + frameSize,
        sealed.sublist(12 + frameSize, 12 + frameSize * 2),
      );
      reordered.setRange(
        12 + frameSize,
        12 + frameSize * 2,
        sealed.sublist(12, 12 + frameSize),
      );
      await expectFailure(reordered);

      final finalFrameStart = 12 + frameSize * 3;
      await expectFailure(sealed.sublist(0, finalFrameStart));
    },
  );
}
