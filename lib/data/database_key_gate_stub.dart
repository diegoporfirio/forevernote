import 'dart:typed_data';

/// Em plataformas nativas a chave do banco fica no Keychain/Keystore, então
/// não há nada a fazer quando o cofre é desbloqueado.
class DatabaseKeyGate {
  DatabaseKeyGate._();

  static final DatabaseKeyGate instance = DatabaseKeyGate._();

  Future<void> unlock(Uint8List masterKey) async {}
}
