import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../l10n/app_strings.dart';

/// Compresses [input] chunks with gzip using the browser Compression Streams
/// API. The browser does not expose a compression-level option, so [level] is
/// accepted for parity with the native implementation.
Stream<List<int>> gzipCompressStream(Stream<List<int>> input, {int level = 6}) {
  return _gzipTransform(input, compress: true);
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

/// Decompresses a chunked gzip stream with the browser Decompression Streams
/// API, enforcing [maxOutputSize] as chunks arrive.
Future<Uint8List> gzipDecompressStream(
  Stream<List<int>> input, {
  required int maxOutputSize,
}) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in _gzipTransform(
    input,
    compress: false,
    maxOutputSize: maxOutputSize,
  )) {
    builder.add(chunk);
  }
  return builder.takeBytes();
}

/// Streaming variant of [gzipDecompressStream]: chunks are forwarded as
/// they are produced instead of being accumulated into one [Uint8List].
Stream<List<int>> gzipDecompressToStream(
  Stream<List<int>> input, {
  required int maxOutputSize,
}) {
  return _gzipTransform(input, compress: false, maxOutputSize: maxOutputSize);
}

Stream<List<int>> _gzipTransform(
  Stream<List<int>> input, {
  required bool compress,
  int? maxOutputSize,
}) {
  late StreamController<List<int>> controller;
  StreamSubscription<List<int>>? inputSubscription;
  web.ReadableStreamDefaultReader? reader;
  web.WritableStreamDefaultWriter? writer;
  final pending = <List<int>>[];
  var outputPaused = false;
  Completer<void>? resumeCompleter;
  var failed = false;
  var writing = false;
  var inputDone = false;
  var inputClosed = false;
  var readerDone = false;
  var outputTotal = 0;

  void completeResume() {
    final completer = resumeCompleter;
    resumeCompleter = null;
    completer?.complete();
  }

  Future<void> waitForOutputDemand() async {
    while (outputPaused && !failed) {
      final completer = resumeCompleter ??= Completer<void>();
      await completer.future;
    }
  }

  Future<void> fail(Object error, StackTrace stackTrace) async {
    if (failed) {
      return;
    }
    failed = true;
    completeResume();
    pending.clear();
    try {
      await inputSubscription?.cancel();
    } catch (_) {
      // Best effort cleanup; the original error is reported below.
    }
    try {
      final promise = reader?.cancel();
      if (promise != null) {
        await promise.toDart;
      }
    } catch (_) {
      // Best effort cleanup.
    }
    try {
      final promise = writer?.abort();
      if (promise != null) {
        await promise.toDart;
      }
    } catch (_) {
      // Best effort cleanup.
    }
    if (!controller.isClosed) {
      controller.addError(error, stackTrace);
      await controller.close();
    }
  }

  Future<void> finishIfDone() async {
    if (failed || controller.isClosed) {
      return;
    }
    if (inputClosed && readerDone) {
      await controller.close();
    }
  }

  Future<void> pumpWrites() async {
    if (writing || failed) {
      return;
    }
    writing = true;
    try {
      while (pending.isNotEmpty && !failed) {
        final chunk = pending.removeAt(0);
        if (chunk.isEmpty) {
          continue;
        }
        final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
        await writer!.write(bytes.toJS).toDart;
      }
      if (!failed && pending.isEmpty) {
        if (inputDone && !inputClosed) {
          await writer!.close().toDart;
          inputClosed = true;
          await finishIfDone();
        } else if (!inputDone) {
          inputSubscription?.resume();
        }
      }
    } catch (error, stackTrace) {
      await fail(error, stackTrace);
    } finally {
      writing = false;
      if (!failed && (pending.isNotEmpty || (inputDone && !inputClosed))) {
        scheduleMicrotask(() => unawaited(pumpWrites()));
      }
    }
  }

  Future<void> readLoop() async {
    try {
      while (!failed) {
        await waitForOutputDemand();
        if (failed) {
          break;
        }
        final result = await reader!.read().toDart;
        if (failed) {
          break;
        }
        if (result.done) {
          readerDone = true;
          break;
        }
        final value = result.value;
        if (value == null) {
          continue;
        }
        final bytes = (value as JSUint8Array).toDart;
        if (bytes.isEmpty) {
          continue;
        }
        if (maxOutputSize != null) {
          outputTotal += bytes.length;
          if (outputTotal > maxOutputSize) {
            throw FormatException(
              AppStrings.tr(
                'O backup excede o limite de tamanho permitido ({size} bytes).',
                args: {'size': maxOutputSize},
              ),
            );
          }
        }
        controller.add(bytes);
        // Give the consumer a chance to pause before reading the next chunk.
        await Future<void>.microtask(() {});
      }
    } catch (error, stackTrace) {
      await fail(error, stackTrace);
      return;
    }
    if (!failed) {
      readerDone = true;
      await finishIfDone();
    }
  }

  controller = StreamController<List<int>>(
    onListen: () {
      try {
        final web.ReadableStream readable;
        final web.WritableStream writable;
        if (compress) {
          final transform = web.CompressionStream('gzip');
          readable = transform.readable;
          writable = transform.writable;
        } else {
          final transform = web.DecompressionStream('gzip');
          readable = transform.readable;
          writable = transform.writable;
        }
        reader = readable.getReader() as web.ReadableStreamDefaultReader;
        writer = writable.getWriter();
        unawaited(readLoop());
        inputSubscription = input.listen(
          (chunk) {
            if (failed) {
              return;
            }
            pending.add(chunk);
            inputSubscription?.pause();
            unawaited(pumpWrites());
          },
          onError: (Object error, StackTrace stackTrace) {
            unawaited(fail(error, stackTrace));
          },
          onDone: () {
            inputDone = true;
            unawaited(pumpWrites());
          },
          cancelOnError: true,
        );
      } catch (error, stackTrace) {
        unawaited(fail(error, stackTrace));
      }
    },
    onPause: () {
      outputPaused = true;
      resumeCompleter ??= Completer<void>();
    },
    onResume: () {
      outputPaused = false;
      final completer = resumeCompleter;
      resumeCompleter = null;
      completer?.complete();
    },
    onCancel: () async {
      failed = true;
      completeResume();
      pending.clear();
      try {
        await inputSubscription?.cancel();
      } catch (_) {
        // Best effort cleanup on cancellation.
      }
      try {
        final promise = reader?.cancel();
        if (promise != null) {
          await promise.toDart;
        }
      } catch (_) {
        // Best effort cleanup on cancellation.
      }
      try {
        final promise = writer?.abort();
        if (promise != null) {
          await promise.toDart;
        }
      } catch (_) {
        // Best effort cleanup on cancellation.
      }
    },
  );
  return controller.stream;
}
