import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/google_auth_base.dart';

void main() {
  bool configured({
    bool isWeb = false,
    TargetPlatform platform = TargetPlatform.macOS,
    String web = '',
    String android = '',
    String ios = '',
    String macos = '',
  }) {
    return isGoogleAuthConfiguredForPlatform(
      isWeb: isWeb,
      platform: platform,
      webClientId: web,
      androidClientId: android,
      iosClientId: ios,
      macosClientId: macos,
    );
  }

  test('uses the web client id in the browser regardless of host OS', () {
    expect(
      googleClientIdForPlatform(
        isWeb: true,
        platform: TargetPlatform.macOS,
        webClientId: 'web',
        androidClientId: 'android',
        iosClientId: 'ios',
        macosClientId: 'macos',
      ),
      'web',
    );
    expect(
      googleClientIdForPlatform(
        isWeb: false,
        platform: TargetPlatform.macOS,
        webClientId: 'web',
        androidClientId: 'android',
        iosClientId: 'ios',
        macosClientId: '',
      ),
      'ios',
    );
  });

  test('requires the client for the current platform', () {
    expect(configured(isWeb: true, web: 'web'), isTrue);
    expect(configured(isWeb: true, ios: 'ios'), isFalse);
    expect(configured(platform: TargetPlatform.macOS, macos: 'mac'), isTrue);
    expect(configured(platform: TargetPlatform.macOS, ios: 'ios'), isTrue);
    expect(configured(platform: TargetPlatform.macOS, web: 'web'), isFalse);
    expect(configured(platform: TargetPlatform.iOS, ios: 'ios'), isTrue);
    expect(configured(platform: TargetPlatform.iOS, macos: 'mac'), isFalse);
    expect(configured(platform: TargetPlatform.android, web: 'web'), isTrue);
    expect(
      configured(platform: TargetPlatform.android, android: 'android'),
      isTrue,
    );
    expect(configured(platform: TargetPlatform.android, ios: 'ios'), isFalse);
  });
}
