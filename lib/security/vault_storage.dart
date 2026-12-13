import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vault_models.dart';

/// Persistência local dos metadados do cofre e da chave em cache.
class VaultStorage {
  VaultStorage({
    FlutterSecureStorage? storage,
    this.namespace = 'forevernote.vault',
  }) : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final String namespace;

  String get _metadataKey => '$namespace.metadata.v1';
  String get _cachedMasterKey => '$namespace.master_key.v1';
  String get _biometricsFlag => '$namespace.biometrics.v1';
  String get _metadataFallbackKey => '$namespace.metadata_fallback.v1';

  Future<VaultMetadata?> readMetadata() async {
    String? raw;
    try {
      raw = await _storage.read(key: _metadataKey);
    } catch (_) {
      raw = null;
    }
    if (raw == null || raw.isEmpty) {
      raw = await _readFallbackMetadata();
    }
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      return VaultMetadata.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on FormatException {
      return null;
    }
  }

  Future<void> writeMetadata(VaultMetadata metadata) async {
    final encoded = jsonEncode(metadata.toJson());
    try {
      await _storage.write(key: _metadataKey, value: encoded);
      await _removeFallbackMetadata();
    } catch (_) {
      // Em builds macOS sem assinatura/keychain, os metadados públicos
      // (chaves já embrulhadas) ficam em SharedPreferences.
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_metadataFallbackKey, encoded);
    }
  }

  Future<void> clearMetadata() async {
    try {
      await _storage.delete(key: _metadataKey);
    } catch (_) {
      // Ignora: o fallback será limpo abaixo.
    }
    await _removeFallbackMetadata();
  }

  Future<Uint8List?> readCachedMasterKey() async {
    try {
      final raw = await _storage.read(key: _cachedMasterKey);
      if (raw == null || raw.isEmpty) {
        return null;
      }
      return base64Decode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<bool> writeCachedMasterKey(Uint8List masterKey) async {
    try {
      await _storage.write(
        key: _cachedMasterKey,
        value: base64Encode(masterKey),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> clearCachedMasterKey() async {
    try {
      await _storage.delete(key: _cachedMasterKey);
    } catch (_) {
      // Sem armazenamento seguro disponível, não há o que limpar.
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
