import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/data/database_lifecycle.dart';
import 'package:forevernote/features/shell/app_shell.dart';
import 'package:forevernote/features/vault/create_vault_screen.dart';
import 'package:forevernote/features/vault/unlock_screen.dart';
import 'package:forevernote/main.dart';
import 'package:forevernote/security/biometric_auth.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:local_auth/local_auth.dart';

class _FakeVaultStorage extends VaultStorage {
  _FakeVaultStorage() : super(namespace: 'forevernote.test.vault');

  VaultMetadata? metadata;
  Uint8List? cachedKey;
  bool biometrics = false;
  int readCachedCalls = 0;

  @override
  Future<VaultMetadata?> readMetadata() async => metadata;

  @override
  Future<void> writeMetadata(VaultMetadata value) async => metadata = value;

  @override
  Future<void> clearMetadata() async => metadata = null;

  @override
  Future<void> clearLegacyCachedMasterKey() async {}

  @override
  Future<bool> hasCachedMasterKey() async => cachedKey != null;

  @override
  Future<Uint8List?> readCachedMasterKey() async {
    readCachedCalls++;
    return cachedKey;
  }

  @override
  Future<bool> writeCachedMasterKey(Uint8List value) async {
    cachedKey = value;
    return true;
  }

  @override
  Future<void> clearCachedMasterKey() async => cachedKey = null;

  @override
  Future<void> invalidateCachedMasterKey() async => cachedKey = null;

  @override
  Future<bool> isBiometricsEnabled() async => biometrics;

  @override
  Future<bool> setBiometricsEnabled(bool value) async {
    biometrics = value;
    return true;
  }
}

class _FakeBiometricAuth implements BiometricAuth {
  @override
  Future<bool> isSupported() async => true;

  @override
  Future<List<BiometricType>> getAvailableBiometrics() async => const [
    BiometricType.fingerprint,
  ];
}

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 120));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }
  fail('Tempo esgotado esperando: $finder');
}

Future<void> _expectStableShell(
  WidgetTester tester,
  _FakeVaultStorage storage,
  int expectedBiometricReads,
) async {
  // Give a bounce-back cycle (re-lock + re-prompt) several chances to
  // fire, then require the shell to still be showing and the protected
  // key to have been read exactly as many times as expected.
  for (var i = 0; i < 15; i++) {
    await tester.pump(const Duration(milliseconds: 200));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      find.byType(UnlockScreen).evaluate(),
      isEmpty,
      reason: 'unlock screen reappeared after unlock (cycle $i)',
    );
    expect(find.byType(AppShell).evaluate(), isNotEmpty);
    expect(storage.readCachedCalls, expectedBiometricReads);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('bootstrap keeps the vault unlocked across database reopen swaps '
      '(biometric auto-prompt)', (tester) async {
    addTearDown(DatabaseLifecycle.instance.resetForTest);

    final opened = <AppDatabase>[];
    final storage = _FakeVaultStorage();
    await tester.pumpWidget(
      ForeverNoteBootstrap(
        openDatabase: () async {
          final database = AppDatabase(NativeDatabase.memory());
          opened.add(database);
          return database;
        },
        overrides: [
          vaultStorageProvider.overrideWithValue(storage),
          vaultCryptoProvider.overrideWithValue(
            VaultCrypto(memoryKib: 16 * 1024, iterations: 2, parallelism: 1),
          ),
          biometricAuthProvider.overrideWithValue(_FakeBiometricAuth()),
        ],
      ),
    );

    await _pumpUntilFound(tester, find.byType(CreateVaultScreen));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(CreateVaultScreen)),
    );
    final notifier = container.read(vaultControllerProvider.notifier);

    final creation = await notifier.createVault(password: 'senha-de-teste-123');
    await notifier.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    // Adoption reopens the database; the app must land on the shell
    // and stay there.
    await _pumpUntilFound(tester, find.byType(AppShell));
    await _expectStableShell(tester, storage, 0);

    // Enable fingerprint quick unlock (fake storage: the cached key
    // is returned without an OS prompt).
    await notifier.setBiometricsEnabled(true);
    expect(storage.cachedKey, isNotNull);

    // Lock: the unlock screen mounts and auto-prompts biometrics.
    // The prompt must unlock exactly once and stick — not loop back
    // to the unlock screen asking for the fingerprint again. This
    // is the regression test for the bootstrap recreating the
    // provider scope on every database reopen, which disposed the
    // vault controller after each successful unlock and re-locked
    // the vault forever.
    notifier.lock();
    await _pumpUntilFound(tester, find.byType(AppShell));
    await _expectStableShell(tester, storage, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    for (final database in opened) {
      try {
        await database.close().timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
