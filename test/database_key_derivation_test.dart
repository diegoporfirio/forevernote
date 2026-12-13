import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_key_derivation.dart';

void main() {
  test('deriva a mesma chave para a mesma chave mestra', () async {
    final master = Uint8List.fromList(List<int>.generate(32, (index) => index));
    final first = await deriveWebDatabaseKey(master);
    final second = await deriveWebDatabaseKey(master);

    expect(first, second);
    expect(first, hasLength(64));
    expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test('converte a chave antiga em base64 para hexadecimal', () {
    final bytes = List<int>.generate(32, (index) => index);
    final encoded = base64Encode(bytes);
    final hex = legacyWebKeyHex(encoded);

    expect(hex, hasLength(64));
    expect(hex, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(legacyWebKeyHex('curta'), isNull);
    expect(legacyWebKeyHex(null), isNull);
  });

  test('chaves mestras diferentes geram chaves de banco diferentes', () async {
    final first = await deriveWebDatabaseKey(
      Uint8List.fromList(List<int>.filled(32, 1)),
    );
    final second = await deriveWebDatabaseKey(
      Uint8List.fromList(List<int>.filled(32, 2)),
    );

    expect(first, isNot(second));
  });
}
