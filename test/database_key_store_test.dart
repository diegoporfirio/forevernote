import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_key_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSecureStorage implements SecureKeyStorage {
  String? value;
  Object? readError;
  Object? writeError;
  int writeCalls = 0;

  @override
  Future<String?> read() async {
    final error = readError;
    if (error != null) {
      throw error;
    }
    return value;
  }

  @override
  Future<void> write(String next) async {
    writeCalls++;
    final error = writeError;
    if (error != null) {
      throw error;
    }
    value = next;
  }

  @override
  Future<void> delete() async {
    value = null;
  }
}

String _encodedKey(int seed) {
  return base64Encode(Uint8List.fromList(List<int>.filled(32, seed)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('generates and reuses a 256-bit key in secure storage', () async {
    SharedPreferences.setMockInitialValues({});
    final secure = _FakeSecureStorage();
    final store = DatabaseKeyStore(secureStorage: secure);

    final first = await store.getOrCreateHexKey();
    final second = await store.getOrCreateHexKey();

    expect(first.length, 64);
    expect(first, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(second, first);
    expect(secure.writeCalls, 1);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('forevernote.db.key.fallback.v1'), isNull);
  });

  test('read failure aborts without generating or writing a key', () async {
    SharedPreferences.setMockInitialValues({
      'forevernote.db.key.fallback.v1': _encodedKey(7),
    });
    final secure = _FakeSecureStorage()..readError = StateError('tmp failure');
    final store = DatabaseKeyStore(secureStorage: secure);

    await expectLater(store.getOrCreateHexKey(), throwsA(isA<StateError>()));
    expect(secure.writeCalls, 0);
    expect(secure.value, isNull);
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString('forevernote.db.key.fallback.v1'),
      _encodedKey(7),
    );
  });

  test('migrates legacy fallback and removes the weak copy', () async {
    final legacy = _encodedKey(9);
    SharedPreferences.setMockInitialValues({
      'forevernote.db.key.fallback.v1': legacy,
    });
    final secure = _FakeSecureStorage();
    final store = DatabaseKeyStore(secureStorage: secure);

    final hex = await store.getOrCreateHexKey();
    expect(
      hex,
      '0909090909090909090909090909090909090909090909090909090909090909',
    );
    expect(secure.value, legacy);
    expect(secure.writeCalls, 1);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('forevernote.db.key.fallback.v1'), isNull);
  });

  test('keeps legacy fallback when migration write fails', () async {
    final legacy = _encodedKey(11);
    SharedPreferences.setMockInitialValues({
      'forevernote.db.key.fallback.v1': legacy,
    });
    final secure = _FakeSecureStorage()..writeError = StateError('denied');
    final store = DatabaseKeyStore(secureStorage: secure);

    final hex = await store.getOrCreateHexKey();
    expect(
      hex,
      '0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b',
    );
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('forevernote.db.key.fallback.v1'), legacy);
  });

  test(
    'accepts an explicitly absent read to create a fallback in debug',
    () async {
      SharedPreferences.setMockInitialValues({});
      final secure = _FakeSecureStorage()
        ..writeError = StateError('no keychain');
      final store = DatabaseKeyStore(secureStorage: secure);

      final hex = await store.getOrCreateHexKey();
      expect(hex.length, 64);
      final preferences = await SharedPreferences.getInstance();
      expect(
        preferences.getString('forevernote.db.key.fallback.v1'),
        isNotNull,
      );
    },
  );

  test('readStoredHexKey returns null without creating when absent', () async {
    SharedPreferences.setMockInitialValues({});
    final secure = _FakeSecureStorage();
    final store = DatabaseKeyStore(secureStorage: secure);

    expect(await store.readStoredHexKey(), isNull);
    expect(secure.writeCalls, 0);
    expect(secure.value, isNull);
  });

  test('readStoredHexKey decodes a stored key without writes', () async {
    SharedPreferences.setMockInitialValues({});
    final secure = _FakeSecureStorage()..value = _encodedKey(9);
    final store = DatabaseKeyStore(secureStorage: secure);

    expect(
      await store.readStoredHexKey(),
      '0909090909090909090909090909090909090909090909090909090909090909',
    );
    expect(secure.writeCalls, 0);
  });

  test(
    'requireStoredHexKey fails with the lost-key cause when absent',
    () async {
      SharedPreferences.setMockInitialValues({});
      final secure = _FakeSecureStorage();
      final store = DatabaseKeyStore(secureStorage: secure);

      await expectLater(
        store.requireStoredHexKey(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('chave do banco local não foi encontrada'),
          ),
        ),
      );
      // The whole point: never mask a lost key by generating a new one.
      expect(secure.writeCalls, 0);
      expect(secure.value, isNull);
    },
  );

  test(
    'read failures are reported as storage errors, not as a missing key',
    () async {
      SharedPreferences.setMockInitialValues({});
      final secure = _FakeSecureStorage()..readError = StateError('keychain');
      final store = DatabaseKeyStore(secureStorage: secure);

      await expectLater(
        store.readStoredHexKey(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('armazenamento seguro'),
          ),
        ),
      );
      await expectLater(
        store.requireStoredHexKey(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            isNot(contains('não foi encontrada')),
          ),
        ),
      );
    },
  );

  test('requireStoredHexKey returns the stored key when present', () async {
    SharedPreferences.setMockInitialValues({});
    final secure = _FakeSecureStorage()..value = _encodedKey(11);
    final store = DatabaseKeyStore(secureStorage: secure);

    expect(
      await store.requireStoredHexKey(),
      '0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b',
    );
  });
}
