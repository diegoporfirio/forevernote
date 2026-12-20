import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import 'html_service.dart';

class WebClipException implements Exception {
  const WebClipException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ClippedPage {
  const ClippedPage({
    required this.title,
    required this.source,
    required this.siteName,
    required this.deltaJson,
  });

  final String title;
  final Uri source;
  final String siteName;
  final String deltaJson;
}

/// Fetches a web page and converts its readable content into a rich note.
class WebClipperService {
  WebClipperService({
    required this.client,
    required this.htmlService,
    this.maxBytes = 2 * 1024 * 1024,
    this.timeout = const Duration(seconds: 20),
  });

  final http.Client client;
  final HtmlService htmlService;
  final int maxBytes;
  final Duration timeout;

  /// Browsers enforce CORS and the web build's CSP, so arbitrary external pages
  /// cannot be clipped from the web app. Use the native app or a browser
  /// extension instead.
  bool get canClipExternalPages => !kIsWeb;

  Future<ClippedPage> clip(String rawUrl) async {
    if (!canClipExternalPages) {
      throw WebClipException(
        AppStrings.tr(
          'No navegador, o recorte de páginas externas não é suportado. Use o app nativo ou uma extensão de navegador.',
        ),
      );
    }
    final url = rawUrl.trim();
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || !_isAllowedClipUri(uri)) {
      throw WebClipException(
        AppStrings.tr('Informe uma URL http ou https válida.'),
      );
    }

    // Follow redirects manually so every hop is re-validated against the
    // same policy (an https page must not bounce the clipper to a plain
    // http or intranet address).
    var currentUri = uri;
    http.StreamedResponse response;
    for (var redirects = 0; ; redirects++) {
      final http.Request request;
      try {
        request = http.Request('GET', currentUri)
          ..followRedirects = false
          ..headers.addAll(const {
            'User-Agent':
                'ForeverNote/${AppConfig.appVersion} '
                '(+https://github.com/diegoporfirio/forevernote)',
            'Accept': 'text/html,application/xhtml+xml',
          });
        response = await client.send(request).timeout(timeout);
      } on Exception {
        throw WebClipException(
          AppStrings.tr('Não foi possível acessar esta página.'),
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
        throw WebClipException(
          AppStrings.tr(
            'A página respondeu com o status {status}.',
            args: {'status': status},
          ),
        );
      }
      final next = currentUri.resolve(location);
      if (!_isAllowedClipUri(next)) {
        throw WebClipException(
          AppStrings.tr('Informe uma URL http ou https válida.'),
        );
      }
      currentUri = next;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.drain<void>();
      throw WebClipException(
        AppStrings.tr(
          'A página respondeu com o status {status}.',
          args: {'status': response.statusCode},
        ),
      );
    }
    if (response.contentLength != null && response.contentLength! > maxBytes) {
      await response.stream.drain<void>();
      throw WebClipException(
        AppStrings.tr('A página é muito grande para ser recortada.'),
      );
    }
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        builder.add(chunk);
        if (builder.length > maxBytes) {
          throw WebClipException(
            AppStrings.tr('A página é muito grande para ser recortada.'),
          );
        }
      }
    } on WebClipException {
      rethrow;
    } on Exception {
      throw WebClipException(
        AppStrings.tr('Não foi possível acessar esta página.'),
      );
    }
    final html = utf8.decode(builder.takeBytes(), allowMalformed: true);
    final document = html_parser.parse(html);
    final title = _firstNonEmpty([
      _meta(document, 'og:title'),
      document.querySelector('title')?.text,
      document.querySelector('h1')?.text,
      currentUri.host,
    ]);
    final siteName = _firstNonEmpty([
      _meta(document, 'og:site_name'),
      _meta(document, 'application-name'),
      currentUri.host,
    ]);

    final container =
        document.querySelector('article') ??
        document.querySelector('main') ??
        document.body;
    if (container != null) {
      for (final selector in const [
        'script',
        'style',
        'nav',
        'header',
        'footer',
        'aside',
        'form',
        'noscript',
        'svg',
        'iframe',
      ]) {
        for (final element in container.querySelectorAll(selector)) {
          element.remove();
        }
      }
    }

