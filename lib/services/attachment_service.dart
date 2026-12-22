import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:image/image.dart' as img;
import 'package:uuid/uuid.dart';

import '../core/safe_file_name.dart';
import 'search/search_index_service.dart';

import '../core/delta_utils.dart';
import '../data/app_database.dart';
import '../l10n/app_strings.dart';

class AttachmentException implements Exception {
  const AttachmentException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AttachmentService {
  AttachmentService(this._database, {this.searchIndex});

  final AppDatabase _database;
  final SearchIndexService? searchIndex;

  static const int maxInlineImageBytes = 12 * 1024 * 1024;
  static const int maxAttachmentBytes = 80 * 1024 * 1024;
  static const int _resizeThresholdBytes = 320 * 1024;
  static const int _maxImageDimension = 1600;

  Future<Attachment?> addFile({
    required int noteId,
    required XFile file,
  }) async {
    final length = await file.length();
    if (length > maxAttachmentBytes) {
      throw AttachmentException(
        AppStrings.tr(
          'Este arquivo é muito grande. O limite por anexo é 80 MB.',
        ),
      );
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxAttachmentBytes) {
      throw AttachmentException(
        AppStrings.tr(
          'Este arquivo é muito grande. O limite por anexo é 80 MB.',
        ),
      );
    }
    final name = safeAttachmentFileName(file.name, fallback: 'anexo');
    final mime = file.mimeType ?? _mimeFromName(name);
    final attachment = await _insertAttachment(
      noteId: noteId,
      name: name,
      mimeType: mime,
      bytes: bytes,
    );
    return attachment;
  }

  Future<Attachment> _insertAttachment({
    required int noteId,
    required String name,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final digest = sha256.convert(bytes).toString();
    final id = const Uuid().v4();
    final attachment = Attachment(
      id: id,
      noteId: noteId,
      name: name,
      mimeType: mimeType,
      size: bytes.length,
      sha256: digest,
      bytes: bytes,
      cached: true,
      createdAt: DateTime.now(),
    );
    await _database.insertAttachment(
      AttachmentsCompanion.insert(
        id: id,
        noteId: noteId,
        name: name,
        mimeType: mimeType,
        size: bytes.length,
        sha256: digest,
        bytes: bytes,
      ),
    );
    final index = searchIndex;
    if (index != null) {
      unawaited(index.indexAttachment(attachment));
    }
    return attachment;
  }

  Future<Attachment?> addBytes({
    required int noteId,
    required String name,
    required String mimeType,
    required Uint8List bytes,
  }) {
    if (bytes.length > maxAttachmentBytes) {
      return Future.value(null);
    }
    return _insertAttachment(
      noteId: noteId,
      name: safeAttachmentFileName(name, fallback: 'anexo'),
      mimeType: mimeType,
      bytes: bytes,
    );
  }

  Future<void> saveAttachment(Attachment attachment) async {
    await FileSaver.instance.saveAs(
      name: safeAttachmentFileName(attachment.name, fallback: 'anexo'),
      bytes: attachment.bytes,
      mimeType: MimeType.custom,
      customMimeType: attachment.mimeType,
    );
  }

  /// Converts an image into a data URI to embed in the Quill Delta.
  ///
  /// Large photos are resized to keep the database and backups
  /// reasonable. GIFs and formats without re-encoding support are kept.
  Future<String> imageDataUri(XFile file) async {
    final length = await file.length();
    if (length > maxInlineImageBytes) {
      throw AttachmentException(
        AppStrings.tr('Imagem muito grande. Use até 12 MB por imagem.'),
      );
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > maxInlineImageBytes) {
      throw AttachmentException(
        AppStrings.tr('Imagem muito grande. Use até 12 MB por imagem.'),
      );
    }
    final suppliedMime = file.mimeType?.trim().toLowerCase();
    final originalMime =
        suppliedMime != null && suppliedMime.startsWith('image/')
        ? suppliedMime
        : _mimeFromName(file.name);
    if (!originalMime.startsWith('image/')) {
      throw AttachmentException(
        AppStrings.tr('O arquivo selecionado não é uma imagem.'),
      );
    }

    final isGif = originalMime == 'image/gif';
    final isWebp = originalMime == 'image/webp';
    final isHeic = originalMime == 'image/heic' || originalMime == 'image/heif';
    if (isGif || isWebp || isHeic || bytes.length <= _resizeThresholdBytes) {
      return 'data:$originalMime;base64,${base64Encode(bytes)}';
    }
    // Decoding/resizing/encoding a multi-megabyte photo is CPU heavy; keep it
    // off the UI isolate.
    return compute(_encodeImageDataUri, <Object>[bytes, originalMime]);
  }

  static String _encodeImageDataUri(List<Object> args) {
    final bytes = args[0] as Uint8List;
    final originalMime = args[1] as String;
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return 'data:$originalMime;base64,${base64Encode(bytes)}';
    }
    final longestSide = math.max(decoded.width, decoded.height);
    final resized = longestSide > _maxImageDimension
        ? img.copyResize(
            decoded,
            width: decoded.width >= decoded.height ? _maxImageDimension : null,
            height: decoded.height > decoded.width ? _maxImageDimension : null,
            interpolation: img.Interpolation.linear,
          )
        : img.bakeOrientation(decoded);

    final keepPng = originalMime == 'image/png';
    final encoded = keepPng
        ? img.encodePng(resized, level: 6)
        : img.encodeJpg(resized, quality: 86);
    final mime = keepPng ? 'image/png' : 'image/jpeg';
    if (encoded.length >= bytes.length) {
      return 'data:$originalMime;base64,${base64Encode(bytes)}';
    }
    return 'data:$mime;base64,${base64Encode(encoded)}';
  }

  static String _mimeFromName(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.png')) {
      return 'image/png';
    }
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (lower.endsWith('.gif')) {
      return 'image/gif';
    }
    if (lower.endsWith('.webp')) {
      return 'image/webp';
    }
    if (lower.endsWith('.heic')) {
      return 'image/heic';
    }
    if (lower.endsWith('.heif')) {
      return 'image/heif';
    }
    if (lower.endsWith('.pdf')) {
      return 'application/pdf';
    }
    if (lower.endsWith('.md') || lower.endsWith('.markdown')) {
      return 'text/markdown';
    }
    if (lower.endsWith('.txt')) {
      return 'text/plain';
    }
    if (lower.endsWith('.json')) {
      return 'application/json';
    }
    return 'application/octet-stream';
  }

  /// Extracts plain text from a Delta for search.
  String plainText(String deltaJson) => plainTextFromDeltaJson(deltaJson);
}
