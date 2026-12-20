import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

class _DigestResultSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// Incrementally computes SHA-256 while a byte stream is consumed.
class StreamDigest {
  StreamDigest() {
    _sink = sha256.startChunkedConversion(_result);
  }

  final _DigestResultSink _result = _DigestResultSink();
  late final ByteConversionSink _sink;

  void add(List<int> chunk) => _sink.add(chunk);

  void close() => _sink.close();

  String get sha256Hex {
    final digest = _result.value;
    if (digest == null) {
      throw StateError('Stream digest has not been finalized.');
    }
    return digest.toString();
  }

  /// Returns a transformer that feeds every chunk into this digest and
  /// finalizes it when the upstream stream completes.
  StreamTransformer<List<int>, List<int>> transformer() {
    return StreamTransformer<List<int>, List<int>>.fromHandlers(
      handleData: (chunk, sink) {
        add(chunk);
        sink.add(chunk);
      },
      handleError: (error, stackTrace, sink) {
        sink.addError(error, stackTrace);
      },
      handleDone: (sink) {
        close();
        sink.close();
      },
    );
  }
}
