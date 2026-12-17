import 'dart:async';

import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import 'google_auth_base.dart';

/// Google login on platforms with support for the `google_sign_in` plugin:
/// Android, iOS, macOS, and web.
class GoogleSignInAuthService implements GoogleAuthService {
  Future<void>? _initializing;
  GoogleSignInAccount? _account;
  StreamSubscription<GoogleSignInAuthenticationEvent>? _events;

  static const List<String> _scopes = [AppConfig.driveScope];

  @override
  bool get isConfigured => isGoogleAuthConfiguredForPlatform(
    isWeb: kIsWeb,
    platform: defaultTargetPlatform,
    webClientId: AppConfig.googleWebClientId,
    androidClientId: AppConfig.googleAndroidClientId,
    iosClientId: AppConfig.googleIosClientId,
    macosClientId: AppConfig.googleMacosClientId,
  );

  @override
  bool get requiresWebButton => kIsWeb;

  @override
  String? get accountEmail => _account?.email;

  @override
  Future<bool> hasSavedSession() async {
    await restoreSession();
    final account = _account;
    if (account == null) {
      return false;
    }
    return await _existingAuthorization(account) != null;
  }

  @override
  Future<void> restoreSession() async {
    await _ensureInitialized();
    if (_account != null) {
      return;
    }
    final future = GoogleSignIn.instance.attemptLightweightAuthentication(
      reportAllExceptions: false,
    );
    if (future != null) {
      _account = await future;
    }
  }

  Future<void> _ensureInitialized() {
    return _initializing ??= _initialize();
  }

  Future<void> _initialize() async {
    final clientId = _clientIdForCurrentPlatform();
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    await GoogleSignIn.instance.initialize(
      clientId: isAndroid || clientId.isEmpty ? null : clientId,
      serverClientId: isAndroid && AppConfig.googleWebClientId.isNotEmpty
          ? AppConfig.googleWebClientId
          : null,
    );
    _events = GoogleSignIn.instance.authenticationEvents.listen((event) {
      switch (event) {
        case GoogleSignInAuthenticationEventSignIn(:final user):
          _account = user;
        case GoogleSignInAuthenticationEventSignOut():
          _account = null;
      }
    });
  }

  String _clientIdForCurrentPlatform() {
    return googleClientIdForPlatform(
      isWeb: kIsWeb,
      platform: defaultTargetPlatform,
      webClientId: AppConfig.googleWebClientId,
      androidClientId: AppConfig.googleAndroidClientId,
      iosClientId: AppConfig.googleIosClientId,
      macosClientId: AppConfig.googleMacosClientId,
    );
  }

  @override
  Future<http.Client> client({bool interactive = false}) async {
    if (!isConfigured) {
      throw GoogleAuthException(
        AppStrings.tr('O Google Drive ainda não foi configurado neste build.'),
      );
    }
    await restoreSession();
    var account = _account;
    if (account == null) {
      if (!interactive) {
        throw GoogleAuthException(
          AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
        );
      }
      if (kIsWeb || !GoogleSignIn.instance.supportsAuthenticate()) {
        throw GoogleAuthException(
          AppStrings.tr('Use o botão do Google para entrar na conta.'),
        );
      }
      try {
        account = await GoogleSignIn.instance.authenticate();
      } on Exception catch (error) {
        throw GoogleAuthException(
          AppStrings.tr(
            'Não foi possível entrar: {error}',
            args: {'error': error},
          ),
        );
      }
      _account = account;
    }

    final authorization = await _authorize(account, interactive: interactive);
    return authorization.authClient(scopes: _scopes);
  }

  Future<GoogleSignInClientAuthorization?> _existingAuthorization(
    GoogleSignInAccount account,
  ) async {
    try {
      return await account.authorizationClient.authorizationForScopes(_scopes);
    } on Exception {
      return null;
    }
  }

  Future<GoogleSignInClientAuthorization> _authorize(
    GoogleSignInAccount account, {
    required bool interactive,
  }) async {
    final existing = await _existingAuthorization(account);
    if (existing != null) {
      return existing;
    }
    if (!interactive) {
      throw GoogleAuthException(
        AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
      );
    }
    try {
      return await account.authorizationClient.authorizeScopes(_scopes);
    } on Exception catch (error) {
      throw GoogleAuthException(
        AppStrings.tr(
          'Autorização do Google Drive negada ou indisponível: {error}',
          args: {'error': error},
        ),
      );
    }
  }

  @override
  Future<void> signOut() async {
    await _ensureInitialized();
    await GoogleSignIn.instance.signOut();
    _account = null;
  }

  void dispose() {
    _events?.cancel();
  }
}
