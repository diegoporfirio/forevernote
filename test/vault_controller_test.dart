import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/database_lifecycle.dart';
import 'package:forevernote/security/biometric_auth.dart';
import 'package:forevernote/security/unlock_throttle.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:local_auth/local_auth.dart';

class _FakeBiometricAuth implements BiometricAuth {
  bool supported = false;
  List<BiometricType> types = const [];

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<List<BiometricType>> getAvailableBiometrics() async => types;
}

class _FakeVaultStorage extends VaultStorage {
  _FakeVaultStorage() : super(namespace: 'forevernote.test.vault');

  VaultMetadata? metadata;
  Uint8List? cachedKey;
  bool biometrics = false;
  bool writeCachedKeySucceeds = true;
  Object? readError;
  Object? metadataReadError;
  Object? clearCachedKeyError;
  Object? setBiometricsError;
  Completer<void>? readGate;
  Completer<void>? writeCachedGate;
  int readCalls = 0;
  int writeCalls = 0;
  int clearLegacyCalls = 0;
  int invalidateCalls = 0;
  int cancelPromptCalls = 0;

  @override
  Future<void> cancelPendingBiometricPrompt() async {
    cancelPromptCalls++;
  }

  @override
  Future<VaultMetadata?> readMetadata() async {
    final failure = metadataReadError;
    if (failure != null) {
      throw failure;
    }
    return metadata;
  }

  @override
  Future<void> writeMetadata(VaultMetadata value) async => metadata = value;

  @override
  Future<void> clearMetadata() async => metadata = null;

  @override
  Future<void> clearLegacyCachedMasterKey() async {
    clearLegacyCalls++;
  }

  @override
  Future<bool> hasCachedMasterKey() async => cachedKey != null;

  @override
  Future<Uint8List?> readCachedMasterKey() async {
    readCalls++;
    final gate = readGate;
    if (gate != null) {
      await gate.future;
    }
    final failure = readError;
    if (failure != null) {
      throw failure;
    }
    return cachedKey;
  }

  @override
  Future<bool> writeCachedMasterKey(Uint8List value) async {
    writeCalls++;
    final gate = writeCachedGate;
    if (gate != null) {
      await gate.future;
    }
    if (!writeCachedKeySucceeds) {
      return false;
    }
    cachedKey = value;
    return true;
  }

  @override
  Future<void> clearCachedMasterKey() async {
    final failure = clearCachedKeyError;
    if (failure != null) {
      throw failure;
    }
    cachedKey = null;
  }

  @override
  Future<void> invalidateCachedMasterKey() async {
    invalidateCalls++;
    cachedKey = null;
  }

  @override
  Future<bool> isBiometricsEnabled() async => biometrics;

