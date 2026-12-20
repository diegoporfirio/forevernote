import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

/// Thin wrapper around `local_auth` for capability detection only.
///
/// Actual biometric authentication for quick unlock is enforced by the
/// operating system through the secure storage protecting the cached key.
abstract class BiometricAuth {
  Future<bool> isSupported();

  Future<List<BiometricType>> getAvailableBiometrics();
}

class LocalAuthBiometricAuth implements BiometricAuth {
  LocalAuthBiometricAuth([LocalAuthentication? localAuth])
    : _localAuth = localAuth ?? LocalAuthentication();

  final LocalAuthentication _localAuth;

  @override
  Future<bool> isSupported() => _localAuth.isDeviceSupported();

  @override
  Future<List<BiometricType>> getAvailableBiometrics() =>
      _localAuth.getAvailableBiometrics();
}

final biometricAuthProvider = Provider<BiometricAuth>((ref) {
  return LocalAuthBiometricAuth();
});
