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
import 'password_policy.dart';
import 'unlock_throttle.dart';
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
    // Hand operations their own copy: lock() zeroizes the controller's
    // byte list in place, and a long-running backup/sync that captured
    // this session must neither lose its key mid-seal nor keep using
    // the controller's list after the vault locked. 32 bytes per access
    // is irrelevant next to the operations that consume it.
    return VaultSession(
      metadata: metadata,
      masterKey: Uint8List.fromList(masterKey),
    );
  }
}

VaultUnlockException _unlockError(
  String message, [
  Map<String, Object?> args = const {},
]) => VaultUnlockException(AppStrings.tr(message, args: args));

class VaultController extends Notifier<VaultState> {
  BiometricAuth get _biometrics => ref.read(biometricAuthProvider);
  VaultStorage get _storage => ref.read(vaultStorageProvider);
  VaultCrypto get _crypto => ref.read(vaultCryptoProvider);

  /// Failed-attempt backoff for password/recovery unlocks. Visible for
  /// tests that need a controllable clock.
  UnlockThrottle unlockThrottle = UnlockThrottle();

  /// Upper bound for OS biometric storage reads and the database reopen. A
  /// native prompt/plugin call can be left pending when the app is
  /// backgrounded and resumed; timing out keeps the UI usable and retryable
  /// instead of showing "Desbloqueando…" forever.
  Duration biometricUnlockTimeout = const Duration(seconds: 20);

  /// Upper bound for reopening the local database on password/recovery unlock
  /// so a wedged close/reopen transition can never lock the unlock button
  /// forever.
  Duration databaseOperationTimeout = const Duration(seconds: 15);

  bool _unlockInFlight = false;

  /// Generation of the latest biometric attempt. Pending platform reads whose
  /// generation is no longer current (the user switched to password, the vault
  /// locked again, or the app went to background/foreground) must be ignored.
  int _biometricAttemptToken = 0;

  /// Guards the start of a password/recovery unlock attempt: serializes
  /// concurrent password attempts (and doubles as the double-submit guard).
  /// Biometric attempts deliberately do not set this flag so the user can
  /// always fall back to the password while an OS prompt is pending.
  void _beginUnlockAttempt({bool checkCooldown = true}) {
    if (_unlockInFlight) {
      throw _unlockError(
        'Já existe uma tentativa de desbloqueio em andamento. Aguarde alguns segundos.',
      );
    }
    if (checkCooldown && unlockThrottle.isCoolingDown) {
      final seconds = unlockThrottle.remaining.inSeconds;
      throw _unlockError(
        'Muitas tentativas incorretas. Aguarde {seconds} segundos e tente novamente.',
        {'seconds': seconds < 1 ? 1 : seconds},
      );
    }
    _unlockInFlight = true;
    _biometricAttemptToken++;
  }

  /// Cancels any in-flight biometric attempt and asks the native layer to
  /// dismiss its pending prompt (for example when the app goes to background).
  void cancelPendingBiometricAttempt() {
    _biometricAttemptToken++;
    unawaited(_storage.cancelPendingBiometricPrompt());
  }

  void _endUnlockAttempt() {
    _unlockInFlight = false;
  }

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
  static const int minimumPasswordLength = PasswordPolicy.minimumLength;

  /// Creates the vault in memory, but only adopts it after the user confirms
  /// that they saved the recovery key.
  bool _vaultCreationInFlight = false;
  bool _passwordChangeInFlight = false;

  Future<VaultCreation> createVault({required String password}) async {
    if (_vaultCreationInFlight) {
      throw _unlockError(
        'Já existe uma tentativa de desbloqueio em andamento. Aguarde alguns segundos.',
      );
    }
    _vaultCreationInFlight = true;
    try {
      final policyError = PasswordPolicy.validateNewPassword(
        password,
        minLengthMessage: 'Use uma senha com pelo menos 12 caracteres.',
      );
      if (policyError != null) {
        throw VaultUnlockException(policyError);
      }
      return await _crypto.createVault(password: password);
    } finally {
      _vaultCreationInFlight = false;
    }
  }

