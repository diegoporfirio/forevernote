import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/external_image_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final pngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  ExternalImageService service(
    MockClient client, {
    int maxBytes = 12 * 1024 * 1024,
  }) {
    return ExternalImageService(client: client, maxBytes: maxBytes);
  }

  test('downloads an image only on explicit call with a data URI', () async {
    final client = MockClient((request) async {
      expect(request.url.toString(), 'https://example.com/a.png');
      return http.Response.bytes(
        pngBytes,
        200,
        headers: {'content-type': 'image/png'},
      );
    });
    final result = await service(client)
        .downloadAsDataUri('https://example.com/a.png');
    expect(result, startsWith('data:image/png;base64,'));
    expect(isEmbeddedImageData(result), isTrue);
    expect(decodeEmbeddedImageData(result), pngBytes);
  });

  test(
    'accepts embedded raster images including HEIC and parameterized MIME',
    () {
      for (final uri in const [
        'data:image/png;base64,AAAA',
        'data:image/jpeg;base64,AAAA',
        'data:image/jpg;base64,AAAA',
        'data:image/webp;base64,AAAA',
        'data:image/bmp;base64,AAAA',
        'data:image/heic;base64,AAAA',
        'data:image/heif;base64,AAAA',
        'DATA:IMAGE/HEIC;BASE64,AAAA',
        'data:image/heic;charset=utf-8;base64,AAAA',
        'data:image/png;base64,AA\nAA',
      ]) {
        expect(isEmbeddedImageData(uri), isTrue, reason: uri);
        expect(decodeEmbeddedImageData(uri), Uint8List.fromList([0, 0, 0]));
      }
      for (final uri in const [
        'data:image/svg+xml;base64,AAAA',
        'data:text/html;base64,AAAA',
        'data:image/png,AAAA',
        'data:image/png;base64,',
        'data:image/png;base64,***',
        'https://example.com/a.png',
        'file:///etc/passwd',
        '/etc/passwd',
      ]) {
        expect(isEmbeddedImageData(uri), isFalse, reason: uri);
        expect(decodeEmbeddedImageData(uri), isNull, reason: uri);
      }
    },
  );

  test('rejects local paths and non-http schemes without a request', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response.bytes(pngBytes, 200);
    });
    final imageService = service(client);
    for (final url in const [
      'file:///etc/passwd',
      '/etc/passwd',
      'C:\\secret.png',
      'ftp://example.com/a.png',
    ]) {
      await expectLater(
        imageService.downloadAsDataUri(url),
        throwsA(isA<ExternalImageException>()),
      );
    }
    expect(calls, 0);
  });

  test('rejects non-image, empty, oversized, and failed responses', () async {
    await expectLater(
      service(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode('<html>'),
            200,
            headers: {'content-type': 'text/html'},
          ),
        ),
      ).downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );
    await expectLater(
      service(
        MockClient(
          (_) async => http.Response.bytes(
            Uint8List(0),
            200,
            headers: {'content-type': 'image/png'},
          ),
        ),
      ).downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );
    await expectLater(
      service(
        MockClient(
          (_) async => http.Response.bytes(
            pngBytes,
            200,
            headers: {'content-type': 'image/png'},
          ),
        ),
        maxBytes: 4,
      ).downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );
    await expectLater(
      service(MockClient((_) async => http.Response('missing', 404)))
          .downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );
  });

  test('rejects plain http and private IP hosts without a request', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response.bytes(pngBytes, 200);
    });
    final imageService = service(client);
    for (final url in const [
      'http://example.com/a.png',
      'https://192.168.1.10/a.png',
      'https://169.254.169.254/latest/meta-data',
      'https://10.0.0.5/a.png',
    ]) {
      await expectLater(
        imageService.downloadAsDataUri(url),
        throwsA(isA<ExternalImageException>()),
        reason: url,
      );
    }
    expect(calls, 0);
  });

  test('allows http on loopback only', () async {
    final result = await service(
      MockClient((_) async => http.Response.bytes(pngBytes, 200)),
    ).downloadAsDataUri('http://127.0.0.1:8080/a.png');
    expect(result, startsWith('data:image/png;base64,'));
  });

  test('revalidates redirect hops', () async {
    var calls = 0;
    final downgrade = MockClient((request) async {
      calls++;
      return http.Response(
        '',
        302,
        headers: {'location': 'http://example.com/a.png'},
      );
    });
    await expectLater(
      service(downgrade).downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );
    expect(calls, 1);

    final intranet = MockClient((_) async {
      calls++;
      return http.Response(
        '',
        302,
        headers: {'location': 'https://192.168.0.1/a.png'},
      );
    });
    await expectLater(
      service(intranet).downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );

    var okCalls = 0;
    final healthy = MockClient((request) async {
      okCalls++;
      if (okCalls == 1) {
        return http.Response('', 302, headers: {'location': '/b.png'});
      }
      expect(request.url.toString(), 'https://example.com/b.png');
      return http.Response.bytes(pngBytes, 200);
    });
    final result = await service(healthy)
        .downloadAsDataUri('https://example.com/a.png');
    expect(result, startsWith('data:image/png;base64,'));
    expect(okCalls, 2);
  });

  test('sniffs the payload instead of trusting headers', () async {
    // Server claims PNG but serves HTML.
    await expectLater(
      service(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode('<html><script>alert(1)</script></html>'),
            200,
            headers: {'content-type': 'image/png'},
          ),
        ),
      ).downloadAsDataUri('https://example.com/a.png'),
      throwsA(isA<ExternalImageException>()),
    );
    // SVG is rejected even with an image/* content type.
    await expectLater(
      service(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode('<svg xmlns="http://www.w3.org/2000/svg"/>'),
            200,
            headers: {'content-type': 'image/svg+xml'},
          ),
        ),
      ).downloadAsDataUri('https://example.com/a.svg'),
      throwsA(isA<ExternalImageException>()),
    );
  });
}
