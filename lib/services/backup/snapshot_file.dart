import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../l10n/app_strings.dart';
import '../../security/chunked_aead.dart';
import '../../security/vault_crypto.dart';
import '../../security/vault_models.dart';
import 'gzip_stream.dart';
import 'snapshot_document.dart';
import 'snapshot_encoding.dart';

/// `.fnec` backup file.
///
/// Structure:
/// ```
/// "FNEC" (4 bytes) | version (1 byte) | header size (uint32 BE)
/// JSON header (vault metadata) | sealed payload
/// ```
///
/// Version 1 sealed the gzip-compressed JSON as one AES-256-GCM ciphertext.
/// Version 2 streams the JSON through gzip and seals it as chunked
/// AES-256-GCM frames (see [ChunkedAead]). Both versions remain readable.
///
/// The header is authenticated by the AAD, so changing it invalidates the
/// backup.
FormatException _formatError(String message) =>
    FormatException(AppStrings.tr(message));

class SnapshotFile {
  const SnapshotFile({
    required this.metadata,
    required this.headerBytes,
    required this.sealedPayload,
    this.kind = SnapshotDocumentKind.snapshot,
    this.maxDecodedBytes = defaultMaxDecodedBytes,
    this.formatVersion = currentVersion,
    this.partial = false,
  });

  static const List<int> magic = [0x46, 0x4E, 0x45, 0x43]; // FNEC
  static const int legacyVersion = 1;
  static const int currentVersion = 2;
  static const int streamChunkSize = ChunkedAead.defaultChunkSize;
  static const int _maxHeaderBytes = 64 * 1024;
  static const int defaultMaxDecodedBytes = 512 * 1024 * 1024;
  static const int maxBackupBytes = defaultMaxDecodedBytes;

  static const String _snapshotHeaderKind = 'forevernote-snapshot';
  static const String _deltaHeaderKind = 'forevernote-delta';

  final VaultMetadata metadata;
  final Uint8List headerBytes;
  final Uint8List sealedPayload;
  final SnapshotDocumentKind kind;
  final int maxDecodedBytes;
  final int formatVersion;

  /// True when the authenticated header marks this as a selective export
  /// containing only part of the vault (see [SnapshotDocument.partial]).
  final bool partial;

  static String fileNameFor(DateTime date) {
    final local = date.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return 'forevernote-${local.year}${two(local.month)}${two(local.day)}'
        '-${two(local.hour)}${two(local.minute)}${two(local.second)}.fnec';
  }

  /// Streams a sealed `.fnec` file, respecting listener backpressure.
  ///
  /// The snapshot JSON, gzip payload and chunked AES-256-GCM frames are
  /// produced lazily, so callers writing to a file or transport can keep memory
  /// bounded without buffering the complete encrypted backup.
  static FormatException _tooLargeError(int maxDecodedBytes) => FormatException(
    AppStrings.tr(
      'O backup excede o limite de tamanho permitido ({size} bytes).',
      args: {'size': maxDecodedBytes},
    ),
  );

  /// Counts the snapshot JSON bytes that [sealStream] will consume.
  static Future<int> plaintextJsonByteLength(
    SnapshotDocument document, {
    int maxDecodedBytes = defaultMaxDecodedBytes,
  }) {
    return snapshotJsonByteLength(
      document,
      maxDecodedBytes: maxDecodedBytes,
      tooLarge: () => _tooLargeError(maxDecodedBytes),
    );
  }

  static Stream<List<int>> sealStream({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    int maxDecodedBytes = defaultMaxDecodedBytes,
    int chunkSize = streamChunkSize,
    int? totalJsonBytes,
    void Function(int processedBytes, int totalBytes)? onJsonProgress,
  }) async* {
    final kind = document.documentKind;
    final headerJson = jsonEncode(<String, dynamic>{
      'kind': kind == SnapshotDocumentKind.delta
          ? _deltaHeaderKind
          : _snapshotHeaderKind,
      'version': currentVersion,
      'metadata': metadata.toJson(),
      if (document.partial) 'partial': true,
    });
    final headerBytes = Uint8List.fromList(utf8.encode(headerJson));
    final headerHash = sha256.convert(headerBytes).bytes;
    final aad = _aadFor(headerHash, kind);
    final prefix = BytesBuilder(copy: false)
      ..add(magic)
      ..addByte(currentVersion);
    final lengthBytes = ByteData(4)
      ..setUint32(0, headerBytes.length, Endian.big);
    prefix
      ..add(lengthBytes.buffer.asUint8List())
      ..add(headerBytes);
    yield prefix.takeBytes();

    final rawJsonStream = snapshotJsonChunkStream(
      document,
      maxDecodedBytes: maxDecodedBytes,
      tooLarge: () => _tooLargeError(maxDecodedBytes),
    );
    final jsonStream = onJsonProgress == null
        ? rawJsonStream
        : (() async* {
            var processed = 0;
            final total = totalJsonBytes ?? 0;
            await for (final chunk in rawJsonStream) {
              processed += chunk.length;
              if (total > 0) {
                onJsonProgress(processed, total);
              }
              yield chunk;
            }
          })();
    yield* ChunkedAead.encryptToStream(
      input: gzipCompressStream(jsonStream),
      keyBytes: masterKey,
      baseAad: aad,
      chunkSize: chunkSize,
    );
  }

