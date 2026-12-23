import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../l10n/app_strings.dart';
import '../../security/chunked_aead.dart';

/// Encrypted content-addressed blob stored in the Drive `blobs/` folder.
///
/// Format: `"FNBL"` magic + version (1 byte) + [ChunkedAead] frames. The AAD
/// binds the vault ID and the SHA-256 of the plaintext, so a blob from another
/// vault or a swapped/tampered blob fails authentication before its hash is
/// even checked.
class SyncBlobFile {
  const SyncBlobFile._();

  static const List<int> magic = [0x46, 0x4E, 0x42, 0x4C]; // FNBL
  static const int currentVersion = 1;
  static const int defaultMaxBlobBytes = 512 * 1024 * 1024;

  static String fileNameFor(String sha256Hex) => 'blob_$sha256Hex.fnb';

  /// Exact sealed size for [plaintextLength] bytes of blob input.
  ///
  /// Format: 5-byte header + 12-byte base nonce + chunked AES-GCM frames
  /// (4-byte length + 16-byte GCM tag per frame). Knowing the size ahead of
  /// time lets the uploader report byte-accurate progress.
  static int sealedLength(
    int plaintextLength, {
    int chunkSize = ChunkedAead.defaultChunkSize,
  }) {
    if (plaintextLength < 0) {
      throw ArgumentError.value(
        plaintextLength,
        'plaintextLength',
        'must not be negative',
      );
    }
    final frames = plaintextLength <= chunkSize
        ? 1
        : (plaintextLength + chunkSize - 1) ~/ chunkSize;
    return 5 +
        ChunkedAead.nonceBytes +
        plaintextLength +
        frames * (4 + ChunkedAead.tagBytes);
  }

  static List<int> _aad(String vaultId, String sha256Hex) =>
      utf8.encode('forevernote:blob:v1:$vaultId:$sha256Hex');

  static Stream<List<int>> sealStream({
    required Stream<List<int>> input,
    required Uint8List masterKey,
    required String vaultId,
    required String sha256Hex,
  }) async* {
    yield Uint8List.fromList([...magic, currentVersion]);
    yield* ChunkedAead.encryptToStream(
      input: input,
      keyBytes: masterKey,
      baseAad: _aad(vaultId, sha256Hex),
    );
  }

  /// Decrypts and verifies a blob, returning its plaintext bytes.
  static Future<Uint8List> decryptToBytes(
    Stream<List<int>> input, {
    required Uint8List masterKey,
    required String vaultId,
    required String sha256Hex,
    int maxBytes = defaultMaxBlobBytes,
  }) async {
    final iterator = StreamIterator(input);
    final prefix = BytesBuilder(copy: false);
    try {
      while (prefix.length < magic.length + 1) {
        if (!await iterator.moveNext()) {
          throw _invalid();
        }
        prefix.add(iterator.current);
      }
      final head = prefix.takeBytes();
      for (var index = 0; index < magic.length; index++) {
        if (head[index] != magic[index]) {
          throw _invalid();
        }
      }
      if (head[magic.length] != currentVersion) {
        throw FormatException(
          AppStrings.tr(
            'Versão de blob de sincronização não suportada ({version}).',
            args: {'version': head[magic.length]},
          ),
        );
      }
      // Bytes read in the same chunk after the header belong to the payload.
      Stream<List<int>> remaining() async* {
        if (head.length > magic.length + 1) {
          yield Uint8List.sublistView(head, magic.length + 1);
        }
        while (await iterator.moveNext()) {
          yield iterator.current;
        }
      }

      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in ChunkedAead.decryptStream(
        input: remaining(),
        keyBytes: masterKey,
        baseAad: _aad(vaultId, sha256Hex),
      )) {
        total += chunk.length;
        if (total > maxBytes) {
          throw FormatException(
            AppStrings.tr(
              'O blob de sincronização excede o limite de tamanho permitido ({size} bytes).',
              args: {'size': maxBytes},
            ),
          );
        }
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      if (sha256.convert(bytes).toString() != sha256Hex) {
        throw _invalid();
      }
      return bytes;
    } finally {
      await iterator.cancel();
    }
  }

  static FormatException _invalid() => FormatException(
    AppStrings.tr('O blob de sincronização está corrompido ou foi adulterado.'),
  );
}
