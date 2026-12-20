import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Controls OS-level capture protection (Android FLAG_SECURE).
abstract class ScreenSecurity {
  Future<void> setSecure(bool enabled);
}

class MethodChannelScreenSecurity implements ScreenSecurity {
  const MethodChannelScreenSecurity();

  static const MethodChannel channel = MethodChannel(
    'forevernote/screen_security',
  );

  @override
  Future<void> setSecure(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    try {
      await channel.invokeMethod<void>('setSecure', {'enabled': enabled});
    } on MissingPluginException {
      // The native channel is not available (for example in tests).
    } on PlatformException {
      // Keep the platform default (FLAG_SECURE starts enabled on Android).
    }
  }
}

final screenSecurityProvider = Provider<ScreenSecurity>((ref) {
  return const MethodChannelScreenSecurity();
});
