import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/platform_support.dart';
import 'package:forevernote/security/vault_storage.dart';

void main() {
  test('biometric storage binds the cached key to OS access control', () {
    final storage = VaultStorage.createBiometricStorage(
      namespace: 'forevernote_test_vault',
      promptTitle: 'ForeverNote',
      promptSubtitle: 'Quick unlock',
      promptNegativeButton: 'Cancel',
    );

    final android = storage.aOptions.toMap();
    expect(android['enforceBiometrics'], 'true');
    expect(android['requireBiometricsPerOperation'], 'true');
    expect(android['biometricType'], 'strongBiometricOnly');
    expect(android['keyCipherAlgorithm'], 'AES_GCM_NoPadding');
    expect(android['storageCipherAlgorithm'], 'AES_GCM_NoPadding');
    expect(android['storageNamespace'], 'forevernote_test_vault');
    expect(android['resetOnError'], 'false');
    expect(android['biometricPromptTitle'], 'ForeverNote');
    expect(android['biometricPromptSubtitle'], 'Quick unlock');
    expect(android['biometricPromptNegativeButton'], 'Cancel');

    final ios = storage.iOptions.toMap();
    expect(ios['accessibility'], 'unlocked_this_device');
    expect(ios['accessControlFlags'], contains('biometryCurrentSet'));

    final macos = storage.mOptions.toMap();
    expect(macos['accessibility'], 'unlocked_this_device');
    expect(macos['accessControlFlags'], contains('biometryCurrentSet'));
    expect(macos['usesDataProtectionKeychain'], 'true');
  });

  test('readCachedMasterKey rejects keys with invalid length', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    String? stored;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'read') {
            return stored;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    final storage = VaultStorage(
      namespace: 'forevernote.test.biometric.length',
    );
    stored = base64Encode(Uint8List.fromList([1, 2, 3]));
    expect(await storage.readCachedMasterKey(), isNull);

    stored = base64Encode(Uint8List(32));
    expect(await storage.readCachedMasterKey(), hasLength(32));
  });

  test('quick unlock is restricted to OS-bound biometric platforms', () {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      expect(supportsBiometricQuickUnlock, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(supportsBiometricQuickUnlock, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(supportsBiometricQuickUnlock, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(supportsBiometricQuickUnlock, isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(supportsBiometricQuickUnlock, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test(
    'Android uses the native biometric keystore channel and cancels prompts',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const secureChannel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      const nativeChannel = MethodChannel('forevernote/biometric_keystore');
      final secureValues = <String, String>{};
      final nativeValues = <String, String>{};
      var cancelCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureChannel, (call) async {
            final args = call.arguments as Map?;
            final key = args?['key'] as String?;
            switch (call.method) {
              case 'read':
                return key == null ? null : secureValues[key];
              case 'write':
                if (key != null) {
                  secureValues[key] = args?['value'] as String? ?? '';
                }
                return null;
              case 'delete':
                if (key != null) {
                  secureValues.remove(key);
                }
                return null;
            }
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
            final args = call.arguments as Map?;
            final keyName = args?['keyName'] as String?;
            switch (call.method) {
              case 'writeKey':
                nativeValues[keyName!] = args!['value'] as String;
                return true;
              case 'readKey':
                return nativeValues[keyName];
              case 'hasKey':
                return nativeValues.containsKey(keyName);
              case 'deleteKey':
                nativeValues.remove(keyName);
                return null;
              case 'cancelPendingPrompt':
                cancelCalls++;
                return null;
            }
            return null;
          });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativeChannel, null);
      });

      final storage = VaultStorage(
        namespace: 'forevernote.test.android.native',
      );
      final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));

      expect(await storage.hasCachedMasterKey(), isFalse);
      expect(await storage.writeCachedMasterKey(key), isTrue);
      expect(await storage.hasCachedMasterKey(), isTrue);
      expect(await storage.readCachedMasterKey(), equals(key));

      await storage.cancelPendingBiometricPrompt();
      expect(cancelCalls, 1);

      await storage.clearCachedMasterKey();
      expect(await storage.hasCachedMasterKey(), isFalse);
      expect(nativeValues, isEmpty);
    },
  );

  test(
    'Android uses the native biometric keystore channel and cancels prompts',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const secureChannel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      const nativeChannel = MethodChannel('forevernote/biometric_keystore');
      final secureValues = <String, String>{};
      final nativeValues = <String, String>{};
      var cancelCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureChannel, (call) async {
            final args = call.arguments as Map?;
            final key = args?['key'] as String?;
            switch (call.method) {
              case 'read':
                return key == null ? null : secureValues[key];
              case 'write':
                if (key != null) {
                  secureValues[key] = args?['value'] as String? ?? '';
                }
                return null;
              case 'delete':
                if (key != null) {
                  secureValues.remove(key);
                }
                return null;
            }
            return null;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativeChannel, (call) async {
            final args = call.arguments as Map?;
            final keyName = args?['keyName'] as String?;
            switch (call.method) {
              case 'writeKey':
                nativeValues[keyName!] = args!['value'] as String;
                return true;
              case 'readKey':
                return nativeValues[keyName];
              case 'hasKey':
                return nativeValues.containsKey(keyName);
              case 'deleteKey':
                nativeValues.remove(keyName);
                return null;
              case 'cancelPendingPrompt':
                cancelCalls++;
                return null;
            }
            return null;
          });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureChannel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(nativeChannel, null);
      });

      final storage = VaultStorage(
        namespace: 'forevernote.test.android.native',
      );
      final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));

      expect(await storage.hasCachedMasterKey(), isFalse);
      expect(await storage.writeCachedMasterKey(key), isTrue);
      expect(await storage.hasCachedMasterKey(), isTrue);
      expect(await storage.readCachedMasterKey(), equals(key));

      await storage.cancelPendingBiometricPrompt();
      expect(cancelCalls, 1);

      await storage.clearCachedMasterKey();
      expect(await storage.hasCachedMasterKey(), isFalse);
      expect(nativeValues, isEmpty);
    },
  );
}
