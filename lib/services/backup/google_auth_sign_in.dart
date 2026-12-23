import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis_auth/googleapis_auth.dart' as gapis;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import 'google_auth_base.dart';
import 'google_web_activation.dart';

/// Google login on platforms with support for the `google_sign_in` plugin:
/// Android, iOS, macOS, and web.
class GoogleSignInAuthService implements GoogleAuthService {
  GoogleSignInAuthService({
    Future<SharedPreferences> Function()? preferences,
    @visibleForTesting FlutterSecureStorage? secureStorage,
    @visibleForTesting bool? isWeb,
    @visibleForTesting http.Client Function()? httpClientFactory,
    @visibleForTesting
    GoogleWebActivationStopper Function(GoogleWebActivationCallback)?
    activationListener,
  }) : _preferences = preferences ?? SharedPreferences.getInstance,
       _secureStorage = secureStorage ?? const FlutterSecureStorage(),
       _isWeb = isWeb ?? kIsWeb,
       _httpClientFactory = httpClientFactory ?? http.Client.new,
       _activationListener = activationListener ?? listenForGoogleWebActivation;

  static const String _linkedKey = 'forevernote.google.drive.linked.v1';
  static const String _connectedOnceKey =
      'forevernote.google.drive.connected_once.v1';
  static const String _accountEmailKey =
      'forevernote.google.drive.account_email.v1';
  static const String _webSessionKey = 'forevernote.google.web.session.v1';

  final Future<SharedPreferences> Function() _preferences;
  final FlutterSecureStorage _secureStorage;
  final bool _isWeb;
  final http.Client Function() _httpClientFactory;
  final GoogleWebActivationStopper Function(GoogleWebActivationCallback)
  _activationListener;

  Future<void>? _initializing;
  SharedPreferences? _store;
  bool _linked = true;
  bool _connectedOnce = false;
  String? _accountEmail;
  GoogleSignInAccount? _account;
  GoogleSignInClientAuthorization? _authorization;
  String? _webAccessToken;
  DateTime? _webTokenExpiresAt;
  bool _webTokenLoaded = false;
  bool _pluginAuthorizedInProcess = false;
  Future<String?>? _webRenewalInFlight;
  DateTime? _webRenewalBlockedUntil;
  GoogleWebActivationStopper? _stopActivation;
  final StreamController<void> _sessionEvents =
      StreamController<void>.broadcast();
  StreamSubscription<GoogleSignInAuthenticationEvent>? _events;
  bool _webSdkTimedOut = false;

  /// Safety margin below Google's one-hour access-token lifetime. The token
  /// is renewed proactively on the next browser interaction before it can
  /// expire.
  @visibleForTesting
  Duration webTokenLifetime = const Duration(minutes: 55);

  /// Renew the web token when less than this remains on a user interaction.
  @visibleForTesting
  Duration webRenewalMargin = const Duration(minutes: 10);

  /// Bound on the GIS renewal call triggered from a user gesture.
  @visibleForTesting
  Duration webRenewalTimeout = const Duration(seconds: 20);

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

  /// Emits when a previously expired web session was renewed from a user
  /// gesture and the Drive connection should be restored automatically.
  Stream<void> get sessionEvents => _sessionEvents.stream;