  /// Streams a sealed backup into [sink] without buffering the complete
  /// snapshot JSON, gzip payload or sealed payload in memory.
  static Future<void> sealToSink({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    required Sink<List<int>> sink,
    int maxDecodedBytes = defaultMaxDecodedBytes,
    int chunkSize = streamChunkSize,
  }) async {
    await for (final chunk in sealStream(
      document: document,
      metadata: metadata,
      masterKey: masterKey,
      maxDecodedBytes: maxDecodedBytes,
      chunkSize: chunkSize,
    )) {
      sink.add(chunk);
    }
  }

  static Future<Uint8List> seal({
    required SnapshotDocument document,
    required VaultMetadata metadata,
    required Uint8List masterKey,
    int maxDecodedBytes = defaultMaxDecodedBytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in sealStream(
      document: document,
      metadata: metadata,
      masterKey: masterKey,
      maxDecodedBytes: maxDecodedBytes,
    )) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Reads only the authenticated header from [input] and returns the
  /// remaining payload as a single-subscription stream.
  ///
  /// This allows downloads to be parsed and decrypted without buffering the
  /// complete sealed file in memory.
  static Future<SnapshotFileStream> openStream(
    Stream<List<int>> input, {
    int maxDecodedBytes = defaultMaxDecodedBytes,
  }) async {
    final reader = _SnapshotByteReader(input);
    try {
      final prefix = await reader.readExact(9);
      if (prefix == null) {
        throw _formatError('Arquivo de backup muito curto ou corrompido.');
      }
      _validateMagic(prefix);
      final version = _validateVersion(prefix[4]);
      final headerLength = ByteData.sublistView(
        prefix,
        5,
        9,
      ).getUint32(0, Endian.big);
      if (headerLength <= 0 || headerLength > _maxHeaderBytes) {
        throw _formatError('Cabeçalho de backup inválido.');
      }
      final headerBytes = await reader.readExact(headerLength);
      if (headerBytes == null) {
        throw _formatError('Cabeçalho de backup truncado.');
      }
      if (!await reader.hasMore()) {
        throw _formatError('Cabeçalho de backup truncado.');
      }
      final (metadata, kind, partial) = _parseHeaderBytes(headerBytes);
      return SnapshotFileStream(
        file: SnapshotFile(
          metadata: metadata,
          headerBytes: headerBytes,
          sealedPayload: Uint8List(0),
          kind: kind,
          maxDecodedBytes: maxDecodedBytes,
          formatVersion: version,
          partial: partial,
        ),
        payload: reader.remaining(),
        cancelCallback: reader.cancel,
      );
    } catch (_) {
      await reader.cancel();
      rethrow;
    }
  }

  static void _validateMagic(List<int> bytes) {
    for (var index = 0; index < magic.length; index++) {
      if (bytes[index] != magic[index]) {
        throw _formatError('Este arquivo não é um backup do ForeverNote.');
      }
    }
  }

  static int _validateVersion(int version) {
    if (version != legacyVersion && version != currentVersion) {
      throw FormatException(
        AppStrings.tr(
          'Versão de backup não suportada ({version}).',
          args: {'version': version},
        ),
      );
    }
    return version;
  }

  static (VaultMetadata, SnapshotDocumentKind, bool) _parseHeaderBytes(
    Uint8List headerBytes,
  ) {
    final headerJson = jsonDecode(utf8.decode(headerBytes));
    if (headerJson is! Map) {
      throw _formatError('Cabeçalho de backup inválido.');
    }
    final map = headerJson.cast<String, dynamic>();
    final metadataJson = map['metadata'];
    if (metadataJson is! Map) {
      throw _formatError('Metadados do cofre não encontrados.');
    }
    final rawKind = map['kind'];
    final kind = switch (rawKind) {
      null || _snapshotHeaderKind => SnapshotDocumentKind.snapshot,
      _deltaHeaderKind => SnapshotDocumentKind.delta,
      _ => throw _formatError('Tipo de arquivo de backup inválido.'),
    };
    return (
      VaultMetadata.fromJson(metadataJson.cast<String, dynamic>()),
      kind,
      map['partial'] == true,
    );
  }

  static SnapshotFile parse(
    Uint8List bytes, {
    int maxDecodedBytes = defaultMaxDecodedBytes,
  }) {
    if (bytes.length < magic.length + 1 + 4 + 12 + 16) {
      throw _formatError('Arquivo de backup muito curto ou corrompido.');
    }
    // Reuse the streaming header validation so the in-memory and streaming
    // parsers can never diverge on this security-sensitive header.
    _validateMagic(bytes);
    final version = _validateVersion(bytes[4]);
    final headerLength = ByteData.sublistView(
      bytes,
      5,
      9,
    ).getUint32(0, Endian.big);
    if (headerLength <= 0 || headerLength > _maxHeaderBytes) {
      throw _formatError('Cabeçalho de backup inválido.');
    }
    final headerStart = 9;
    final headerEnd = headerStart + headerLength;
    if (headerEnd >= bytes.length) {
      throw _formatError('Cabeçalho de backup truncado.');
    }
    final headerBytes = Uint8List.sublistView(bytes, headerStart, headerEnd);
    final sealedPayload = Uint8List.sublistView(bytes, headerEnd);
    final (metadata, kind, partial) = _parseHeaderBytes(headerBytes);
    return SnapshotFile(
      metadata: metadata,
      headerBytes: headerBytes,
      sealedPayload: sealedPayload,
      kind: kind,
      maxDecodedBytes: maxDecodedBytes,
      formatVersion: version,
      partial: partial,
    );
  }

  Future<SnapshotDocument> decrypt(
    Uint8List masterKey, {
    SnapshotDocumentKind? expectedKind,
  }) {
    return decryptPayload(
      Stream<List<int>>.value(sealedPayload),
      masterKey,
      expectedKind: expectedKind,
    );
  }

  /// Streaming decryption (format v2 only): yields the plaintext JSON
  /// chunks as they are authenticated and decompressed, without buffering
  /// the sealed payload, the decompressed bytes, or the decoded document.
  /// Legacy v1 files must go through [decryptPayload] instead.
  Stream<List<int>> decryptToPlaintextStream(
    Stream<List<int>> payload,
    Uint8List masterKey, {
    SnapshotDocumentKind? expectedKind,
  }) async* {
    if (expectedKind != null && kind != expectedKind) {
      throw _formatError(
        kind == SnapshotDocumentKind.delta
            ? 'Um delta de sincronização não pode ser restaurado como backup completo.'
            : 'Um backup completo não pode ser aplicado como delta de sincronização.',
      );
    }
    if (formatVersion != currentVersion) {
      throw FormatException(
        AppStrings.tr(
          'Versão de backup não suportada ({version}).',
          args: {'version': formatVersion},
        ),
      );
    }
    final headerHash = sha256.convert(headerBytes).bytes;
    final aad = _aadFor(headerHash, kind);
    yield* gzipDecompressToStream(
      ChunkedAead.decryptStream(
        input: payload,
        keyBytes: masterKey,
        baseAad: aad,
        chunkSize: streamChunkSize,
      ),
      maxOutputSize: maxDecodedBytes,
    );
  }

  Future<SnapshotDocument> decryptPayload(
    Stream<List<int>> payload,
    Uint8List masterKey, {
    SnapshotDocumentKind? expectedKind,
  }) async {
    if (expectedKind != null && kind != expectedKind) {
      throw _formatError(
        kind == SnapshotDocumentKind.delta
            ? 'Um delta de sincronização não pode ser restaurado como backup completo.'
            : 'Um backup completo não pode ser aplicado como delta de sincronização.',
      );
    }
    final headerHash = sha256.convert(headerBytes).bytes;
    final aad = _aadFor(headerHash, kind);
    final SnapshotDocument document;
    if (formatVersion == legacyVersion) {
      final builder = BytesBuilder(copy: false);
      var total = 0;
      await for (final chunk in payload) {
        total += chunk.length;
        if (total > maxBackupBytes) {
          throw FormatException(
            AppStrings.tr(
              'O backup excede o limite de tamanho permitido ({size} bytes).',
              args: {'size': maxBackupBytes},
            ),
          );
        }
        builder.add(chunk);
      }
      final clear = await VaultCrypto.open(
        keyBytes: masterKey,
        sealedBytes: builder.takeBytes(),
        aad: aad,
      );
      final decompressed = await gzipDecompressBytes(
        clear,
        maxOutputSize: maxDecodedBytes,
      );
      document = decodeSnapshotJson(decompressed);
    } else if (formatVersion == currentVersion) {
      // Streamed decode: chunks are authenticated, decompressed and parsed
      // element by element, so neither the plaintext nor a second decoded
      // tree is ever fully materialized.
      final compressed = ChunkedAead.decryptStream(
        input: payload,
        keyBytes: masterKey,
        baseAad: aad,
        chunkSize: streamChunkSize,
      );
      document = await SnapshotDocument.fromPlaintextStream(
        gzipDecompressToStream(compressed, maxOutputSize: maxDecodedBytes),
      );
    } else {
      throw FormatException(
        AppStrings.tr(
          'Versão de backup não suportada ({version}).',
          args: {'version': formatVersion},
        ),
      );
    }
    if (!document.legacyDocumentKind && document.documentKind != kind) {
      throw _formatError('O tipo declarado no arquivo de backup não confere.');
    }
    return document;
  }

  static List<int> _aadFor(List<int> headerHash, SnapshotDocumentKind kind) {
    final prefix = kind == SnapshotDocumentKind.delta
        ? 'forevernote:delta:v1'
        : 'forevernote:snapshot:v1';
    return utf8.encode('$prefix:${base64Encode(headerHash)}');
  }
}

class SnapshotFileStream {
  SnapshotFileStream({
    required this.file,
    required this.payload,
    required this.cancelCallback,
  });

