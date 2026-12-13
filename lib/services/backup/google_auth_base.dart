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

  /// Checks whether a saved session exists without opening a login UI.
  Future<bool> hasSavedSession();

  Future<void> restoreSession();

  Future<http.Client> client();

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
