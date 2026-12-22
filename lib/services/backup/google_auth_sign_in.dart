import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis_auth/googleapis_auth.dart' as gapis;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import 'google_auth_base.dart';

/// Google login on platforms with support for the `google_sign_in` plugin:
/// Android, iOS, macOS, and web.
class GoogleSignInAuthService implements GoogleAuthService {
  GoogleSignInAuthService({
    Future<SharedPreferences> Function()? preferences,
    @visibleForTesting bool? isWeb,
    @visibleForTesting http.Client Function()? httpClientFactory,
  }) : _preferences = preferences ?? SharedPreferences.getInstance,
       _isWeb = isWeb ?? kIsWeb,
       _httpClientFactory = httpClientFactory ?? http.Client.new;

  static const String _linkedKey = 'forevernote.google.drive.linked.v1';
  static const String _accountEmailKey =
      'forevernote.google.drive.account_email.v1';

  final Future<SharedPreferences> Function() _preferences;
  final bool _isWeb;
  final http.Client Function() _httpClientFactory;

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
      !_isWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  bool get isConfigured => isGoogleAuthConfiguredForPlatform(
    isWeb: _isWeb,
    platform: defaultTargetPlatform,
    webClientId: AppConfig.googleWebClientId,
    androidClientId: AppConfig.googleAndroidClientId,
    iosClientId: AppConfig.googleIosClientId,
    macosClientId: AppConfig.googleMacosClientId,
  );

  @override
  bool get requiresWebButton => _isWeb;

  @override
  String? get accountEmail =>
      _account?.email ?? (_linked ? _accountEmail : null);

  @override
  Future<bool> hasSavedSession() async {
    await restoreSession();
    if (_usesAccountlessAuthorization || _isWeb) {
      return _authorization != null;
    }
    final account = _account;
    if (account == null) {
      return false;
    }
    return await _existingAuthorization(account) != null;
  }

  @override
  Future<void> restoreSession() async {
    if (_isWeb) {
      await _ensureInitializedWithTimeout();
      if (!_linked) {
        _authorization = null;
        return;
      }
      // The plugin keeps its own expiry-aware token cache. Re-read it on every
      // check instead of trusting the last authorization held here: GIS access
      // tokens expire after about an hour, and reusing the stale object sends
      // invalid_token to Drive until the user reconnects.
      _authorization = await _silentAuthorization();
      return;
    }
    await _ensureInitialized();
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
      isWeb: _isWeb,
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
    if (_isWeb) {
      // On the web, request the Drive scope directly through the GIS token
      // client. This is one explicit popup from the connect button (login +
      // consent) and works without waiting for a separate GIS button sign-in.
      final existing = _linked ? _authorization : null;
      if (existing != null) {
        if (interactive) {
          await _rememberConnected(_account?.email ?? _accountEmail);
        }
        return _authorizedClient(existing);
      }
      if (!interactive) {
        throw GoogleAuthException(
          AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
        );
      }
      final authorization = await _authorizeWithoutAccount();
      _authorization = authorization;
      await _rememberConnected(_account?.email ?? _accountEmail);
      return _authorizedClient(authorization);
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
    return _authorizedClient(authorization);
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
      return _authorizedClient(silent);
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
    return _authorizedClient(authorization);
  }

  http.Client _authorizedClient(GoogleSignInClientAuthorization authorization) {
    final client = gapis.authenticatedClient(
      _httpClientFactory(),
      gapis.AccessCredentials(
        gapis.AccessToken(
          'Bearer',
          authorization.accessToken,
          DateTime.now().toUtc().add(const Duration(hours: 1)),
        ),
        null,
        _scopes,
      ),
      closeUnderlyingClient: true,
    );
    return SignInAuthClient(
      client,
      onAccessDenied: () =>
          _handleRejectedAuthorization(authorization.accessToken),
    );
  }

  Future<void> _handleRejectedAuthorization(String accessToken) async {
    if (_authorization?.accessToken == accessToken) {
      _authorization = null;
    }
    try {
      await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(
        accessToken: accessToken,
      );
    } catch (_) {
      // Evicting the plugin cache is best effort; the service already stopped
      // using the rejected token and the caller marks the session expired.
    }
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

/// HTTP client for Drive that turns an expired/rejected Google access token
/// into a [GoogleAuthException], clearing the cached token first so the next
/// interactive connect obtains a new one instead of retrying the same invalid
/// bearer token.
class SignInAuthClient extends http.BaseClient {
  SignInAuthClient(this._inner, {required this.onAccessDenied});

  final http.Client _inner;
  final Future<void> Function() onAccessDenied;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    http.StreamedResponse response;
    try {
      response = await _inner.send(request);
    } on gapis.AccessDeniedException {
      await _reject();
    }
    if (response.statusCode == 401) {
      try {
        await response.stream.drain<void>();
      } catch (_) {
        // The status is authoritative; ignore a broken error stream.
      }
      await _reject();
    }
    return response;
  }

  Future<Never> _reject() async {
    await onAccessDenied();
    throw GoogleAuthException(
      AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
    );
  }

  @override
  void close() {
    _inner.close();
  }
}
