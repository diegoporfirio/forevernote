import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_config.dart';

void main() {
  test('release version metadata stays in sync across project files', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(
      r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml must declare version');
    expect(match!.group(1), AppConfig.appVersion);
    expect(int.parse(match.group(2)!), greaterThan(0));

    final changelog = File('CHANGELOG.md').readAsStringSync();
    expect(changelog, contains('## [${AppConfig.appVersion}]'));

    final readme = File('README.md').readAsStringSync();
    expect(readme, contains('MVP `${AppConfig.appVersion}`'));

    final extensionManifest = jsonDecode(
      File('browser_extension/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(extensionManifest['version'], AppConfig.appVersion);
  });
}
