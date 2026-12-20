import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _pubspecVersion() {
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final match = RegExp(
    r'^version:\s*(\d+\.\d+\.\d+)',
    multiLine: true,
  ).firstMatch(pubspec);
  expect(match, isNotNull, reason: 'pubspec.yaml version not found');
  return match!.group(1)!;
}

void main() {
  test('pubspec version matches the browser extension manifest', () {
    final manifest = jsonDecode(
      File('browser_extension/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(manifest['version'], _pubspecVersion());
  });

  test('AppConfig.appVersion matches the pubspec version name', () {
    final appConfig = File('lib/core/app_config.dart').readAsStringSync();
    final match = RegExp(r"appVersion = '(\d+\.\d+\.\d+)'")
        .firstMatch(appConfig);
    expect(match, isNotNull, reason: 'AppConfig.appVersion not found');
    expect(match!.group(1), _pubspecVersion());
  });

  test('every workflow pins the Flutter version from .fvmrc', () {
    final fvmrc =
        jsonDecode(File('.fvmrc').readAsStringSync()) as Map<String, dynamic>;
    final pinned = fvmrc['flutter'] as String;
    final workflows = Directory('.github/workflows')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.yml'));
    expect(workflows, isNotEmpty);
    for (final workflow in workflows) {
      final versions = RegExp(r"flutter-version:\s*'([^']+)'")
          .allMatches(workflow.readAsStringSync())
          .map((m) => m.group(1));
      for (final version in versions) {
        expect(
          version,
          pinned,
          reason: '${workflow.path} pins Flutter $version, .fvmrc pins $pinned',
        );
      }
    }
  });
}
