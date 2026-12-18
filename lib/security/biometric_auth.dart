import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

/// Thin wrapper around `local_auth` so vault code can be tested with a fake.
abstract class BiometricAuth {
  Future<bool> isSupported();

  Future<List<BiometricType>> getAvailableBiometrics();

  /// Prompts for biometric authentication only, never device credentials.
  Future<bool> authenticate(String reason);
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

  @override
  Future<bool> authenticate(String reason) =>
      _localAuth.authenticate(localizedReason: reason, biometricOnly: true);
}

final biometricAuthProvider = Provider<BiometricAuth>((ref) {
  return LocalAuthBiometricAuth();
});
