import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../l10n/app_strings.dart';

class ExternalImageException implements Exception {
  const ExternalImageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Downloads remote images only on explicit user action, with strict scheme,
/// content-type, timeout and size limits.
class ExternalImageService {
  ExternalImageService({
    required this.client,
    this.maxBytes = 12 * 1024 * 1024,
    this.timeout = const Duration(seconds: 20),
  });

  final http.Client client;
  final int maxBytes;
  final Duration timeout;

  Future<String> downloadAsDataUri(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw ExternalImageException(
        AppStrings.tr('Somente imagens http ou https podem ser baixadas.'),
      );
    }
    http.Response response;
    try {
      response = await client
          .get(uri, headers: const {'Accept': 'image/*'})
          .timeout(timeout);
    } on Exception {
      throw ExternalImageException(
        AppStrings.tr('Não foi possível baixar a imagem.'),
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ExternalImageException(
        AppStrings.tr(
          'A imagem respondeu com o status {status}.',
          args: {'status': response.statusCode},
        ),
      );
    }
    final bytes = response.bodyBytes;
    if (bytes.isEmpty) {
      throw ExternalImageException(AppStrings.tr('A imagem está vazia.'));
    }
    if (bytes.length > maxBytes) {
      throw ExternalImageException(
        AppStrings.tr(
          'A imagem é muito grande (limite de {size} bytes).',
          args: {'size': maxBytes},
        ),
      );
    }
    final mime = response.headers['content-type']
        ?.split(';')
        .first
        .trim()
        .toLowerCase();
    if (mime == null || !mime.startsWith('image/')) {
      throw ExternalImageException(
        AppStrings.tr('O arquivo baixado não é uma imagem.'),
      );
    }
    return 'data:$mime;base64,${base64Encode(bytes)}';
  }
}

const Set<String> _embeddedImageMimeTypes = {
  'image/png',
  'image/jpeg',
  'image/jpg',
  'image/jfif',
  'image/gif',
  'image/webp',
  'image/bmp',
  'image/x-ms-bmp',
  'image/heic',
  'image/heif',
  'image/avif',
  'image/tiff',
  'image/x-icon',
  'image/vnd.microsoft.icon',
};

final RegExp _base64PayloadPattern = RegExp(r'^[A-Za-z0-9+/=\s]+$');

String? _embeddedImagePayload(String value) {
  final trimmed = value.trim();
  if (!trimmed.toLowerCase().startsWith('data:')) {
    return null;
  }
  final comma = trimmed.indexOf(',');
  if (comma <= 5) {
    return null;
  }
  final header = trimmed.substring(5, comma);
  final segments = header.split(';');
  if (segments.length < 2) {
    return null;
  }
  final mime = segments.first.trim().toLowerCase();
  if (!_embeddedImageMimeTypes.contains(mime)) {
    return null;
  }
  final isBase64 = segments
      .skip(1)
      .any((segment) => segment.trim().toLowerCase() == 'base64');
  if (!isBase64) {
    return null;
  }
  final payload = trimmed.substring(comma + 1);
  if (payload.trim().isEmpty || !_base64PayloadPattern.hasMatch(payload)) {
    return null;
  }
  return payload;
}

bool isEmbeddedImageData(String value) => _embeddedImagePayload(value) != null;

Uint8List? decodeEmbeddedImageData(String value) {
  final payload = _embeddedImagePayload(value);
  if (payload == null) {
    return null;
  }
  try {
    return Uint8List.fromList(
      base64Decode(payload.replaceAll(RegExp(r'\s'), '')),
    );
  } on FormatException {
    return null;
  }
}
