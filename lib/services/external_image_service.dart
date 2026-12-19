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

final RegExp _embeddedImagePattern = RegExp(
  r'^data:image/(png|jpe?g|gif|webp);base64,[A-Za-z0-9+/=\s]+$',
  caseSensitive: false,
);

bool isEmbeddedImageData(String value) =>
    _embeddedImagePattern.hasMatch(value.trim());

Uint8List? decodeEmbeddedImageData(String value) {
  final trimmed = value.trim();
  if (!isEmbeddedImageData(trimmed)) {
    return null;
  }
  final comma = trimmed.indexOf(',');
  if (comma < 0) {
    return null;
  }
  try {
    return Uint8List.fromList(
      base64Decode(trimmed.substring(comma + 1).replaceAll(RegExp(r'\s'), '')),
    );
  } on FormatException {
    return null;
  }
}
