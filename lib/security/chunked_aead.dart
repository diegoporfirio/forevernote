import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../l10n/app_strings.dart';
import 'vault_models.dart';

/// Chunked AES-256-GCM used by backup format v2.
///
/// Each frame contains a big-endian uint32 plaintext length, the ciphertext
/// and the 16-byte GCM tag. Chunk nonces are derived from a random base nonce
/// and the frame index; the associated data binds the caller's base AAD, the
/// frame index and whether the frame is the final one. That makes truncation,
/// reordering and appending detectable without buffering the whole payload.
class ChunkedAead {
  const ChunkedAead._();

  static const int nonceBytes = 12;
  static const int tagBytes = 16;
  static const int defaultChunkSize = 256 * 1024;

  static Future<void> encryptStream({
    required Stream<List<int>> input,
    required Uint8List keyBytes,
    required List<int> baseAad,
    required Sink<List<int>> output,
    int chunkSize = defaultChunkSize,
  }) async {
    await for (final chunk in encryptToStream(
      input: input,
      keyBytes: keyBytes,
      baseAad: baseAad,
      chunkSize: chunkSize,
    )) {
      output.add(chunk);
    }
  }

  /// Emits the base nonce followed by authenticated frames as the input is
  /// consumed. The generator respects listener backpressure.
  /// The base nonce is always generated internally with secure randomness;
  /// callers must never supply one (reuse under the same key would be
  /// catastrophic for GCM).
  static Stream<List<int>> encryptToStream({
    required Stream<List<int>> input,
    required Uint8List keyBytes,
    required List<int> baseAad,
    int chunkSize = defaultChunkSize,
  }) async* {
    if (chunkSize <= 0) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
    }
    final algorithm = AesGcm.with256bits();
    final secretKey = SecretKey(keyBytes);
    try {
      final baseNonce = _randomBytes(nonceBytes);
      yield Uint8List.fromList(baseNonce);

      var index = 0;
      final buffer = Uint8List(chunkSize);
      var buffered = 0;

      Future<Uint8List> buildFrame(Uint8List chunk, bool isFinal) async {
        final frameIndex = index++;
        final box = await algorithm.encrypt(
          chunk,
          secretKey: secretKey,
          nonce: _nonceFor(baseNonce, frameIndex),
          aad: _aadForChunk(baseAad, frameIndex, isFinal),
        );
        final length = ByteData(4)..setUint32(0, chunk.length, Endian.big);
        final frame = BytesBuilder(copy: false)
          ..add(length.buffer.asUint8List())
          ..add(box.cipherText)
          ..add(box.mac.bytes);
        return frame.takeBytes();
      }

      await for (final incoming in input) {
        if (incoming.isEmpty) {
          continue;
        }
        var offset = 0;
        while (offset < incoming.length) {
          // Keep at least 1 byte buffered until EOF so we always know whether
          // a full chunk is the final frame or followed by more bytes.
          if (buffered == chunkSize) {
            yield await buildFrame(Uint8List.fromList(buffer), false);
            buffered = 0;
          }
          final space = chunkSize - buffered;
          final take = min(space, incoming.length - offset);
          buffer.setRange(buffered, buffered + take, incoming, offset);
          buffered += take;
          offset += take;
        }
      }
      yield await buildFrame(
        Uint8List.fromList(buffer.sublist(0, buffered)),
        true,
      );
    } finally {
      secretKey.destroy();
    }
  }

  static Stream<List<int>> decryptStream({
    required Stream<List<int>> input,
    required Uint8List keyBytes,
    required List<int> baseAad,
    int chunkSize = defaultChunkSize,
  }) async* {
    if (chunkSize <= 0) {
      throw ArgumentError.value(chunkSize, 'chunkSize', 'must be positive');
    }
    final reader = _StreamByteReader(input);
    SecretKey? secretKey;
    try {
      final baseNonce = await reader.readExact(nonceBytes);
      if (baseNonce == null) {
        throw _formatError();
      }
      final algorithm = AesGcm.with256bits();
      secretKey = SecretKey(keyBytes);
      var index = 0;
      var sawFinal = false;
      while (!sawFinal) {
        final lengthBytes = await reader.readExact(4);
        if (lengthBytes == null) {
          if (index == 0) {
            throw _formatError();
          }
          break;
        }
        final plainLength = ByteData.sublistView(lengthBytes)
            .getUint32(0, Endian.big);
        if (plainLength > chunkSize) {
          throw _formatError();
        }
        final body = await reader.readExact(plainLength + tagBytes);
        if (body == null) {
          throw _formatError();
        }
        final isFinal = !await reader.hasMore();
        if (!isFinal && plainLength != chunkSize) {
          throw _formatError();
        }
        final cipherText = Uint8List.sublistView(body, 0, plainLength);
        final macBytes = Uint8List.sublistView(
          body,
          plainLength,
          plainLength + tagBytes,
        );
        List<int> clear;
        try {
          clear = await algorithm.decrypt(
            SecretBox(
              cipherText,
              nonce: _nonceFor(baseNonce, index),
              mac: Mac(macBytes),
            ),
            secretKey: secretKey,
            aad: _aadForChunk(baseAad, index, isFinal),
          );
        } on SecretBoxAuthenticationError {
          throw _decryptError();
        }
        if (clear.isNotEmpty) {
          yield clear;
        }
        index++;
        if (isFinal) {
          sawFinal = true;
        }
      }
      if (index == 0) {
        throw _formatError();
      }
    } finally {
      secretKey?.destroy();
      await reader.cancel();
    }
  }

  static Uint8List _nonceFor(Uint8List baseNonce, int index) {
    if (index < 0 || index > 0xFFFFFFFF) {
      throw _formatError();
    }
    final nonce = Uint8List.fromList(baseNonce);
    nonce[nonce.length - 4] ^= (index >> 24) & 0xFF;
    nonce[nonce.length - 3] ^= (index >> 16) & 0xFF;
    nonce[nonce.length - 2] ^= (index >> 8) & 0xFF;
    nonce[nonce.length - 1] ^= index & 0xFF;
    return nonce;
  }

  static Uint8List _aadForChunk(List<int> baseAad, int index, bool isFinal) {
    final suffix = _ascii(':chunk:$index:${isFinal ? 'f' : 'n'}');
    final aad = Uint8List(baseAad.length + suffix.length);
    aad.setRange(0, baseAad.length, baseAad);
    aad.setRange(baseAad.length, aad.length, suffix);
    return aad;
  }

  static Uint8List _ascii(String text) {
    final bytes = Uint8List(text.length);
    for (var i = 0; i < text.length; i++) {
      bytes[i] = text.codeUnitAt(i);
    }
    return bytes;
  }

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    final bytes = Uint8List(length);
    for (var index = 0; index < length; index++) {
      bytes[index] = random.nextInt(256);
    }
    return bytes;
  }

  static VaultUnlockException _decryptError() {
    return VaultUnlockException(
      AppStrings.tr(
        'Não foi possível descriptografar: senha ou arquivo inválido.',
      ),
    );
  }

  static FormatException _formatError() {
    return FormatException(
      AppStrings.tr('Arquivo de backup muito curto ou corrompido.'),
    );
  }
}

