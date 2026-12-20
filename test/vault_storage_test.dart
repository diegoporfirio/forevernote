import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSecureStorage extends FlutterSecureStorage {
  _FakeSecureStorage();

  final Map<String, String> values = {};
  Object? readError;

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
