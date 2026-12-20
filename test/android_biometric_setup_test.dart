import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

void main() {
  test('Android manifest declares the biometric permission', () {
    final document = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    final permissions = document
        .findAllElements('uses-permission')
        .map((element) => element.getAttribute('android:name'))
        .toList();

    expect(permissions, contains('android.permission.USE_BIOMETRIC'));
  });

  test('Android activity extends FlutterFragmentActivity', () {
    final source = File(
      'android/app/src/main/kotlin/com/forevernote/MainActivity.kt',
    ).readAsStringSync();

    expect(source, contains('FlutterFragmentActivity'));
  });

  for (final path in const [
    'android/app/src/main/res/values/styles.xml',
    'android/app/src/main/res/values-night/styles.xml',
    'android/app/src/main/res/values-v31/styles.xml',
    'android/app/src/main/res/values-night-v31/styles.xml',
  ]) {
    test('$path uses AppCompat themes for the biometric prompt', () {
      final document = XmlDocument.parse(File(path).readAsStringSync());
      final styles = {
        for (final style in document.findAllElements('style'))
          style.getAttribute('name'): style.getAttribute('parent') ?? '',
      };

      expect(styles['LaunchTheme'], startsWith('Theme.AppCompat'));
      expect(styles['NormalTheme'], startsWith('Theme.AppCompat'));
    });
  }
}