  @override
  Future<bool> setBiometricsEnabled(bool value) async {
    final failure = setBiometricsError;
    if (failure != null) {
      throw failure;
    }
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

class _SlowVaultCrypto extends VaultCrypto {
  _SlowVaultCrypto()
    : super(memoryKib: 16 * 1024, iterations: 2, parallelism: 1);

  Completer<void> gate = Completer<void>();

  @override
  Future<Uint8List> unlockWithPassword(
    VaultMetadata metadata,
    String password,
  ) async {
    await gate.future;
    return super.unlockWithPassword(metadata, password);
  }
}

ProviderContainer _container(
  _FakeVaultStorage storage, {
  BiometricAuth? biometrics,
}) {
  return ProviderContainer(
    overrides: [
      vaultStorageProvider.overrideWithValue(storage),
      vaultCryptoProvider.overrideWithValue(
        VaultCrypto(memoryKib: 16 * 1024, iterations: 2, parallelism: 1),
      ),
      biometricAuthProvider.overrideWithValue(
        biometrics ?? _FakeBiometricAuth(),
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

  test('rejects new vault passwords shorter than 12 characters', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    await expectLater(
      controller.createVault(password: 'senha-12345'),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          contains('12'),
        ),
      ),
    );
  });

  test('guards concurrent vault creation and password changes', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final first = controller.createVault(password: 'senha-concorrente-1');
    final second = controller.createVault(password: 'senha-concorrente-2');
    await expectLater(second, throwsA(isA<VaultUnlockException>()));
    final creation = await first;
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    final slowContainer = ProviderContainer(
      overrides: [
        vaultStorageProvider.overrideWithValue(storage),
        vaultCryptoProvider.overrideWithValue(_SlowVaultCrypto()),
        biometricAuthProvider.overrideWithValue(_FakeBiometricAuth()),
      ],
    );
    addTearDown(slowContainer.dispose);
    await _waitFor(
      slowContainer,
      (state) => state.status == VaultStatus.locked,
    );
    final slowController = slowContainer.read(vaultControllerProvider.notifier);
    final slowCrypto =
        slowContainer.read(vaultCryptoProvider) as _SlowVaultCrypto;
    slowCrypto.gate.complete();
    await slowController.unlockWithPassword('senha-concorrente-1');
    slowCrypto.gate = Completer<void>();
    final change = slowController.changePassword(
      currentPassword: 'senha-concorrente-1',
      newPassword: 'senha-nova-123',
    );
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await expectLater(
      slowController.changePassword(
        currentPassword: 'senha-concorrente-1',
        newPassword: 'senha-nova-456',
      ),
      throwsA(isA<VaultUnlockException>()),
    );
    slowCrypto.gate.complete();
    await change;
  });

  test('lock zeroizes the master key bytes', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-1');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    final key = creation.masterKey;
    expect(key.any((byte) => byte != 0), isTrue);

    controller.lock();
    expect(key.every((byte) => byte == 0), isTrue);
  });