  Future<void> unlockWithPassword(String password) async {
    _beginUnlockAttempt();
    try {
      final metadata = state.metadata ?? await _storage.readMetadata();
      if (metadata == null) {
        throw _unlockError('Nenhum cofre encontrado neste aparelho.');
      }
      final Uint8List masterKey;
      try {
        masterKey = await _crypto.unlockWithPassword(metadata, password);
      } catch (_) {
        unlockThrottle.recordFailure();
        rethrow;
      }
      unlockThrottle.recordSuccess();
      await _afterUnlock(metadata, masterKey);
    } finally {
      _endUnlockAttempt();
    }
  }

  Future<void> unlockWithRecoveryKey(String recoveryKey) async {
    _beginUnlockAttempt();
    try {
      final metadata = state.metadata ?? await _storage.readMetadata();
      if (metadata == null) {
        throw _unlockError('Nenhum cofre encontrado neste aparelho.');
      }
      final Uint8List masterKey;
      try {
        masterKey = await _crypto.unlockWithRecoveryKey(metadata, recoveryKey);
      } catch (_) {
        unlockThrottle.recordFailure();
        rethrow;
      }
      unlockThrottle.recordSuccess();
      await _afterUnlock(metadata, masterKey);
    } finally {
      _endUnlockAttempt();
    }
  }

