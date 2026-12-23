import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../l10n/app_strings.dart';

/// Argon2id parameters used to derive the key that wraps the master key.
FormatException _formatError(String message) =>
    FormatException(AppStrings.tr(message));

class KdfParams {
  const KdfParams({
    required this.salt,
    required this.memoryKib,
    required this.iterations,
    required this.parallelism,
    required this.hashLength,
  });

  final Uint8List salt;
  final int memoryKib;
  final int iterations;
  final int parallelism;
  final int hashLength;

  static const int defaultMemoryKib = 64 * 1024;
  static const int defaultIterations = 3;
  static const int defaultParallelism = 1;
  static const int defaultHashLength = 32;

  Map<String, dynamic> toJson() => {
    'salt': base64Encode(salt),
    'memoryKib': memoryKib,
    'iterations': iterations,
    'parallelism': parallelism,
    'hashLength': hashLength,
  };

  /// Accepted bounds for imported KDF parameters.
  ///
  /// The floors stop a crafted (downgraded) metadata set from weakening
  /// offline-guessing resistance on this device: every vault this app
  /// has ever created uses 64 MiB / 3 iterations / parallelism 1 /
  /// 32-byte output, so anything far below that is not a vault this
  /// app produced. The ceilings stop a crafted header from forcing
  /// excessive memory/CPU consumption when deriving the key.
  static const int minMemoryKib = 16 * 1024;
  static const int maxMemoryKib = 128 * 1024;
  static const int minIterations = 2;
  static const int maxIterations = 6;
  static const int maxParallelism = 4;

  factory KdfParams.fromJson(Map<String, dynamic> json) {
    final salt = base64Decode(json['salt'] as String);
    final memoryKib = json['memoryKib'] as int;
    final iterations = json['iterations'] as int;
    final parallelism = json['parallelism'] as int;
    final hashLength = json['hashLength'] as int;
    if (salt.length < 16 || salt.length > 64) {
      throw _formatError('Salt do KDF inválido.');
    }
    if (memoryKib < minMemoryKib || memoryKib > maxMemoryKib) {
      throw _formatError('Memória do KDF fora do limite.');
    }
    if (iterations < minIterations || iterations > maxIterations) {
      throw _formatError('Iterações do KDF fora do limite.');
    }
    if (parallelism < 1 || parallelism > maxParallelism) {
      throw _formatError('Paralelismo do KDF fora do limite.');
    }
    // The derived key wraps the master key with AES-256-GCM, so only
    // the 32-byte output this app writes is valid; anything else is
    // rejected here as malformed metadata instead of failing deep
    // inside the cipher with a non-uniform error.
    if (hashLength != defaultHashLength) {
      throw _formatError('Tamanho da chave derivada inválido.');
    }
    return KdfParams(
      salt: salt,
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      hashLength: hashLength,
    );
  }
}

/// Master key wrapped by AES-GCM, serialized in Base64.
class WrappedKey {
  const WrappedKey({
    required this.nonce,
    required this.cipherText,
    required this.mac,
  });

  final Uint8List nonce;
  final Uint8List cipherText;
  final Uint8List mac;

  factory WrappedKey.fromSecretBox(SecretBox box) {
    return WrappedKey(
      nonce: Uint8List.fromList(box.nonce),
      cipherText: Uint8List.fromList(box.cipherText),
      mac: Uint8List.fromList(box.mac.bytes),
    );
  }

  SecretBox toSecretBox() {
    return SecretBox(cipherText, nonce: nonce, mac: Mac(mac));
  }

  Map<String, dynamic> toJson() => {
    'nonce': base64Encode(nonce),
    'cipherText': base64Encode(cipherText),
    'mac': base64Encode(mac),
  };

  factory WrappedKey.fromJson(Map<String, dynamic> json) {
    final nonce = base64Decode(json['nonce'] as String);
    final cipherText = base64Decode(json['cipherText'] as String);
    final mac = base64Decode(json['mac'] as String);
    if (nonce.length != 12 || mac.length != 16 || cipherText.length != 32) {
      throw _formatError('Chave embrulhada inválida.');
    }
    return WrappedKey(nonce: nonce, cipherText: cipherText, mac: mac);
  }
}

