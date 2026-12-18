import 'package:flutter/foundation.dart';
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
}
