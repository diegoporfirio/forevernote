import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/services/backup/google_auth_base.dart';
import 'package:forevernote/services/backup/google_auth_desktop_io.dart';
import 'package:googleapis_auth/auth_io.dart';

/// In-memory stand-in for the platform secure-storage channel, keyed by the
/// storage item names the desktop auth service uses.
class _SecureStorageMock {
  final Map<String, String> values = {};

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, _handle);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  }

  static const MethodChannel _channel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  Future<Object?> _handle(MethodCall call) async {
    final args = (call.arguments as Map?) ?? const {};
    final key = args['key'] as String?;
    switch (call.method) {
      case 'read':
        return values[key];
      case 'write':
        if (key != null) {
          values[key] = args['value'] as String? ?? '';
        }
        return null;
      case 'delete':
        values.remove(key);
        return null;
      default:
        return null;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const refreshTokenKey = 'forevernote.google.refresh_token.v1';

  test('client() requires desktop OAuth configuration', () async {
    final service = DesktopGoogleAuthService();
    await expectLater(
      service.client(interactive: true),
      throwsA(isA<GoogleAuthException>()),
    );
  });

  test('transient refresh failures keep the saved refresh token', () async {
    final mock = _SecureStorageMock()
      ..values[refreshTokenKey] = 'token-1'
      ..install();
    addTearDown(mock.uninstall);

    final service = DesktopGoogleAuthService(
      desktopClientId: 'client-id',
      desktopClientSecret: 'client-secret',
      refreshClient: (_, _, _) async {
        throw const SocketException('offline');
      },
    );
    await expectLater(service.client(), throwsA(isA<GoogleAuthException>()));
    expect(mock.values[refreshTokenKey], 'token-1');
    expect(await service.hasSavedSession(), isTrue);
  });

  test('rejected refresh tokens are cleared', () async {
    final mock = _SecureStorageMock()
      ..values[refreshTokenKey] = 'token-1'
      ..install();
    addTearDown(mock.uninstall);

    final service = DesktopGoogleAuthService(
      desktopClientId: 'client-id',
      desktopClientSecret: 'client-secret',
      refreshClient: (_, _, _) async {
        throw ServerRequestFailedException(
          'bad request',
          statusCode: 400,
          responseContent: {'error': 'invalid_grant'},
        );
      },
    );
    await expectLater(service.client(), throwsA(isA<GoogleAuthException>()));
    expect(mock.values.containsKey(refreshTokenKey), isFalse);
    expect(await service.hasSavedSession(), isFalse);
  });

  test(
    'saved refresh token drives hasSavedSession; signOut deletes it',
    () async {
      final mock = _SecureStorageMock()
        ..values[refreshTokenKey] = 'token-1'
        ..install();
      addTearDown(mock.uninstall);

      final service = DesktopGoogleAuthService();
      expect(await service.hasSavedSession(), isTrue);

      await service.signOut();
      expect(mock.values.containsKey(refreshTokenKey), isFalse);
      expect(await service.hasSavedSession(), isFalse);
    },
  );
}
