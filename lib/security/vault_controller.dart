import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../core/platform_support.dart';
import '../l10n/app_strings.dart';
import '../data/database_key_gate.dart';
import 'biometric_auth.dart';
import 'vault_crypto.dart';
import 'vault_models.dart';
import 'vault_storage.dart';

enum VaultStatus { loading, absent, locked, unlocked }

class VaultSession {
  const VaultSession({required this.metadata, required this.masterKey});

  final VaultMetadata metadata;
  final Uint8List masterKey;
}

class VaultState {
  const VaultState({
    required this.status,
    this.metadata,
    this.masterKey,
    this.biometricsAvailable = false,
    this.biometricsEnabled = false,
    this.hasCachedKey = false,
    this.biometricType,
  });

  final VaultStatus status;
  final VaultMetadata? metadata;
  final Uint8List? masterKey;
  final bool biometricsAvailable;
  final bool biometricsEnabled;
  final bool hasCachedKey;
  final BiometricType? biometricType;

  bool get isUnlocked => status == VaultStatus.unlocked;

  bool get canQuickUnlock =>
      biometricsAvailable &&
      biometricsEnabled &&
      hasCachedKey &&
      metadata != null;

  VaultSession? get session {
    final metadata = this.metadata;
    final masterKey = this.masterKey;
    if (metadata == null || masterKey == null) {
      return null;
    }
    return VaultSession(metadata: metadata, masterKey: masterKey);
  }
}

VaultUnlockException _unlockError(String message) =>
    VaultUnlockException(AppStrings.tr(message));

class VaultController extends Notifier<VaultState> {
  BiometricAuth get _biometrics => ref.read(biometricAuthProvider);
  VaultStorage get _storage => ref.read(vaultStorageProvider);
  VaultCrypto get _crypto => ref.read(vaultCryptoProvider);

  Future<bool> _authenticate(String reason) async {
    try {
      return await _biometrics.authenticate(reason);
    } on LocalAuthException catch (error) {
      throw _unlockError(_biometricErrorMessage(error));
    } on PlatformException {
      throw _unlockError('Não foi possível confirmar sua identidade.');
    }
  }

  String _biometricErrorMessage(LocalAuthException error) {
    return switch (error.code) {
      LocalAuthExceptionCode.noBiometricsEnrolled => 'Nenhuma biometria cadastrada neste aparelho. Cadastre uma digital nas configurações do sistema.',
      LocalAuthExceptionCode.noBiometricHardware ||
      LocalAuthExceptionCode.noCredentialsSet =>
        'Biometria indisponível neste aparelho.',
      LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable =>
        'Leitor biométrico indisponível no momento. Tente novamente.',
      LocalAuthExceptionCode.temporaryLockout =>
        'Muitas tentativas biométricas. Tente novamente em instantes.',
      LocalAuthExceptionCode.biometricLockout => 'Biometria bloqueada. Desbloqueie o aparelho com a senha e tente novamente.',
      _ => 'Não foi possível confirmar sua identidade.',
    };
  }

  @override
  VaultState build() {
    Future<void>.microtask(_load);
    return const VaultState(status: VaultStatus.loading);
  }

  Future<void> _load() async {
    try {
      final metadata = await _storage.readMetadata();
      final enabled = await _storage.isBiometricsEnabled();
      final cached = await _storage.readCachedMasterKey();

      var available = false;
      BiometricType? biometricType;
      if (supportsLocalBiometrics) {
        try {
          final supported = await _biometrics.isSupported();
          final types = supported
              ? await _biometrics.getAvailableBiometrics()
              : const <BiometricType>[];
          available = supported && types.isNotEmpty;
          if (available) {
            biometricType = types.contains(BiometricType.face)
                ? BiometricType.face
                : types.contains(BiometricType.fingerprint)
                ? BiometricType.fingerprint
                : types.contains(BiometricType.iris)
                ? BiometricType.iris
                : types.first;
          }
        } catch (_) {
          available = false;
          biometricType = null;
        }
      }

      if (metadata == null) {
        state = VaultState(
          status: VaultStatus.absent,
          biometricsAvailable: available,
          biometricType: biometricType,
        );
        return;
      }

      state = VaultState(
        status: VaultStatus.locked,
        metadata: metadata,
        biometricsAvailable: available,
        biometricsEnabled: enabled,
        hasCachedKey: cached != null,
        biometricType: biometricType,
      );
    } catch (error) {
      state = const VaultState(status: VaultStatus.absent);
    }
  }

  /// Creates the vault in memory, but only adopts it after the user confirms
  /// that they saved the recovery key.
  Future<VaultCreation> createVault({required String password}) async {
    if (password.trim().length < 8) {
      throw _unlockError('Use uma senha com pelo menos 8 caracteres.');
    }
    return _crypto.createVault(password: password);
  }

  Future<void> unlockWithPassword(String password) async {
    final metadata = state.metadata ?? await _storage.readMetadata();
    if (metadata == null) {
      throw _unlockError('Nenhum cofre encontrado neste aparelho.');
    }
    final masterKey = await _crypto.unlockWithPassword(metadata, password);
    await _afterUnlock(metadata, masterKey);
  }

