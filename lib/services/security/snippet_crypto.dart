import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../l10n/app_strings.dart';
import '../../security/password_policy.dart';

class SnippetException implements Exception {
  const SnippetException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Encrypted text embedded in a note.
///
/// The password is never stored. Each snippet carries its own Argon2id salt
/// and AES-256-GCM nonce, so two snippets can use different passwords.
class EncryptedSnippetPayload {
  const EncryptedSnippetPayload({
    required this.version,
    required this.hint,
    required this.salt,
    required this.memoryKib,
    required this.iterations,
    required this.parallelism,
    required this.nonce,
    required this.cipherText,
    required this.mac,
  });

  static const int currentVersion = 1;
  static const int maxHintLength = 120;
  static const int maxCipherTextBytes = 1024 * 1024;

  final int version;
  final String hint;
  final Uint8List salt;
  final int memoryKib;
  final int iterations;
  final int parallelism;
  final Uint8List nonce;
  final Uint8List cipherText;
  final Uint8List mac;

  Map<String, dynamic> toJson() => {
    'v': version,
    'hint': hint,
    'salt': base64Encode(salt),
    'memoryKib': memoryKib,
    'iterations': iterations,
    'parallelism': parallelism,
    'nonce': base64Encode(nonce),
    'cipherText': base64Encode(cipherText),
    'mac': base64Encode(mac),
  };

  factory EncryptedSnippetPayload.fromJson(Map<String, dynamic> json) {
    final version = json['v'];
    if (version != currentVersion) {
      throw SnippetException(
        AppStrings.tr('Versão de texto criptografado não suportada.'),
      );
    }
    final salt = _decode(json['salt']);
    final nonce = _decode(json['nonce']);
    final cipherText = _decode(json['cipherText']);
    final mac = _decode(json['mac']);
    final memoryKib = json['memoryKib'];
    final iterations = json['iterations'];
    final parallelism = json['parallelism'];
    final hint = (json['hint'] as String? ?? '').trim();

    if (salt.length < 16 ||
        salt.length > 64 ||
        nonce.length != 12 ||
        mac.length != 16 ||
        cipherText.isEmpty ||
        cipherText.length > maxCipherTextBytes ||
        memoryKib is! int ||
        // Floors mirror the vault KDF policy: snippets this app writes
        // always use 64 MiB / 3 iterations, so weaker parameters in a
        // payload are a downgrade attempt, not legacy data.
        memoryKib < 16 * 1024 ||
        memoryKib > 128 * 1024 ||
        iterations is! int ||
        iterations < 2 ||
        iterations > 5 ||
        parallelism is! int ||
        parallelism < 1 ||
        parallelism > 4 ||
        hint.length > maxHintLength) {
      throw SnippetException(
        AppStrings.tr('Texto criptografado inválido ou corrompido.'),
      );
    }

    return EncryptedSnippetPayload(
      version: version,
      hint: hint,
      salt: salt,
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      nonce: nonce,
      cipherText: cipherText,
      mac: mac,
    );
  }

  static Uint8List _decode(Object? value) {
    if (value is! String || value.isEmpty) {
      throw SnippetException(
        AppStrings.tr('Texto criptografado inválido ou corrompido.'),
      );
    }
    try {
      return Uint8List.fromList(base64Decode(value));
    } on FormatException {
      throw SnippetException(
        AppStrings.tr('Texto criptografado inválido ou corrompido.'),
      );
    }
  }
}

class SnippetCrypto {
  SnippetCrypto({
    this.memoryKib = 64 * 1024,
    this.iterations = 3,
    this.parallelism = 1,
  }) {
    // Snippets written by this instance must always pass the payload
    // bounds checked on decrypt (see EncryptedSnippetPayload.fromJson).
    if (memoryKib < 16 * 1024 ||
        memoryKib > 128 * 1024 ||
        iterations < 2 ||
        iterations > 5 ||
        parallelism < 1 ||
        parallelism > 4) {
      throw ArgumentError(
        'Parâmetros de KDF fora dos limites aceitos pelo trecho criptografado.',
      );
    }
  }

