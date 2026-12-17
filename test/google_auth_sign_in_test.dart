import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/google_auth_base.dart';
import 'package:forevernote/services/backup/google_auth_sign_in.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';

class _FakeGoogleSignInPlatform extends GoogleSignInPlatform {
  AuthenticationResults? lightweightResult;
  AuthenticationResults? authenticateResult;
  ClientAuthorizationTokenData? authorization;
  bool authorizationLookupThrows = false;
  bool authorizeScopesThrows = false;
  int lightweightCalls = 0;
  int authenticateCalls = 0;
  int nonInteractiveAuthorizationCalls = 0;
  int interactiveAuthorizationCalls = 0;
  int signOutCalls = 0;

  @override
  Future<void> init(InitParameters params) async {}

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
  ) async {}

  @override
  Future<void> signOut(SignOutParams params) async {
    signOutCalls++;
  }

  @override
  Future<void> disconnect(DisconnectParams params) async {}
}

class _TestGoogleSignInAuthService extends GoogleSignInAuthService {
  @override
  bool get isConfigured => true;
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

  test(
    'hasSavedSession does not prompt when Drive authorization is missing',
    () async {
      platform.lightweightResult = _account;

      expect(await service.hasSavedSession(), isFalse);
      expect(platform.lightweightCalls, 1);
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
      expect(platform.authenticateCalls, 0);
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
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
    },
  );

  test('hasSavedSession is false when authorization lookup fails', () async {
    platform.lightweightResult = _account;
    platform.authorizationLookupThrows = true;

    expect(await service.hasSavedSession(), isFalse);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test(
    'silent client never opens consent when authorization is missing',
    () async {
      platform.lightweightResult = _account;

      await expectLater(service.client(), throwsA(isA<GoogleAuthException>()));
      expect(platform.nonInteractiveAuthorizationCalls, 1);
      expect(platform.interactiveAuthorizationCalls, 0);
      expect(platform.authenticateCalls, 0);
    },
  );

  test('silent client never opens sign-in when there is no account', () async {
    platform.lightweightResult = null;

    await expectLater(service.client(), throwsA(isA<GoogleAuthException>()));
    expect(platform.authenticateCalls, 0);
    expect(platform.interactiveAuthorizationCalls, 0);
  });

  test('interactive client signs in and requests consent', () async {
    platform.lightweightResult = null;
    platform.authenticateResult = _account;

    final client = await service.client(interactive: true);
    client.close();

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
      expect(platform.interactiveAuthorizationCalls, 1);
    },
  );
}
