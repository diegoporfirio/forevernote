import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/google_auth_base.dart';
import 'package:forevernote/services/backup/google_auth_sign_in.dart';
import 'package:forevernote/services/backup/google_web_activation.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:googleapis_auth/googleapis_auth.dart'
    show AccessDeniedException;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  AuthenticationResults? lightweightResult;
  AuthenticationResults? authenticateResult;
  ClientAuthorizationTokenData? authorization;
  bool authorizationLookupThrows = false;
  bool authorizationLookupHangs = false;
  bool authorizeScopesThrows = false;
  int initCalls = 0;
  int initFailures = 0;
  int lightweightCalls = 0;
  int authenticateCalls = 0;
  int nonInteractiveAuthorizationCalls = 0;
  int interactiveAuthorizationCalls = 0;
  int signOutCalls = 0;
  final List<String> clearedTokens = [];
  final List<ClientAuthorizationTokensForScopesParameters>
  clientAuthorizationRequests = [];

  @override
  Future<void> init(InitParameters params) async {
    initCalls++;
    if (initFailures > 0) {
      initFailures--;
      throw const GoogleSignInException(
        code: GoogleSignInExceptionCode.unknownError,
        description: 'transient init failure',
      );
    }
  }

  @override
  Future<AuthenticationResults?>? attemptLightweightAuthentication(
    AttemptLightweightAuthenticationParameters params,
  ) async {
    lightweightCalls++;
    return lightweightResult;
  }

  @override
  bool supportsAuthenticate() => true;

  @override
  Future<AuthenticationResults> authenticate(
    AuthenticateParameters params,
  ) async {
    authenticateCalls++;
    final result = authenticateResult ?? lightweightResult;
    if (result == null) {
      throw const GoogleSignInException(
        code: GoogleSignInExceptionCode.canceled,
        description: 'cancelled',
      );
    }
    return result;
  }

  @override
  bool authorizationRequiresUserInteraction() => false;

  @override
  Future<ClientAuthorizationTokenData?> clientAuthorizationTokensForScopes(
    ClientAuthorizationTokensForScopesParameters params,
  ) async {
    clientAuthorizationRequests.add(params);
    if (params.request.promptIfUnauthorized) {
      interactiveAuthorizationCalls++;
      if (authorizeScopesThrows) {
        throw const GoogleSignInException(
          code: GoogleSignInExceptionCode.unknownError,
          description: 'Access blocked: app has not completed verification',
        );
      }
      return authorization ??= const ClientAuthorizationTokenData(
        accessToken: 'consent-token',
      );
    }
    nonInteractiveAuthorizationCalls++;
    if (authorizationLookupHangs) {
      return Completer<ClientAuthorizationTokenData?>().future;
    }
    if (authorizationLookupThrows) {
      throw const GoogleSignInException(
        code: GoogleSignInExceptionCode.unknownError,
        description: 'authorization lookup failed',
      );
    }
    return authorization;
  }

  @override
  Future<ServerAuthorizationTokenData?> serverAuthorizationTokensForScopes(
    ServerAuthorizationTokensForScopesParameters params,
  ) async {
    return null;
  }

  @override
  Future<void> clearAuthorizationToken(
    ClearAuthorizationTokenParams params,
  ) async {
    clearedTokens.add(params.accessToken);
    if (authorization?.accessToken == params.accessToken) {
      authorization = null;
    }
  }

  @override
  Future<void> signOut(SignOutParams params) async {
    signOutCalls++;
  }

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

class _TestGoogleSignInAuthService extends GoogleSignInAuthService {
  _TestGoogleSignInAuthService({
    super.isWeb,
    super.httpClientFactory,
    super.activationListener,
  });

  @override
  bool get isConfigured => true;
}

class _ThrowingHttpClient extends http.BaseClient {
  _ThrowingHttpClient(this.error);

  final Object error;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    return Future<http.StreamedResponse>.error(error);
  }
}

const _account = AuthenticationResults(
  user: GoogleSignInUserData(
    email: 'teste@forevernote.local',
    id: 'user-1',
    displayName: 'Teste',
  ),
  authenticationTokens: AuthenticationTokenData(idToken: 'id-token'),
);

