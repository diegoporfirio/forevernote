import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android release signing reads android/key.properties', () {
    final source = File('android/app/build.gradle.kts').readAsStringSync();

    expect(
      source,
      contains(
        'val keystorePropertiesFile = rootProject.file("key.properties")',
      ),
    );
    expect(
      source,
      contains(
        'keystoreProperties.load(FileInputStream(keystorePropertiesFile))',
      ),
    );
    expect(source, contains('signingConfigs.getByName("release")'));
    expect(source, isNot(contains('appcompat:1.2.0')));
  });
}
