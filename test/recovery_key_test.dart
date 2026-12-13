import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/security/recovery_key.dart';

void main() {
  group('RecoveryKey', () {
    test('faz round-trip de 32 bytes', () {
      final bytes = Uint8List.fromList(
        List.generate(32, (index) => index * 7 % 256),
      );
      final encoded = RecoveryKey.encode(bytes);
      final decoded = RecoveryKey.decode(encoded);
      expect(decoded, bytes);
      expect(RecoveryKey.isValid(RecoveryKey.format(encoded)), isTrue);
    });

    test('normaliza hífens, espaços e caracteres ambíguos', () {
      final bytes = Uint8List.fromList(List.generate(32, (index) => index));
      final formatted = RecoveryKey.format(RecoveryKey.encode(bytes));
      final messy = formatted.toLowerCase().replaceAll('-', ' ');
      expect(RecoveryKey.decode(messy), bytes);
    });

    test('rejeita caracteres inválidos', () {
      expect(() => RecoveryKey.decode('ABCU'), throwsFormatException);
      expect(RecoveryKey.isValid('curta'), isFalse);
    });
  });
}
