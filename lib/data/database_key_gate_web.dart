import 'dart:async';
import 'dart:typed_data';

import 'database_key_derivation.dart';
import 'database_key_store.dart';

/// Chaves usadas para abrir o banco no web.
class WebDatabaseKeys {
  const WebDatabaseKeys({required this.openKey, this.rekeyTo});

  /// Chave usada para abrir o banco agora.
  final String openKey;

  /// Quando não nulo, o banco foi aberto com uma chave legada e deve ser
  /// recifrado com esta chave derivada do cofre.
  final String? rekeyTo;
}

/// Entrega a chave do banco somente depois que o cofre é desbloqueado.
///
/// No web não existe Keychain: persistir a chave (mesmo "criptografada" pelo
/// navegador) permitiria abrir o banco sem a senha. Por isso a chave é
/// derivada da chave mestra e mantida apenas em memória.
class DatabaseKeyGate {
  DatabaseKeyGate._();

  static final DatabaseKeyGate instance = DatabaseKeyGate._();

  final Completer<WebDatabaseKeys> _completer = Completer<WebDatabaseKeys>();
  Future<void>? _unlocking;

  Future<WebDatabaseKeys> get keys => _completer.future;

  bool get isUnlocked => _completer.isCompleted;

  Future<void> unlock(Uint8List masterKey) {
    if (_completer.isCompleted) {
      return Future<void>.value();
    }
    return _unlocking ??= _deriveAndComplete(masterKey);
  }

  Future<void> _deriveAndComplete(Uint8List masterKey) async {
    final derived = await deriveWebDatabaseKey(masterKey);
    // Instalações antigas guardavam uma chave aleatória no navegador. Ela é
    // usada uma única vez para abrir o banco existente e recifrá-lo com a
    // chave derivada do cofre; depois é apagada.
    final legacy = await const DatabaseKeyStore().readStoredEncoded();
    final legacyHex = legacyWebKeyHex(legacy);
    if (_completer.isCompleted) {
      return;
    }
    if (legacyHex != null && legacyHex != derived) {
      _completer.complete(
        WebDatabaseKeys(openKey: legacyHex, rekeyTo: derived),
      );
      return;
    }
    _completer.complete(WebDatabaseKeys(openKey: derived));
  }
}
