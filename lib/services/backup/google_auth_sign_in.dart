import 'dart:async';

import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import 'google_auth_base.dart';

/// Google login on platforms with support for the `google_sign_in` plugin:
/// Android, iOS, macOS, and web.
class GoogleSignInAuthService implements GoogleAuthService {
  GoogleSignInAuthService({Future<SharedPreferences> Function()? preferences})
    : _preferences = preferences ?? SharedPreferences.getInstance;

  static const String _linkedKey = 'forevernote.google.drive.linked.v1';
  static const String _accountEmailKey =
      'forevernote.google.drive.account_email.v1';

  final Future<SharedPreferences> Function() _preferences;

  Future<void>? _initializing;
  SharedPreferences? _store;
  bool _linked = true;
  String? _accountEmail;
  GoogleSignInAccount? _account;
  GoogleSignInClientAuthorization? _authorization;
  StreamSubscription<GoogleSignInAuthenticationEvent>? _events;
  bool _webSdkTimedOut = false;

  /// Upper bound for a silent (non-interactive) authorization lookup. The
  /// web GIS token client has no error path when its iframe/callback never
  /// answers, so without a bound every silent Drive call (startup restore,
  /// refresh, download) would spin forever. A timeout is treated as "no
  /// silent session", which surfaces the normal reconnect flow instead.
  Duration silentAuthorizationTimeout = const Duration(seconds: 30);

  static const List<String> _scopes = [AppConfig.driveScope];

  bool get _usesAccountlessAuthorization =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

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
  String? get accountEmail =>
      _account?.email ?? (_linked ? _accountEmail : null);

  @override
  Future<bool> hasSavedSession() async {
    await restoreSession();
    if (_usesAccountlessAuthorization) {
      return _authorization != null;
    }
    if (kIsWeb) {
      // Web uses the OAuth token client directly; there is no separate
      // GoogleSignInAccount that must exist first.
      return await _webAuthorization() != null;
    }
    final account = _account;
    if (account == null) {
      return false;
    }
    return await _existingAuthorization(account) != null;
  }

