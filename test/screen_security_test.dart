import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/security/screen_security.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('forwards the setting to the Android method channel', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MethodChannelScreenSecurity.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(
        MethodChannelScreenSecurity.channel,
        null,
      );
      debugDefaultTargetPlatformOverride = null;
    });

    const security = MethodChannelScreenSecurity();
    await security.setSecure(true);
    await security.setSecure(false);

    expect(calls.map((call) => call.method), ['setSecure', 'setSecure']);
    expect(calls.map((call) => call.arguments), [
      {'enabled': true},
      {'enabled': false},
    ]);
  });

  test('does nothing on non-Android platforms', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MethodChannelScreenSecurity.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(
        MethodChannelScreenSecurity.channel,
        null,
      );
      debugDefaultTargetPlatformOverride = null;
    });

    await const MethodChannelScreenSecurity().setSecure(true);
    expect(calls, isEmpty);
  });
}
