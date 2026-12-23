import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/platform_support.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('platform capabilities match each native target', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(isDesktopPlatform, isFalse);
    expect(isWindowsDesktop, isFalse);
    expect(supportsScreenCaptureBlocking, isTrue);
    expect(supportsBiometricQuickUnlock, isTrue);
    expect(platformName, 'Android');
    expect(shortcutModifier, 'Ctrl');

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(isDesktopPlatform, isFalse);
    expect(supportsScreenCaptureBlocking, isFalse);
    expect(supportsBiometricQuickUnlock, isTrue);
    expect(platformName, 'iOS');

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    expect(isDesktopPlatform, isTrue);
    expect(isWindowsDesktop, isFalse);
    expect(supportsScreenCaptureBlocking, isFalse);
    expect(supportsBiometricQuickUnlock, isTrue);
    expect(platformName, 'macOS');
    expect(shortcutModifier, '⌘');

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(isDesktopPlatform, isTrue);
    expect(isWindowsDesktop, isTrue);
    expect(supportsScreenCaptureBlocking, isFalse);
    expect(supportsBiometricQuickUnlock, isFalse);
    expect(platformName, 'Windows');
    expect(shortcutModifier, 'Ctrl');

    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(isDesktopPlatform, isTrue);
    expect(isWindowsDesktop, isFalse);
    expect(supportsBiometricQuickUnlock, isFalse);
    expect(platformName, 'Linux');

    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    expect(isDesktopPlatform, isFalse);
    expect(platformName, 'Fuchsia');
  });

  test('isWeb reflects kIsWeb (false on VM tests)', () {
    expect(isWeb, isFalse);
  });
}