/// Public vault metadata.
///
/// This file can be uploaded to Google Drive safely: it contains only
/// KDF parameters and keys wrapped by AES-GCM.
class VaultMetadata {
  const VaultMetadata({
    required this.version,
    required this.vaultId,
    required this.createdAt,
    required this.kdf,
    required this.passwordKey,
    required this.recoveryKey,
    this.metadataVersion = 1,
  });

  static const int currentVersion = 1;

  final int version;
  final String vaultId;
  final DateTime createdAt;
  final KdfParams kdf;
  final WrappedKey passwordKey;
  final WrappedKey recoveryKey;

  /// Monotonic counter bumped on every credential rewrap (password change
  /// or recovery-key regeneration), starting at 1 at creation. Legacy
  /// metadata without the field parses as 1. The sync manifest records
  /// the hash + version of the metadata it published, so a rolled-back
  /// `vault.json` (which would silently re-enable revoked credentials)
  /// is detectable by other devices. See
  /// `SyncManifestService.assertRemoteVaultMatches`.
  final int metadataVersion;

  VaultMetadata copyWith({
    KdfParams? kdf,
    WrappedKey? passwordKey,
    WrappedKey? recoveryKey,
    int? metadataVersion,
  }) {
    return VaultMetadata(
      version: version,
      vaultId: vaultId,
      createdAt: createdAt,
      kdf: kdf ?? this.kdf,
      passwordKey: passwordKey ?? this.passwordKey,
      recoveryKey: recoveryKey ?? this.recoveryKey,
      metadataVersion: metadataVersion ?? this.metadataVersion,
    );
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'metadataVersion': metadataVersion,
    'vaultId': vaultId,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'kdf': kdf.toJson(),
    'passwordKey': passwordKey.toJson(),
    'recoveryKey': recoveryKey.toJson(),
  };

  factory VaultMetadata.fromJson(Map<String, dynamic> json) {
    try {
      final version = json['version'] as int;
      if (version != currentVersion) {
        throw FormatException(
          AppStrings.tr(
            'Versão de cofre não suportada ({version}).',
            args: {'version': version},
          ),
        );
      }
      final vaultId = json['vaultId'] as String;
      if (vaultId.isEmpty || vaultId.length > 128) {
        throw _formatError('Identificador de cofre inválido.');
      }
      final metadataVersion = json['metadataVersion'] as int? ?? 1;
      if (metadataVersion < 1 || metadataVersion > 1000000000) {
        throw _formatError('Versão dos metadados do cofre inválida.');
      }
      return VaultMetadata(
        version: version,
        metadataVersion: metadataVersion,
        vaultId: vaultId,
        createdAt: DateTime.parse(json['createdAt'] as String),
        kdf: KdfParams.fromJson(json['kdf'] as Map<String, dynamic>),
        passwordKey: WrappedKey.fromJson(
          json['passwordKey'] as Map<String, dynamic>,
        ),
        recoveryKey: WrappedKey.fromJson(
          json['recoveryKey'] as Map<String, dynamic>,
        ),
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      // Untrusted JSON (backup headers, vault.json) must fail as a
      // FormatException, never as a raw TypeError/RangeError.
      throw _formatError('Metadados do cofre inválidos.');
    }
  }
}

/// Material returned when creating a vault.
class VaultCreation {
  const VaultCreation({
    required this.metadata,
    required this.masterKey,
    required this.recoveryKey,
  });

  final VaultMetadata metadata;
  final Uint8List masterKey;
  final String recoveryKey;
}

class VaultUnlockException implements Exception {
  const VaultUnlockException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The OS biometric prompt or the database reopen did not answer in time.
///
/// Transient and retryable: the cached key is kept so the next attempt can
/// succeed without asking for the password.
class VaultBiometricTimeoutException extends VaultUnlockException {
  const VaultBiometricTimeoutException(super.message);
}
