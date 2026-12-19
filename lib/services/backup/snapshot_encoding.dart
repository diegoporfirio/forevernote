import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'gzip_stream.dart';
import 'snapshot_document.dart';

/// Encodes [value] as UTF-8 JSON chunks without materialising the whole JSON
/// string or byte array. Raw [Uint8List] values (attachment/media bytes) are
/// Base64-encoded in bounded chunks directly into the JSON stream.
Stream<List<int>> jsonUtf8ChunkStream(
  Object? value, {
  int bufferSize = 64 * 1024,
  int? maxBytes,
  FormatException Function()? tooLarge,
}) {
  return Stream.fromIterable(
    _jsonUtf8Chunks(
      value,
      bufferSize: bufferSize,
      maxBytes: maxBytes,
      tooLarge:
          tooLarge ??
          (() => const FormatException('JSON payload exceeds size limit.')),
    ),
  );
}

Iterable<List<int>> _jsonUtf8Chunks(
  Object? value, {
  required int bufferSize,
  required int? maxBytes,
  required FormatException Function() tooLarge,
}) sync* {
  final writer = _ChunkedJsonWriter(
    bufferSize,
    maxBytes: maxBytes,
    tooLarge: tooLarge,
  );
  yield* writer.writeValue(value);
  yield* writer.flush();
}

/// Streams the snapshot JSON bytes while enforcing [maxDecodedBytes].
Stream<List<int>> snapshotJsonChunkStream(
  SnapshotDocument document, {
  required int maxDecodedBytes,
  required FormatException Function() tooLarge,
  int bufferSize = 64 * 1024,
}) {
  return jsonUtf8ChunkStream(
    document.toStreamableJson(),
    bufferSize: bufferSize,
    maxBytes: maxDecodedBytes,
    tooLarge: tooLarge,
  );
}

/// Compresses a snapshot document to gzip bytes while enforcing the decoded
/// JSON size limit on the streamed bytes.
Future<Uint8List> gzipSnapshotDocument(
  SnapshotDocument document, {
  required int maxDecodedBytes,
  required FormatException Function() tooLarge,
  int bufferSize = 64 * 1024,
}) async {
  final jsonStream = snapshotJsonChunkStream(
    document,
    maxDecodedBytes: maxDecodedBytes,
    tooLarge: tooLarge,
    bufferSize: bufferSize,
  );
  final builder = BytesBuilder(copy: false);
  await for (final chunk in gzipCompressStream(jsonStream)) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

class _ChunkedJsonWriter {
  _ChunkedJsonWriter(this._bufferSize, {this.maxBytes, required this.tooLarge});

  final int _bufferSize;
  final int? maxBytes;
  final FormatException Function() tooLarge;
  final StringBuffer _buffer = StringBuffer();
  var _length = 0;
  var _totalBytes = 0;

  Iterable<List<int>> writeValue(Object? value) sync* {
    if (value == null || value is bool || value is num || value is String) {
      _append(jsonEncode(value));
      yield* _flushIfNeeded();
      return;
    }
    if (value is Uint8List) {
      yield* _writeBase64(value);
      return;
    }
    if (value is List) {
      _append('[');
      yield* _flushIfNeeded();
      for (var index = 0; index < value.length; index++) {
        if (index > 0) {
          _append(',');
          yield* _flushIfNeeded();
        }
        yield* writeValue(value[index]);
      }
      _append(']');
      yield* _flushIfNeeded();
      return;
    }
    if (value is Map) {
      _append('{');
      yield* _flushIfNeeded();
      var first = true;
      for (final entry in value.entries) {
        if (!first) {
          _append(',');
          yield* _flushIfNeeded();
        }
        first = false;
        _append(jsonEncode(entry.key.toString()));
        _append(':');
        yield* _flushIfNeeded();
        yield* writeValue(entry.value);
      }
      _append('}');
      yield* _flushIfNeeded();
      return;
    }
    _append(jsonEncode(value.toString()));
    yield* _flushIfNeeded();
  }

  void _append(String text) {
    _buffer.write(text);
    _length += text.length;
  }

  Iterable<List<int>> _flushIfNeeded() sync* {
    if (_length >= _bufferSize) {
      yield _flush();
    }
  }

  Iterable<List<int>> _writeBase64(Uint8List bytes) sync* {
    _append('"');
    yield* _flushIfNeeded();
    // Keep chunks aligned to 3 bytes so each chunk encodes independently.
    const chunkSize = 3 * 1024;
    for (var offset = 0; offset < bytes.length; offset += chunkSize) {
      final end = offset + chunkSize < bytes.length
          ? offset + chunkSize
          : bytes.length;
      final chunk = Uint8List.sublistView(bytes, offset, end);
      _append(base64Encode(chunk));
      yield* _flushIfNeeded();
    }
    _append('"');
    yield* _flushIfNeeded();
  }

  List<int> _flush() {
    if (_length == 0) {
      return const <int>[];
    }
    final text = _buffer.toString();
    _buffer.clear();
    _length = 0;
    final bytes = utf8.encode(text);
    _totalBytes += bytes.length;
    final limit = maxBytes;
    if (limit != null && _totalBytes > limit) {
      throw tooLarge();
    }
    return bytes;
  }

  Iterable<List<int>> flush() sync* {
    if (_length > 0) {
      yield _flush();
    }
  }
}
