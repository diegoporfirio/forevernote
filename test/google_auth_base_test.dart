import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/google_auth.dart';

void main() {
  test('requires the matching OAuth client for each platform', () {
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: true,
        platform: TargetPlatform.macOS,
        webClientId: 'web',
        androidClientId: '',
        iosClientId: '',
        macosClientId: 'mac',
      ),
      isTrue,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: true,
        platform: TargetPlatform.macOS,
        webClientId: '',
        androidClientId: 'android',
        iosClientId: '',
        macosClientId: 'mac',
      ),
      isFalse,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: false,
        platform: TargetPlatform.android,
        webClientId: '',
        androidClientId: 'android',
        iosClientId: '',
        macosClientId: '',
      ),
      isTrue,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: false,
        platform: TargetPlatform.android,
        webClientId: 'web',
        androidClientId: '',
        iosClientId: '',
        macosClientId: '',
      ),
      isTrue,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: false,
        platform: TargetPlatform.iOS,
        webClientId: 'web',
        androidClientId: 'android',
        iosClientId: '',
        macosClientId: 'mac',
      ),
      isFalse,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: false,
        platform: TargetPlatform.macOS,
        webClientId: '',
        androidClientId: '',
        iosClientId: 'ios',
        macosClientId: '',
      ),
      isTrue,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: false,
        platform: TargetPlatform.windows,
        webClientId: 'web',
        androidClientId: '',
        iosClientId: '',
        macosClientId: '',
      ),
      isTrue,
    );
    expect(
      isGoogleAuthConfiguredForPlatform(
        isWeb: false,
        platform: TargetPlatform.windows,
        webClientId: '',
        androidClientId: 'android',
        iosClientId: 'ios',
        macosClientId: 'mac',
      ),
      isFalse,
    );
  });

  test('selects the client id for the platform, preferring web on web', () {
    String pick(
      bool isWeb,
      TargetPlatform platform, {
      String web = 'web',
      String android = 'android',
      String ios = 'ios',
      String macos = 'mac',
    }) {
      return googleClientIdForPlatform(
        isWeb: isWeb,
        platform: platform,
        webClientId: web,
        androidClientId: android,
        iosClientId: ios,
        macosClientId: macos,
      );
    }

    expect(pick(true, TargetPlatform.macOS), 'web');
    expect(pick(false, TargetPlatform.android), 'android');
    expect(pick(false, TargetPlatform.iOS), 'ios');
    expect(pick(false, TargetPlatform.macOS), 'mac');
    expect(pick(false, TargetPlatform.macOS, macos: ''), 'ios');
    expect(pick(false, TargetPlatform.windows), 'web');
    expect(pick(false, TargetPlatform.linux), 'web');
  });

  test('GoogleAuthException keeps its message', () {
    const error = GoogleAuthException('expirou');
    expect(error.toString(), 'expirou');
    expect(error.message, 'expirou');
  });
}
