import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_strings.dart';
import 'vault_models.dart';

/// Failure reading the vault metadata from secure storage.
class VaultStorageException implements Exception {
  const VaultStorageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The stored vault metadata is present but cannot be decoded.
class VaultMetadataCorruptedException extends VaultStorageException {
  const VaultMetadataCorruptedException(super.message);
}

/// Local persistence of vault metadata and the cached key.
///
/// The cached master key is stored separately from the public vault metadata
/// and is bound to operating-system biometric access control:
/// - Android: Keystore AES-GCM key requiring a strong biometric per operation.
/// - iOS/macOS: device-only Keychain item with `biometryCurrentSet` access
///   control, which invalidates the item when the enrolled biometrics change.
///
/// Legacy cached keys written without that binding are deleted on load and
/// re-created under the protected store on the next password unlock.
class VaultStorage {
  VaultStorage({
    FlutterSecureStorage? storage,
    this.namespace = 'forevernote.vault',
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final String namespace;

  static const String _biometricNamespacePrefix = 'forevernote_vault_biometric';

  String get _metadataKey => '$namespace.metadata.v1';
  String get _legacyCachedMasterKey => '$namespace.master_key.v1';
  String get _biometricGenerationKey => '$namespace.biometric_generation.v1';
  String get _cachedKeyMarker => '$namespace.has_biometric_key.v1';
  String get _biometricsFlag => '$namespace.biometrics.v1';
  String get _metadataFallbackKey => '$namespace.metadata_fallback.v1';

  String _biometricKeyName(int generation) =>
      '$namespace.biometric_key.v1.$generation';

  /// Creates the secure-storage instance used for the cached master key.
  static FlutterSecureStorage createBiometricStorage({
    required String namespace,
    required String promptTitle,
    required String promptSubtitle,
    required String promptNegativeButton,
  }) {
    return FlutterSecureStorage(
      aOptions: AndroidOptions.biometric(
        enforceBiometrics: true,
        requireBiometricsPerOperation: true,
        biometricType: AndroidBiometricType.strongBiometricOnly,
        resetOnError: false,
        migrateOnAlgorithmChange: false,
        storageNamespace: namespace,
        biometricPromptTitle: promptTitle,
        biometricPromptSubtitle: promptSubtitle,
        biometricPromptNegativeButton: promptNegativeButton,
      ),
      iOptions: const IOSOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
        accessControlFlags: [AccessControlFlag.biometryCurrentSet],
      ),
      mOptions: const MacOsOptions(
        accessibility: KeychainAccessibility.unlocked_this_device,
        accessControlFlags: [AccessControlFlag.biometryCurrentSet],
      ),
    );
  }

  Future<FlutterSecureStorage> _biometricStorage(int generation) async {
    return createBiometricStorage(
      namespace: '$_biometricNamespacePrefix.$generation',
      promptTitle: 'ForeverNote',
      promptSubtitle: AppStrings.tr('Desbloqueio rápido'),
      promptNegativeButton: AppStrings.tr('Cancelar'),
    );
  }

  Future<int> _readBiometricGeneration() async {
    try {
      final raw = await _storage.read(key: _biometricGenerationKey);
      return int.tryParse(raw ?? '') ?? 1;
    } catch (_) {
      return 1;
    }
  }

  Future<void> _writeBiometricGeneration(int generation) async {
    try {
      await _storage.write(key: _biometricGenerationKey, value: '$generation');
    } catch (_) {
      // The next operation will retry the current generation.
    }
  }

  Future<void> _writeMarker(bool present) async {
    try {
      if (present) {
        await _storage.write(key: _cachedKeyMarker, value: 'true');
      } else {
        await _storage.delete(key: _cachedKeyMarker);
      }
    } catch (_) {
      // Best effort; the marker is a prompt-free existence hint.
    }
  }

  Future<VaultMetadata?> readMetadata() async {
    String? raw;
    Object? secureError;
    try {
      raw = await _storage.read(key: _metadataKey);
    } catch (error) {
      secureError = error;
    }
    Object? fallbackError;
    if (raw == null || raw.isEmpty) {
      try {
        raw = await _readFallbackMetadata();
      } catch (error) {
        fallbackError = error;
      }
    }
    if (raw == null || raw.isEmpty) {
      final failure = secureError ?? fallbackError;
      if (failure != null) {
        throw VaultStorageException(
          AppStrings.tr(
            'Não foi possível acessar o armazenamento seguro do cofre: {error}',
            args: {'error': failure},
          ),
        );
      }
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw FormatException(
          AppStrings.tr('Os metadados do cofre estão corrompidos.'),
        );
      }
      return VaultMetadata.fromJson(decoded);
    } catch (error) {
      throw VaultMetadataCorruptedException(
        AppStrings.tr(
          'Os metadados do cofre estão corrompidos: {error}',
          args: {'error': error},
        ),
      );
    }
  }

