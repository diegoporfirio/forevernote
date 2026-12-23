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
  DesktopGoogleAuthService({
    FlutterSecureStorage? storage,
    String? desktopClientId,
    String? desktopClientSecret,
    Future<AutoRefreshingAuthClient> Function(
      ClientId clientId,
      String refreshToken,
      List<String> scopes,
    )?
    refreshClient,
  }) : _storage = storage ?? const FlutterSecureStorage(),
       _clientId = desktopClientId ?? AppConfig.googleDesktopClientId,
       _clientSecret =
           desktopClientSecret ?? AppConfig.googleDesktopClientSecret,
       _refreshClient = refreshClient ?? clientViaRefreshToken;

  static const String _refreshTokenKey = 'forevernote.google.refresh_token.v1';
  static const List<String> _scopes = [AppConfig.driveScope];

  final FlutterSecureStorage _storage;
  final String _clientId;
  final String _clientSecret;
  final Future<AutoRefreshingAuthClient> Function(
    ClientId clientId,
    String refreshToken,
    List<String> scopes,
  )
  _refreshClient;
  String? _refreshToken;

  @override
  bool get isConfigured => _clientId.isNotEmpty && _clientSecret.isNotEmpty;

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
    final clientId = ClientId(_clientId, _clientSecret);

    final token = _refreshToken;
    if (token != null && token.isNotEmpty) {
      try {
        return await _refreshClient(clientId, token, _scopes);
      } on AccessDeniedException {
        await _clearRefreshToken();
      } on ServerRequestFailedException catch (error) {
        if (_isPermanentRefreshFailure(error)) {
          await _clearRefreshToken();
        } else {
          throw GoogleAuthException(
            AppStrings.tr(
              'Não foi possível conectar ao Google. Verifique sua conexão e tente novamente.',
            ),
          );
        }
      } on Exception {
        // A network/timeout failure must not sign the user out: keep the
        // refresh token so the next attempt can reuse it.
        throw GoogleAuthException(
          AppStrings.tr(
            'Não foi possível conectar ao Google. Verifique sua conexão e tente novamente.',
          ),
        );
      }
    }

    if (!interactive) {
      throw GoogleAuthException(
        AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
      );
    }

    final consentClient = http.Client();
    final AccessCredentials credentials;
    try {
      credentials = await obtainAccessCredentialsViaUserConsent(
        clientId,
        _scopes,
        consentClient,
        (uri) {
          unawaited(
            launchUrl(
              Uri.parse(uri),
              mode: LaunchMode.externalApplication,
            ).then((opened) {
              if (!opened) {
                consentClient.close();
              }
            }),
          );
        },
      ).timeout(const Duration(minutes: 3));
    } on TimeoutException {
      throw GoogleAuthException(
        AppStrings.tr('Tempo esgotado aguardando o Google. Tente novamente.'),
      );
    } finally {
      consentClient.close();
    }
    final refreshToken = credentials.refreshToken;
    if (refreshToken != null && refreshToken.isNotEmpty) {
      await _storage.write(key: _refreshTokenKey, value: refreshToken);
      _refreshToken = refreshToken;
    }
    return autoRefreshingClient(clientId, credentials, http.Client());
  }

  Future<void> _clearRefreshToken() async {
    await _storage.delete(key: _refreshTokenKey);
    _refreshToken = null;
  }

  static bool _isPermanentRefreshFailure(ServerRequestFailedException error) {
    final content = (error.responseContent?.toString() ?? '').toLowerCase();
    if (content.contains('invalid_grant') ||
        content.contains('invalid_client') ||
        content.contains('unauthorized_client') ||
        content.contains('invalid_token')) {
      return true;
    }
    return error.statusCode == 400 || error.statusCode == 401;
  }

  @override
  Future<void> signOut() async {
    await _clearRefreshToken();
  }
}

GoogleAuthService? createDesktopGoogleAuthService() {
  if (!AppConfig.hasDesktopClientId) {
    return null;
  }
  return DesktopGoogleAuthService();
}