void main() {
  late GoogleSignInPlatform originalPlatform;
  late _FakeGoogleSignInPlatform platform;
  late _TestGoogleSignInAuthService service;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    originalPlatform = GoogleSignInPlatform.instance;
    platform = _FakeGoogleSignInPlatform();
    GoogleSignInPlatform.instance = platform;
    service = _TestGoogleSignInAuthService();
  });

  tearDown(() {
    service.dispose();
    GoogleSignInPlatform.instance = originalPlatform;
    debugDefaultTargetPlatformOverride = null;
  });

  test('a failed sign-in initialization is retried on the next call', () async {
    platform.initFailures = 1;
    await expectLater(
      service.hasSavedSession(),
      throwsA(isA<GoogleSignInException>()),
    );
    expect(platform.initCalls, 1);

    expect(await service.hasSavedSession(), isFalse);
    expect(platform.initCalls, 2);
  });

  test(
    'hasSavedSession does not prompt when Drive authorization is missing',
    () async {
      platform.lightweightResult = _account;

      expect(await service.hasSavedSession(), isFalse);
      expect(platform.lightweightCalls, 0);
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
      expect(platform.authenticateCalls, 0);
      final request = platform.clientAuthorizationRequests.single.request;
      expect(request.email, isNull);
      expect(request.userId, isNull);
      expect(request.promptIfUnauthorized, isFalse);
    },
  );

  test(
    'hasSavedSession returns true with an existing Drive authorization',
    () async {
      platform.lightweightResult = _account;
      platform.authorization = const ClientAuthorizationTokenData(
        accessToken: 'saved-token',
      );

      expect(await service.hasSavedSession(), isTrue);
      expect(platform.lightweightCalls, 0);
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
    },
  );

  test(
    'silent authorization that never answers times out as no session',
    () async {
      // Regression: the web GIS silent token request has no error path
      // when its callback never fires; without a bound, startup/refresh
      // Drive calls spin forever instead of reporting no saved session.
      platform.lightweightResult = _account;
      platform.authorizationLookupHangs = true;
      service.silentAuthorizationTimeout = const Duration(milliseconds: 100);

      expect(
        await service.hasSavedSession().timeout(const Duration(seconds: 5)),
        isFalse,
      );
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
    },
  );

  test('hasSavedSession is false when authorization lookup fails', () async {
    platform.lightweightResult = _account;
    platform.authorizationLookupThrows = true;

    expect(await service.hasSavedSession(), isFalse);
    expect(platform.lightweightCalls, 0);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test(
    'silent client never opens consent when authorization is missing',
    () async {
      platform.lightweightResult = _account;

      await expectLater(service.client(), throwsA(isA<GoogleAuthException>()));
      expect(platform.lightweightCalls, 0);
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
      expect(platform.authenticateCalls, 0);
    },
  );

  test('silent client never opens sign-in when there is no account', () async {
    platform.lightweightResult = null;

    await expectLater(service.client(), throwsA(isA<GoogleAuthException>()));
    expect(platform.lightweightCalls, 0);
    expect(platform.nonInteractiveAuthorizationCalls, 1);
    expect(platform.authenticateCalls, 0);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test('interactive client signs in and requests consent', () async {
    platform.lightweightResult = null;
    platform.authenticateResult = _account;

    final client = await service.client(interactive: true);
    client.close();

    expect(platform.lightweightCalls, 0);
    expect(platform.authenticateCalls, 1);
    expect(platform.interactiveAuthorizationCalls, 1);
    expect(service.accountEmail, 'teste@forevernote.local');
  });

  test('interactive client reuses an existing Drive authorization', () async {
    platform.lightweightResult = _account;
    platform.authorization = const ClientAuthorizationTokenData(
      accessToken: 'saved-token',
    );

    final client = await service.client(interactive: true);
    client.close();

    expect(platform.lightweightCalls, 0);
    expect(platform.authenticateCalls, 0);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test(
    'interactive client wraps blocked consent in GoogleAuthException',
    () async {
      platform.lightweightResult = _account;
      platform.authorizeScopesThrows = true;

      await expectLater(
        service.client(interactive: true),
        throwsA(
          isA<GoogleAuthException>().having(
            (error) => error.message,
            'message',
            contains('Access blocked'),
          ),
        ),
      );
      expect(platform.lightweightCalls, 0);
      expect(platform.interactiveAuthorizationCalls, 1);
    },
  );

  test('restores the saved account email without signing in again', () async {
    platform.authenticateResult = _account;

    final client = await service.client(interactive: true);
    client.close();
    expect(platform.authenticateCalls, 1);
    service.dispose();

    final restored = _TestGoogleSignInAuthService();
    addTearDown(restored.dispose);
    platform.lightweightCalls = 0;
    platform.authenticateCalls = 0;

    expect(await restored.hasSavedSession(), isTrue);
    expect(restored.accountEmail, 'teste@forevernote.local');
    expect(platform.lightweightCalls, 0);
    expect(platform.authenticateCalls, 0);
  });

  test('does not silently reconnect after an explicit sign out', () async {
    platform.authorization = const ClientAuthorizationTokenData(
      accessToken: 'saved-token',
    );
    await service.signOut();
    expect(platform.signOutCalls, 1);
    service.dispose();

    final restored = _TestGoogleSignInAuthService();
    addTearDown(restored.dispose);
    platform.lightweightResult = _account;
    platform.lightweightCalls = 0;
    platform.nonInteractiveAuthorizationCalls = 0;
    platform.interactiveAuthorizationCalls = 0;

    expect(await restored.hasSavedSession(), isFalse);
    expect(restored.accountEmail, isNull);
    expect(platform.lightweightCalls, 0);
    expect(platform.nonInteractiveAuthorizationCalls, 0);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test(
    'an explicit connect after sign out re-enables silent restore',
    () async {
      platform.authenticateResult = _account;
      final client = await service.client(interactive: true);
      client.close();
      await service.signOut();
      service.dispose();

      final reconnected = _TestGoogleSignInAuthService();
      addTearDown(reconnected.dispose);
      platform.authenticateCalls = 0;

      final newClient = await reconnected.client(interactive: true);
      newClient.close();
      // Explicit sign-out also forgets the stored account email; the
      // accountless silent reconnect restores the session (below) but does
      // not resurrect the previous account identity from preferences.
      expect(reconnected.accountEmail, isNull);
      expect(platform.lightweightCalls, 0);
      expect(platform.authenticateCalls, 0);
      expect(await reconnected.hasSavedSession(), isTrue);
    },
  );

  test('other platforms keep lightweight session restoration', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    platform.lightweightResult = _account;
    platform.authorization = const ClientAuthorizationTokenData(
      accessToken: 'saved-token',
    );

    expect(await service.hasSavedSession(), isTrue);
    expect(platform.lightweightCalls, 1);
    expect(platform.nonInteractiveAuthorizationCalls, 1);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test(
    'web reads the current plugin token instead of reusing an expired one',
    () async {
      final web = _TestGoogleSignInAuthService(isWeb: true);
      addTearDown(web.dispose);
      platform.authorization = const ClientAuthorizationTokenData(
        accessToken: 'expiring-token',
      );

      expect(await web.hasSavedSession(), isTrue);
      final first = await web.client();
      first.close();

      // Once the GIS token expires, the web plugin reports no silent token.
      platform.authorization = null;

      expect(await web.hasSavedSession(), isFalse);
      await expectLater(
        web.client(),
        throwsA(
          isA<GoogleAuthException>().having(
            (error) => error.message,
            'message',
            anyOf(contains('expirou'), contains('expired')),
          ),
        ),
      );
      expect(platform.interactiveAuthorizationCalls, 0);
    },
  );

  test(
    'web interactive reconnect asks GIS for a fresh token after expiry',
    () async {
      final web = _TestGoogleSignInAuthService(isWeb: true);
      addTearDown(web.dispose);
      platform.authorization = const ClientAuthorizationTokenData(
        accessToken: 'old-token',
      );
      expect(await web.hasSavedSession(), isTrue);
      platform.authorization = null;

      final client = await web.client(interactive: true);
      client.close();

      expect(platform.interactiveAuthorizationCalls, 1);
      expect(await web.hasSavedSession(), isTrue);
    },
  );

  test(
    'web rejected access token is cleared and surfaces an expired session',
    () async {
      final web = _TestGoogleSignInAuthService(
        isWeb: true,
        httpClientFactory: () => MockClient((request) async {
          return http.Response(
            '',
            401,
            headers: {
              'www-authenticate':
                  'Bearer realm="https://accounts.google.com/", '
                  'error="invalid_token"',
            },
          );
        }),
      );
      addTearDown(web.dispose);
      platform.authorization = const ClientAuthorizationTokenData(
        accessToken: 'rejected-token',
      );
      final client = await web.client();
      addTearDown(client.close);

      await expectLater(
        client.get(Uri.parse('https://www.googleapis.com/drive/v3/files')),
        throwsA(
          isA<GoogleAuthException>().having(
            (error) => error.message,
            'message',
            anyOf(contains('expirou'), contains('expired')),
          ),
        ),
      );

      expect(platform.clearedTokens, contains('rejected-token'));
      expect(platform.authorization, isNull);
      expect(await web.hasSavedSession(), isFalse);
    },
  );

  test('web persists its short-lived token across page reloads', () async {
    final first = _TestGoogleSignInAuthService(isWeb: true);
    addTearDown(first.dispose);
    final firstClient = await first.client(interactive: true);
    firstClient.close();
    expect(platform.interactiveAuthorizationCalls, 1);

    // Simulate a page reload: the plugin's in-memory GIS cache is empty.
    platform.authorization = null;

    final restored = _TestGoogleSignInAuthService(isWeb: true);
    addTearDown(restored.dispose);
    expect(await restored.hasSavedSession(), isTrue);
    final restoredClient = await restored.client();
    restoredClient.close();
    expect(platform.interactiveAuthorizationCalls, 1);
  });

  test('web expires its persisted token after the token lifetime', () async {
    final first = _TestGoogleSignInAuthService(isWeb: true)
      ..webTokenLifetime = const Duration(milliseconds: 1);
    addTearDown(first.dispose);
    final client = await first.client(interactive: true);
    client.close();
    await Future<void>.delayed(const Duration(milliseconds: 5));
    platform.authorization = null;

    final restored = _TestGoogleSignInAuthService(isWeb: true);
    addTearDown(restored.dispose);
    expect(await restored.hasSavedSession(), isFalse);
    await expectLater(
      restored.client(),
      throwsA(
        isA<GoogleAuthException>().having(
          (error) => error.message,
          'message',
          anyOf(contains('expirou'), contains('expired')),
        ),
      ),
    );
  });

  test(
    'web renews an expired token on user activation and notifies listeners',
    () async {
      final first = _TestGoogleSignInAuthService(isWeb: true)
        ..webTokenLifetime = const Duration(milliseconds: 1);
      addTearDown(first.dispose);
      final client = await first.client(interactive: true);
      client.close();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      platform.authorization = null;

      GoogleWebActivationCallback? activation;
      String? seenAuthorization;
      final restored = _TestGoogleSignInAuthService(
        isWeb: true,
        activationListener: (callback) {
          activation = callback;
          return () {};
        },
        httpClientFactory: () => MockClient((request) async {
          seenAuthorization =
              request.headers['authorization'] ??
              request.headers['Authorization'];
          return http.Response('{}', 200);
        }),
      );
      addTearDown(restored.dispose);

      expect(await restored.hasSavedSession(), isFalse);
      expect(activation, isNotNull);
      expect(platform.interactiveAuthorizationCalls, 1);

      platform.authorization = const ClientAuthorizationTokenData(
        accessToken: 'renewed-token',
      );
      final renewed = restored.sessionEvents.first;
      activation!();
      await renewed.timeout(const Duration(seconds: 5));

      expect(platform.interactiveAuthorizationCalls, 2);
      expect(await restored.hasSavedSession(), isTrue);
      final renewedClient = await restored.client();
      await renewedClient.get(
        Uri.parse('https://www.googleapis.com/drive/v3/files'),
      );
      renewedClient.close();
      expect(seenAuthorization, 'Bearer renewed-token');
    },
  );

  test('web user activation leaves a fresh token alone', () async {
    GoogleWebActivationCallback? activation;
    final web = _TestGoogleSignInAuthService(
      isWeb: true,
      activationListener: (callback) {
        activation = callback;
        return () {};
      },
    );
    addTearDown(web.dispose);
    final client = await web.client(interactive: true);
    client.close();
    expect(platform.interactiveAuthorizationCalls, 1);
    expect(activation, isNotNull);

    activation!();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(platform.interactiveAuthorizationCalls, 1);
  });

  test('web failed activation renewal backs off before retrying', () async {
    GoogleWebActivationCallback? activation;
    final web = _TestGoogleSignInAuthService(
      isWeb: true,
      activationListener: (callback) {
        activation = callback;
        return () {};
      },
    );
    addTearDown(web.dispose);
    final client = await web.client(interactive: true);
    client.close();
    expect(platform.interactiveAuthorizationCalls, 1);

    web.webRenewalMargin = const Duration(hours: 2);
    platform.authorizeScopesThrows = true;
    activation!();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(platform.interactiveAuthorizationCalls, 2);

    activation!();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(platform.interactiveAuthorizationCalls, 2);
  });

  test(
    'web user activation does not reconnect after an explicit sign out',
    () async {
      GoogleWebActivationCallback? activation;
      final web = _TestGoogleSignInAuthService(
        isWeb: true,
        activationListener: (callback) {
          activation = callback;
          return () {};
        },
      );
      addTearDown(web.dispose);
      final client = await web.client(interactive: true);
      client.close();
      await web.signOut();
      platform.authorization = const ClientAuthorizationTokenData(
        accessToken: 'stale-token',
      );

      activation!();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(platform.interactiveAuthorizationCalls, 1);
      expect(await web.hasSavedSession(), isFalse);
    },
  );

  test('SignInAuthClient maps googleapis AccessDeniedException', () async {
    var rejected = 0;
    final client = SignInAuthClient(
      _ThrowingHttpClient(AccessDeniedException('invalid_token')),
      onAccessDenied: () async => rejected++,
    );
    addTearDown(client.close);

    await expectLater(
      client.get(Uri.parse('https://www.googleapis.com/drive/v3/files')),
      throwsA(isA<GoogleAuthException>()),
    );
    expect(rejected, 1);
  });
}