  test('session hands out a copy isolated from lock zeroization', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-1');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );

    final captured = container.read(vaultControllerProvider).session!;
    final capturedBytes = Uint8List.fromList(captured.masterKey);

    controller.lock();

    // The controller-owned list was zeroized; the copy an in-flight
    // operation captured through the session must survive untouched.
    expect(creation.masterKey.every((byte) => byte == 0), isTrue);
    expect(captured.masterKey, orderedEquals(capturedBytes));
    expect(captured.masterKey.any((byte) => byte != 0), isTrue);
  });

  test('throttles password unlock after repeated failures', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-1');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    controller.lock();

    var now = DateTime.utc(2026, 1, 1, 12);
    controller.unlockThrottle = UnlockThrottle(clock: () => now);

    for (var i = 0; i < UnlockThrottle.freeAttempts; i++) {
      await expectLater(
        controller.unlockWithPassword('senha-errada'),
        throwsA(isA<VaultUnlockException>()),
      );
    }
    // Even the correct password is refused during the cool-down.
    await expectLater(
      controller.unlockWithPassword('senha-segura-1'),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('Muitas tentativas'), contains('Too many')),
        ),
      ),
    );
    expect(container.read(vaultControllerProvider).isUnlocked, isFalse);

    now = now.add(const Duration(seconds: 11));
    await controller.unlockWithPassword('senha-segura-1');
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test('serializes concurrent unlock attempts', () async {
    final storage = _FakeVaultStorage();
    final slow = _SlowVaultCrypto();
    final container = ProviderContainer(
      overrides: [
        vaultStorageProvider.overrideWithValue(storage),
        vaultCryptoProvider.overrideWithValue(slow),
        biometricAuthProvider.overrideWithValue(_FakeBiometricAuth()),
      ],
    );
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-1');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    controller.lock();

    final first = controller.unlockWithPassword('senha-segura-1');
    await expectLater(
      controller.unlockWithPassword('senha-segura-1'),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('em andamento'), contains('in progress')),
        ),
      ),
    );
    slow.gate.complete();
    await first;
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test('rejects common and overlong new vault passwords', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    await expectLater(
      controller.createVault(password: 'password1234'),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('comum'), contains('common')),
        ),
      ),
    );
    await expectLater(
      controller.createVault(password: 'a' * 257),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          contains('256'),
        ),
      ),
    );
  });

  test('lock suspends and unlock resumes the database lifecycle', () async {
    final lifecycle = DatabaseLifecycle.instance;
    lifecycle.resetForTest();
    addTearDown(lifecycle.resetForTest);

    var closes = 0;
    var reopens = 0;
    lifecycle.register(
      close: () async => closes++,
      reopen: () async => reopens++,
    );

    Future<void> until(bool Function() condition) async {
      for (var attempt = 0; attempt < 200; attempt++) {
        if (condition()) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      fail('Tempo esgotado esperando o lifecycle do banco.');
    }

    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);
    // Initial load with no vault suspends the bootstrap-opened database.
    await until(() => closes == 1);

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-segura-3');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    expect(reopens, 1);
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);

    controller.lock();
    await until(() => closes == 2);

    await controller.unlockWithPassword('senha-segura-3');
    expect(reopens, 2);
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
    'pending recovery key does not replace metadata until committed',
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
      final originalMetadata = storage.metadata;

      final pending = await controller.prepareRecoveryKeyRegeneration(
        currentPassword: 'senha-recovery',
      );
      expect(pending.recoveryKey, isNot(creation.recoveryKey));
      expect(storage.metadata, same(originalMetadata));

      controller.lock();
      await controller.unlockWithRecoveryKey(creation.recoveryKey);
      expect(container.read(vaultControllerProvider).isUnlocked, isTrue);

      await controller.commitRecoveryKeyRegeneration(pending);
      expect(storage.metadata?.vaultId, creation.metadata.vaultId);
      expect(storage.metadata, isNot(same(originalMetadata)));

      controller.lock();
      await expectLater(
        controller.unlockWithRecoveryKey(creation.recoveryKey),
        throwsA(isA<VaultUnlockException>()),
      );
      await controller.unlockWithRecoveryKey(pending.recoveryKey);
      expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
    },
  );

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

  test('enables quick unlock and unlocks with biometrics', () async {
    final storage = _FakeVaultStorage();
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);
    expect(container.read(vaultControllerProvider).biometricsAvailable, isTrue);
    expect(
      container.read(vaultControllerProvider).biometricType,
      BiometricType.fingerprint,
    );

    final controller = container.read(vaultControllerProvider.notifier);
    final creation = await controller.createVault(password: 'senha-biometria');
    await controller.adoptVault(
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
    await controller.setBiometricsEnabled(true);

    expect(storage.biometrics, isTrue);
    expect(storage.cachedKey, creation.masterKey);
    expect(storage.writeCalls, 1);
    final unlocked = container.read(vaultControllerProvider);
    expect(unlocked.biometricsEnabled, isTrue);
    expect(unlocked.canQuickUnlock, isTrue);
    expect(unlocked.biometricType, BiometricType.fingerprint);

    controller.lock();
    expect(container.read(vaultControllerProvider).canQuickUnlock, isTrue);
    expect(storage.readCalls, 0);
    await controller.unlockWithBiometrics();
    final afterUnlock = container.read(vaultControllerProvider);
    expect(afterUnlock.isUnlocked, isTrue);
    expect(afterUnlock.biometricType, BiometricType.fingerprint);
    expect(storage.readCalls, 1);
    expect(storage.writeCalls, 1);
  });

  test('does not read the protected key at startup', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-startup');
    storage
      ..metadata = creation.metadata
      ..cachedKey = creation.masterKey
      ..biometrics = true;
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.face];

    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    final state = container.read(vaultControllerProvider);
    expect(state.biometricsEnabled, isTrue);
    expect(state.hasCachedKey, isTrue);
    expect(state.canQuickUnlock, isTrue);
    expect(storage.readCalls, 0);
    expect(storage.clearLegacyCalls, 1);

    await container
        .read(vaultControllerProvider.notifier)
        .unlockWithBiometrics();
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
    expect(storage.readCalls, 1);
  });

  test('recovers a legacy cached key on the next password unlock', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-legado');
    storage
      ..metadata = creation.metadata
      ..cachedKey = null
      ..biometrics = true;
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];

    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);
    expect(container.read(vaultControllerProvider).biometricsEnabled, isTrue);
    expect(container.read(vaultControllerProvider).hasCachedKey, isFalse);

    final controller = container.read(vaultControllerProvider.notifier);
    await controller.unlockWithPassword('senha-legado');
    final unlocked = container.read(vaultControllerProvider);
    expect(unlocked.hasCachedKey, isTrue);
    expect(storage.cachedKey, creation.masterKey);
    expect(storage.writeCalls, 1);

    controller.lock();
    await controller.unlockWithPassword('senha-legado');
    expect(storage.writeCalls, 1, reason: 'existing protected key is reused');
  });

  test('handles invalidated and missing protected keys', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-invalida');
    storage
      ..metadata = creation.metadata
      ..cachedKey = creation.masterKey
      ..biometrics = true;
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    final controller = container.read(vaultControllerProvider.notifier);
    storage.readError = PlatformException(
      code: 'Exception encountered',
      message: 'BIOMETRIC_UNAVAILABLE: No biometric hardware detected',
    );
    await expectLater(
      controller.unlockWithBiometrics(),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          contains('Biometrics are unavailable'),
        ),
      ),
    );
    expect(storage.invalidateCalls, 1);
    final afterError = container.read(vaultControllerProvider);
    expect(afterError.isUnlocked, isFalse);
    expect(afterError.hasCachedKey, isFalse);
    expect(afterError.biometricsEnabled, isTrue);

    storage.readError = null;
    await expectLater(
      controller.unlockWithBiometrics(),
      throwsA(
        isA<VaultUnlockException>().having(
          (error) => error.message,
          'message',
          contains('Quick unlock unavailable'),
        ),
      ),
    );
    final afterMissing = container.read(vaultControllerProvider);
    expect(afterMissing.isUnlocked, isFalse);
    expect(afterMissing.hasCachedKey, isFalse);
    expect(afterMissing.biometricsEnabled, isFalse);
    expect(storage.biometrics, isFalse);
  });

  test('canceling the biometric prompt keeps quick unlock available', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-cancelar');
    storage
      ..metadata = creation.metadata
      ..cachedKey = creation.masterKey
      ..biometrics = true;
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    final controller = container.read(vaultControllerProvider.notifier);
    storage.readError = PlatformException(
      code: 'Exception encountered',
      message: 'Biometric authentication error [10]: User canceled',
    );
    expect(await controller.unlockWithBiometrics(), isFalse);
    expect(storage.invalidateCalls, 0);
    var state = container.read(vaultControllerProvider);
    expect(state.isUnlocked, isFalse);
    expect(state.hasCachedKey, isTrue);
    expect(state.biometricsEnabled, isTrue);
    expect(state.canQuickUnlock, isTrue);

    storage.readError = PlatformException(
      code: 'Unexpected security result code',
      message: 'User canceled',
      details: -128,
    );
    expect(await controller.unlockWithBiometrics(), isFalse);
    state = container.read(vaultControllerProvider);
    expect(state.canQuickUnlock, isTrue);

    storage.readError = null;
    expect(await controller.unlockWithBiometrics(), isTrue);
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test(
    'transient biometric prompt errors keep quick unlock available',
    () async {
      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-timeout');
      storage
        ..metadata = creation.metadata
        ..cachedKey = creation.masterKey
        ..biometrics = true;
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier);
      for (final code in const [1, 3, 7, 9]) {
        storage.readError = PlatformException(
          code: 'Exception encountered',
          message: 'Biometric authentication error [$code]: transient',
        );
        await expectLater(
          controller.unlockWithBiometrics(),
          throwsA(isA<VaultUnlockException>()),
        );
        final state = container.read(vaultControllerProvider);
        expect(state.isUnlocked, isFalse);
        expect(state.hasCachedKey, isTrue);
        expect(state.canQuickUnlock, isTrue);
        expect(storage.invalidateCalls, 0);
      }

      storage.readError = null;
      expect(await controller.unlockWithBiometrics(), isTrue);
      expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
    },
  );

  test('ambiguous biometric errors never invalidate the cached key', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-ambigua');
    storage
      ..metadata = creation.metadata
      ..cachedKey = creation.masterKey
      ..biometrics = true;
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    final controller = container.read(vaultControllerProvider.notifier);
    final ambiguous = <Object>[
      PlatformException(
        code: 'Exception encountered',
        message: 'Biometric authentication error [14]: Not available',
      ),
      PlatformException(
        code: 'Exception encountered',
        message:
            'BIOMETRIC_UNAVAILABLE: Biometric hardware temporarily unavailable',
      ),
      PlatformException(
        code: 'Unexpected security result code',
        message: 'User interaction is not allowed',
        details: -25308,
      ),
      StateError('unexpected platform failure'),
    ];
    for (final error in ambiguous) {
      storage.readError = error;
      await expectLater(
        controller.unlockWithBiometrics(),
        throwsA(isA<VaultUnlockException>()),
      );
      final state = container.read(vaultControllerProvider);
      expect(state.isUnlocked, isFalse);
      expect(state.hasCachedKey, isTrue);
      expect(state.biometricsEnabled, isTrue);
      expect(state.canQuickUnlock, isTrue);
      expect(storage.invalidateCalls, 0);
    }

    storage.readError = null;
    expect(await controller.unlockWithBiometrics(), isTrue);
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test('password unlock succeeds while biometric prompt is pending', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-concorrente');
    storage
      ..metadata = creation.metadata
      ..cachedKey = creation.masterKey
      ..biometrics = true
      ..readGate = Completer<void>();
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    final controller = container.read(vaultControllerProvider.notifier);
    final biometricAttempt = controller.unlockWithBiometrics();
    await Future<void>.delayed(const Duration(milliseconds: 10));

    // Password must not be blocked by the pending OS biometric read.
    await controller.unlockWithPassword('senha-concorrente');
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);

    storage.readGate!.complete();
    expect(await biometricAttempt, isFalse);
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test('does not offer quick unlock when no biometrics are enrolled', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-sem-digital');
    storage.metadata = creation.metadata;
    final biometrics = _FakeBiometricAuth()..supported = true;

    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    final state = container.read(vaultControllerProvider);
    expect(state.biometricsAvailable, isFalse);
    expect(state.biometricType, isNull);
  });

  test(
    'surfaces protected-store failures when enabling quick unlock',
    () async {
      final storage = _FakeVaultStorage();
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.absent);

      final controller = container.read(vaultControllerProvider.notifier);
      final creation = await controller.createVault(password: 'senha-erro-bio');
      await controller.adoptVault(
        metadata: creation.metadata,
        masterKey: creation.masterKey,
      );
      storage.writeCachedKeySucceeds = false;

      await expectLater(
        controller.setBiometricsEnabled(true),
        throwsA(
          isA<VaultUnlockException>().having(
            (error) => error.message,
            'message',
            contains('Could not enable quick unlock'),
          ),
        ),
      );
      expect(storage.biometrics, isFalse);
      expect(storage.cachedKey, isNull);
      expect(
        container.read(vaultControllerProvider).biometricsEnabled,
        isFalse,
      );
    },
  );

  test('does not offer quick unlock when caching the key fails', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-cache-falha');
    storage
      ..metadata = creation.metadata
      ..biometrics = true;
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];

    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.locked);

    storage.writeCachedKeySucceeds = false;
    final controller = container.read(vaultControllerProvider.notifier);
    await controller.unlockWithPassword('senha-cache-falha');

    final state = container.read(vaultControllerProvider);
    expect(state.isUnlocked, isTrue);
    expect(state.biometricsEnabled, isFalse);
    expect(state.hasCachedKey, isFalse);
    expect(state.canQuickUnlock, isFalse);
    expect(storage.cachedKey, isNull);
  });

  test('adopting another vault clears the biometric cache', () async {
    final storage = _FakeVaultStorage();
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final first = await controller.createVault(password: 'senha-cofre-1');
    await controller.adoptVault(
      metadata: first.metadata,
      masterKey: first.masterKey,
    );
    await controller.setBiometricsEnabled(true);
    expect(storage.cachedKey, first.masterKey);
    expect(storage.biometrics, isTrue);

    final second = await controller.createVault(password: 'senha-cofre-2');
    await controller.adoptVault(
      metadata: second.metadata,
      masterKey: second.masterKey,
    );

    expect(storage.metadata?.vaultId, second.metadata.vaultId);
    expect(storage.cachedKey, isNull);
    expect(storage.biometrics, isFalse);
    final state = container.read(vaultControllerProvider);
    expect(state.isUnlocked, isTrue);
    expect(state.biometricsEnabled, isFalse);
    expect(state.hasCachedKey, isFalse);
    expect(state.canQuickUnlock, isFalse);

    final restarted = _container(storage, biometrics: biometrics);
    addTearDown(restarted.dispose);
    await _waitFor(restarted, (state) => state.status == VaultStatus.locked);
    final afterRestart = restarted.read(vaultControllerProvider);
    expect(afterRestart.biometricsEnabled, isFalse);
    expect(afterRestart.hasCachedKey, isFalse);
    expect(afterRestart.canQuickUnlock, isFalse);
  });

  test('serializes rapid biometric enable/disable toggles', () async {
    final storage = _FakeVaultStorage();
    final biometrics = _FakeBiometricAuth()
      ..supported = true
      ..types = const [BiometricType.fingerprint];
    final container = _container(storage, biometrics: biometrics);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final first = await controller.createVault(password: 'senha-cofre-1');
    await controller.adoptVault(
      metadata: first.metadata,
      masterKey: first.masterKey,
    );
    storage.writeCachedGate = Completer<void>();
    final enabling = controller.setBiometricsEnabled(true);
    final disabling = controller.setBiometricsEnabled(false);
    storage.writeCachedGate!.complete();
    await Future.wait([enabling, disabling]);

    expect(storage.cachedKey, isNull);
    expect(storage.biometrics, isFalse);
    final state = container.read(vaultControllerProvider);
    expect(state.biometricsEnabled, isFalse);
    expect(state.hasCachedKey, isFalse);
    expect(state.canQuickUnlock, isFalse);
  });

  test('adoption commits even when old cache cleanup fails', () async {
    final storage = _FakeVaultStorage();
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.absent);

    final controller = container.read(vaultControllerProvider.notifier);
    final first = await controller.createVault(password: 'senha-cofre-1');
    await controller.adoptVault(
      metadata: first.metadata,
      masterKey: first.masterKey,
    );
    final second = await controller.createVault(password: 'senha-cofre-2');
    storage
      ..clearCachedKeyError = StateError('keystore indisponível')
      ..setBiometricsError = StateError('biometria indisponível');

    await controller.adoptVault(
      metadata: second.metadata,
      masterKey: second.masterKey,
    );

    final state = container.read(vaultControllerProvider);
    expect(state.isUnlocked, isTrue);
    expect(state.metadata?.vaultId, second.metadata.vaultId);
    expect(state.biometricsEnabled, isFalse);
    expect(state.hasCachedKey, isFalse);
    expect(storage.metadata?.vaultId, second.metadata.vaultId);
  });

  test('loads an existing vault and disables the biometric cache', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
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

  test(
    'failed DB reopen rolls back adopted vault metadata and cache',
    () async {
      final lifecycle = DatabaseLifecycle.instance;
      lifecycle.resetForTest();
      addTearDown(lifecycle.resetForTest);
      var failReopen = true;
      lifecycle.register(
        close: () async {},
        reopen: () async {
          if (failReopen) {
            throw StateError('reopen falhou');
          }
        },
      );
      await lifecycle.suspend();

      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final vaultA = await crypto.createVault(password: 'senha-cofre-a');
      final vaultB = await crypto.createVault(password: 'senha-cofre-b');
      storage
        ..metadata = vaultA.metadata
        ..cachedKey = vaultA.masterKey
        ..biometrics = true;
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier);
      await expectLater(
        controller.adoptVault(
          metadata: vaultB.metadata,
          masterKey: vaultB.masterKey,
        ),
        throwsA(isA<VaultUnlockException>()),
      );

      // Previous vault metadata, cached key and biometric state are intact.
      expect(storage.metadata?.vaultId, vaultA.metadata.vaultId);
      expect(storage.cachedKey, vaultA.masterKey);
      expect(storage.biometrics, isTrue);
      final afterFailure = container.read(vaultControllerProvider);
      expect(afterFailure.status, VaultStatus.locked);
      expect(afterFailure.metadata?.vaultId, vaultA.metadata.vaultId);
      expect(afterFailure.hasCachedKey, isTrue);

      failReopen = false;
      await controller.adoptVault(
        metadata: vaultB.metadata,
        masterKey: vaultB.masterKey,
      );
      expect(storage.metadata?.vaultId, vaultB.metadata.vaultId);
      expect(storage.cachedKey, isNull);
      expect(storage.biometrics, isFalse);
      expect(
        container.read(vaultControllerProvider).metadata?.vaultId,
        vaultB.metadata.vaultId,
      );
    },
  );

  test('distinguishes a metadata read error from an absent vault', () async {
    final storage = _FakeVaultStorage()
      ..metadataReadError = StateError('keychain denied');
    final container = _container(storage);
    addTearDown(container.dispose);
    await _waitFor(container, (state) => state.status == VaultStatus.error);
    final failed = container.read(vaultControllerProvider);
    expect(failed.metadata, isNull);
    expect(failed.errorMessage, contains('keychain denied'));

    storage.metadataReadError = null;
    await container.read(vaultControllerProvider.notifier).reload();
    await _waitFor(container, (state) => state.status == VaultStatus.absent);
  });

  test(
    'times out a stuck biometric read without discarding the cached key',
    () async {
      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(
        password: 'senha-timeout-storage',
      );
      storage
        ..metadata = creation.metadata
        ..cachedKey = creation.masterKey
        ..biometrics = true
        ..readGate = Completer<void>();
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier)
        ..biometricUnlockTimeout = const Duration(milliseconds: 20);
      await expectLater(
        controller.unlockWithBiometrics(),
        throwsA(
          isA<VaultBiometricTimeoutException>().having(
            (error) => error.message,
            'message',
            isNotEmpty,
          ),
        ),
      );
      var state = container.read(vaultControllerProvider);
      expect(state.isUnlocked, isFalse);
      expect(state.hasCachedKey, isTrue);
      expect(state.biometricsEnabled, isTrue);
      expect(state.canQuickUnlock, isTrue);
      expect(storage.invalidateCalls, 0);

      // A late native result after the timeout is ignored.
      storage.readGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      state = container.read(vaultControllerProvider);
      expect(state.isUnlocked, isFalse);

      // The next explicit attempt can reuse the protected key.
      storage.readGate = null;
      expect(await controller.unlockWithBiometrics(), isTrue);
      expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
    },
  );

  test(
    'password unlock does not hang when caching the biometric key times out',
    () async {
      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(
        password: 'senha-timeout-cache',
      );
      storage
        ..metadata = creation.metadata
        ..biometrics = true
        ..writeCachedGate = Completer<void>();
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier)
        ..biometricUnlockTimeout = const Duration(milliseconds: 20);
      await controller.unlockWithPassword('senha-timeout-cache');

      final state = container.read(vaultControllerProvider);
      expect(state.isUnlocked, isTrue);
      expect(state.biometricsEnabled, isTrue);
      expect(state.hasCachedKey, isFalse);
      expect(storage.cancelPromptCalls, 1);
    },
  );

  test('password unlock fails cleanly on database reopen timeout and stays retryable', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-timeout-reopen');
    storage.metadata = creation.metadata;
    final container = _container(storage);
    var hangReopen = true;
    DatabaseLifecycle.instance
      ..resetForTest()
      ..operationTimeout = const Duration(milliseconds: 30)
      ..register(
        close: () async {},
        reopen: () async {
          if (hangReopen) {
            await Completer<void>().future;
          }
        },
      );
    addTearDown(() {
      DatabaseLifecycle.instance.resetForTest();
      container.dispose();
    });
    await _waitFor(container, (state) => state.status == VaultStatus.locked);
    await DatabaseLifecycle.instance.suspend();

    final controller = container.read(vaultControllerProvider.notifier)
      ..databaseOperationTimeout = const Duration(milliseconds: 20);
    await expectLater(
      controller.unlockWithPassword('senha-timeout-reopen'),
      throwsA(isA<VaultUnlockException>()),
    );
    expect(container.read(vaultControllerProvider).isUnlocked, isFalse);

    // Once reopen recovers, a second password attempt succeeds instead of
    // remaining stuck in _unlockInFlight.
    hangReopen = false;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await controller.unlockWithPassword('senha-timeout-reopen');
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test(
    'cancelPendingBiometricAttempt cancels prompt and invalidates token',
    () async {
      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-cancel-bio');
      storage
        ..metadata = creation.metadata
        ..cachedKey = creation.masterKey
        ..biometrics = true
        ..readGate = Completer<void>();
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier);
      final pending = controller.unlockWithBiometrics();
      await Future<void>.delayed(Duration.zero);

      controller.cancelPendingBiometricAttempt();
      expect(storage.cancelPromptCalls, 1);

      storage.readGate!.complete();
      expect(await pending, isFalse);
      expect(container.read(vaultControllerProvider).isUnlocked, isFalse);
    },
  );

  test(
    'password unlock does not hang when caching the biometric key times out',
    () async {
      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(
        password: 'senha-timeout-cache',
      );
      storage
        ..metadata = creation.metadata
        ..biometrics = true
        ..writeCachedGate = Completer<void>();
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier)
        ..biometricUnlockTimeout = const Duration(milliseconds: 20);
      await controller.unlockWithPassword('senha-timeout-cache');

      final state = container.read(vaultControllerProvider);
      expect(state.isUnlocked, isTrue);
      expect(state.biometricsEnabled, isTrue);
      expect(state.hasCachedKey, isFalse);
      expect(storage.cancelPromptCalls, 1);
    },
  );

  test('password unlock fails cleanly on database reopen timeout and stays retryable', () async {
    final storage = _FakeVaultStorage();
    final crypto = VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    );
    final creation = await crypto.createVault(password: 'senha-timeout-reopen');
    storage.metadata = creation.metadata;
    final container = _container(storage);
    var hangReopen = true;
    DatabaseLifecycle.instance
      ..resetForTest()
      ..operationTimeout = const Duration(milliseconds: 30)
      ..register(
        close: () async {},
        reopen: () async {
          if (hangReopen) {
            await Completer<void>().future;
          }
        },
      );
    addTearDown(() {
      DatabaseLifecycle.instance.resetForTest();
      container.dispose();
    });
    await _waitFor(container, (state) => state.status == VaultStatus.locked);
    await DatabaseLifecycle.instance.suspend();

    final controller = container.read(vaultControllerProvider.notifier)
      ..databaseOperationTimeout = const Duration(milliseconds: 20);
    await expectLater(
      controller.unlockWithPassword('senha-timeout-reopen'),
      throwsA(isA<VaultUnlockException>()),
    );
    expect(container.read(vaultControllerProvider).isUnlocked, isFalse);

    // Once reopen recovers, a second password attempt succeeds instead of
    // remaining stuck in _unlockInFlight.
    hangReopen = false;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    await controller.unlockWithPassword('senha-timeout-reopen');
    expect(container.read(vaultControllerProvider).isUnlocked, isTrue);
  });

  test(
    'cancelPendingBiometricAttempt cancels prompt and invalidates token',
    () async {
      final storage = _FakeVaultStorage();
      final crypto = VaultCrypto(
        memoryKib: 16 * 1024,
        iterations: 2,
        parallelism: 1,
      );
      final creation = await crypto.createVault(password: 'senha-cancel-bio');
      storage
        ..metadata = creation.metadata
        ..cachedKey = creation.masterKey
        ..biometrics = true
        ..readGate = Completer<void>();
      final biometrics = _FakeBiometricAuth()
        ..supported = true
        ..types = const [BiometricType.fingerprint];
      final container = _container(storage, biometrics: biometrics);
      addTearDown(container.dispose);
      await _waitFor(container, (state) => state.status == VaultStatus.locked);

      final controller = container.read(vaultControllerProvider.notifier);
      final pending = controller.unlockWithBiometrics();
      await Future<void>.delayed(Duration.zero);

      controller.cancelPendingBiometricAttempt();
      expect(storage.cancelPromptCalls, 1);

      storage.readGate!.complete();
      expect(await pending, isFalse);
      expect(container.read(vaultControllerProvider).isUnlocked, isFalse);
    },
  );
}
