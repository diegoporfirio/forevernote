import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal interface around the OS secure storage so tests can inject read and
/// write failures without touching platform channels.
abstract class SecureKeyStorage {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> delete();
}

class FlutterSecureKeyStorage implements SecureKeyStorage {
  const FlutterSecureKeyStorage();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static const String _secureKey = 'forevernote.db.key.v1';

  @override
  Future<String?> read() => _storage.read(key: _secureKey);

  @override
  Future<void> write(String value) =>
      _storage.write(key: _secureKey, value: value);

  @override
  Future<void> delete() => _storage.delete(key: _secureKey);
}

/// Stores the local database encryption key.
///
/// On platforms with secure storage available, the key lives in
/// Keychain/Keystore/DPAPI. On unsigned macOS builds, the Keychain denies
/// access and the key falls back to SharedPreferences; the database stays
/// encrypted, but that protection is weaker and should be avoided in
/// distribution.
class DatabaseKeyStore {
  const DatabaseKeyStore({
    this.secureStorage = const FlutterSecureKeyStorage(),
  });

  static const String _fallbackKey = 'forevernote.db.key.fallback.v1';
  static const int _keyLength = 32;

  final SecureKeyStorage secureStorage;

  Future<String> getOrCreateHexKey() async {
    return _hexOf(await _readOrCreateEncoded());
  }

  static String _hexOf(String encoded) {
    final bytes = base64Decode(encoded);
    if (bytes.length != _keyLength) {
      throw StateError('Chave do banco local com tamanho inválido.');
    }
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Reads the stored key as hex without ever creating a new one.
  ///
  /// Returns null when no key is stored anywhere (secure storage reported
  /// "absent" and there is no legacy fallback).
  Future<String?> readStoredHexKey() async {
    final encoded = await readStoredEncoded();
    if (encoded == null || encoded.isEmpty) {
      return null;
    }
    return _hexOf(encoded);
  }

  /// Like [readStoredHexKey], but fails loudly when no key is stored.
  ///
  /// Used when an encrypted database file already exists: generating a
  /// fresh key there would silently make the database unreadable and mask
  /// the real cause (the local key was lost), so the caller can tell the
  /// user to restore a backup instead.
  Future<String> requireStoredHexKey() async {
    final hexKey = await readStoredHexKey();
    if (hexKey == null) {
      throw StateError(
        'A chave do banco local não foi encontrada e já existe um banco criptografado. Restaure um backup (.fnec) para continuar.',
      );
    }
    return hexKey;
  }

  /// Reads an existing key without creating another.
  ///
  /// Used only to migrate web databases that still use the old random
  /// key. New installations do not store any key.
  Future<String?> readStoredEncoded() async {
    Object? secureReadError;
    try {
      final secure = await secureStorage.read();
      if (secure != null && secure.isNotEmpty) {
        return secure;
      }
    } on MissingPluginException {
      // Platforms without the secure-storage plugin (tests/unsupported
      // builds) simply have no legacy key copy.
    } catch (error) {
      // A failed read is not the same as an absent key: remember the error
      // and only fall back to the legacy copy if one actually exists.
      secureReadError = error;
    }
    final preferences = await SharedPreferences.getInstance();
    final fallback = preferences.getString(_fallbackKey);
    if (fallback != null && fallback.isNotEmpty) {
      return fallback;
    }
    if (secureReadError != null) {
      throw StateError(
        'Não foi possível ler a chave do banco local no armazenamento seguro: '
        '$secureReadError',
      );
    }
    return null;
  }

  /// Removes the persisted key (used after re-encrypting the web database).
  Future<void> deleteStoredKey() async {
    try {
      await secureStorage.delete();
    } catch (_) {
      // Ignore.
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_fallbackKey);
  }

  Future<String> _readOrCreateEncoded() async {
    String? encoded;
    try {
      encoded = await secureStorage.read();
    } catch (error) {
      // A failed read must never be treated as "no key": generating and
      // storing a new key would make the existing database unreadable.
      throw StateError(
        'Não foi possível ler a chave do banco local no armazenamento seguro: '
        '$error',
      );
    }

    if (encoded != null && encoded.isNotEmpty) {
      // The secure copy is authoritative; a leftover legacy copy is stale.
      final preferences = await SharedPreferences.getInstance();
      if (preferences.containsKey(_fallbackKey)) {
        await preferences.remove(_fallbackKey);
      }
      return encoded;
    }

    // Only after a successful read explicitly reported "absent" may we look
    // at the legacy fallback or generate a new key.
    final preferences = await SharedPreferences.getInstance();
    final fallback = preferences.getString(_fallbackKey);
    if (fallback != null && fallback.isNotEmpty) {
      try {
        await secureStorage.write(fallback);
        // Only remove the weaker copy after it is safely in secure storage.
        await preferences.remove(_fallbackKey);
      } catch (error) {
        if (!kDebugMode) {
          // A release build must never keep running on a plaintext
          // SharedPreferences copy of the database key: anyone with access
          // to the preferences file could open the database without the
          // vault password. Fail closed and let the user restore a backup.
          throw StateError(
            'Não foi possível migrar a chave do banco local para o '
            'armazenamento seguro: $error',
          );
        }
        // Keep the legacy fallback if migration is not possible right now
        // (debug builds only, e.g. unsigned development builds).
      }
      return fallback;
    }

    final random = Random.secure();
    final bytes = List<int>.generate(_keyLength, (_) => random.nextInt(256));
    encoded = base64Encode(bytes);
    var savedSecurely = false;
    try {
      await secureStorage.write(encoded);
      savedSecurely = true;
    } catch (_) {
      savedSecurely = false;
    }
    if (!savedSecurely) {
      if (!kDebugMode) {
        throw StateError(
          'O armazenamento seguro do sistema não está disponível. '
          'Assine o aplicativo para criar a chave do banco local.',
        );
      }
      await preferences.setString(_fallbackKey, encoded);
    }
    return encoded;
  }
}