  final SnapshotFile file;
  final Stream<List<int>> payload;
  final Future<void> Function() cancelCallback;

  Future<void> cancel() => cancelCallback();

  Future<void> drain() => payload.drain<void>();

  Future<SnapshotDocument> decrypt(
    Uint8List masterKey, {
    SnapshotDocumentKind? expectedKind,
  }) {
    return file.decryptPayload(payload, masterKey, expectedKind: expectedKind);
  }

  /// Plaintext JSON chunks (v2 files); see
  /// [SnapshotFile.decryptToPlaintextStream].
  Stream<List<int>> decryptStream(
    Uint8List masterKey, {
    SnapshotDocumentKind? expectedKind,
  }) {
    return file.decryptToPlaintextStream(
      payload,
      masterKey,
      expectedKind: expectedKind,
    );
  }
}

class _SnapshotByteReader {
  _SnapshotByteReader(Stream<List<int>> input)
    : _iterator = StreamIterator(input);

  final StreamIterator<List<int>> _iterator;
  Uint8List? _chunk;
  var _offset = 0;

  Future<bool> _ensureChunk() async {
    while (_chunk == null || _offset >= _chunk!.length) {
      if (!await _iterator.moveNext()) {
        _chunk = null;
        _offset = 0;
        return false;
      }
      final current = _iterator.current;
      _chunk = current is Uint8List ? current : Uint8List.fromList(current);
      _offset = 0;
    }
    return true;
  }

