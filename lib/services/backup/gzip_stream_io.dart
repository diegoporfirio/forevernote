import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../l10n/app_strings.dart';

/// Compresses [input] chunks with gzip without buffering the whole input.
Stream<List<int>> gzipCompressStream(Stream<List<int>> input, {int level = 6}) {
  late StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  ByteConversionSink? encoder;
  var closed = false;

  void closeController([Object? error, StackTrace? stackTrace]) {
    if (closed) {
      return;
    }
    closed = true;
    if (error != null) {
      controller.addError(error, stackTrace ?? StackTrace.current);
    }
    controller.close();
  }

  controller = StreamController<List<int>>(
    sync: true,
    onListen: () {
      final output = _ForwardSink(
        onData: (chunk) {
          if (!closed) {
            controller.add(chunk);
          }
        },
        onClose: closeController,
      );
      encoder = GZipCodec(level: level).encoder.startChunkedConversion(output);
      subscription = input.listen(
        (chunk) {
          if (closed) {
            return;
          }
          try {
            encoder!.add(chunk);
          } catch (error, stackTrace) {
            closeController(error, stackTrace);
            subscription?.cancel();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          closeController(error, stackTrace);
        },
        onDone: () {
          if (closed) {
            return;
          }
          try {
            encoder!.close();
          } catch (error, stackTrace) {
            closeController(error, stackTrace);
          }
        },
        cancelOnError: true,
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () async {
      closed = true;
      await subscription?.cancel();
    },
  );
  return controller.stream;
}

/// Decompresses gzip bytes while enforcing [maxOutputSize].
Future<Uint8List> gzipDecompressBytes(
  List<int> input, {
  required int maxOutputSize,
}) {
  return gzipDecompressStream(
    Stream<List<int>>.value(input),
    maxOutputSize: maxOutputSize,
  );
}

/// Decompresses a chunked gzip stream without holding the compressed or a
/// second decompressed copy in memory.
Future<Uint8List> gzipDecompressStream(
  Stream<List<int>> input, {
  required int maxOutputSize,
}) {
  final completer = Completer<Uint8List>();
  final builder = BytesBuilder(copy: false);
  var total = 0;
  var finished = false;
  StreamSubscription<List<int>>? subscription;
  ByteConversionSink? decoder;

  void fail(Object error, StackTrace stackTrace) {
    if (finished) {
      return;
    }
    finished = true;
    final cancel = subscription?.cancel();
    if (cancel != null) {
      unawaited(cancel);
    }
    if (!completer.isCompleted) {
      completer.completeError(error, stackTrace);
    }
  }

  void finish() {
    if (finished) {
      return;
    }
    finished = true;
    if (!completer.isCompleted) {
      completer.complete(builder.takeBytes());
    }
  }

  final output = _ForwardSink(
    onData: (chunk) {
      if (finished) {
        return;
      }
      total += chunk.length;
      if (total > maxOutputSize) {
        fail(
          FormatException(
            AppStrings.tr(
              'O backup excede o limite de tamanho permitido ({size} bytes).',
              args: {'size': maxOutputSize},
            ),
          ),
          StackTrace.current,
        );
        return;
      }
      builder.add(chunk);
    },
    onClose: finish,
  );

  try {
    decoder = GZipCodec().decoder.startChunkedConversion(output);
  } catch (error, stackTrace) {
    fail(error, stackTrace);
    return completer.future;
  }

  subscription = input.listen(
    (chunk) {
      if (finished) {
        return;
      }
      try {
        decoder!.add(chunk);
      } catch (error, stackTrace) {
        fail(error, stackTrace);
      }
    },
    onError: (Object error, StackTrace stackTrace) => fail(error, stackTrace),
    onDone: () {
      if (finished) {
        return;
      }
      try {
        decoder!.close();
      } catch (error, stackTrace) {
        fail(error, stackTrace);
      }
    },
    cancelOnError: true,
  );
  return completer.future;
}

/// Streaming variant of [gzipDecompressStream]: decompressed chunks are
/// forwarded as they are produced (with the same output cap enforced)
/// instead of being accumulated into one [Uint8List].
Stream<List<int>> gzipDecompressToStream(
  Stream<List<int>> input, {
  required int maxOutputSize,
}) {
  late StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  ByteConversionSink? decoder;
  var closed = false;
  var total = 0;

  void closeController([Object? error, StackTrace? stackTrace]) {
    if (closed) {
      return;
    }
    closed = true;
    if (error != null) {
      controller.addError(error, stackTrace ?? StackTrace.current);
    }
    controller.close();
  }

  controller = StreamController<List<int>>(
    sync: true,
    onListen: () {
      final output = _ForwardSink(
        onData: (chunk) {
          if (closed) {
            return;
          }
          total += chunk.length;
          if (total > maxOutputSize) {
            closeController(
              FormatException(
                AppStrings.tr(
                  'O backup excede o limite de tamanho permitido ({size} bytes).',
                  args: {'size': maxOutputSize},
                ),
              ),
              StackTrace.current,
            );
            subscription?.cancel();
            return;
          }
          controller.add(chunk);
        },
        onClose: closeController,
      );
      try {
        decoder = GZipCodec().decoder.startChunkedConversion(output);
      } catch (error, stackTrace) {
        closeController(error, stackTrace);
        return;
      }
      subscription = input.listen(
        (chunk) {
          if (closed) {
            return;
          }
          try {
            decoder!.add(chunk);
          } catch (error, stackTrace) {
            closeController(error, stackTrace);
            subscription?.cancel();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          closeController(error, stackTrace);
        },
        onDone: () {
          if (closed) {
            return;
          }
          try {
            decoder!.close();
          } catch (error, stackTrace) {
            closeController(error, stackTrace);
          }
        },
        cancelOnError: true,
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () async {
      closed = true;
      await subscription?.cancel();
      try {
        decoder?.close();
      } catch (_) {
        // The decoder is already torn down by the cancellation.
      }
    },
  );
  return controller.stream;
}

class _ForwardSink extends ByteConversionSink {
  _ForwardSink({required this.onData, required this.onClose});

  final void Function(List<int>) onData;
  final void Function() onClose;

  @override
  void add(List<int> chunk) {
    if (chunk.isEmpty) {
      return;
    }
    onData(Uint8List.fromList(chunk));
  }

  @override
  void addSlice(List<int> chunk, int start, int end, bool isLast) {
    if (end > start) {
      onData(Uint8List.fromList(chunk.sublist(start, end)));
    }
    if (isLast) {
      onClose();
    }
  }

  @override
  void close() => onClose();
}
