import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Reads, writes, and deletes values from [FlutterSecureStorage], falling back
/// to the standard macOS Login Keychain (`usesDataProtectionKeychain: false`)
/// when the macOS Data Protection Keychain is unavailable (for example
/// `errSecMissingEntitlement` / `-34018` in Developer ID or unsigned builds) or
/// holds no copy of a legacy key.
class PlatformSecureStorage {
  const PlatformSecureStorage({
    FlutterSecureStorage? primary,
    this.legacyMacOs,
    this.useMacOsFallback,
  }) : _primary = primary ?? const FlutterSecureStorage();

  static const FlutterSecureStorage _defaultLegacyMacOs = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  final FlutterSecureStorage _primary;
  final FlutterSecureStorage? legacyMacOs;
  final bool? useMacOsFallback;

  bool get _macOsFallbackEnabled =>
      useMacOsFallback ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS);

  FlutterSecureStorage get _macOsFallback => legacyMacOs ?? _defaultLegacyMacOs;

  Future<String?> read({required String key}) async {
    Object? primaryError;
    try {
      final value = await _primary.read(key: key);
      if (value != null && value.isNotEmpty) {
        return value;
      }
    } catch (error) {
      if (!_macOsFallbackEnabled) {
        rethrow;
      }
      primaryError = error;
    }
    if (!_macOsFallbackEnabled) {
      return null;
    }
    try {
      final fallback = await _macOsFallback.read(key: key);
      if (fallback != null && fallback.isNotEmpty) {
        return fallback;
      }
      if (primaryError != null) {
        // Data Protection Keychain failed, but the Login Keychain succeeded
        // with "absent": do not surface a spurious DP-keychain error when the
        // Login Keychain is healthy and ready to store keys.
        return null;
      }
      return null;
    } catch (_) {
      if (primaryError != null) {
        throw primaryError;
      }
      rethrow;
    }
  }

  Future<void> write({required String key, required String value}) async {
    try {
      await _primary.write(key: key, value: value);
      return;
    } catch (error) {
      if (!_macOsFallbackEnabled) {
        rethrow;
      }
      try {
        await _macOsFallback.write(key: key, value: value);
      } catch (_) {
        throw error;
      }
    }
  }

  Future<void> delete({required String key}) async {
    Object? primaryError;
    var deletedAny = false;
    try {
      await _primary.delete(key: key);
      deletedAny = true;
    } catch (error) {
      if (!_macOsFallbackEnabled) {
        rethrow;
      }
      primaryError = error;
    }
    if (!_macOsFallbackEnabled) {
      return;
    }
    try {
      await _macOsFallback.delete(key: key);
      deletedAny = true;
    } catch (fallbackError) {
      if (!deletedAny) {
        throw primaryError ?? fallbackError;
      }
    }
  }
}