  Future<void> unlockWithRecoveryKey(String recoveryKey) async {
    final metadata = state.metadata ?? await _storage.readMetadata();
    if (metadata == null) {
      throw _unlockError('Nenhum cofre encontrado neste aparelho.');
    }
    final masterKey = await _crypto.unlockWithRecoveryKey(
      metadata,
      recoveryKey,
    );
    await _afterUnlock(metadata, masterKey);
  }

  Future<void> _afterUnlock(VaultMetadata metadata, Uint8List masterKey) async {
    var hasCachedKey = false;
    if (state.biometricsEnabled) {
      hasCachedKey = await _storage.writeCachedMasterKey(masterKey);
    }
    await DatabaseKeyGate.instance.unlock(masterKey);
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: metadata,
      masterKey: masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: hasCachedKey,
      biometricType: state.biometricType,
    );
  }

  Future<void> unlockWithBiometrics() async {
    final metadata = state.metadata;
    if (metadata == null) {
      throw _unlockError('Nenhum cofre encontrado.');
    }
    final cached = await _storage.readCachedMasterKey();
    if (cached == null) {
      throw _unlockError('Desbloqueio rápido indisponível. Entre com a senha.');
    }
    final authenticated = await _authenticate('Desbloquear o ForeverNote');
    if (!authenticated) {
      throw _unlockError('Não foi possível confirmar sua identidade.');
    }
    await DatabaseKeyGate.instance.unlock(cached);
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: metadata,
      masterKey: cached,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: true,
      biometricType: state.biometricType,
    );
  }

  Future<void> setBiometricsEnabled(bool enabled) async {
    if (enabled) {
      final session = state.session;
      if (session == null) {
        throw _unlockError('Desbloqueie o cofre primeiro.');
      }
      final authenticated = await _authenticate('Ativar o desbloqueio rápido');
      if (!authenticated) {
        throw _unlockError('Não foi possível ativar o desbloqueio rápido.');
      }
      final cached = await _storage.writeCachedMasterKey(session.masterKey);
      final saved = await _storage.setBiometricsEnabled(true);
      if (!cached || !saved) {
        await _storage.clearCachedMasterKey();
        await _storage.setBiometricsEnabled(false);
        throw _unlockError(
          'O armazenamento seguro deste aparelho não está disponível. '
          'Assine o app ou use a senha.',
        );
      }
      state = VaultState(
        status: VaultStatus.unlocked,
        metadata: state.metadata,
        masterKey: state.masterKey,
        biometricsAvailable: true,
        biometricsEnabled: true,
        hasCachedKey: true,
        biometricType: state.biometricType,
      );
      return;
    }

    await _storage.clearCachedMasterKey();
    await _storage.setBiometricsEnabled(false);
    state = VaultState(
      status: state.status,
      metadata: state.metadata,
      masterKey: state.masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: false,
      hasCachedKey: false,
      biometricType: state.biometricType,
    );
  }

  void lock() {
    if (state.metadata == null) {
      return;
    }
    state = VaultState(
      status: VaultStatus.locked,
      metadata: state.metadata,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: state.hasCachedKey,
      biometricType: state.biometricType,
    );
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final session = state.session;
    if (session == null) {
      throw _unlockError('Desbloqueie o cofre primeiro.');
    }
    if (newPassword.trim().length < 8) {
      throw _unlockError('Use uma senha com pelo menos 8 caracteres.');
    }
    await _crypto.unlockWithPassword(session.metadata, currentPassword);
    final updated = await _crypto.rewrapPassword(
      metadata: session.metadata,
      masterKey: session.masterKey,
      newPassword: newPassword,
    );
    await _storage.writeMetadata(updated);
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: updated,
      masterKey: session.masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: state.hasCachedKey,
      biometricType: state.biometricType,
    );
  }

  Future<String> regenerateRecoveryKey({
    required String currentPassword,
  }) async {
    final session = state.session;
    if (session == null) {
      throw _unlockError('Desbloqueie o cofre primeiro.');
    }
    await _crypto.unlockWithPassword(session.metadata, currentPassword);
    final (updated, recovery) = await _crypto.rewrapRecovery(
      metadata: session.metadata,
      masterKey: session.masterKey,
    );
    await _storage.writeMetadata(updated);
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: updated,
      masterKey: session.masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: state.hasCachedKey,
      biometricType: state.biometricType,
    );
    return recovery;
  }

  /// Removes the vault metadata and cached keys from this device.
  Future<void> deleteVault() async {
    await _storage.clearMetadata();
    await _storage.clearCachedMasterKey();
    await _storage.setBiometricsEnabled(false);
    state = const VaultState(status: VaultStatus.absent);
  }

  Future<void> adoptVault({
    required VaultMetadata metadata,
    required Uint8List masterKey,
  }) async {
    await _storage.writeMetadata(metadata);
    // A restored vault can have a different master key. Never keep a cached
    // key or biometric flag from the previous vault on this device.
    await _storage.clearCachedMasterKey();
    await _storage.setBiometricsEnabled(false);
    await DatabaseKeyGate.instance.unlock(masterKey);
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: metadata,
      masterKey: masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: false,
      hasCachedKey: false,
      biometricType: state.biometricType,
    );
  }
}

final vaultStorageProvider = Provider<VaultStorage>((ref) {
  return VaultStorage();
});

final vaultCryptoProvider = Provider<VaultCrypto>((ref) {
  return VaultCrypto();
});

final vaultControllerProvider = NotifierProvider<VaultController, VaultState>(
  VaultController.new,
);