  @override
  Future<void> restoreSession() async {
    if (kIsWeb) {
      await _ensureInitializedWithTimeout();
    } else {
      await _ensureInitialized();
    }
    if (kIsWeb) {
      if (!_linked || _authorization != null) {
        return;
      }
      final authorization = await _silentAuthorization();
      if (authorization != null) {
        _authorization = authorization;
      }
      return;
    }
    if (!_linked || _account != null || _authorization != null) {
      return;
    }
    if (_usesAccountlessAuthorization) {
      _authorization = await _silentAuthorization();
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
    final existing = _initializing;
    if (existing != null) {
      return existing;
    }
    final future = _initialize();
    _initializing = future;
    // A transient plugin/configuration failure must not poison every future
    // Drive call for the lifetime of the process.
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_initializing, future)) {
          _initializing = null;
        }
      },
    );
    return future;
  }

  Future<void> _initialize() async {
    try {
      final store = await _preferences();
      _store = store;
      _linked = store.getBool(_linkedKey) ?? true;
      _accountEmail = store.getString(_accountEmailKey);
    } catch (_) {
      // Without local preferences we still allow explicit connections and
      // default to the previous behavior of attempting a silent restore.
      _store = null;
      _linked = true;
      _accountEmail = null;
    }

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
          _accountEmail = user.email;
        case GoogleSignInAuthenticationEventSignOut():
          _account = null;
          _authorization = null;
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
    if (_usesAccountlessAuthorization) {
      await _ensureInitialized();
      return _accountlessClient(interactive: interactive);
    }

    await restoreSession();
    if (kIsWeb) {
      // On the web, request the Drive scope directly through the GIS token
      // client. This is one explicit popup from the connect button (login +
      // consent) and works without waiting for a separate GIS button sign-in.
      final existing = await _webAuthorization();
      if (existing != null) {
        if (interactive) {
          await _rememberConnected(_account?.email ?? _accountEmail);
        }
        return existing.authClient(scopes: _scopes);
      }
      if (!interactive) {
        throw GoogleAuthException(
          AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
        );
      }
      final authorization = await _authorizeWithoutAccount();
      _authorization = authorization;
      await _rememberConnected(_account?.email ?? _accountEmail);
      return authorization.authClient(scopes: _scopes);
    }

    var account = _account;
    if (account == null) {
      if (!interactive) {
        throw GoogleAuthException(
          AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
        );
      }
      if (!GoogleSignIn.instance.supportsAuthenticate()) {
        throw GoogleAuthException(
          AppStrings.tr('Use o botão do Google para entrar na conta.'),
        );
      }
      account = await _authenticate();
    }

    final authorization = await _authorize(account, interactive: interactive);
    if (interactive) {
      await _rememberConnected(account.email);
    }
    return authorization.authClient(scopes: _scopes);
  }

  /// The GIS web SDK loader has no error path: if the script is blocked or
  /// fails to load, its future never completes and login would spin forever.
  Future<void> _ensureInitializedWithTimeout() async {
    const message =
        'Não foi possível carregar o login do Google. Verifique sua conexão ou bloqueador de conteúdo e recarregue a página.';
    if (_webSdkTimedOut) {
      throw GoogleAuthException(AppStrings.tr(message));
    }
    try {
      await _ensureInitialized().timeout(const Duration(seconds: 20));
    } on TimeoutException {
      _webSdkTimedOut = true;
      throw GoogleAuthException(AppStrings.tr(message));
    }
  }

  Future<GoogleSignInClientAuthorization?> _webAuthorization() async {
    final cached = _authorization;
    if (cached != null) {
      return cached;
    }
    final silent = await _silentAuthorization();
    if (silent != null) {
      _authorization = silent;
    }
    return silent;
  }

  Future<GoogleSignInClientAuthorization> _authorizeWithoutAccount() async {
    try {
      return await GoogleSignIn.instance.authorizationClient
          .authorizeScopes(_scopes)
          .timeout(const Duration(minutes: 3));
    } on TimeoutException {
      throw GoogleAuthException(
        AppStrings.tr('Tempo esgotado aguardando o Google. Tente novamente.'),
      );
    } on Exception catch (error) {
      throw GoogleAuthException(
        AppStrings.tr(
          'Autorização do Google Drive negada ou indisponível: {error}',
          args: {'error': error},
        ),
      );
    }
  }

  Future<http.Client> _accountlessClient({required bool interactive}) async {
    if (!_linked && !interactive) {
      throw GoogleAuthException(
        AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
      );
    }

    // AuthorizationClient without a selected account returns a cached access
    // token only when this app already has Drive authorization. With
    // `promptIfUnauthorized: false` it never opens the Android Credential
    // Manager bottom sheet or a consent screen.
    final silent = await _silentAuthorization();
    if (silent != null) {
      _authorization = silent;
      if (interactive) {
        await _rememberConnected(_account?.email ?? _accountEmail);
      }
      return silent.authClient(scopes: _scopes);
    }
    _authorization = null;

    if (!interactive) {
      throw GoogleAuthException(
        AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
      );
    }
    if (!GoogleSignIn.instance.supportsAuthenticate()) {
      throw GoogleAuthException(
        AppStrings.tr('Use o botão do Google para entrar na conta.'),
      );
    }
    final account = _account ?? await _authenticate();
    _account = account;
    final authorization = await _authorize(account, interactive: true);
    _authorization = authorization;
    await _rememberConnected(account.email);
    return authorization.authClient(scopes: _scopes);
  }

  Future<GoogleSignInAccount> _authenticate() async {
    try {
      return await GoogleSignIn.instance.authenticate();
    } on Exception catch (error) {
      throw GoogleAuthException(
        AppStrings.tr(
          'Não foi possível entrar: {error}',
          args: {'error': error},
        ),
      );
    }
  }

  Future<GoogleSignInClientAuthorization?> _silentAuthorization() async {
    try {
      return await GoogleSignIn.instance.authorizationClient
          .authorizationForScopes(_scopes)
          .timeout(silentAuthorizationTimeout);
    } on TimeoutException {
      return null;
    } on Exception {
      return null;
    }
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

  Future<void> _rememberConnected(String? email) async {
    if (email != null && email.isNotEmpty) {
      _accountEmail = email;
    }
    _linked = true;
    final store = _store;
    if (store == null) {
      return;
    }
    try {
      await store.setBool(_linkedKey, true);
      final currentEmail = _accountEmail;
      if (currentEmail != null && currentEmail.isNotEmpty) {
        await store.setString(_accountEmailKey, currentEmail);
      }
    } catch (_) {
      // Persistence is best effort; the in-memory session still works.
    }
  }

  @override
  Future<void> signOut() async {
    await _ensureInitialized();
    try {
      await GoogleSignIn.instance.signOut();
    } finally {
      _account = null;
      _authorization = null;
      _accountEmail = null;
      _linked = false;
      final store = _store;
      if (store != null) {
        try {
          await store.setBool(_linkedKey, false);
          await store.remove(_accountEmailKey);
        } catch (_) {
          // Persistence is best effort.
        }
      }
    }
  }

  void dispose() {
    _events?.cancel();
  }
}
