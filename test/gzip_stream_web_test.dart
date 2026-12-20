@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/gzip_stream.dart';

Uint8List _bytes(int length) {
  final bytes = Uint8List(length);
  var state = 0x12345678;
  for (var index = 0; index < length; index++) {
    state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
    bytes[index] = (state >> 16) & 0xFF;
  }
  return bytes;
}

List<List<int>> _split(Uint8List bytes, int chunkSize) {
  return [
    for (var offset = 0; offset < bytes.length; offset += chunkSize)
      Uint8List.sublistView(
        bytes,
        offset,
        offset + chunkSize < bytes.length ? offset + chunkSize : bytes.length,
      ),
  ];
}

void main() {
  test('streams gzip compression and decompression in the browser', () async {
    final data = _bytes(220 * 1024);
    final compressed = BytesBuilder(copy: false);
    await for (final chunk in gzipCompressStream(
      Stream<List<int>>.fromIterable(_split(data, 4096)),
    )) {
      compressed.add(chunk);
    }
    final compressedBytes = compressed.takeBytes();
    expect(compressedBytes, isNotEmpty);

    final decompressed = await gzipDecompressStream(
      Stream<List<int>>.fromIterable(_split(compressedBytes, 997)),
      maxOutputSize: data.length,
    );
    expect(decompressed, data);

    await expectLater(
      gzipDecompressStream(
        Stream<List<int>>.value(compressedBytes),
        maxOutputSize: data.length - 1,
      ),
      throwsFormatException,
    );
    await expectLater(
      gzipDecompressStream(
        Stream<List<int>>.value(Uint8List.fromList([1, 2, 3])),
        maxOutputSize: data.length,
      ),
      throwsA(isA<FormatException>()),
    );
  });
}
