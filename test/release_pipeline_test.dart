import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CI artifacts are explicitly smoke builds without OAuth', () {
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('forevernote-web-smoke-no-oauth'));
    expect(ci, contains('forevernote-android-smoke-debug-apk'));
    expect(ci, contains('flutter build apk --debug'));
    expect(ci, isNot(contains('forevernote-android-release-apk')));
    expect(ci, isNot(contains('forevernote-web-release')));
    final windows = File('.github/workflows/windows-artifact.yml')
        .readAsStringSync();
    expect(windows, contains('windows-smoke-unsigned'));
    expect(windows, contains('flutter build windows --debug'));
  });

  test('official release workflow requires secrets and verifies artifacts', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    for (final required in const [
      'ANDROID_KEYSTORE_BASE64',
      'MACOS_CERTIFICATE_BASE64',
      'MACOS_NOTARY_KEY_BASE64',
      'WINDOWS_CERTIFICATE_BASE64',
      'GOOGLE_ANDROID_CLIENT_ID',
      'GOOGLE_WEB_CLIENT_ID',
      'GOOGLE_MACOS_CLIENT_ID',
      'GOOGLE_DESKTOP_CLIENT_ID',
      'GOOGLE_DESKTOP_CLIENT_SECRET',
      'apksigner',
      'codesign --verify',
      'notarytool submit',
      'stapler staple',
      'spctl -a',
      'signtool',
      'verify /pa',
      'dart-define-from-file=dart_defines.json',
    ]) {
      expect(release, contains(required), reason: 'Missing $required');
    }
    expect(release, contains('CN=Android Debug'));
    expect(release, contains('get-task-allow'));
  });
}
