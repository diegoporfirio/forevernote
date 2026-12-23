import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

void main() {
  test('macOS Release uses Developer ID with hardened runtime', () {
    final project = File('macos/Runner.xcodeproj/project.pbxproj')
        .readAsStringSync();
    final match = RegExp(
      r'33CC10FD2044A3C60003C045 /\* Release \*/ = \{.*?\n\t\t\};',
      dotAll: true,
    ).firstMatch(project);
    expect(match, isNotNull);
    final release = match!.group(0)!;
    expect(
      release,
      contains('CODE_SIGN_IDENTITY = "Developer ID Application"'),
    );
    expect(release, contains('ENABLE_HARDENED_RUNTIME = YES'));
    expect(release, contains('CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO'));
    expect(release, isNot(contains('Apple Development')));
    final entitlements = File('macos/Runner/Release.entitlements')
        .readAsStringSync();
    expect(entitlements, isNot(contains('get-task-allow')));
  });

  for (final path in const [
    'macos/Runner/DebugProfile.entitlements',
    'macos/Runner/Release.entitlements',
  ]) {
    test('$path allows the app and Google Sign-In keychain groups', () {
      final document = XmlDocument.parse(File(path).readAsStringSync());
      final groups = document
          .findAllElements('key')
          .where((element) => element.innerText == 'keychain-access-groups')
          .map((element) => element.nextElementSibling)
          .whereType<XmlElement>()
          .single
          .findAllElements('string')
          .map((element) => element.innerText)
          .toList();

      expect(groups, contains(r'$(AppIdentifierPrefix)com.forevernote'));
      expect(groups, contains(r'$(AppIdentifierPrefix)com.google.GIDSignIn'));
      final bookmarkKey = document
          .findAllElements('key')
          .where(
            (element) =>
                element.innerText ==
                'com.apple.security.files.bookmarks.app-scope',
          );
      expect(bookmarkKey, isNotEmpty);
    });
  }
}
