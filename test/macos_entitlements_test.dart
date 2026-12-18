import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

void main() {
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
    });
  }
}
