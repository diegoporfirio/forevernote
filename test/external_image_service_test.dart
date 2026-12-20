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
}
