import 'package:flutter/foundation.dart';

import 'dart:async';

import 'package:http/http.dart' as http;

class GoogleAuthException implements Exception {
  const GoogleAuthException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Common contract between native login (Android/iOS/macOS/web) and the
/// loopback flow used on Windows.
abstract class GoogleAuthService {
  bool get isConfigured;

  /// On the web, login must be done with the official Google Identity
  /// Services button, not a regular button.
  bool get requiresWebButton;

  String? get accountEmail;

  /// Checks whether a saved session with Drive authorization exists without
  /// opening any Google UI.
  ///
  /// Implementations must not trigger sign-in or consent screens here.
  Future<bool> hasSavedSession();

  Future<void> restoreSession();

  /// Returns an HTTP client for Drive API calls.
  ///
  /// When [interactive] is false (the default), this must never open Google
  /// sign-in or consent screens; if the user needs to sign in or grant access,
  /// it throws [GoogleAuthException]. Only explicit user actions, such as the
  /// "Connect Google Drive" button, should pass `interactive: true`.
  Future<http.Client> client({bool interactive = false});

  Future<void> signOut();
}

/// Whether this build has the OAuth client required by the current platform.
bool isGoogleAuthConfiguredForPlatform({
  required bool isWeb,
  required TargetPlatform platform,
  required String webClientId,
  required String androidClientId,
  required String iosClientId,
  required String macosClientId,
}) {
  if (isWeb) {
    return webClientId.isNotEmpty;
  }
  return switch (platform) {
    TargetPlatform.android =>
      webClientId.isNotEmpty || androidClientId.isNotEmpty,
    TargetPlatform.iOS => iosClientId.isNotEmpty,
    TargetPlatform.macOS => macosClientId.isNotEmpty || iosClientId.isNotEmpty,
    _ => webClientId.isNotEmpty,
  };
}

/// OAuth client ID to use for the current platform.
///
/// On the web the browser's `defaultTargetPlatform` is the host OS (for
/// example macOS), so `kIsWeb` must be checked before the platform switch.
String googleClientIdForPlatform({
  required bool isWeb,
  required TargetPlatform platform,
  required String webClientId,
  required String androidClientId,
  required String iosClientId,
  required String macosClientId,
}) {
  if (isWeb) {
    return webClientId;
  }
  return switch (platform) {
    TargetPlatform.android => androidClientId,
    TargetPlatform.iOS => iosClientId,
    TargetPlatform.macOS =>
      macosClientId.isNotEmpty ? macosClientId : iosClientId,
    _ => webClientId,
  };
}
