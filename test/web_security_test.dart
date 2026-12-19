import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  String webIndexCsp() {
    final html = File('web/index.html').readAsStringSync();
    final header = html.toLowerCase().indexOf(
      'http-equiv="content-security-policy"',
    );
    expect(header, isNonNegative, reason: 'CSP meta tag not found');
    final contentStart = html.indexOf('content="', header);
    expect(contentStart, isNonNegative, reason: 'CSP content not found');
    final contentEnd = html.indexOf('"', contentStart + 'content="'.length);
    return html
        .substring(contentStart + 'content="'.length, contentEnd)
        .toLowerCase();
  }

  test('web index restricts external sources with a CSP', () {
    final csp = webIndexCsp();

    expect(csp, contains("default-src 'self'"));
    expect(csp, contains("object-src 'none'"));
    expect(csp, contains("base-uri 'self'"));
    expect(csp, contains('https://accounts.google.com'));
    expect(csp, contains('https://cdn.jsdelivr.net'));
    expect(csp, contains("'wasm-unsafe-eval'"));
  });

  test('web index enforces Trusted Types with a policy allowlist', () {
    final csp = webIndexCsp();
    expect(csp, contains("require-trusted-types-for 'script'"));
    expect(csp, contains('trusted-types'));
    for (final policy in const [
      'flutter-js',
      'flutter-engine',
      'gis-dart',
      'flutter-tesseract',
    ]) {
      expect(csp, contains(policy));
    }
    final scriptSrc =
        RegExp(r'script-src[^;]*').firstMatch(csp)?.group(0) ?? '';
    expect(scriptSrc, isNot(contains("'unsafe-inline'")));
    final html = File('web/index.html').readAsStringSync();
    expect(html, isNot(contains('<script id="splash-screen-script">')));
    expect(html, contains('<script src="splash_screen.js"></script>'));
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
    expect(source, contains("createPolicy"));
    expect(source, contains("'flutter-tesseract'"));
    expect(source, contains("createScriptURL"));
  });

  test('hosting layer denies framing via HTTP headers', () {
    final headers = File('web/_headers').readAsStringSync();
    expect(headers, contains("frame-ancestors 'none'"));
    expect(headers, contains('X-Frame-Options: DENY'));
    final docs = File('docs/WEB_HOSTING.md').readAsStringSync();
    expect(docs, contains("frame-ancestors 'none'"));
    expect(docs, contains('nginx'));
  });
}
