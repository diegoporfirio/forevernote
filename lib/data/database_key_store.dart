import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stores the local database encryption key.
///
/// On platforms with secure storage available, the key lives in
/// Keychain/Keystore/DPAPI. On unsigned macOS builds, the Keychain denies
/// access and the key falls back to SharedPreferences; the database stays
/// encrypted, but that protection is weaker and should be avoided in
/// distribution.
class DatabaseKeyStore {
  const DatabaseKeyStore();

  static const String _secureKey = 'forevernote.db.key.v1';
  static const String _fallbackKey = 'forevernote.db.key.fallback.v1';
  static const int _keyLength = 32;

  Future<String> getOrCreateHexKey() async {
    final encoded = await _readOrCreateEncoded();
    final bytes = base64Decode(encoded);
    if (bytes.length != _keyLength) {
      throw StateError('Chave do banco local com tamanho inválido.');
    }
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Reads an existing key without creating another.
  ///
  /// Used only to migrate web databases that still use the old random
  /// key. New installations do not store any key.
  Future<String?> readStoredEncoded() async {
    try {
      final secure = await const FlutterSecureStorage().read(key: _secureKey);
      if (secure != null && secure.isNotEmpty) {
        return secure;
      }
    } catch (_) {
      // No secure storage: try the fallback.
    }
    final preferences = await SharedPreferences.getInstance();
    final fallback = preferences.getString(_fallbackKey);
    if (fallback == null || fallback.isEmpty) {
      return null;
    }
    return fallback;
  }

  /// Removes the persisted key (used after re-encrypting the web database).
  Future<void> deleteStoredKey() async {
    try {
      await const FlutterSecureStorage().delete(key: _secureKey);
    } catch (_) {
      // Ignore.
    }
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(_fallbackKey);
  }

  Future<String> _readOrCreateEncoded() async {
    const secure = FlutterSecureStorage();
    String? encoded;

    try {
      encoded = await secure.read(key: _secureKey);
    } catch (_) {
      encoded = null;
    }

    if (encoded == null || encoded.isEmpty) {
      final preferences = await SharedPreferences.getInstance();
      encoded = preferences.getString(_fallbackKey);
    }

    if (encoded == null || encoded.isEmpty) {
      final random = Random.secure();
      final bytes = List<int>.generate(_keyLength, (_) => random.nextInt(256));
      encoded = base64Encode(bytes);
      var savedSecurely = false;
      try {
        await secure.write(key: _secureKey, value: encoded);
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
        final preferences = await SharedPreferences.getInstance();
        await preferences.setString(_fallbackKey, encoded);
      }
      return encoded;
    }

    // If the key came from the fallback, try to copy it to secure storage
    // so a future signed build keeps opening the same database.
    try {
      final secureValue = await secure.read(key: _secureKey);
      if (secureValue == null || secureValue.isEmpty) {
        await secure.write(key: _secureKey, value: encoded);
      }
    } catch (_) {
      // Keep the fallback.
    }
    return encoded;
  }
}
