import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_config.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/services/html_service.dart';
import 'package:forevernote/services/web_clipper_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const html = '''
<!doctype html>
<html>
  <head>
    <title>Fallback title</title>
    <meta property="og:title" content="My article" />
    <meta property="og:site_name" content="Example" />
  </head>
  <body>
    <nav>Menu</nav>
    <article>
      <h1>Hello</h1>
      <p>Hello world from the article.</p>
      <script>alert('xss')</script>
    </article>
    <footer>Footer</footer>
  </body>
</html>
''';

  WebClipperService service(
    http.Client client, {
    int maxBytes = 2 * 1024 * 1024,
  }) {
    return WebClipperService(
      client: client,
      htmlService: const HtmlService(),
      maxBytes: maxBytes,
    );
  }

  test('extracts the title, readable content, and source URL', () async {
    final client = MockClient(
      (_) async => http.Response(
        html,
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    final page = await service(client).clip('https://example.com/post');

    expect(page.title, 'My article');
    expect(page.siteName, 'Example');
    final delta = jsonDecode(page.deltaJson) as List;
    final text = delta
        .whereType<Map>()
        .map((row) => row['insert'])
        .whereType<String>()
        .join();
    expect(text, contains('Hello world from the article.'));
    expect(text, isNot(contains('alert')));
    expect(text, isNot(contains('Menu')));
    expect(text, contains('https://example.com/post'));
  });

  test('rejects invalid URLs and non-success responses', () async {
    final client = MockClient((_) async => http.Response('nope', 500));
    await expectLater(
      service(client).clip('ftp://example.com'),
      throwsA(isA<WebClipException>()),
    );
    await expectLater(
      service(client).clip('https://example.com/error'),
      throwsA(isA<WebClipException>()),
    );
  });

  test('rejects plaintext and private-network clip targets', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(html, 200);
    });
    final clipper = service(client);

    // Plain http to a remote host is a downgrade; never even requested.
    await expectLater(
      clipper.clip('http://example.com/post'),
      throwsA(isA<WebClipException>()),
    );
    // Private/reserved IP literals are rejected on any scheme.
    for (final url in [
      'https://192.168.1.10/admin',
      'https://10.0.0.5/internal',
      'https://172.16.0.9/',
      'https://169.254.169.254/latest/meta-data/',
      'https://[fe80::1]/',
      'https://[fd00::1]/',
    ]) {
      await expectLater(
        clipper.clip(url),
        throwsA(isA<WebClipException>()),
        reason: url,
      );
    }
    expect(requests, 0);

    // Loopback http stays allowed for local development pages.
    final page = await clipper.clip('http://localhost:8080/post');
    expect(page.title, 'My article');
    expect(requests, 1);
  });

  test('revalidates redirect targets before following them', () async {
    var requests = 0;
    final client = MockClient((_) async {
      requests++;
      return http.Response(
        '',
        302,
        headers: {'location': 'https://192.168.1.10/admin'},
      );
    });

    await expectLater(
      service(client).clip('https://example.com/post'),
      throwsA(isA<WebClipException>()),
    );
    // The private redirect target was rejected without being requested.
    expect(requests, 1);
  });

  test('rejects pages larger than the configured limit', () async {
    final client = MockClient(
      (_) async => http.Response(
        '<html><body>${'x' * 1000}</body></html>',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    await expectLater(
      service(client, maxBytes: 100).clip('https://example.com/big'),
      throwsA(isA<WebClipException>()),
    );
  });

  test('blocks remote and local images while keeping embedded data images', () async {
    final png =
        'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    final client = MockClient(
      (_) async => http.Response(
        '''
<!doctype html><html><head><title>Imagens</title></head><body>
<article>
  <p>Conteúdo</p>
  <img src="https://tracker.example/pixel.png">
  <img src="file:///etc/passwd">
  <img src="$png">
</article>
</body></html>
''',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      ),
    );
    final page = await service(client).clip('https://example.com/images');
    expect(page.deltaJson, isNot(contains('tracker.example')));
    expect(page.deltaJson, isNot(contains('file:///etc/passwd')));
    expect(page.deltaJson, contains(png));
    expect(page.deltaJson, contains(AppStrings.tr('Imagem externa bloqueada')));
  });

  test('reports clipping capability explicitly on the web', () {
    final source = File('lib/services/web_clipper_service.dart')
        .readAsStringSync();
    expect(source, contains('bool get canClipExternalPages => !kIsWeb'));
    final dialog = File('lib/features/notes/web_clip_dialog.dart')
        .readAsStringSync();
    expect(dialog, contains('canClipExternalPages'));
    expect(dialog, contains('CORS/CSP'));
    final scheduler = File(
      'lib/services/reminders/local_notification_scheduler.dart',
    ).readAsStringSync();
    expect(
      scheduler,
      contains('bool get supportsBackgroundScheduling => !kIsWeb'),
    );
    expect(scheduler, contains('if (!supportsBackgroundScheduling)'));
  });

  test('identifies itself with the current app version', () async {
    String? userAgent;
    final client = MockClient((request) async {
      userAgent = request.headers.entries
          .firstWhere((entry) => entry.key.toLowerCase() == 'user-agent')
          .value;
      return http.Response(
        '<html><body><p>ok</p></body></html>',
        200,
        headers: {'content-type': 'text/html; charset=utf-8'},
      );
    });
    await service(client).clip('https://example.com/agent');

    expect(userAgent, contains('ForeverNote/${AppConfig.appVersion}'));
  });
}
