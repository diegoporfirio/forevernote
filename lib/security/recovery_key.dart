import 'dart:typed_data';

import '../l10n/app_strings.dart';

/// Crockford Base32 encoding used for the recovery key.
///
/// The key has 256 bits and is displayed in groups of 4 characters, for example
/// `7Q4M-...`. The format tolerates hyphens, spaces, and common confusions
/// (`O` → `0`, `I`/`L` → `1`).
///
/// Newly generated keys append one checksum character to the 52-character
/// body (53 total), so a transcription typo is detected locally instead of
/// surfacing as a generic unwrap failure. [decode] still accepts the
/// legacy 52-character form printed by older versions, keeping existing
/// recovery keys working.
class RecoveryKey {
  const RecoveryKey._();

  static const String alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const int byteLength = 32;

  /// Characters in the plain (legacy) encoding of a 32-byte key:
  /// ceil(256 / 5) = 52, the last carrying a single significant bit.
  static const int encodedLength = 52;

  /// Characters in the checksummed encoding: body + one checksum char.
  static const int checksummedLength = encodedLength + 1;

  /// [encode] plus a trailing checksum character. Use for every newly
  /// generated recovery key.
  static String encodeWithChecksum(List<int> bytes) {
    final body = encode(bytes);
    return '$body${alphabet[_checksumIndex(body)]}';
  }

  /// Position-sensitive rolling checksum over the body characters. Every
  /// single-character substitution changes the result (the multiplier is
  /// coprime with the alphabet size), so the common transcription typo is
  /// caught before key derivation; rare multi-character collisions still
  /// fall through to the AES-GCM unwrap, which is authoritative.
  static int _checksumIndex(String body) {
    var hash = 0;
    for (final unit in body.codeUnits) {
      final value = alphabet.indexOf(String.fromCharCode(unit));
      hash = (hash * 31 + value + 1) % 32;
    }
    return hash;
  }

  static String encode(List<int> bytes) {
    if (bytes.isEmpty) {
      return '';
    }
    final buffer = StringBuffer();
    int accumulator = 0;
    int bits = 0;
    for (final byte in bytes) {
      accumulator = (accumulator << 8) | (byte & 0xFF);
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        buffer.write(alphabet[(accumulator >> bits) & 31]);
      }
    }
    if (bits > 0) {
      buffer.write(alphabet[(accumulator << (5 - bits)) & 31]);
    }
    return buffer.toString();
  }

  static Uint8List decode(String input) {
    final normalized = normalize(input);
    if (normalized.isEmpty) {
      throw FormatException(AppStrings.tr('Chave de recuperação vazia.'));
    }
    var body = normalized;
    if (normalized.length == checksummedLength) {
      final expected =
          alphabet[_checksumIndex(normalized.substring(0, encodedLength))];
      if (normalized[encodedLength] != expected) {
        throw FormatException(
          AppStrings.tr('Dígito verificador da chave de recuperação inválido.'),
        );
      }
      body = normalized.substring(0, encodedLength);
    }
    final bytes = <int>[];
    int accumulator = 0;
    int bits = 0;
    for (final unit in body.codeUnits) {
      final value = alphabet.indexOf(String.fromCharCode(unit));
      if (value < 0) {
        throw FormatException(
          AppStrings.tr(
            'Caractere inválido na chave: {char}',
            args: {'char': String.fromCharCode(unit)},
          ),
        );
      }
      accumulator = (accumulator << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add((accumulator >> bits) & 0xFF);
      }
    }
    return Uint8List.fromList(bytes);
  }

  /// Removes hyphens/spaces and applies the Crockford substitutions.
  static String normalize(String input) {
    final upper = input.toUpperCase().replaceAll(RegExp(r'[^0-9A-Z]'), '');
    return upper.replaceAll('O', '0').replaceAll('I', '1').replaceAll('L', '1');
  }

  /// Formats the key in groups of four characters.
  static String format(String raw) {
    final normalized = normalize(raw);
    final buffer = StringBuffer();
    for (var index = 0; index < normalized.length; index += 4) {
      if (index > 0) {
        buffer.write('-');
      }
      buffer.write(
        normalized.substring(
          index,
          index + 4 > normalized.length ? normalized.length : index + 4,
        ),
      );
    }
    return buffer.toString();
  }

  static bool isValid(String input) {
    try {
      return decode(input).length == byteLength;
    } on FormatException {
      return false;
    }
  }
}
