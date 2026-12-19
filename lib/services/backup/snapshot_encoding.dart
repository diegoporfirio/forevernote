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
  late StreamController<List<int>> controller;
  controller = StreamController<List<int>>(
    sync: true,
    onListen: () {
      final writer = _ChunkedJsonWriter(
        controller,
        bufferSize,
        maxBytes: maxBytes,
        tooLarge: tooLarge,
      );
      try {
        writer.writeValue(value);
        writer.flush();
      } catch (error, stackTrace) {
        controller.addError(error, stackTrace);
      } finally {
        controller.close();
      }
    },
  );
  return controller.stream;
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
  _ChunkedJsonWriter(
    this._controller,
    this._bufferSize, {
    this.maxBytes,
    FormatException Function()? tooLarge,
  }) : _tooLarge =
           tooLarge ??
           (() => const FormatException('JSON payload exceeds size limit.'));

  final StreamController<List<int>> _controller;
  final int _bufferSize;
  final int? maxBytes;
  final FormatException Function() _tooLarge;
  final StringBuffer _buffer = StringBuffer();
  var _length = 0;
  var _totalBytes = 0;

  void writeValue(Object? value) {
    if (value == null || value is bool || value is num) {
      _writeRaw(jsonEncode(value));
      return;
    }
    if (value is String) {
      _writeRaw(jsonEncode(value));
      return;
    }
    if (value is Uint8List) {
      _writeBase64(value);
      return;
    }
    if (value is List) {
      _writeRaw('[');
      for (var index = 0; index < value.length; index++) {
        if (index > 0) {
          _writeRaw(',');
        }
        writeValue(value[index]);
      }
      _writeRaw(']');
      return;
    }
    if (value is Map) {
      _writeRaw('{');
      var first = true;
      for (final entry in value.entries) {
        if (!first) {
          _writeRaw(',');
        }
        first = false;
        _writeRaw(jsonEncode(entry.key.toString()));
        _writeRaw(':');
        writeValue(entry.value);
      }
      _writeRaw('}');
      return;
    }
    _writeRaw(jsonEncode(value.toString()));
  }

  void _writeRaw(String text) {
    _buffer.write(text);
    _length += text.length;
    if (_length >= _bufferSize) {
      flush();
    }
  }

  void _writeBase64(Uint8List bytes) {
    _writeRaw('"');
    // Keep chunks aligned to 3 bytes so each chunk encodes independently.
    const chunkSize = 3 * 1024;
    for (var offset = 0; offset < bytes.length; offset += chunkSize) {
      final end = offset + chunkSize < bytes.length
          ? offset + chunkSize
          : bytes.length;
      final chunk = Uint8List.sublistView(bytes, offset, end);
      _writeRaw(base64Encode(chunk));
    }
    _writeRaw('"');
  }

  void flush() {
    if (_length == 0) {
      return;
    }
    final text = _buffer.toString();
    _buffer.clear();
    _length = 0;
    final bytes = utf8.encode(text);
    _totalBytes += bytes.length;
    final limit = maxBytes;
    if (limit != null && _totalBytes > limit) {
      throw _tooLarge();
    }
    _controller.add(bytes);
  }
}