  Future<bool> hasMore() => _ensureChunk();

  Future<Uint8List?> readExact(int length) async {
    if (length == 0) {
      return Uint8List(0);
    }
    final builder = BytesBuilder(copy: false);
    var read = 0;
    while (read < length) {
      if (!await _ensureChunk()) {
        if (read == 0) {
          return null;
        }
        throw _formatError('Arquivo de backup muito curto ou corrompido.');
      }
      final available = _chunk!.length - _offset;
      final take = available < length - read ? available : length - read;
      builder.add(Uint8List.sublistView(_chunk!, _offset, _offset + take));
      _offset += take;
      read += take;
      if (_offset >= _chunk!.length) {
        _chunk = null;
        _offset = 0;
      }
    }
    return builder.takeBytes();
  }

  Stream<List<int>> remaining() async* {
    try {
      final current = _chunk;
      if (current != null && _offset < current.length) {
        yield Uint8List.fromList(Uint8List.sublistView(current, _offset));
        _chunk = null;
        _offset = 0;
      }
      while (await _iterator.moveNext()) {
        final chunk = _iterator.current;
        if (chunk.isNotEmpty) {
          yield chunk;
        }
      }
    } finally {
      await _iterator.cancel();
    }
  }

  Future<void> cancel() => _iterator.cancel();
}
