import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Guarda a chave de criptografia do banco local.
///
/// Em plataformas com armazenamento seguro disponível, a chave fica no
/// Keychain/Keystore/DPAPI. Em builds macOS sem assinatura, o Keychain nega
/// acesso e a chave cai para SharedPreferences; o banco continua cifrado, mas
/// essa proteção é mais fraca e deve ser evitada em distribuição.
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

  /// Lê uma chave já existente sem criar outra.
  ///
  /// Usado apenas para migrar bancos do web que ainda usam a chave aleatória
  /// antiga. Instalações novas não guardam nenhuma chave.
  Future<String?> readStoredEncoded() async {
    try {
      final secure = await const FlutterSecureStorage().read(key: _secureKey);
      if (secure != null && secure.isNotEmpty) {
        return secure;
      }
    } catch (_) {
      // Sem armazenamento seguro: tenta o fallback.
    }
    final preferences = await SharedPreferences.getInstance();
    final fallback = preferences.getString(_fallbackKey);
    if (fallback == null || fallback.isEmpty) {
      return null;
    }
    return fallback;
  }

  /// Remove a chave persistida (usado depois de recifrar o banco do web).
  Future<void> deleteStoredKey() async {
    try {
      await const FlutterSecureStorage().delete(key: _secureKey);
    } catch (_) {
      // Ignora.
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

    // Se a chave veio do fallback, tenta copiá-la para o armazenamento seguro
    // para que uma build assinada futura continue abrindo o mesmo banco.
    try {
      final secureValue = await secure.read(key: _secureKey);
      if (secureValue == null || secureValue.isEmpty) {
        await secure.write(key: _secureKey, value: encoded);
      }
    } catch (_) {
      // Mantém o fallback.
    }
    return encoded;
  }
}