  Future<void> writeMetadata(VaultMetadata metadata) async {
    final encoded = jsonEncode(metadata.toJson());
    try {
      await _storage.write(key: _metadataKey, value: encoded);
      await _removeFallbackMetadata();
    } catch (error) {
      if (!kDebugMode) {
        // Release builds fail closed instead of silently widening the
        // offline-guessing surface to a plaintext preferences file.
        throw VaultStorageException(
          AppStrings.tr(
            'Não foi possível acessar o armazenamento seguro do cofre: {error}',
            args: {'error': error},
          ),
        );
      }
      // On unsigned macOS dev builds without keychain, public metadata
      // (already wrapped keys) is stored in SharedPreferences.
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_metadataFallbackKey, encoded);
    }
  }

  Future<void> clearMetadata() async {
    try {
      await _storage.delete(key: _metadataKey);
    } catch (_) {
      // Ignore: the fallback will be cleared below.
    }
    await _removeFallbackMetadata();
  }

  /// Deletes the old unprotected cached key written by versions before
  /// OS-level biometric binding was introduced.
  Future<void> clearLegacyCachedMasterKey() async {
    try {
      await _storage.delete(key: _legacyCachedMasterKey);
    } catch (_) {
      // Nothing to clean up.
    }
  }

  /// Whether a protected cached key was successfully stored.
  ///
  /// This reads a non-sensitive marker only, so it never triggers an OS
  /// biometric prompt during app startup.
  Future<bool> hasCachedMasterKey() async {
    try {
      return await _storage.read(key: _cachedKeyMarker) == 'true';
    } catch (_) {
      return false;
    }
  }

  /// Reads the protected cached key, triggering OS biometric authentication.
  ///
  /// Returns `null` when no key is stored. Storage/authentication errors are
  /// propagated as [PlatformException] so the caller can show an error message.
  Future<Uint8List?> readCachedMasterKey() async {
    final generation = await _readBiometricGeneration();
    final storage = await _biometricStorage(generation);
    final raw = await storage.read(key: _biometricKeyName(generation));
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final decoded = base64Decode(raw);
      // A master key is always 256 bits; anything else is corruption and
      // must never be adopted as the session key.
      return decoded.length == 32 ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// Writes the master key to the OS-biometric-protected store.
  ///
  /// On Android this triggers the native biometric prompt. Returns `false` if
  /// authentication/storage fails; on failure the generation is advanced so a
  /// later attempt never reuses an invalidated Keystore alias.
  Future<bool> writeCachedMasterKey(Uint8List masterKey) async {
    final generation = await _readBiometricGeneration();
    final storage = await _biometricStorage(generation);
    try {
      await storage.write(
        key: _biometricKeyName(generation),
        value: base64Encode(masterKey),
      );
      await _writeMarker(true);
      return true;
    } catch (_) {
      await _writeMarker(false);
      await _writeBiometricGeneration(generation + 1);
      return false;
    }
  }

  /// Removes the cached key and marker, keeping the generation so a future
  /// write can reuse valid device keys.
  Future<void> clearCachedMasterKey() async {
    await _writeMarker(false);
    final generation = await _readBiometricGeneration();
    try {
      final storage = await _biometricStorage(generation);
      await storage.delete(key: _biometricKeyName(generation));
    } catch (_) {
      // The marker is cleared; if this device key is unusable the next write
      // advances the generation.
    }
    await clearLegacyCachedMasterKey();
  }

  /// Drops the cached key and advances to a fresh device-key generation.
  ///
  /// Used when an unlock attempt discovers a missing, invalidated, or
  /// unreadable protected key so the next successful password unlock can
  /// recreate it cleanly.
  Future<void> invalidateCachedMasterKey() async {
    await _writeMarker(false);
    final generation = await _readBiometricGeneration();
    await _writeBiometricGeneration(generation + 1);
    try {
      final storage = await _biometricStorage(generation);
      await storage.delete(key: _biometricKeyName(generation));
    } catch (_) {
      // Best effort cleanup of the old key item.
    }
    await clearLegacyCachedMasterKey();
  }

  Future<bool> isBiometricsEnabled() async {
    try {
      return await _storage.read(key: _biometricsFlag) == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<bool> setBiometricsEnabled(bool enabled) async {
    try {
      await _storage.write(
        key: _biometricsFlag,
        value: enabled ? 'true' : 'false',
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _readFallbackMetadata() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getString(_metadataFallbackKey);
  }

  Future<void> _removeFallbackMetadata() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_metadataFallbackKey);
  }
}
