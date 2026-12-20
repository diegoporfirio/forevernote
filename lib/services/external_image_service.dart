import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../core/url_policy.dart';
import '../../l10n/app_strings.dart';

class ExternalImageException implements Exception {
  const ExternalImageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Downloads remote images only on explicit user action, with strict scheme,
/// timeout and size limits. The URL policy is UrlPolicy's (https or
/// loopback http, no private/reserved IP literals) and the MIME type is
/// derived from the payload's magic bytes, never from response headers.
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
    if (uri == null || !uri.hasScheme || !UrlPolicy.isAllowedRemoteUri(uri)) {
      throw ExternalImageException(
        AppStrings.tr('Somente imagens https podem ser baixadas.'),
      );
    }
    // Follow redirects manually so every hop is re-validated against the
    // same policy (an https image must not bounce the download to a plain
    // http or intranet address).
    var currentUri = uri;
    http.StreamedResponse response;
    for (var redirects = 0; ; redirects++) {
      try {
        final request = http.Request('GET', currentUri)
          ..followRedirects = false
          ..headers.addAll(const {'Accept': 'image/*'});
        response = await client.send(request).timeout(timeout);
      } on Exception {
        throw ExternalImageException(
          AppStrings.tr('Não foi possível baixar a imagem.'),
        );
      }
      final status = response.statusCode;
      final isRedirect =
          status == 301 ||
          status == 302 ||
          status == 303 ||
          status == 307 ||
          status == 308;
      if (!isRedirect) {
        break;
      }
      final location = response.headers['location'];
      await response.stream.drain<void>();
      if (location == null || redirects >= 5) {
        throw ExternalImageException(
          AppStrings.tr(
            'A imagem respondeu com o status {status}.',
            args: {'status': status},
          ),
        );
      }
      final next = currentUri.resolve(location);
      if (!UrlPolicy.isAllowedRemoteUri(next)) {
        throw ExternalImageException(
          AppStrings.tr('Somente imagens https podem ser baixadas.'),
        );
      }
      currentUri = next;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw ExternalImageException(
        AppStrings.tr(
          'A imagem respondeu com o status {status}.',
          args: {'status': response.statusCode},
        ),
      );
    }
    final builder = BytesBuilder(copy: false);
    var total = 0;
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        total += chunk.length;
        if (total > maxBytes) {
          throw ExternalImageException(
            AppStrings.tr(
              'A imagem é muito grande (limite de {size} bytes).',
              args: {'size': maxBytes},
            ),
          );
        }
        builder.add(chunk);
      }
    } on ExternalImageException {
      rethrow;
    } on Exception {
      throw ExternalImageException(
        AppStrings.tr('Não foi possível baixar a imagem.'),
      );
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      throw ExternalImageException(AppStrings.tr('A imagem está vazia.'));
    }
    final mime = _sniffImageMime(bytes);
    if (mime == null) {
      throw ExternalImageException(
        AppStrings.tr('A imagem baixada não é um formato de imagem suportado.'),
      );
    }
    return 'data:$mime;base64,${base64Encode(bytes)}';
  }
}

/// Derives the image MIME type from magic bytes. Response headers are
/// never trusted: a server claiming `image/png` while serving HTML (or an
/// SVG, which can carry scripts) is rejected.
String? _sniffImageMime(Uint8List bytes) {
  bool signature(List<int> expected, [int offset = 0]) {
    if (bytes.length < offset + expected.length) {
      return false;
    }
    for (var i = 0; i < expected.length; i++) {
      if (bytes[offset + i] != expected[i]) {
        return false;
      }
    }
    return true;
  }

  bool asciiAt(String text, int offset) => signature(text.codeUnits, offset);

  if (signature(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return 'image/png';
  }
  if (signature(const [0xFF, 0xD8, 0xFF])) {
    return 'image/jpeg';
  }
  if (asciiAt('GIF87a', 0) || asciiAt('GIF89a', 0)) {
    return 'image/gif';
  }
  if (asciiAt('RIFF', 0) && asciiAt('WEBP', 8)) {
    return 'image/webp';
  }
  if (asciiAt('BM', 0)) {
    return 'image/bmp';
  }
  if (signature(const [0x49, 0x49, 0x2A, 0x00]) ||
      signature(const [0x4D, 0x4D, 0x00, 0x2A])) {
    return 'image/tiff';
  }
  if (signature(const [0x00, 0x00, 0x01, 0x00])) {
    return 'image/x-icon';
  }
  // ISO BMFF (HEIF/HEIC/AVIF): major brand at offset 8.
  if (asciiAt('ftyp', 4) && bytes.length >= 12) {
    final brand = String.fromCharCodes(bytes.sublist(8, 12));
    if (brand == 'avif' || brand == 'avis') {
      return 'image/avif';
    }
    const heifBrands = {
      'heic',
      'heix',
      'hevc',
      'hevx',
      'heim',
      'heis',
      'hevm',
      'hevs',
      'mif1',
      'mif2',
      'miaf',
      'msf1',
    };
    if (heifBrands.contains(brand)) {
      return 'image/heic';
    }
  }
  return null;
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
