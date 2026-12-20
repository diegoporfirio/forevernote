import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android release signing reads android/key.properties', () {
    final source = File('android/app/build.gradle.kts').readAsStringSync();
    final settings = File('android/settings.gradle.kts').readAsStringSync();
    expect(settings, contains('id("com.android.application") version "9.1.1"'));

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
    expect(source, isNot(contains('signingConfigs.getByName("debug")')));
    expect(source, contains('gradle.taskGraph.whenReady'));
    expect(source, contains('GradleException'));
    expect(source, contains('android/key.properties'));
    expect(source, isNot(contains('appcompat:1.2.0')));
  });

  test('Android manifest registers the scheduled notification receivers', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();

    expect(manifest, contains('android.permission.RECEIVE_BOOT_COMPLETED'));
    expect(
      manifest,
      contains(
        'com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver',
      ),
    );
    expect(
      manifest,
      contains(
        'com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver',
      ),
    );
    for (final action in const [
      'android.intent.action.BOOT_COMPLETED',
      'android.intent.action.MY_PACKAGE_REPLACED',
      'android.intent.action.QUICKBOOT_POWERON',
      'com.htc.intent.action.QUICKBOOT_POWERON',
    ]) {
      expect(manifest, contains(action));
    }
    expect(
      RegExp(
        r'android:exported="false"\s+android:name="com\.dexterous\.flutterlocalnotifications\.ScheduledNotificationReceiver"',
      ).hasMatch(manifest),
      isTrue,
    );
  });

  test('MainActivity implements the FLAG_SECURE channel', () {
    final source = File(
      'android/app/src/main/kotlin/com/forevernote/MainActivity.kt',
    ).readAsStringSync();

    expect(source, contains('forevernote/screen_security'));
    expect(source, contains('WindowManager.LayoutParams.FLAG_SECURE'));
    expect(source, contains('addFlags'));
    expect(source, contains('clearFlags'));
  });
}