class _StreamByteReader {
  _StreamByteReader(Stream<List<int>> input)
    : _iterator = StreamIterator(input);

  final StreamIterator<List<int>> _iterator;
  List<int>? _chunk;
  var _offset = 0;

  Future<bool> _ensureChunk() async {
    while (_chunk == null || _offset >= _chunk!.length) {
      if (!await _iterator.moveNext()) {
        _chunk = null;
        _offset = 0;
        return false;
      }
      _chunk = _iterator.current;
      _offset = 0;
    }
    return true;
  }

  Future<bool> hasMore() => _ensureChunk();

  /// Reads exactly [length] bytes. Returns null only if called at EOF with no
  /// bytes available; partial reads throw a format error.
  Future<Uint8List?> readExact(int length) async {
    if (length == 0) {
      return Uint8List(0);
    }
    if (!await _ensureChunk()) {
      return null;
    }
    final result = Uint8List(length);
    var filled = 0;
    while (filled < length) {
      if (_chunk == null || _offset >= _chunk!.length) {
        if (!await _ensureChunk()) {
          throw ChunkedAead._formatError();
        }
      }
      final available = _chunk!.length - _offset;
      final take = min(available, length - filled);
      result.setRange(filled, filled + take, _chunk!, _offset);
      filled += take;
      _offset += take;
      if (_chunk != null && _offset >= _chunk!.length) {
        _chunk = null;
        _offset = 0;
      }
    }
    return result;
  }

  Future<void> cancel() => _iterator.cancel();
}
