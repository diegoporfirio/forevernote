import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import 'google_auth_base.dart';

/// Google login on desktop (Windows) via the OAuth 2.0 loopback flow for
/// installed applications.
///
/// The refresh token is kept in the system's secure storage. The browser is
/// opened once and returns to `http://localhost:<port>`.
class DesktopGoogleAuthService implements GoogleAuthService {
  DesktopGoogleAuthService({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _refreshTokenKey = 'forevernote.google.refresh_token.v1';
  static const List<String> _scopes = [AppConfig.driveScope];

  final FlutterSecureStorage _storage;
  String? _refreshToken;

  @override
  bool get isConfigured => AppConfig.hasDesktopClientId;

  @override
  bool get requiresWebButton => false;

  @override
  String? get accountEmail => null;

  @override
  Future<bool> hasSavedSession() async {
    await restoreSession();
    return _refreshToken != null && _refreshToken!.isNotEmpty;
  }

  @override
  Future<void> restoreSession() async {
    _refreshToken ??= await _storage.read(key: _refreshTokenKey);
  }

  @override
  Future<http.Client> client({bool interactive = false}) async {
    if (!isConfigured) {
      throw GoogleAuthException(
        AppStrings.tr(
          'Configure GOOGLE_DESKTOP_CLIENT_ID e GOOGLE_DESKTOP_CLIENT_SECRET para usar o Drive no Windows.',
        ),
      );
    }
    await restoreSession();
    final clientId = ClientId(
      AppConfig.googleDesktopClientId,
      AppConfig.googleDesktopClientSecret,
    );

    final token = _refreshToken;
    if (token != null && token.isNotEmpty) {
      try {
        return await clientViaRefreshToken(clientId, token, _scopes);
      } on Exception {
        await _storage.delete(key: _refreshTokenKey);
        _refreshToken = null;
      }
    }

    if (!interactive) {
      throw GoogleAuthException(
        AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
      );
    }

    final credentials = await obtainAccessCredentialsViaUserConsent(
      clientId,
      _scopes,
      http.Client(),
      (uri) {
        unawaited(
          launchUrl(Uri.parse(uri), mode: LaunchMode.externalApplication),
        );
      },
    );
    final refreshToken = credentials.refreshToken;
    if (refreshToken != null && refreshToken.isNotEmpty) {
      await _storage.write(key: _refreshTokenKey, value: refreshToken);
      _refreshToken = refreshToken;
    }
    return autoRefreshingClient(clientId, credentials, http.Client());
  }

  @override
  Future<void> signOut() async {
    await _storage.delete(key: _refreshTokenKey);
    _refreshToken = null;
  }
}

GoogleAuthService? createDesktopGoogleAuthService() {
  if (!AppConfig.hasDesktopClientId) {
    return null;
  }
  return DesktopGoogleAuthService();
}
