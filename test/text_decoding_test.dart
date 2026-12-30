import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/text_decoding.dart';

void main() {
  test('decodes UTF-8 with and without BOM', () {
    expect(decodeTextBytes(Uint8List.fromList(utf8.encode('olá'))), 'olá');
    expect(
      decodeTextBytes(
        Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('olá')]),
      ),
      'olá',
    );
  });

  test('decodes UTF-16 LE and BE with BOM', () {
    Uint8List utf16(String value, {required bool littleEndian}) {
      final bytes = <int>[
        if (littleEndian) 0xFF else 0xFE,
        if (littleEndian) 0xFE else 0xFF,
      ];
      for (final unit in value.codeUnits) {
        if (littleEndian) {
          bytes
            ..add(unit & 0xFF)
            ..add(unit >> 8);
        } else {
          bytes
            ..add(unit >> 8)
            ..add(unit & 0xFF);
        }
      }
      return Uint8List.fromList(bytes);
    }

    expect(decodeTextBytes(utf16('Olá', littleEndian: true)), 'Olá');
    expect(decodeTextBytes(utf16('Olá', littleEndian: false)), 'Olá');
  });

  test('falls back to Latin-1 for invalid UTF-8', () {
    final latin1Bytes = Uint8List.fromList(latin1.encode('café ç'));
    expect(decodeTextBytes(latin1Bytes), 'café ç');
    expect(decodeTextBytes(Uint8List(0)), '');
  });
}
