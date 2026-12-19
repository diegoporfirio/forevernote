import 'dart:async';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Web fallback: gzip encoding is buffered, while JSON generation remains
/// chunked before reaching this sink.
Stream<List<int>> gzipCompressStream(
  Stream<List<int>> input, {
  int level = 6,
}) async* {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in input) {
    builder.add(chunk);
  }
  final compressed = GZipEncoder().encodeBytes(
    builder.takeBytes(),
    level: level,
  );
  yield compressed;
}

/// Web fallback for decompressing bytes with the same decoded size limit.
Future<Uint8List> gzipDecompressBytes(
  List<int> input, {
  required int maxOutputSize,
}) async {
  return GZipDecoder().decodeBytes(
    input,
    verify: true,
    maxOutputSize: maxOutputSize,
  );
}

/// Web fallback: buffers compressed input and delegates to archive with the
/// decoded size limit enforced by the decoder.
Future<Uint8List> gzipDecompressStream(
  Stream<List<int>> input, {
  required int maxOutputSize,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in input) {
    builder.add(chunk);
  }
  return gzipDecompressBytes(builder.takeBytes(), maxOutputSize: maxOutputSize);
}
