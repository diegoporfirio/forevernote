import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/security/vault_storage.dart';

class _FakeVaultStorage extends VaultStorage {
  _FakeVaultStorage() : super(namespace: 'forevernote.test.vault');

  VaultMetadata? metadata;
  Uint8List? cachedKey;
  bool biometrics = false;

  @override
  Future<VaultMetadata?> readMetadata() async => metadata;

  @override
  Future<void> writeMetadata(VaultMetadata value) async => metadata = value;

  @override
  Future<void> clearMetadata() async => metadata = null;

  @override
  Future<Uint8List?> readCachedMasterKey() async => cachedKey;

  @override
  Future<bool> writeCachedMasterKey(Uint8List value) async {
    cachedKey = value;
    return true;
  }

  @override
  Future<void> clearCachedMasterKey() async => cachedKey = null;

  @override
  Future<bool> isBiometricsEnabled() async => biometrics;

  @override
  Future<bool> setBiometricsEnabled(bool value) async {
    biometrics = value;
    return true;
  }
}

Future<void> _waitFor(
  ProviderContainer container,
  bool Function(VaultState state) predicate,
) async {
  for (var attempt = 0; attempt < 200; attempt++) {
    if (predicate(container.read(vaultControllerProvider))) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Tempo esgotado esperando o estado do cofre.');
}

ProviderContainer _container(_FakeVaultStorage storage) {
  return ProviderContainer(
    overrides: [
      vaultStorageProvider.overrideWithValue(storage),
      vaultCryptoProvider.overrideWithValue(
        VaultCrypto(memoryKib: 1024, iterations: 1, parallelism: 1),
      ),
    ],
  );
}

void main() {
  test('creates, adopts, locks, and unlocks with a password', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-1');
    expect(storage.metadata, isNull);
    expect(creation.recoveryKey, isNotEmpty);

    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    expect(storage.metadata?.vaultId, creation.metadata.vaultId);
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);

    controller.lock();
    expect(container.read(vaultControllerProvider).isUnlocked, isFalse);
    expect(container.read(vaultControllerProvider).masterKey, isNull);

    await expectLater(
      controller.unlockWithPassword('senha-errada'),
      throwsA(isA<VaultUnlockException>()),
    );
    await controller.unlockWithPassword('senha-segura-1');
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test('unlocks with a recovery key', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-2');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    controller.lock();

    await expectLater(
      controller.unlockWithRecoveryKey(
        '0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000-0000',
      ),
      throwsA(isA<VaultUnlockException>()),
    );
    await controller.unlockWithRecoveryKey(creation.recoveryKey);
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test('changing the password keeps the master key', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-antiga');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final masterKey = container.read(vaultControllerProvider).masterKey;

    await controller.changePassword(
      currentPassword: 'senha-antiga',
      newPassword: 'senha-nova-123',
    );
    expect(container.read(vaultControllerProvider).masterKey, masterKey);

    controller.lock();
    await expectLater(
      controller.unlockWithPassword('senha-antiga'),
      throwsA(isA<VaultUnlockException>()),
    );
    await controller.unlockWithPassword('senha-nova-123');
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test(
    'regenerates the recovery key and invalidates the previous one',
    () async {
      final storage = _FakeVaultStorage();
      final container = _container(storage);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.absent);

      final controller = container.read(vaultControllerProvider.notifier);
      final creation = await controller.createVault(password: 'senha-recovery');
      await controller.adoptVault(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );

      final newRecovery = await controller.regenerateRecoveryKey(
        currentPassword: 'senha-recovery',
      );
      expect(newRecovery, isNot(creation.recoveryKey));

      controller.lock();
      await expectLater(
        controller.unlockWithRecoveryKey(creation.recoveryKey),
        throwsA(isA<VaultUnlockException>()),
      );
      await controller.unlockWithRecoveryKey(newRecovery);
      expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
    },
  );

  test('loads an existing vault and disables the biometric cache', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(memoryKib: 1024, iterations: 1, parallelism: 1);
    final creation = await crypto.createVault(password: 'senha-existente');
    storage
      ..metadata = creation.metadata
      ..cachedKey = creation.masterKey
      ..biometrics = true;

    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);
    expect(container.read(vaultControllerProvider).biometricsEnabled, isTrue);

    final controller = container.read(vaultControllerProvider.notifier);
    await controller.unlockWithPassword('senha-existente');
    await controller.setBiometricsEnabled(false);
    expect(storage.cachedKey, isNull);
    expect(storage.biometrics, isFalse);
    expect(container.read(vaultControllerProvider).biometricsEnabled, isFalse);
  });
}
