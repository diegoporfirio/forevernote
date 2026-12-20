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

  test('workflow actions are pinned and Gradle wrapper has a checksum', () {
    for (final path in [
      '.github/workflows/ci.yml',
      '.github/workflows/release.yml',
      '.github/workflows/windows-artifact.yml',
      '.github/workflows/nightly.yml',
    ]) {
      final content = File(path).readAsStringSync();
      for (final match in RegExp(r'uses:\s+([^\s]+)').allMatches(content)) {
        final action = match.group(1)!;
        expect(
          action,
          matches(RegExp(r'^[^@]+@[0-9a-f]{40}$')),
          reason: '$path should pin $action by commit SHA',
        );
      }
    }
    final wrapper = File('android/gradle/wrapper/gradle-wrapper.properties')
        .readAsStringSync();
    expect(
      wrapper,
      contains(
        'distributionSha256Sum=17f277867f6914d61b1aa02efab1ba7bb439ad652ca485cd8ca6842fccec6e43',
      ),
    );
  });

  test('CI covers iOS, Android/Windows integration, and plugin checks', () {
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('build-ios:'));
    expect(ci, contains('flutter build ios --simulator --debug'));
    expect(ci, contains('integration-android:'));
    expect(
      ci,
      contains('integration_test/native_services_test.dart -d emulator-5554'),
    );
    expect(ci, contains(':tesseract_ocr:testDebugUnitTest'));
    expect(ci, contains('Run Windows integration tests'));
    final options = File('analysis_options.yaml').readAsStringSync();
    expect(options, isNot(contains('third_party/**')));
    final nativeTest = File('integration_test/native_services_test.dart')
        .readAsStringSync();
    expect(
      nativeTest,
      contains('TargetPlatform.windows => const WindowsOcrService()'),
    );
    expect(nativeTest, isNot(contains('NoopOcrService')));
  });

  test('release signing is gated on analyze/format/test', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    expect(release, contains('Analyze, format & test gate'));
    expect(release, contains('flutter test --no-pub'));
    expect(release, contains('needs: gate'));
    // Every release job must depend on the gate (count the job headers).
    for (final job in const [
      'android-release:',
      'macos-release:',
      'windows-release:',
      'ios-release:',
      'web-release:',
    ]) {
      final at = release.indexOf('\n  $job');
      expect(at, isNonNegative, reason: 'missing job $job');
      // The needs: line sits within the first lines of the job header.
      final header = release.substring(at, at + 300);
      expect(header, contains('needs: gate'), reason: '$job not gated');
    }
  });

  test('CI collects coverage, enforces the lockfile, nightly audits run', () {
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('flutter test --no-pub --coverage'));
    expect(ci, contains('coverage/lcov.info'));
    expect(ci, contains('--enforce-lockfile'));
    expect(ci, isNot(contains('runs-on: macos-latest')));
    expect(ci, isNot(contains('runs-on: ubuntu-latest')));
    expect(ci, isNot(contains('runs-on: windows-latest')));

    final nightly = File('.github/workflows/nightly.yml').readAsStringSync();
    expect(nightly, contains('benchmark/scale_benchmark_test.dart'));
    expect(nightly, contains('test/gzip_stream_web_test.dart'));
    expect(nightly, contains('tool/osv_audit.py'));
    expect(nightly, contains('node --test browser_extension/popup.test.mjs'));
    expect(nightly, contains('schedule:'));
  });

  test('official release workflow signs and checks an iOS IPA', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    for (final required in const [
      'ios-release:',
      'IOS_CERTIFICATE_BASE64',
      'IOS_PROVISIONING_PROFILE_BASE64',
      'flutter build ipa --release',
      'export-options-plist=ios/ExportOptions.plist',
      'Authority=Apple Distribution',
      'forevernote-ios-release',
    ]) {
      expect(release, contains(required), reason: 'Missing $required');
    }
  });

  test(
    'release workflow scopes GOOGLE secrets per job behind an environment',
    () {
      final release = File('.github/workflows/release.yml').readAsStringSync();
      // No workflow-level env block exposing every GOOGLE_* secret to all jobs.
      expect(release, isNot(contains('\nenv:\n  GOOGLE_')));
      // Each signing/build job declares the release environment and its own
      // per-job GOOGLE_* env entries.
      expect(
        RegExp(r'environment: release').allMatches(release).length,
        5,
        reason: 'android/macos/windows/ios/web jobs need the environment',
      );
      for (final required in const [
        r'GOOGLE_ANDROID_CLIENT_ID: ${{ secrets.GOOGLE_ANDROID_CLIENT_ID }}',
        r'GOOGLE_IOS_CLIENT_ID: ${{ secrets.GOOGLE_IOS_CLIENT_ID }}',
        r'GOOGLE_MACOS_CLIENT_ID: ${{ secrets.GOOGLE_MACOS_CLIENT_ID }}',
        r'GOOGLE_DESKTOP_CLIENT_ID: ${{ secrets.GOOGLE_DESKTOP_CLIENT_ID }}',
        r'GOOGLE_DESKTOP_CLIENT_SECRET: ${{ secrets.GOOGLE_DESKTOP_CLIENT_SECRET }}',
      ]) {
        expect(
          release,
          contains(required),
          reason: 'Missing job env $required',
        );
      }
      expect(release, contains('cancel-in-progress: false'));
      expect(release, isNot(contains('cancel-in-progress: true')));
    },
  );

  test('every checkout disables credential persistence', () {
    for (final path in [
      '.github/workflows/ci.yml',
      '.github/workflows/release.yml',
      '.github/workflows/windows-artifact.yml',
      '.github/workflows/nightly.yml',
    ]) {
      final content = File(path).readAsStringSync();
      final checkouts = RegExp(r'uses:\s+actions/checkout@')
          .allMatches(content)
          .length;
      final persisted = RegExp(r'persist-credentials: false')
          .allMatches(content)
          .length;
      expect(persisted, checkouts, reason: '$path checkout hardening');
    }
  });

  test('release signing jobs skip the pub cache, gate and CI keep it', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    expect(RegExp(r'cache: true').allMatches(release).length, 1);
    final ci = File('.github/workflows/ci.yml').readAsStringSync();
    expect(ci, contains('cache: true'));
  });

  test('Windows unzip install is pinned and the timestamp URL is HTTPS', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    expect(release, contains('https://timestamp.digicert.com'));
    expect(release, isNot(contains('http://timestamp.digicert.com')));
    for (final path in [
      '.github/workflows/ci.yml',
      '.github/workflows/windows-artifact.yml',
    ]) {
      final content = File(path).readAsStringSync();
      expect(content, contains('choco install unzip --version='));
      expect(content, isNot(contains('choco install unzip -y')));
    }
  });

  test('release gate mirrors the web smoke build and trusted types check', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    expect(release, contains('Build web smoke bundle (no OAuth)'));
    expect(
      release,
      contains('node tool/check_web_trusted_types.mjs build/web'),
    );
  });

  test('release builds the AAB, a web bundle, and per-platform checksums', () {
    final release = File('.github/workflows/release.yml').readAsStringSync();
    for (final required in const [
      'flutter build appbundle --release',
      'build/app/outputs/bundle/release/app-release.aab',
      'web-release:',
      'flutter build web --release --dart-define-from-file=dart_defines.json',
      'forevernote-web-release',
      'checksums-android.txt',
      'checksums-macos.txt',
      'checksums-windows.txt',
      'checksums-ios.txt',
      'checksums-web.txt',
      'forevernote-android-checksums',
      'forevernote-macos-checksums',
      'forevernote-windows-checksums',
      'forevernote-ios-checksums',
      'forevernote-web-checksums',
      'Get-FileHash',
    ]) {
      expect(release, contains(required), reason: 'Missing $required');
    }
  });
}
