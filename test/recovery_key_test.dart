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
  });
}