  @override
  Future<bool> hasSavedSession() async {
    await restoreSession();
    if (_usesAccountlessAuthorization) {
      return _authorization != null;
    }
    if (_isWeb) {
      return _hasValidWebToken();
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
        if (_webAccessToken != null || _webTokenExpiresAt != null) {
          _webAccessToken = null;
          _webTokenExpiresAt = null;
          await _clearPersistedWebSession();
        }
        return;
      }
      // The plugin keeps its own expiry-aware token cache. Re-read it on every
      // check instead of trusting the last authorization held here: GIS access
      // tokens expire after about an hour, and reusing the stale object sends
      // invalid_token to Drive until the user reconnects.
      final silent = await _silentAuthorization();
      if (silent != null) {
        _pluginAuthorizedInProcess = true;
        _authorization = silent;
        await _rememberWebToken(silent.accessToken);
        if (!_connectedOnce) {
          _connectedOnce = true;
          await _persistConnectedOnce();
        }
        return;
      }
      _authorization = null;
      if (_pluginAuthorizedInProcess) {
        // The plugin cache previously held a token in this page session and
        // now reports none: it expired or was revoked. Never fall back to a
        // stale persisted copy.
        _pluginAuthorizedInProcess = false;
        _webAccessToken = null;
        _webTokenExpiresAt = null;
        await _clearPersistedWebSession();
        return;
      }
      // Fresh page session: reuse the encrypted persisted access token until
      // its short lifetime ends; the next user interaction renews it before
      // expiry when `_connectedOnce` is set.
      if (!_hasValidWebToken() &&
          (_webAccessToken != null || _webTokenExpiresAt != null)) {
        _webAccessToken = null;
        _webTokenExpiresAt = null;
        await _clearPersistedWebSession();
      }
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
    _account = await _lightweightAuth();
  }

  /// Upper bound for interactive native sign-in/consent flows so an abandoned
  /// Credential Manager sheet or stalled plugin call never wedges the UI.
  Duration interactiveAuthTimeout = const Duration(minutes: 3);

  /// Monotonic counter incremented on every [signOut] so an in-flight web
  /// renewal that finishes afterwards cannot re-link the signed-out account.
  int _signOutGeneration = 0;

  /// True on native platforms where clearing an expired bearer token allows a
  /// single silent token refresh without forcing the user to sign in again.
  bool get supportsSilentTokenRetry => !_isWeb;

  Future<GoogleSignInAccount?> _lightweightAuth() async {
    try {
      final future = GoogleSignIn.instance.attemptLightweightAuthentication(
        reportAllExceptions: false,
      );
      if (future == null) {
        return null;
      }
      return await future.timeout(silentAuthorizationTimeout);
    } on TimeoutException {
      return null;
    } on Exception {
      return null;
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
      _connectedOnce = store.getBool(_connectedOnceKey) ?? false;
      _accountEmail = store.getString(_accountEmailKey);
    } catch (_) {
      // Without local preferences we still allow explicit connections and
      // default to the previous behavior of attempting a silent restore.
      _store = null;
      _linked = true;
      _connectedOnce = false;
      _accountEmail = null;
    }
    if (_isWeb) {
      await _loadPersistedWebToken();
    }

    final clientId = _clientIdForCurrentPlatform();
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    await GoogleSignIn.instance.initialize(
      clientId: isAndroid || clientId.isEmpty ? null : clientId,
      serverClientId: isAndroid && AppConfig.googleWebClientId.isNotEmpty
          ? AppConfig.googleWebClientId
          : null,
    );
    _webSdkTimedOut = false;
    _events = GoogleSignIn.instance.authenticationEvents.listen((event) {
      switch (event) {
        case GoogleSignInAuthenticationEventSignIn(:final user):
          _account = user;
          _accountEmail = user.email;
        case GoogleSignInAuthenticationEventSignOut():
          _account = null;
          _authorization = null;
          _webAccessToken = null;
          _webTokenExpiresAt = null;
      }
    });
    if (_isWeb) {
      _stopActivation = _activationListener(_onWebUserActivation);
    }
  }

  void _onWebUserActivation() {
    unawaited(_maybeRenewWebSessionForActivation());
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
      // client. The access token is kept in memory/encrypted browser storage
      // and renewed on user interaction before it expires; only the first
      // Connect click needs the Google consent popup.
      var token = _hasValidWebToken() ? _webAccessToken : null;
      if (token == null) {
        final renewing = _webRenewalInFlight;
        if (renewing != null) {
          await renewing;
          if (_hasValidWebToken()) {
            token = _webAccessToken;
          }
        }
      }
      if (token != null) {
        if (interactive) {
          await _rememberConnected(_account?.email ?? _accountEmail);
        }
        return _authorizedClientToken(token);
      }
      if (!interactive) {
        throw GoogleAuthException(
          AppStrings.tr('A sessão do Google expirou. Entre novamente.'),
        );
      }
      final authorization = await _authorizeWithoutAccount();
      _pluginAuthorizedInProcess = true;
      _webRenewalBlockedUntil = null;
      _authorization = authorization;
      await _rememberWebToken(authorization.accessToken, fresh: true);
      await _rememberConnected(_account?.email ?? _accountEmail);
      return _authorizedClientToken(authorization.accessToken);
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
    return _authorizedClientToken(authorization.accessToken);
  }

