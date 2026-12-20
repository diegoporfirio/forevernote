import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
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
    expect(csp, contains("'wasm-unsafe-eval'"));
    expect(csp, isNot(contains('cdn.jsdelivr.net')));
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
      'flutter-tesseract-worker',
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

  test('Tesseract OCR runtime is self-hosted and SRI-pinned', () {
    final source = File('third_party/tesseract_ocr/lib/tesseract_ocr_web.dart')
        .readAsStringSync();
    final loader = File('web/tesseract/tesseract.min.js');
    final worker = File('web/tesseract/worker.min.js');
    final core = File('web/tesseract/tesseract-core-simd.wasm.js');
    expect(loader.existsSync(), isTrue);
    expect(worker.existsSync(), isTrue);
    expect(core.existsSync(), isTrue);

    final digest = base64Encode(sha384.convert(loader.readAsBytesSync()).bytes);
    expect(source, contains("'sha384-$digest'"));
    expect(source, contains("'integrity'.toJS, tesseractJsSRI.toJS"));
    expect(source, contains("'tesseract/tesseract.min.js'"));
    expect(source, contains("'tesseract/worker.min.js'"));
    expect(source, contains("'tesseract/tesseract-core-simd.wasm.js'"));
    expect(source, contains("'workerPath': workerUrl"));
    expect(source, contains("'corePath': coreUrl"));
    expect(source, contains("'workerBlobURL': false"));
    expect(source, contains('createPolicy'));
    expect(source, contains("'flutter-tesseract'"));
    expect(source, contains('createScriptURL'));
    expect(source, contains("'__fnTrustedScriptUrl'"));
    expect(source, isNot(contains('cdn.jsdelivr.net')));

    final loaderSource = loader.readAsStringSync();
    expect(loaderSource, contains('__fnTrustedScriptUrl'));
    final workerSource = worker.readAsStringSync();
    expect(workerSource, contains("createPolicy('flutter-tesseract-worker'"));
    expect(workerSource, contains('createScriptURL'));
    expect(workerSource, contains('importScripts'));

    final browserCheck = File('tool/check_web_trusted_types.mjs')
        .readAsStringSync();
    expect(browserCheck, contains("Tesseract.createWorker('eng'"));
    expect(browserCheck, contains('tesseract-core-simd.wasm.js'));
    expect(browserCheck, contains('assets/assets/tessdata'));
    expect(browserCheck, isNot(contains('cdn.jsdelivr.net')));
  });

  test('hosting layer denies framing via HTTP headers', () {
    final headers = File('web/_headers').readAsStringSync();
    expect(headers, contains("frame-ancestors 'none'"));
    expect(headers, contains('X-Frame-Options: DENY'));
    expect(headers, contains('Strict-Transport-Security:'));
    expect(headers, contains('X-Content-Type-Options: nosniff'));
    expect(headers, contains('Cross-Origin-Opener-Policy:'));
    expect(headers, contains('Cross-Origin-Resource-Policy: same-origin'));
    expect(headers, contains('payment=()'));
    final docs = File('docs/WEB_HOSTING.md').readAsStringSync();
    expect(docs, contains("frame-ancestors 'none'"));
    expect(docs, contains('nginx'));
    expect(docs, contains('Strict-Transport-Security'));
    expect(docs, contains('X-Content-Type-Options'));
  });

  test('committed WASM and worker artifacts match pinned digests', () {
    // These binaries execute in the vault origin. Pinning their SHA-384
    // means a tampered or accidentally refreshed artifact fails the suite
    // until a maintainer consciously updates the digest (the Tesseract
    // loader already carries SRI in the app code itself).
    const pinned = {
      'web/sqlite3.wasm': 'sha384-AZpDMqrGF9tZSRGG30QcoWQbRv4uQNCAQWeY1iTJas7l0yXeOW6plYiCt3DsFzw9',
      'web/sqlite3mc.wasm': 'sha384-AnumdUeRbwJFzNh6cxDscFHnOzbaHX2gvfQLazWzXdMEvxKNOIGQF0A6na2bDhCX',
      'web/drift_worker.js': 'sha384-JtK2TQK3SoQC+ds4v7lHXx2ncm3z1v8bKq4I28DvpaoVhd18j3zyN49zWhIOia5D',
      'web/tesseract/worker.min.js': 'sha384-I91HFp5EzR0oFOexlbwaiwAglvdG3GYXTf0kq1apLf8JzcUG0sKU0+AacZgnEsf9',
      'web/tesseract/tesseract-core-simd.wasm.js': 'sha384-gZAb4UDTypwF5EiJkLDa2s3Mp8JVif4/nbvQloFOL6UFo8sM4hjCxmc9H6LDxvdC',
    };
    for (final entry in pinned.entries) {
      final file = File(entry.key);
      expect(file.existsSync(), isTrue, reason: entry.key);
      final digest = base64Encode(sha384.convert(file.readAsBytesSync()).bytes);
      expect('sha384-$digest', entry.value, reason: entry.key);
    }
  });
}