  final int memoryKib;
  final int iterations;
  final int parallelism;

  static const int _saltLength = 16;
  static const int _nonceLength = 12;
  static const int _hashLength = 32;

  Future<EncryptedSnippetPayload> encrypt({
    required String text,
    required String password,
    String hint = '',
  }) async {
    // New snippets require a real password; decrypting legacy snippets
    // encrypted with shorter passwords keeps working (see decrypt).
    final policyError = PasswordPolicy.validateNewPassword(
      password,
      minLengthMessage:
          'Use uma senha com pelo menos 12 caracteres para criptografar.',
    );
    if (policyError != null) {
      throw SnippetException(policyError);
    }
    if (text.isEmpty) {
      throw SnippetException(
        AppStrings.tr('Selecione um texto para criptografar.'),
      );
    }
    final clearBytes = utf8.encode(text);
    if (clearBytes.length > EncryptedSnippetPayload.maxCipherTextBytes) {
      throw SnippetException(
        AppStrings.tr(
          'O trecho é grande demais para ser criptografado (limite de 1 MB).',
        ),
      );
    }
    final safeHint = hint.trim();
    if (safeHint.length > EncryptedSnippetPayload.maxHintLength) {
      throw SnippetException(
        AppStrings.tr('A dica é longa demais (limite de 120 caracteres).'),
      );
    }
    final salt = _randomBytes(_saltLength);
    final nonce = _randomBytes(_nonceLength);
    final key = await _derive(
      password,
      salt,
      memoryKib,
      iterations,
      parallelism,
    );
    final SecretBox box;
    try {
      box = await AesGcm.with256bits().encrypt(
        clearBytes,
        secretKey: key,
        nonce: nonce,
        aad: _aad(safeHint),
      );
    } finally {
      key.destroy();
      clearBytes.fillRange(0, clearBytes.length, 0);
    }
    return EncryptedSnippetPayload(
      version: EncryptedSnippetPayload.currentVersion,
      hint: safeHint,
      salt: salt,
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      nonce: nonce,
      cipherText: Uint8List.fromList(box.cipherText),
      mac: Uint8List.fromList(box.mac.bytes),
    );
  }

  Future<String> decrypt({
    required EncryptedSnippetPayload payload,
    required String password,
  }) async {
    if (password.trim().isEmpty) {
      throw SnippetException(
        AppStrings.tr('Informe a senha do texto criptografado.'),
      );
    }
    final key = await _derive(
      password,
      payload.salt,
      payload.memoryKib,
      payload.iterations,
      payload.parallelism,
    );
    try {
      final clear = await AesGcm.with256bits().decrypt(
        SecretBox(
          payload.cipherText,
          nonce: payload.nonce,
          mac: Mac(payload.mac),
        ),
        secretKey: key,
        aad: _aad(payload.hint),
      );
      try {
        return utf8.decode(clear);
      } finally {
        clear.fillRange(0, clear.length, 0);
      }
    } on SecretBoxAuthenticationError {
      throw SnippetException(
        AppStrings.tr('Senha incorreta ou texto criptografado corrompido.'),
      );
    } on FormatException {
      throw SnippetException(
        AppStrings.tr('Senha incorreta ou texto criptografado corrompido.'),
      );
    } finally {
      key.destroy();
    }
  }

  Future<SecretKey> _derive(
    String password,
    Uint8List salt,
    int memory,
    int rounds,
    int parallel,
  ) async {
    final passwordBytes = utf8.encode(password);
    final passwordKey = SecretKey(passwordBytes);
    try {
      return await Argon2id(
        memory: memory,
        iterations: rounds,
        parallelism: parallel,
        hashLength: _hashLength,
      ).deriveKey(secretKey: passwordKey, nonce: salt);
    } finally {
      passwordKey.destroy();
      passwordBytes.fillRange(0, passwordBytes.length, 0);
    }
  }

  static List<int> _aad(String hint) =>
      utf8.encode('forevernote:snippet:v1:$hint');

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    final bytes = Uint8List(length);
    for (var index = 0; index < length; index++) {
      bytes[index] = random.nextInt(256);
    }
    return bytes;
  }
}
