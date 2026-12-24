import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/macos_keychain_storage.dart';

class _FakeFlutterSecureStorage extends FlutterSecureStorage {
  _FakeFlutterSecureStorage({
    this.readError,
    this.writeError,
    this.deleteError,
    Map<String, String>? initial,
  }) : data = Map<String, String>.from(initial ?? const {});

  final Map<String, String> data;
  Object? readError;
  Object? writeError;
  Object? deleteError;
  int readCalls = 0;
  int writeCalls = 0;
  int deleteCalls = 0;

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
    readCalls++;
    if (readError != null) {
      throw readError!;
    }
    return data[key];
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
    writeCalls++;
    if (writeError != null) {
      throw writeError!;
    }
    if (value == null) {
      data.remove(key);
    } else {
      data[key] = value;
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
    deleteCalls++;
    if (deleteError != null) {
      throw deleteError!;
    }
    data.remove(key);
  }
}

void main() {
  test(
    'macOS falls back to Login Keychain when Data Protection fails',
    () async {
      final dpKeychain = _FakeFlutterSecureStorage(
        readError: PlatformException(
          code: '-34018',
          message: 'missing entitlement',
        ),
        writeError: PlatformException(
          code: '-34018',
          message: 'missing entitlement',
        ),
        deleteError: PlatformException(
          code: '-34018',
          message: 'missing entitlement',
        ),
      );
      final loginKeychain = _FakeFlutterSecureStorage();
      final storage = PlatformSecureStorage(
        primary: dpKeychain,
        legacyMacOs: loginKeychain,
        useMacOsFallback: true,
      );

      // Absent in healthy Login Keychain returns null instead of throwing DP error.
      expect(await storage.read(key: 'k'), isNull);

      await storage.write(key: 'k', value: 'secret-key');
      expect(loginKeychain.data['k'], 'secret-key');
      expect(await storage.read(key: 'k'), 'secret-key');

      await storage.delete(key: 'k');
      expect(loginKeychain.data['k'], isNull);
    },
  );

  test(
    'macOS reads legacy key from Login Keychain when DP keychain has none',
    () async {
      final dpKeychain = _FakeFlutterSecureStorage();
      final loginKeychain = _FakeFlutterSecureStorage(
        initial: {'k': 'legacy-value'},
      );
      final storage = PlatformSecureStorage(
        primary: dpKeychain,
        legacyMacOs: loginKeychain,
        useMacOsFallback: true,
      );

      expect(await storage.read(key: 'k'), 'legacy-value');
      expect(dpKeychain.readCalls, 1);
      expect(loginKeychain.readCalls, 1);
    },
  );

  test('macOS propagates primary error when both keychains fail', () async {
    final dpKeychain = _FakeFlutterSecureStorage(
      readError: PlatformException(code: '-34018'),
    );
    final loginKeychain = _FakeFlutterSecureStorage(
      readError: PlatformException(code: '-25308'),
    );
    final storage = PlatformSecureStorage(
      primary: dpKeychain,
      legacyMacOs: loginKeychain,
      useMacOsFallback: true,
    );

    await expectLater(
      storage.read(key: 'k'),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', '-34018')),
    );
  });

  test('non-macOS does not fall back when primary storage fails', () async {
    final primary = _FakeFlutterSecureStorage(
      readError: PlatformException(code: 'err'),
    );
    final loginKeychain = _FakeFlutterSecureStorage(initial: {'k': 'ignored'});
    final storage = PlatformSecureStorage(
      primary: primary,
      legacyMacOs: loginKeychain,
      useMacOsFallback: false,
    );

    await expectLater(
      storage.read(key: 'k'),
      throwsA(isA<PlatformException>()),
    );
    expect(loginKeychain.readCalls, 0);
  });
}