  http.Client _authorizedClientToken(String accessToken) {
    final client = gapis.authenticatedClient(
      _httpClientFactory(),
      gapis.AccessCredentials(
        gapis.AccessToken(
          'Bearer',
          accessToken,
          DateTime.now().toUtc().add(const Duration(hours: 1)),
        ),
        null,
        _scopes,
      ),
      closeUnderlyingClient: true,
    );
    return SignInAuthClient(
      client,
      onAccessDenied: () => _handleRejectedAuthorization(accessToken),
    );
  }

  Future<void> _handleRejectedAuthorization(String accessToken) async {
    if (_authorization?.accessToken == accessToken) {
      _authorization = null;
    }
    if (_webAccessToken == accessToken) {
      _webAccessToken = null;
      _webTokenExpiresAt = null;
      await _clearPersistedWebSession();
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

  bool _hasValidWebToken({Duration margin = Duration.zero}) {
    final token = _webAccessToken;
    final expiresAt = _webTokenExpiresAt;
    if (token == null || token.isEmpty || expiresAt == null) {
      return false;
    }
    return expiresAt.isAfter(DateTime.now().add(margin));
  }

  Future<void> _rememberWebToken(String token, {bool fresh = false}) async {
    if (!fresh && _webAccessToken == token && _webTokenExpiresAt != null) {
      return;
    }
    final expiresAt = DateTime.now().add(webTokenLifetime);
    _webAccessToken = token;
    _webTokenExpiresAt = expiresAt;
    await _persistWebSession(token, expiresAt);
  }

  Future<void> _persistWebSession(String token, DateTime expiresAt) async {
    if (!_isWeb) {
      return;
    }
    try {
      await _secureStorage.write(
        key: _webSessionKey,
        value: jsonEncode({
          'accessToken': token,
          'expiresAt': expiresAt.toUtc().toIso8601String(),
        }),
      );
    } catch (_) {
      // Encrypted browser storage may be unavailable (for example in tests or
      // insecure contexts); the in-memory token still works for this tab.
    }
  }

  Future<void> _loadPersistedWebToken() async {
    if (_webTokenLoaded) {
      return;
    }
    _webTokenLoaded = true;
    try {
      final raw = await _secureStorage.read(key: _webSessionKey);
      if (raw == null || raw.isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      final token = decoded['accessToken'];
      final expiresRaw = decoded['expiresAt'];
      if (token is! String || token.isEmpty || expiresRaw is! String) {
        return;
      }
      final expiresAt = DateTime.tryParse(expiresRaw);
      if (expiresAt == null) {
        return;
      }
      _webAccessToken ??= token;
      _webTokenExpiresAt ??= expiresAt;
    } catch (_) {
      // Corrupt or unavailable encrypted storage is treated as no saved token.
    }
  }

  Future<void> _clearPersistedWebSession() async {
    if (!_isWeb) {
      return;
    }
    try {
      await _secureStorage.delete(key: _webSessionKey);
    } catch (_) {
      // Best effort.
    }
  }

  Future<void> _persistConnectedOnce() async {
    final store = _store;
    if (store == null) {
      return;
    }
    try {
      await store.setBool(_connectedOnceKey, true);
    } catch (_) {
      // Persistence is best effort.
    }
  }

  /// Renews the web access token when the user interacts with the page (a
  /// browser gesture is required by Google Identity Services) and the current
  /// token is missing, expired, or close to expiry.
  Future<void> _maybeRenewWebSessionForActivation() async {
    if (!_isWeb || !_linked || !_connectedOnce) {
      return;
    }
    final blockedUntil = _webRenewalBlockedUntil;
    if (blockedUntil != null && blockedUntil.isAfter(DateTime.now())) {
      return;
    }
    final renewing = _webRenewalInFlight;
    if (renewing != null) {
      await renewing;
      return;
    }
    if (_hasValidWebToken(margin: webRenewalMargin)) {
      return;
    }
    await _renewWebSession();
  }

  @visibleForTesting
  Future<void> handleWebUserActivation() =>
      _maybeRenewWebSessionForActivation();

  Future<String?> _renewWebSession() {
    final existing = _webRenewalInFlight;
    if (existing != null) {
      return existing;
    }
    final future = _performWebRenewal();
    late final Future<String?> tracked;
    tracked = future.whenComplete(() {
      if (identical(_webRenewalInFlight, tracked)) {
        _webRenewalInFlight = null;
      }
    });
    _webRenewalInFlight = tracked;
    return tracked;
  }

  Future<String?> _performWebRenewal() async {
    final hadValidToken = _hasValidWebToken();
    final generation = _signOutGeneration;
    try {
      final authorization = await GoogleSignIn.instance.authorizationClient
          .authorizeScopes(_scopes)
          .timeout(webRenewalTimeout);
      // If signOut() ran while renewal was pending, never re-link the account.
      if (generation != _signOutGeneration || !_linked) {
        return null;
      }
      _pluginAuthorizedInProcess = true;
      _webRenewalBlockedUntil = null;
      _authorization = authorization;
      await _rememberWebToken(authorization.accessToken, fresh: true);
      if (!hadValidToken) {
        await _rememberConnected(_account?.email ?? _accountEmail);
        if (!_sessionEvents.isClosed) {
          _sessionEvents.add(null);
        }
      }
      return authorization.accessToken;
    } on TimeoutException {
      _webRenewalBlockedUntil = DateTime.now().add(const Duration(minutes: 1));
      return null;
    } on Exception {
      _webRenewalBlockedUntil = DateTime.now().add(const Duration(minutes: 1));
      return null;
    }
  }

  Future<GoogleSignInAccount> _authenticate() async {
    try {
      return await GoogleSignIn.instance.authenticate().timeout(
        interactiveAuthTimeout,
      );
    } on TimeoutException {
      throw GoogleAuthException(
        AppStrings.tr('Tempo esgotado aguardando o Google. Tente novamente.'),
      );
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
      return await account.authorizationClient
          .authorizationForScopes(_scopes)
          .timeout(silentAuthorizationTimeout);
    } on TimeoutException {
      return null;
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
      return await account.authorizationClient
          .authorizeScopes(_scopes)
          .timeout(interactiveAuthTimeout);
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

  Future<void> _rememberConnected(String? email) async {
    if (email != null && email.isNotEmpty) {
      _accountEmail = email;
    }
    _linked = true;
    _connectedOnce = true;
    final store = _store;
    if (store == null) {
      return;
    }
    try {
      await store.setBool(_linkedKey, true);
      await store.setBool(_connectedOnceKey, true);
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
    _signOutGeneration++;
    _linked = false;
    try {
      if (_isWeb) {
        await _ensureInitializedWithTimeout();
      } else {
        await _ensureInitialized().timeout(silentAuthorizationTimeout);
      }
      await GoogleSignIn.instance.signOut().timeout(
        const Duration(seconds: 10),
      );
    } catch (_) {
      // Best effort plugin sign-out: local state must always be cleared even
      // if GIS failed to load or signOut timed out.
    } finally {
      _account = null;
      _authorization = null;
      _webAccessToken = null;
      _webTokenExpiresAt = null;
      _pluginAuthorizedInProcess = false;
      _webRenewalBlockedUntil = null;
      _accountEmail = null;
      _linked = false;
      _connectedOnce = false;
      await _clearPersistedWebSession();
      final store = _store;
      if (store != null) {
        try {
          await store.setBool(_linkedKey, false);
          await store.setBool(_connectedOnceKey, false);
          await store.remove(_accountEmailKey);
        } catch (_) {
          // Persistence is best effort.
        }
      }
    }
  }

  void dispose() {
    _stopActivation?.call();
    _events?.cancel();
    if (!_sessionEvents.isClosed) {
      unawaited(_sessionEvents.close());
    }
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
