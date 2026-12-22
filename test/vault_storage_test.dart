import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  _FakeSecureStorage();

  final Map<String, String> values = {};
  final Set<String> failWriteKeys = {};
  Object? readError;
  Object? writeError;
  Object? deleteError;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final error = readError;
    if (error != null) {
      throw error;
    }
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final error = writeError;
    if (error != null) {
      throw error;
    }
    if (failWriteKeys.contains(key)) {
      throw PlatformException(code: 'WRITE_FAILED');
    }
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final error = deleteError;
    if (error != null) {
      throw error;
    }
    values.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'reports corrupted metadata instead of pretending it is absent',
    () async {
      SharedPreferences.setMockInitialValues({});
      final secure = _FakeSecureStorage()
        ..values['forevernote.test.storage.metadata.v1'] = '{not valid json';
      final storage = VaultStorage(
        storage: secure,
        namespace: 'forevernote.test.storage',
      );

      await expectLater(
        storage.readMetadata(),
        throwsA(isA<VaultMetadataCorruptedException>()),
      );
    },
  );

  test(
    'reports a secure storage read failure when no fallback exists',
    () async {
      SharedPreferences.setMockInitialValues({});
      final secure = _FakeSecureStorage()
        ..readError = PlatformException(code: 'KEYCHAIN_DENIED');
      final storage = VaultStorage(
        storage: secure,
        namespace: 'forevernote.test.storage.empty',
      );

      await expectLater(
        storage.readMetadata(),
        throwsA(isA<VaultStorageException>()),
      );
    },
  );

  test('removes the protected key and marker when caching fails', () async {
    SharedPreferences.setMockInitialValues({});
    final secure = _FakeSecureStorage();
    final storage = VaultStorage(
      storage: secure,
      namespace: 'forevernote.test.storage',
      biometricStorageFactory: (_) => secure,
    );
    secure.failWriteKeys.add('forevernote.test.storage.has_biometric_key.v1');
    final ok = await storage.writeCachedMasterKey(
      Uint8List.fromList(List<int>.filled(32, 7)),
    );
    expect(ok, isFalse);
    expect(
      secure.values.keys.where((key) => key.contains('biometric_key')),
      isEmpty,
    );
    expect(
      secure.values['forevernote.test.storage.biometric_generation.v1'],
      '2',
    );
  });

  test('clears current and previous generation protected keys', () async {
    SharedPreferences.setMockInitialValues({});
    final secure = _FakeSecureStorage()
      ..values['forevernote.test.storage.biometric_generation.v1'] = '2'
      ..values['forevernote.test.storage.has_biometric_key.v1'] = 'true'
      ..values['forevernote.test.storage.biometric_key.v1.1'] = 'old'
      ..values['forevernote.test.storage.biometric_key.v1.2'] = 'new';
    final storage = VaultStorage(
      storage: secure,
      namespace: 'forevernote.test.storage',
      biometricStorageFactory: (_) => secure,
    );
    await storage.clearCachedMasterKey();
    expect(
      secure.values.keys.where((key) => key.contains('biometric_key')),
      isEmpty,
    );
    expect(
      secure.values.containsKey(
        'forevernote.test.storage.has_biometric_key.v1',
      ),
      isFalse,
    );
  });

  test(
    'uses the public fallback only when secure storage has no metadata',
    () async {
      SharedPreferences.setMockInitialValues({
        'forevernote.test.storage.fallback.metadata_fallback.v1': '{bad',
      });
      final secure = _FakeSecureStorage()
        ..readError = PlatformException(code: 'KEYCHAIN_UNAVAILABLE');
      final storage = VaultStorage(
        storage: secure,
        namespace: 'forevernote.test.storage.fallback',
      );

      await expectLater(
        storage.readMetadata(),
        throwsA(isA<VaultMetadataCorruptedException>()),
      );
    },
  );
}
