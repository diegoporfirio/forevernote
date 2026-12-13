import 'dart:typed_data';

import '../l10n/app_strings.dart';

/// Crockford Base32 encoding used for the recovery key.
///
/// The key has 256 bits and is displayed in groups of 4 characters, for example
/// `7Q4M-...`. The format tolerates hyphens, spaces, and common confusions
/// (`O` → `0`, `I`/`L` → `1`).
class RecoveryKey {
  const RecoveryKey._();

  static const String alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const int byteLength = 32;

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
    final bytes = <int>[];
    int accumulator = 0;
    int bits = 0;
    for (final unit in normalized.codeUnits) {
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