  Future<void> _afterUnlock(VaultMetadata metadata, Uint8List masterKey) async {
    var biometricsEnabled = state.biometricsEnabled;
    var hasCachedKey = state.hasCachedKey;
    if (biometricsEnabled && state.biometricsAvailable && !hasCachedKey) {
      var timedOut = false;
      try {
        hasCachedKey = await _storage
            .writeCachedMasterKey(masterKey)
            .timeout(biometricUnlockTimeout);
      } on TimeoutException {
        timedOut = true;
        unawaited(_storage.cancelPendingBiometricPrompt());
        hasCachedKey = false;
      } catch (_) {
        hasCachedKey = false;
      }
      if (!hasCachedKey && !timedOut) {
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

  Future<bool> unlockWithBiometrics() {
    if (_unlockInFlight) {
      return Future<bool>.error(
        _unlockError(
          'Já existe uma tentativa de desbloqueio em andamento. Aguarde alguns segundos.',
        ),
      );
    }
    final token = ++_biometricAttemptToken;
    return _unlockWithBiometrics(token);
  }

  bool _isCurrentBiometricAttempt(int token, VaultMetadata metadata) {
    return token == _biometricAttemptToken &&
        state.status == VaultStatus.locked &&
        state.metadata?.vaultId == metadata.vaultId;
  }

  Future<bool> _unlockWithBiometrics(int token) async {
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
      cached = await _biometricStep(_storage.readCachedMasterKey(), token);
    } on VaultUnlockException {
      rethrow;
    } on PlatformException catch (error) {
      if (_isBiometricPromptCancellation(error)) {
        return false;
      }
      if (!_isCurrentBiometricAttempt(token, metadata)) {
        return false;
      }
      // Only errors that prove the protected key is permanently unusable may
      // destroy it. Timing/lifecycle failures (for example Android's
      // ERROR_NOT_AVAILABLE while returning from background) and unknown
      // plugin errors must keep quick unlock available so the user can retry
      // instead of being left with no biometric option at all.
      if (_isPermanentBiometricError(error)) {
        await _storage.invalidateCachedMasterKey();
        _markCachedKeyUnavailable(metadata);
      }
      final message = (error.message ?? '').toLowerCase();
      if (message.contains('biometric_unavailable')) {
        throw _unlockError('Biometria indisponível neste aparelho.');
      }
      throw _unlockError('Não foi possível confirmar sua identidade.');
    } catch (_) {
      if (!_isCurrentBiometricAttempt(token, metadata)) {
        return false;
      }
      // Unknown platform/storage failures are treated as transient: never
      // discard the cached key on an ambiguous error.
      throw _unlockError('Não foi possível confirmar sua identidade.');
    }
    if (!_isCurrentBiometricAttempt(token, metadata)) {
      return false;
    }
    if (cached == null) {
      await _storage.invalidateCachedMasterKey();
      await _storage.setBiometricsEnabled(false);
      _markCachedKeyUnavailable(metadata, disable: true);
      throw _unlockError('Desbloqueio rápido indisponível. Entre com a senha.');
    }
    await DatabaseKeyGate.instance.unlock(cached);
    if (!_isCurrentBiometricAttempt(token, metadata)) {
      return false;
    }
    final resume = _resumeDatabase();
    try {
      await _biometricStep(resume, token);
    } on VaultBiometricTimeoutException {
      // If the queued reopen finishes after the timeout, keep the locked
      // invariant: do not leave an open database behind a locked vault.
      unawaited(
        resume.then<void>((_) {
          if (ref.mounted && state.status == VaultStatus.locked) {
            _suspendDatabase();
          }
        }, onError: (Object _, StackTrace _) {}),
      );
      rethrow;
    }
    if (!_isCurrentBiometricAttempt(token, metadata)) {
      return false;
    }
    unlockThrottle.recordSuccess();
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

  Future<T> _biometricStep<T>(Future<T> future, int token) {
    return future.timeout(
      biometricUnlockTimeout,
      onTimeout: () {
        if (token == _biometricAttemptToken) {
          // Invalidate this attempt so a late native result cannot unlock
          // the vault after the timeout was surfaced to the user.
          _biometricAttemptToken++;
        }
        unawaited(_storage.cancelPendingBiometricPrompt());
        throw VaultBiometricTimeoutException(
          AppStrings.tr(
            'O desbloqueio rápido demorou demais para responder. Tente novamente ou use a senha.',
          ),
        );
      },
    );
  }

  static int? _androidBiometricErrorCode(PlatformException error) {
    final match = RegExp(r'biometric authentication error \[(\d+)\]')
        .firstMatch((error.message ?? '').toLowerCase());
    if (match == null) {
      return null;
    }
    return int.tryParse(match.group(1)!);
  }

  /// Whether a platform biometric error proves the protected key cannot be
  /// used again (biometrics removed/hardware absent/key invalidated) and must
  /// be cleared. Everything else is retryable and must keep the key.
  static bool _isPermanentBiometricError(PlatformException error) {
    final code = _androidBiometricErrorCode(error);
    // Android BiometricPrompt: 11 = no biometrics, 12 = hardware not present.
    if (code == 11 || code == 12) {
      return true;
    }
    final message = (error.message ?? '').toLowerCase();
    return message.contains('no biometric hardware') ||
        message.contains('no biometrics enrolled') ||
        message.contains('no fingerprint or face enrolled') ||
        message.contains('device has no pin') ||
        message.contains('key permanently invalidated') ||
        message.contains('keypermanentlyinvalidated') ||
        message.contains('no biometric app key found');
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

  Future<void> _biometricsOperation = Future<void>.value();

  /// Serializes rapid enable/disable toggles so a late enable can never
  /// overwrite a newer disable (which would leave the flag on with no key).
  Future<void> setBiometricsEnabled(bool enabled) {
    final result = Completer<void>();
    _biometricsOperation = _biometricsOperation.then((_) async {
      try {
        await _applyBiometricsEnabled(enabled);
        result.complete();
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  Future<void> _applyBiometricsEnabled(bool enabled) async {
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
      await DatabaseLifecycle.instance.resume().timeout(
        databaseOperationTimeout,
      );
    } on TimeoutException {
      throw _unlockError(
        'O banco local demorou demais para responder. Tente novamente.',
      );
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
    _biometricAttemptToken++;
    unawaited(_storage.cancelPendingBiometricPrompt());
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
    if (_passwordChangeInFlight) {
      throw _unlockError(
        'Já existe uma tentativa de desbloqueio em andamento. Aguarde alguns segundos.',
      );
    }
    _passwordChangeInFlight = true;
    try {
      final session = state.session;
      if (session == null) {
        throw _unlockError('Desbloqueie o cofre primeiro.');
      }
      final policyError = PasswordPolicy.validateNewPassword(
        newPassword,
        minLengthMessage: 'Use uma senha com pelo menos 12 caracteres.',
      );
      if (policyError != null) {
        throw VaultUnlockException(policyError);
      }
      if (unlockThrottle.isCoolingDown) {
        final seconds = unlockThrottle.remaining.inSeconds;
        throw _unlockError(
          'Muitas tentativas incorretas. Aguarde {seconds} segundos e tente novamente.',
          {'seconds': seconds < 1 ? 1 : seconds},
        );
      }
      try {
        await _crypto.unlockWithPassword(session.metadata, currentPassword);
      } catch (_) {
        unlockThrottle.recordFailure();
        rethrow;
      }
      unlockThrottle.recordSuccess();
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
    } finally {
      _passwordChangeInFlight = false;
    }
  }

  Future<PendingRecoveryKey> prepareRecoveryKeyRegeneration({
    required String currentPassword,
  }) async {
    final session = state.session;
    if (session == null) {
      throw _unlockError('Desbloqueie o cofre primeiro.');
    }
    if (unlockThrottle.isCoolingDown) {
      final seconds = unlockThrottle.remaining.inSeconds;
      throw _unlockError(
        'Muitas tentativas incorretas. Aguarde {seconds} segundos e tente novamente.',
        {'seconds': seconds < 1 ? 1 : seconds},
      );
    }
    try {
      await _crypto.unlockWithPassword(session.metadata, currentPassword);
    } catch (_) {
      unlockThrottle.recordFailure();
      rethrow;
    }
    unlockThrottle.recordSuccess();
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
    unlockThrottle.reset();
    _zeroizeMasterKey();
    DatabaseKeyGate.instance.lock();
    _suspendDatabase();
    // Publish the absent state before storage cleanup: once the master key is
    // zeroized the old unlocked state must never remain visible, even if a
    // secure-storage cleanup call fails.
    state = const VaultState(status: VaultStatus.absent);
    await _storage.clearMetadata();
    await _storage.clearCachedMasterKey();
    await _storage.setBiometricsEnabled(false);
  }

  Future<void> adoptVault({
    required VaultMetadata metadata,
    required Uint8List masterKey,
  }) async {
    final previousMetadata = state.metadata;
    final previousMasterKey = state.masterKey;
    unlockThrottle.reset();
    await _storage.writeMetadata(metadata);
    try {
      await DatabaseKeyGate.instance.replaceKey(masterKey);
      await _resumeDatabase();
    } catch (_) {
      // Roll back the metadata (and web DB key gate) so a failed database
      // reopen never leaves the device pointing at the new vault while the
      // caller rolls the database contents back to the previous vault.
      try {
        if (previousMetadata != null) {
          await _storage.writeMetadata(previousMetadata);
        } else {
          await _storage.clearMetadata();
        }
      } catch (_) {
        // Best effort; preserve the original adoption failure.
      }
      try {
        if (previousMasterKey != null) {
          await DatabaseKeyGate.instance.replaceKey(previousMasterKey);
        } else {
          DatabaseKeyGate.instance.lock();
        }
      } catch (_) {
        // Best effort; native key gate is a no-op.
      }
      rethrow;
    }
    // A restored vault can have a different master key. Never keep a cached
    // key or biometric flag from the previous vault on this device. This runs
    // only after the database reopen succeeded so a rollback keeps the old
    // vault's cached key intact. Cleanup failures are reported but must not
    // fail the already-committed adoption (the caller would otherwise roll the
    // database back while the storage metadata already points at the new vault).
    try {
      await _storage.clearCachedMasterKey();
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'vault:clear-cache-after-adopt',
        stackTrace: stackTrace,
      );
    }
    try {
      await _storage.setBiometricsEnabled(false);
    } catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'vault:disable-biometrics-after-adopt',
        stackTrace: stackTrace,
      );
    }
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
