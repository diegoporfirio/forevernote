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
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw WebClipException(
        AppStrings.tr('Informe uma URL http ou https válida.'),
      );
    }

    http.StreamedResponse response;
    try {
      final request = http.Request('GET', uri)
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
      uri.host,
    ]);
    final siteName = _firstNonEmpty([
      _meta(document, 'og:site_name'),
      _meta(document, 'application-name'),
      uri.host,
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
      'insert': uri.toString(),
      'attributes': {'link': uri.toString()},
    });
    delta.add({'insert': '\n'});

    return ClippedPage(
      title: title,
      source: uri,
      siteName: siteName,
      deltaJson: jsonEncode(delta),
    );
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
