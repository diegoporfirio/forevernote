import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart' show DartArgon2id;
import 'package:flutter/foundation.dart' show compute, kIsWeb;

import '../l10n/app_strings.dart';

import 'package:uuid/uuid.dart';

import 'recovery_key.dart';
import 'vault_models.dart';

/// Vault encryption.
///
/// Hierarchy:
/// - random 256-bit master key (MK);
/// - MK wrapped by a key derived from the password (Argon2id) and by a key
///   derived from the recovery key;
/// - backups are sealed with AES-256-GCM using the MK.
VaultUnlockException _cryptoError(String message) =>
    VaultUnlockException(AppStrings.tr(message));

class VaultCrypto {
  VaultCrypto({
    this.memoryKib = KdfParams.defaultMemoryKib,
    this.iterations = KdfParams.defaultIterations,
    this.parallelism = KdfParams.defaultParallelism,
    this.hashLength = KdfParams.defaultHashLength,
  }) {
    // Refuse to ever create vaults below the accepted import floors:
    // a metadata set this instance writes must always pass
    // KdfParams.fromJson on every device that reads it.
    if (memoryKib < KdfParams.minMemoryKib ||
        memoryKib > KdfParams.maxMemoryKib ||
        iterations < KdfParams.minIterations ||
        iterations > KdfParams.maxIterations ||
        parallelism < 1 ||
        parallelism > KdfParams.maxParallelism ||
        hashLength != KdfParams.defaultHashLength) {
      throw ArgumentError(
        'Parâmetros de KDF fora dos limites aceitos pelo cofre.',
      );
    }
  }

  final int memoryKib;
  final int iterations;
  final int parallelism;
  final int hashLength;

  static const String _passwordAadPrefix = 'forevernote:mk:password:v1';
  static const String _recoveryAadPrefix = 'forevernote:mk:recovery:v1';

  final AesGcm _aes = AesGcm.with256bits();

  Future<VaultCreation> createVault({required String password}) async {
    final masterKey = _randomBytes(32);
    final recoveryBytes = _randomBytes(RecoveryKey.byteLength);
    final recovery = RecoveryKey.format(
      RecoveryKey.encodeWithChecksum(recoveryBytes),
    );
    final metadata = await createMetadata(
      masterKey: masterKey,
      password: password,
      recoveryBytes: recoveryBytes,
      vaultId: const Uuid().v4(),
    );
    return VaultCreation(
      metadata: metadata,
      masterKey: masterKey,
      recoveryKey: recovery,
    );
  }

  Future<VaultMetadata> createMetadata({
    required Uint8List masterKey,
    required String password,
    required Uint8List recoveryBytes,
    required String vaultId,
    DateTime? createdAt,
  }) async {
    final salt = _randomBytes(16);
    final kdf = KdfParams(
      salt: salt,
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      hashLength: hashLength,
    );
    final passwordKek = await _derivePasswordKey(password, kdf);
    try {
      final recoveryKek = await _deriveRecoveryKey(recoveryBytes);
      try {
        final passwordWrapped = await _wrap(
          masterKey,
          passwordKek,
          '$_passwordAadPrefix:$vaultId',
        );
        final recoveryWrapped = await _wrap(
          masterKey,
          recoveryKek,
          '$_recoveryAadPrefix:$vaultId',
        );
        return VaultMetadata(
          version: VaultMetadata.currentVersion,
          vaultId: vaultId,
          createdAt: createdAt ?? DateTime.now().toUtc(),
          kdf: kdf,
          passwordKey: passwordWrapped,
          recoveryKey: recoveryWrapped,
        );
      } finally {
        recoveryKek.destroy();
      }
    } finally {
      passwordKek.destroy();
    }
  }

  Future<Uint8List> unlockWithPassword(
    VaultMetadata metadata,
    String password,
  ) async {
    final kek = await _derivePasswordKey(password, metadata.kdf);
    try {
      return await _unwrap(
        metadata.passwordKey,
        kek,
        '$_passwordAadPrefix:${metadata.vaultId}',
        wrongSecretMessage: AppStrings.tr('Senha incorreta.'),
      );
    } finally {
      kek.destroy();
    }
  }

