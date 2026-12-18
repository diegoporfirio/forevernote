import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('web index restricts external sources with a CSP', () {
    final html = File('web/index.html').readAsStringSync();
    final header = html.toLowerCase().indexOf(
      'http-equiv="content-security-policy"',
    );
    expect(header, isNonNegative, reason: 'CSP meta tag not found');
    final contentStart = html.indexOf('content="', header);
    expect(contentStart, isNonNegative, reason: 'CSP content not found');
    final contentEnd = html.indexOf('"', contentStart + 'content="'.length);
    final csp = html
        .substring(contentStart + 'content="'.length, contentEnd)
        .toLowerCase();

    expect(csp, contains("default-src 'self'"));
    expect(csp, contains("object-src 'none'"));
    expect(csp, contains("base-uri 'self'"));
    expect(csp, contains('https://accounts.google.com'));
    expect(csp, contains('https://cdn.jsdelivr.net'));
    expect(csp, contains("'wasm-unsafe-eval'"));
  });

  test('Tesseract.js CDN script is pinned with an SRI hash', () {
    final source = File('third_party/tesseract_ocr/lib/tesseract_ocr_web.dart')
        .readAsStringSync();

    expect(
      source,
      contains(
        "'sha384-r1ru3tcf6FhnCFR4B7pIFG+BhFF9LlFtz/P1y4pblWn3AGs9y3lBx5SKLNf4+rED'",
      ),
    );
    expect(source, contains("'integrity'.toJS"));
    expect(source, contains("'crossOrigin'.toJS, 'anonymous'.toJS"));
    expect(source, contains("tesseractJsVersion = '6.0.1'"));
  });
}
