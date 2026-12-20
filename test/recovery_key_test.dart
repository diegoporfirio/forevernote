import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/recovery_key.dart';

void main() {
  group('RecoveryKey', () {
    test('round-trips 32 bytes', () {
      final bytes = Uint8List.fromList(
        List.generate(32, (index) => index * 7 % 256),
      );
      final encoded = RecoveryKey.encode(bytes);
      final decoded = RecoveryKey.decode(encoded);
      expect(decoded, bytes);
      expect(RecoveryKey.isValid(RecoveryKey.format(encoded)), isTrue);
    });

    test('normalizes hyphens, spaces, and ambiguous characters', () {
      final bytes = Uint8List.fromList(List.generate(32, (index) => index));
      final formatted = RecoveryKey.format(RecoveryKey.encode(bytes));
      final messy = formatted.toLowerCase().replaceAll('-', ' ');
      expect(RecoveryKey.decode(messy), bytes);
    });

    test('rejects invalid characters', () {
      expect(() => RecoveryKey.decode('ABCU'), throwsFormatException);
      expect(RecoveryKey.isValid('curta'), isFalse);
    });

    test('checksummed encoding round-trips and detects typos', () {
      final bytes = Uint8List.fromList(
        List.generate(32, (index) => (index * 13 + 5) % 256),
      );
      final encoded = RecoveryKey.encodeWithChecksum(bytes);
      expect(encoded.length, RecoveryKey.checksummedLength);
      expect(RecoveryKey.decode(encoded), bytes);
      expect(RecoveryKey.isValid(encoded), isTrue);
      expect(
        RecoveryKey.decode(RecoveryKey.format(encoded).toLowerCase()),
        bytes,
      );

      // Flip one body character to a different alphabet character.
      final replacement = encoded[10] == '0' ? '1' : '0';
      final tamperedBody =
          '${encoded.substring(0, 10)}$replacement${encoded.substring(11)}';
      expect(() => RecoveryKey.decode(tamperedBody), throwsFormatException);
      expect(RecoveryKey.isValid(tamperedBody), isFalse);

      // Flip the checksum character itself.
      final last = encoded.length - 1;
      final tamperedCheck =
          '${encoded.substring(0, last)}${encoded[last] == '0' ? '1' : '0'}';
      expect(() => RecoveryKey.decode(tamperedCheck), throwsFormatException);
    });

    test('legacy 52-character keys still decode', () {
      final bytes = Uint8List.fromList(
        List.generate(32, (index) => 255 - index * 3),
      );
      final legacy = RecoveryKey.encode(bytes);
      expect(legacy.length, RecoveryKey.encodedLength);
      expect(RecoveryKey.decode(legacy), bytes);
      expect(RecoveryKey.decode(RecoveryKey.format(legacy)), bytes);
    });
  });
}