  Future<Uint8List> unlockWithRecoveryKey(
    VaultMetadata metadata,
    String recoveryKey,
  ) async {
    final Uint8List raw;
    try {
      raw = RecoveryKey.decode(recoveryKey);
    } on FormatException catch (error) {
      // Surface checksum/format problems (transcription typos) as unlock
      // errors instead of leaking a FormatException to the unlock UI.
      throw VaultUnlockException(error.message);
    }
    if (raw.length != RecoveryKey.byteLength) {
      throw _cryptoError(
        'A chave de recuperação parece incompleta. Confira os caracteres.',
      );
    }
    final kek = await _deriveRecoveryKey(raw);
    try {
      return await _unwrap(
        metadata.recoveryKey,
        kek,
        '$_recoveryAadPrefix:${metadata.vaultId}',
        wrongSecretMessage: AppStrings.tr('Chave de recuperação incorreta.'),
      );
    } finally {
      kek.destroy();
    }
  }

  Future<VaultMetadata> rewrapPassword({
    required VaultMetadata metadata,
    required Uint8List masterKey,
    required String newPassword,
  }) async {
    final salt = _randomBytes(16);
    final kdf = KdfParams(
      salt: salt,
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      hashLength: hashLength,
    );
    final kek = await _derivePasswordKey(newPassword, kdf);
    final WrappedKey wrapped;
    try {
      wrapped = await _wrap(
        masterKey,
        kek,
        '$_passwordAadPrefix:${metadata.vaultId}',
      );
    } finally {
      kek.destroy();
    }
    return metadata.copyWith(
      kdf: kdf,
      passwordKey: wrapped,
      metadataVersion: metadata.metadataVersion + 1,
    );
  }

  Future<(VaultMetadata, String)> rewrapRecovery({
    required VaultMetadata metadata,
    required Uint8List masterKey,
  }) async {
    final recoveryBytes = _randomBytes(RecoveryKey.byteLength);
    final recovery = RecoveryKey.format(
      RecoveryKey.encodeWithChecksum(recoveryBytes),
    );
    final kek = await _deriveRecoveryKey(recoveryBytes);
    final WrappedKey wrapped;
    try {
      wrapped = await _wrap(
        masterKey,
        kek,
        '$_recoveryAadPrefix:${metadata.vaultId}',
      );
    } finally {
      kek.destroy();
    }
    return (
      metadata.copyWith(
        recoveryKey: wrapped,
        metadataVersion: metadata.metadataVersion + 1,
      ),
      recovery,
    );
  }

  static Future<Uint8List> seal({
    required Uint8List keyBytes,
    required Uint8List clearBytes,
    required List<int> aad,
  }) async {
    final algorithm = AesGcm.with256bits();
    final nonce = _randomBytes(12);
    final key = SecretKey(keyBytes);
    try {
      final box = await algorithm.encrypt(
        clearBytes,
        secretKey: key,
        nonce: nonce,
        aad: aad,
      );
      return Uint8List.fromList([
        ...box.nonce,
        ...box.cipherText,
        ...box.mac.bytes,
      ]);
    } finally {
      key.destroy();
    }
  }

