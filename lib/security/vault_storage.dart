import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_strings.dart';
import 'macos_keychain_storage.dart';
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
    this.biometricStorageFactory,
  }) : _storage = PlatformSecureStorage(
         primary: storage,
         // Keep injected fake storages isolated in tests without hitting the
         // real macOS Login Keychain.
         useMacOsFallback: storage == null ? null : false,
       );

  final PlatformSecureStorage _storage;
  final FlutterSecureStorage Function(String namespace)?
  biometricStorageFactory;
  final String namespace;

  static const String _biometricNamespacePrefix = 'forevernote_vault_biometric';
  static const MethodChannel _androidBiometricChannel = MethodChannel(
    'forevernote/biometric_keystore',
  );

  bool get _useAndroidNativeBiometricChannel =>
      biometricStorageFactory == null &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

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
    final storageNamespace = '$_biometricNamespacePrefix.$generation';
    final factory = biometricStorageFactory;
    if (factory != null) {
      return factory(storageNamespace);
    }
    return createBiometricStorage(
      namespace: storageNamespace,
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

  Future<bool> _writeMarker(bool present) async {
    try {
      if (present) {
        await _storage.write(key: _cachedKeyMarker, value: 'true');
      } else {
        await _storage.delete(key: _cachedKeyMarker);
      }
      return true;
    } catch (_) {
      return false;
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
    var secureWriteFailed = false;
    Object? writeError;
    try {
      await _storage.write(key: _metadataKey, value: encoded);
    } catch (error) {
      secureWriteFailed = true;
      writeError = error;
    }
    if (secureWriteFailed) {
      if (!kDebugMode) {
        // Release builds fail closed instead of silently widening the
        // offline-guessing surface to a plaintext preferences file.
        throw VaultStorageException(
          AppStrings.tr(
            'Não foi possível acessar o armazenamento seguro do cofre: {error}',
            args: {'error': writeError},
          ),
        );
      }
      // On unsigned macOS dev builds without keychain, public metadata
      // (already wrapped keys) is stored in SharedPreferences.
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_metadataFallbackKey, encoded);
    }
    // The metadata is safely stored; removing a stale fallback copy is
    // best-effort and must never turn a successful update into an error.
    try {
      await _removeFallbackMetadata();
    } catch (_) {
      // Best effort cleanup only.
    }
  }

  Future<void> clearMetadata() async {
    Object? deleteError;
    try {
      await _storage.delete(key: _metadataKey);
    } catch (error) {
      deleteError = error;
    }
    await _removeFallbackMetadata();
    if (deleteError != null && !kDebugMode) {
      // A failed secure delete must not let a delete-all/delete-vault pretend
      // to have removed metadata that will resurrect the vault on next launch.
      throw VaultStorageException(
        AppStrings.tr(
          'Não foi possível remover os metadados do cofre: {error}',
          args: {'error': deleteError},
        ),
      );
    }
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
      final hasMarker = await _storage.read(key: _cachedKeyMarker) == 'true';
      if (!hasMarker) {
        return false;
      }
      if (_useAndroidNativeBiometricChannel) {
        final generation = await _readBiometricGeneration();
        try {
          final exists = await _androidBiometricChannel.invokeMethod<bool>(
            'hasKey',
            {'keyName': _biometricKeyName(generation)},
          );
          if (exists == false) {
            return false;
          }
        } on MissingPluginException {
          // Unit tests running with Android targetPlatform override without
          // native channel handlers fall back to the marker check.
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Best-effort cancellation of any in-flight native biometric prompt so
  /// backgrounding the app never leaves a stale OS prompt hanging.
  Future<void> cancelPendingBiometricPrompt() async {
    if (!_useAndroidNativeBiometricChannel) {
      return;
    }
    try {
      await _androidBiometricChannel.invokeMethod<void>('cancelPendingPrompt');
    } catch (_) {
      // Best effort only.
    }
  }

  /// Reads the protected cached key, triggering OS biometric authentication.
  ///
  /// Returns `null` when no key is stored. Storage/authentication errors are
  /// propagated as [PlatformException] so the caller can show an error message.
  Future<Uint8List?> readCachedMasterKey() async {
    final generation = await _readBiometricGeneration();
    String? raw;
    if (_useAndroidNativeBiometricChannel) {
      try {
        raw = await _androidBiometricChannel.invokeMethod<String>('readKey', {
          'keyName': _biometricKeyName(generation),
          'title': 'ForeverNote',
          'subtitle': AppStrings.tr('Desbloqueio rápido'),
          'negativeButton': AppStrings.tr('Cancelar'),
        });
      } on MissingPluginException {
        final storage = await _biometricStorage(generation);
        raw = await storage.read(key: _biometricKeyName(generation));
      }
    } else {
      final storage = await _biometricStorage(generation);
      raw = await storage.read(key: _biometricKeyName(generation));
    }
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
    final keyName = _biometricKeyName(generation);
    try {
      if (_useAndroidNativeBiometricChannel) {
        try {
          final ok = await _androidBiometricChannel.invokeMethod<bool>(
            'writeKey',
            {
              'keyName': keyName,
              'value': base64Encode(masterKey),
              'title': 'ForeverNote',
              'subtitle': AppStrings.tr('Desbloqueio rápido'),
              'negativeButton': AppStrings.tr('Cancelar'),
            },
          );
          if (ok != true) {
            throw StateError('Falha ao gravar a chave biométrica.');
          }
        } on MissingPluginException {
          final storage = await _biometricStorage(generation);
          await storage.write(key: keyName, value: base64Encode(masterKey));
        }
      } else {
        final storage = await _biometricStorage(generation);
        await storage.write(key: keyName, value: base64Encode(masterKey));
      }
      final markerWritten = await _writeMarker(true);
      if (!markerWritten) {
        throw StateError('Não foi possível registrar a chave em cache.');
      }
      return true;
    } catch (_) {
      await _writeMarker(false);
      // Never leave the key that was just written (or a previous key under
      // this generation) orphaned in secure storage without a marker.
      if (_useAndroidNativeBiometricChannel) {
        try {
          await _androidBiometricChannel.invokeMethod<void>('deleteKey', {
            'keyName': keyName,
          });
        } catch (_) {
          // Best effort cleanup of this generation.
        }
      }
      try {
        final storage = await _biometricStorage(generation);
        await storage.delete(key: keyName);
      } catch (_) {
        // Best effort cleanup of this generation.
      }
      await _writeBiometricGeneration(generation + 1);
      return false;
    }
  }

  /// Removes the cached key and marker, keeping the generation so a future
  /// write can reuse valid device keys.
  Future<void> clearCachedMasterKey() async {
    await _writeMarker(false);
    final generation = await _readBiometricGeneration();
    await _deleteKeysForRecentGenerations(generation);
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
    await _deleteKeysForRecentGenerations(generation);
    await clearLegacyCachedMasterKey();
  }

  Future<void> _deleteKeysForRecentGenerations(int newestGeneration) async {
    // Older versions could leave keys from previous generations orphaned;
    // clean a bounded window around the current generation.
    final oldest = newestGeneration - 20 < 1 ? 1 : newestGeneration - 20;
    for (
      var generation = newestGeneration;
      generation >= oldest;
      generation--
    ) {
      final keyName = _biometricKeyName(generation);
      if (_useAndroidNativeBiometricChannel) {
        try {
          await _androidBiometricChannel.invokeMethod<void>('deleteKey', {
            'keyName': keyName,
          });
        } catch (_) {
          // Best effort cleanup of an unusable generation.
        }
      }
      try {
        final storage = await _biometricStorage(generation);
        await storage.delete(key: keyName);
      } catch (_) {
        // Best effort cleanup of an unusable generation.
      }
    }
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
