import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../l10n/app_strings.dart';

/// Parâmetros Argon2id usados para derivar a chave que embrulha a chave mestra.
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

  factory KdfParams.fromJson(Map<String, dynamic> json) {
    final salt = base64Decode(json['salt'] as String);
    final memoryKib = json['memoryKib'] as int;
    final iterations = json['iterations'] as int;
    final parallelism = json['parallelism'] as int;
    final hashLength = json['hashLength'] as int;
    // Limites para evitar que um backup malicioso force consumo excessivo
    // de memória/CPU ao derivar a chave.
    if (salt.length < 16 || salt.length > 64) {
      throw _formatError('Salt do KDF inválido.');
    }
    if (memoryKib < 512 || memoryKib > 256 * 1024) {
      throw _formatError('Memória do KDF fora do limite.');
    }
    if (iterations < 1 || iterations > 10) {
      throw _formatError('Iterações do KDF fora do limite.');
    }
    if (parallelism < 1 || parallelism > 8) {
      throw _formatError('Paralelismo do KDF fora do limite.');
    }
    if (hashLength < 16 || hashLength > 64) {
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

/// Chave mestra embrulhada por AES-GCM, serializada em Base64.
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

/// Metadados públicos do cofre.
///
/// Este arquivo pode ser enviado ao Google Drive sem risco: contém apenas
/// parâmetros de KDF e chaves embrulhadas por AES-GCM.
class VaultMetadata {
  const VaultMetadata({
    required this.version,
    required this.vaultId,
    required this.createdAt,
    required this.kdf,
    required this.passwordKey,
    required this.recoveryKey,
  });

  static const int currentVersion = 1;

  final int version;
  final String vaultId;
  final DateTime createdAt;
  final KdfParams kdf;
  final WrappedKey passwordKey;
  final WrappedKey recoveryKey;

  VaultMetadata copyWith({
    KdfParams? kdf,
    WrappedKey? passwordKey,
    WrappedKey? recoveryKey,
  }) {
    return VaultMetadata(
      version: version,
      vaultId: vaultId,
      createdAt: createdAt,
      kdf: kdf ?? this.kdf,
      passwordKey: passwordKey ?? this.passwordKey,
      recoveryKey: recoveryKey ?? this.recoveryKey,
    );
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'vaultId': vaultId,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'kdf': kdf.toJson(),
    'passwordKey': passwordKey.toJson(),
    'recoveryKey': recoveryKey.toJson(),
  };

  factory VaultMetadata.fromJson(Map<String, dynamic> json) {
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
    return VaultMetadata(
      version: version,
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
  }
}

/// Material retornado ao criar um cofre.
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