  static Future<Uint8List> open({
    required Uint8List keyBytes,
    required Uint8List sealedBytes,
    required List<int> aad,
  }) async {
    if (sealedBytes.length < 12 + 16) {
      throw _cryptoError('Arquivo criptografado inválido.');
    }
    final nonce = sealedBytes.sublist(0, 12);
    final macStart = sealedBytes.length - 16;
    final cipherText = sealedBytes.sublist(12, macStart);
    final mac = sealedBytes.sublist(macStart);
    final algorithm = AesGcm.with256bits();
    final key = SecretKey(keyBytes);
    try {
      final clear = await algorithm.decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
        aad: aad,
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw _cryptoError(
        'Não foi possível descriptografar: senha ou arquivo inválido.',
      );
    } finally {
      key.destroy();
    }
  }

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    final bytes = Uint8List(length);
    for (var index = 0; index < length; index++) {
      bytes[index] = random.nextInt(256);
    }
    return bytes;
  }

  /// Blocks processed between event-loop yields during password key
  /// derivation. The package default (500) yields hundreds of times per
  /// derivation; on the web each yield costs a timer tick (clamped to ~4ms in
  /// the foreground and ~1s in background tabs), which made a slow machine's
  /// restore/unlock spinner look frozen for minutes. 4096 keeps the UI
  /// responsive with an order of magnitude fewer timer waits. Output is
  /// identical regardless of this scheduling value.
  static const int _argon2BlocksPerChunk = 4096;

  Future<SecretKey> _derivePasswordKey(
    String password,
    KdfParams params,
  ) async {
    if (!kIsWeb) {
      // Offload 64 MiB Argon2id derivation to a background isolate on native
      // platforms so unlocking never freezes the Android/iOS/desktop UI thread.
      final derived = await compute(_deriveArgon2idBytes, (
        password: password,
        salt: Uint8List.fromList(params.salt),
        memoryKib: params.memoryKib,
        iterations: params.iterations,
        parallelism: params.parallelism,
        hashLength: params.hashLength,
      ));
      return SecretKey(derived);
    }
    final algorithm = DartArgon2id(
      memory: params.memoryKib,
      iterations: params.iterations,
      parallelism: params.parallelism,
      hashLength: params.hashLength,
      blocksPerProcessingChunk: _argon2BlocksPerChunk,
    );
    final passwordBytes = utf8.encode(password);
    final passwordKey = SecretKey(passwordBytes);
    try {
      return await algorithm.deriveKey(
        secretKey: passwordKey,
        nonce: params.salt,
      );
    } finally {
      // Best effort: the String password itself cannot be wiped in Dart,
      // but the encoded copy used for derivation should not linger.
      passwordKey.destroy();
      passwordBytes.fillRange(0, passwordBytes.length, 0);
    }
  }

  Future<SecretKey> _deriveRecoveryKey(Uint8List recoveryBytes) async {
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final recoveryKey = SecretKey(recoveryBytes);
    try {
      return await hkdf.deriveKey(
        secretKey: recoveryKey,
        nonce: utf8.encode('forevernote-recovery-salt'),
        info: utf8.encode('forevernote:recovery:v1'),
      );
    } finally {
      // Call sites pass single-use byte lists (generated or just decoded
      // recovery keys); wipe them once the KEK exists.
      recoveryKey.destroy();
      recoveryBytes.fillRange(0, recoveryBytes.length, 0);
    }
  }

  Future<WrappedKey> _wrap(
    Uint8List masterKey,
    SecretKey kek,
    String aad,
  ) async {
    final nonce = _randomBytes(12);
    final box = await _aes.encrypt(
      masterKey,
      secretKey: kek,
      nonce: nonce,
      aad: utf8.encode(aad),
    );
    return WrappedKey.fromSecretBox(box);
  }

  Future<Uint8List> _unwrap(
    WrappedKey wrapped,
    SecretKey kek,
    String aad, {
    required String wrongSecretMessage,
  }) async {
    try {
      final clear = await _aes.decrypt(
        wrapped.toSecretBox(),
        secretKey: kek,
        aad: utf8.encode(aad),
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw VaultUnlockException(wrongSecretMessage);
    }
  }
}

typedef _Argon2idRequest = ({
  String password,
  Uint8List salt,
  int memoryKib,
  int iterations,
  int parallelism,
  int hashLength,
});

Future<Uint8List> _deriveArgon2idBytes(_Argon2idRequest request) async {
  final algorithm = DartArgon2id(
    memory: request.memoryKib,
    iterations: request.iterations,
    parallelism: request.parallelism,
    hashLength: request.hashLength,
  );
  final passwordBytes = utf8.encode(request.password);
  final passwordKey = SecretKey(passwordBytes);
  try {
    final derived = await algorithm.deriveKey(
      secretKey: passwordKey,
      nonce: request.salt,
    );
    try {
      return Uint8List.fromList(await derived.extractBytes());
    } finally {
      derived.destroy();
    }
  } finally {
    passwordKey.destroy();
    passwordBytes.fillRange(0, passwordBytes.length, 0);
  }
}