    final fragment = container?.innerHtml.trim() ?? '';
    final delta = <Map<String, dynamic>>[];
    if (fragment.isNotEmpty) {
      try {
        final converted = jsonDecode(htmlService.importHtml(fragment));
        if (converted is List) {
          delta.addAll(
            converted.whereType<Map>().map(
              (row) => row.cast<String, dynamic>(),
            ),
          );
        }
      } on Object {
        // Fall through to the plain-text fallback below.
      }
    }
    if (delta.isEmpty) {
      final text = container?.text.trim() ?? '';
      if (text.isEmpty) {
        throw WebClipException(
          AppStrings.tr('Não foi possível encontrar conteúdo nesta página.'),
        );
      }
      delta.add({'insert': '$text\n'});
    }

    delta.add({'insert': '\n\n'});
    delta.add({'insert': '${AppStrings.tr('Fonte')}: $siteName\n'});
    delta.add({
      'insert': currentUri.toString(),
      'attributes': {'link': currentUri.toString()},
    });
    delta.add({'insert': '\n'});

    return ClippedPage(
      title: title,
      source: currentUri,
      siteName: siteName,
      deltaJson: jsonEncode(delta),
    );
  }

  /// Only https URLs are clipped (http only for loopback development), and
  /// literal private/reserved IP hosts are always rejected so a shared
  /// link cannot make the app probe intranet services. Hostnames that
  /// resolve to private addresses are not blocked (no DNS pre-resolution).
  static bool _isAllowedClipUri(Uri uri) {
    if (uri.host.isEmpty) {
      return false;
    }
    final host = uri.host.toLowerCase();
    final loopback = _isLoopbackHost(host);
    if (uri.scheme == 'https') {
      return loopback || !_isPrivateOrReservedHost(host);
    }
    if (uri.scheme == 'http') {
      return loopback;
    }
    return false;
  }

  static bool _isLoopbackHost(String host) {
    if (host == 'localhost' || host == '::1') {
      return true;
    }
    final ipv4 = _parseIpv4(host);
    return ipv4 != null && ipv4[0] == 127;
  }

  static bool _isPrivateOrReservedHost(String host) {
    final ipv4 = _parseIpv4(host);
    if (ipv4 != null) {
      final a = ipv4[0];
      final b = ipv4[1];
      return a == 0 ||
          a == 10 ||
          (a == 100 && b >= 64 && b <= 127) ||
          (a == 169 && b == 254) ||
          (a == 172 && b >= 16 && b <= 31) ||
          (a == 192 && b == 168) ||
          (a == 198 && (b == 18 || b == 19)) ||
          a >= 224;
    }
    // IPv6 literals (Uri.host strips the brackets): unspecified, unique
    // local (fc00::/7), link-local (fe80::/10), multicast (ff00::/8).
    if (host == '::') {
      return true;
    }
    final firstHextet = host.split(':').first;
    final value = int.tryParse(firstHextet, radix: 16);
    if (value == null) {
      return false;
    }
    return (value & 0xfe00) == 0xfc00 || // fc00::/7
        (value & 0xffc0) == 0xfe80 || // fe80::/10
        (value & 0xff00) == 0xff00; // ff00::/8
  }

  static List<int>? _parseIpv4(String host) {
    final match = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$')
        .firstMatch(host);
    if (match == null) {
      return null;
    }
    final octets = [for (var i = 1; i <= 4; i++) int.parse(match.group(i)!)];
    if (octets.any((octet) => octet > 255)) {
      return null;
    }
    return octets;
  }

  String? _meta(Document document, String property) {
    final element =
        document.querySelector('meta[property="$property"]') ??
        document.querySelector('meta[name="$property"]');
    final content = element?.attributes['content']?.trim();
    return content == null || content.isEmpty ? null : content;
  }

  String _firstNonEmpty(List<String?> values) {
    for (final value in values) {
      final trimmed = value?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        return trimmed;
      }
    }
    return '';
  }
}
