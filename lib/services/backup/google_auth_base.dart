import 'dart:async';

import 'package:http/http.dart' as http;

class GoogleAuthException implements Exception {
  const GoogleAuthException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Contrato comum entre o login nativo (Android/iOS/macOS/web) e o fluxo
/// loopback usado no Windows.
abstract class GoogleAuthService {
  bool get isConfigured;

  /// No web o login precisa ser feito pelo botão oficial do Google Identity
  /// Services, não por um botão comum.
  bool get requiresWebButton;

  String? get accountEmail;

  /// Verifica se existe uma sessão salva sem abrir interface de login.
  Future<bool> hasSavedSession();

  Future<void> restoreSession();

  Future<http.Client> client();

  Future<void> signOut();
}
