import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../core/non_fatal_errors.dart';
import '../core/platform_support.dart';
import '../l10n/app_strings.dart';
import '../data/database_key_gate.dart';
import '../data/database_lifecycle.dart';
import 'biometric_auth.dart';
import 'vault_crypto.dart';
import 'vault_models.dart';
import 'vault_storage.dart';

enum VaultStatus { loading, absent, error, locked, unlocked }

class VaultSession {
  const VaultSession({required this.metadata, required this.masterKey});

  final VaultMetadata metadata;
  final Uint8List masterKey;
}

/// A recovery key and matching metadata generated in memory, not yet written.
class PendingRecoveryKey {
  const PendingRecoveryKey({required this.metadata, required this.recoveryKey});

  final VaultMetadata metadata;
  final String recoveryKey;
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
    this.errorMessage,
  });

  final VaultStatus status;
  final VaultMetadata? metadata;
  final Uint8List? masterKey;
  final bool biometricsAvailable;
  final bool biometricsEnabled;
  final bool hasCachedKey;
  final BiometricType? biometricType;
  final String? errorMessage;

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

  @override
  VaultState build() {
    Future<void>.microtask(_load);
    return const VaultState(status: VaultStatus.loading);
  }

  Future<void> _load() async {
    try {
      final metadata = await _storage.readMetadata();
      // Legacy versions stored the cached key without OS biometric binding.
      // Delete it; the next password unlock recreates the protected key.
      await _storage.clearLegacyCachedMasterKey();
      var enabled = await _storage.isBiometricsEnabled();
      if (!supportsBiometricQuickUnlock && enabled) {
        await _storage.clearCachedMasterKey();
        await _storage.setBiometricsEnabled(false);
        enabled = false;
      }
      final hasCachedKey = enabled && await _storage.hasCachedMasterKey();

      var available = false;
      BiometricType? biometricType;
      if (supportsBiometricQuickUnlock) {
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

      if (!ref.mounted) {
        return;
      }
      if (metadata == null) {
        state = VaultState(
          status: VaultStatus.absent,
          biometricsAvailable: available,
          biometricType: biometricType,
        );
        // No vault on this device: the bootstrap may already have opened
        // the (empty) local database; close it until a vault is created
        // or adopted, which resumes it via adoptVault.
        _suspendDatabase();
        return;
      }

      state = VaultState(
        status: VaultStatus.locked,
        metadata: metadata,
        biometricsAvailable: available,
        biometricsEnabled: enabled,
        hasCachedKey: hasCachedKey,
        biometricType: biometricType,
      );
      // Startup unlocked nothing yet: close the bootstrap-opened database
      // until the first successful unlock resumes it.
      _suspendDatabase();
    } catch (error) {
      if (ref.mounted) {
        state = VaultState(
          status: VaultStatus.error,
          errorMessage: error is VaultStorageException
              ? error.message
              : AppStrings.tr(
                  'Não foi possível ler os dados do cofre: {error}',
                  args: {'error': error},
                ),
        );
      }
    }
  }

  /// Retries loading the vault metadata after a storage read failure.
  Future<void> reload() async {
    if (!ref.mounted) {
      return;
    }
    state = const VaultState(status: VaultStatus.loading);
    await _load();
  }

  /// Minimum length for new/changed vault passwords. Unlocking existing
  /// vaults still accepts any password (legacy 8-character vaults keep
  /// working; the user is nudged to change it in Settings).
  static const int minimumPasswordLength = 12;

  /// Creates the vault in memory, but only adopts it after the user confirms
  /// that they saved the recovery key.
  Future<VaultCreation> createVault({required String password}) async {
    if (password.trim().length < minimumPasswordLength) {
      throw _unlockError('Use uma senha com pelo menos 12 caracteres.');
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
    var biometricsEnabled = state.biometricsEnabled;
    var hasCachedKey = state.hasCachedKey;
    if (biometricsEnabled && state.biometricsAvailable && !hasCachedKey) {
      hasCachedKey = await _storage.writeCachedMasterKey(masterKey);
      if (!hasCachedKey) {
        await _storage.clearCachedMasterKey();
        await _storage.setBiometricsEnabled(false);
        biometricsEnabled = false;
      }
    } else if (biometricsEnabled && !hasCachedKey) {
      // The cached key cannot be recreated on this device (e.g. biometrics
      // were removed or the platform is unsupported).
      await _storage.setBiometricsEnabled(false);
      biometricsEnabled = false;
    }
    await DatabaseKeyGate.instance.unlock(masterKey);
    await _resumeDatabase();
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: metadata,
      masterKey: masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: biometricsEnabled,
      hasCachedKey: hasCachedKey,
      biometricType: state.biometricType,
    );
  }

  void _markCachedKeyUnavailable(
    VaultMetadata metadata, {
    bool disable = false,
  }) {
    state = VaultState(
      status: VaultStatus.locked,
      metadata: metadata,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: disable ? false : state.biometricsEnabled,
      hasCachedKey: false,
      biometricType: state.biometricType,
    );
  }

  Future<bool> unlockWithBiometrics() async {
    final metadata = state.metadata;
    if (metadata == null) {
      throw _unlockError('Nenhum cofre encontrado.');
    }
    if (!supportsBiometricQuickUnlock) {
      throw _unlockError('Desbloqueio rápido indisponível. Entre com a senha.');
    }
    Uint8List? cached;
    try {
      // The OS prompts for biometrics while decrypting the protected key.
      cached = await _storage.readCachedMasterKey();
    } on PlatformException catch (error) {
      if (_isBiometricPromptCancellation(error)) {
        return false;
      }
      await _storage.invalidateCachedMasterKey();
      _markCachedKeyUnavailable(metadata);
      final message = error.message ?? '';
      if (message.contains('BIOMETRIC_UNAVAILABLE')) {
        throw _unlockError('Biometria indisponível neste aparelho.');
      }
      throw _unlockError('Não foi possível confirmar sua identidade.');
    } catch (_) {
      await _storage.invalidateCachedMasterKey();
      _markCachedKeyUnavailable(metadata);
      throw _unlockError('Não foi possível confirmar sua identidade.');
    }
    if (cached == null) {
      await _storage.invalidateCachedMasterKey();
      await _storage.setBiometricsEnabled(false);
      _markCachedKeyUnavailable(metadata, disable: true);
      throw _unlockError('Desbloqueio rápido indisponível. Entre com a senha.');
    }
    await DatabaseKeyGate.instance.unlock(cached);
    await _resumeDatabase();
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: metadata,
      masterKey: cached,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: true,
      biometricType: state.biometricType,
    );
    return true;
  }

  /// Whether a platform biometric error means the user dismissed the prompt,
  /// which must not invalidate the protected cached key.
  static bool _isBiometricPromptCancellation(PlatformException error) {
    final message = (error.message ?? '').toLowerCase();
    final details = error.details?.toString().toLowerCase() ?? '';
    if (message.contains('cancel') || details.contains('cancel')) {
      return true;
    }
    // Android BiometricPrompt error codes:
    // 5 = canceled, 10 = user canceled (back/gesture), 13 = negative button.
    final match = RegExp(r'biometric authentication error \[(\d+)\]')
        .firstMatch(message);
    if (match != null) {
      final code = int.tryParse(match.group(1)!);
      if (code == 5 || code == 10 || code == 13) {
        return true;
      }
    }
    // Apple errSecUserCanceled.
    if (error.details == -128 || details.contains('-128')) {
      return true;
    }
    return false;
  }

  Future<void> setBiometricsEnabled(bool enabled) async {
    if (enabled) {
      final session = state.session;
      if (session == null) {
        throw _unlockError('Desbloqueie o cofre primeiro.');
      }
      if (!state.biometricsAvailable || !supportsBiometricQuickUnlock) {
        throw _unlockError('Biometria indisponível neste aparelho.');
      }
      // The protected store authenticates through the OS when writing on
      // Android; on Apple platforms the Keychain item is created with
      // biometric access control and prompts when read.
      final cached = await _storage.writeCachedMasterKey(session.masterKey);
      final saved = cached && await _storage.setBiometricsEnabled(true);
      if (!saved) {
        await _storage.clearCachedMasterKey();
        await _storage.setBiometricsEnabled(false);
        throw _unlockError('Não foi possível ativar o desbloqueio rápido.');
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

  /// Reopens the local database if a previous lock closed it. Unlock
  /// paths await this before publishing the unlocked state, so the UI
  /// never shows notes against a closed database.
  Future<void> _resumeDatabase() async {
    try {
      await DatabaseLifecycle.instance.resume();
    } catch (_) {
      throw _unlockError(
        'Não foi possível abrir o banco local. Tente novamente.',
      );
    }
  }

  /// Closes the local database after locking (fire-and-forget; the vault
  /// is already locked by the time this runs). Close failures are
  /// reported as non-fatal: the key is already dropped from vault state,
  /// but a stuck connection must not break locking.
  void _suspendDatabase() {
    unawaited(
      DatabaseLifecycle.instance.suspend().then(
        (_) {},
        onError: (Object error, StackTrace stackTrace) {
          NonFatalErrors.report(
            error,
            context: 'database-suspend',
            stackTrace: stackTrace,
          );
        },
      ),
    );
  }

  /// Best-effort erasure of the owned master-key bytes. Dart strings
  /// (passwords) cannot be wiped, but the byte arrays this controller owns
  /// can and should be zeroed on lock instead of lingering until GC.
  void _zeroizeMasterKey() {
    final key = state.masterKey;
    if (key != null) {
      key.fillRange(0, key.length, 0);
    }
  }

  void lock() {
    if (state.metadata == null) {
      return;
    }
    _zeroizeMasterKey();
    DatabaseKeyGate.instance.lock();
    state = VaultState(
      status: VaultStatus.locked,
      metadata: state.metadata,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: state.hasCachedKey,
      biometricType: state.biometricType,
    );
    // Actually close the database connection too: locking must drop the
    // codec key from the process, not only hide the UI behind unlock.
    // The reopen on the next unlock is serialized after this close.
    _suspendDatabase();
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final session = state.session;
    if (session == null) {
      throw _unlockError('Desbloqueie o cofre primeiro.');
    }
    if (newPassword.trim().length < minimumPasswordLength) {
      throw _unlockError('Use uma senha com pelo menos 12 caracteres.');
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

  Future<PendingRecoveryKey> prepareRecoveryKeyRegeneration({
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
    return PendingRecoveryKey(metadata: updated, recoveryKey: recovery);
  }

  Future<String> commitRecoveryKeyRegeneration(
    PendingRecoveryKey pending,
  ) async {
    final session = state.session;
    if (session == null) {
      throw _unlockError('Desbloqueie o cofre primeiro.');
    }
    if (session.metadata.vaultId != pending.metadata.vaultId) {
      throw _unlockError('O cofre mudou durante a operação.');
    }
    await _storage.writeMetadata(pending.metadata);
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: pending.metadata,
      masterKey: session.masterKey,
      biometricsAvailable: state.biometricsAvailable,
      biometricsEnabled: state.biometricsEnabled,
      hasCachedKey: state.hasCachedKey,
      biometricType: state.biometricType,
    );
    return pending.recoveryKey;
  }

  Future<String> regenerateRecoveryKey({
    required String currentPassword,
  }) async {
    final pending = await prepareRecoveryKeyRegeneration(
      currentPassword: currentPassword,
    );
    return commitRecoveryKeyRegeneration(pending);
  }

  /// Removes the vault metadata and cached keys from this device.
  Future<void> deleteVault() async {
    _zeroizeMasterKey();
    DatabaseKeyGate.instance.lock();
    _suspendDatabase();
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
    await _resumeDatabase();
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
