import 'package:flutter/foundation.dart';

bool get isWeb => kIsWeb;

bool get isDesktopPlatform {
  if (kIsWeb) {
    return false;
  }
  return defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;
}

bool get isWindowsDesktop =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

/// Whether the platform can block system screenshots and app-switcher
/// thumbnails (Android FLAG_SECURE).
bool get supportsScreenCaptureBlocking =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Platforms where the cached master key can be bound to OS biometric access
/// control (Android Keystore or Apple Keychain). Other platforms stay
/// password-only instead of falling back to an app-level biometric prompt.
bool get supportsBiometricQuickUnlock {
  if (kIsWeb) {
    return false;
  }
  return defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;
}

String get platformName {
  if (kIsWeb) {
    return 'Web';
  }
  return switch (defaultTargetPlatform) {
    TargetPlatform.android => 'Android',
    TargetPlatform.iOS => 'iOS',
    TargetPlatform.macOS => 'macOS',
    TargetPlatform.windows => 'Windows',
    TargetPlatform.linux => 'Linux',
    TargetPlatform.fuchsia => 'Fuchsia',
  };
}

String get shortcutModifier {
  if (kIsWeb) {
    return 'Ctrl';
  }
  return defaultTargetPlatform == TargetPlatform.macOS ? '⌘' : 'Ctrl';
}
