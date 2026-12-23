import 'dart:typed_data';

/// On native platforms the database key lives in the Keychain/Keystore, so
/// there is nothing to do when the vault is unlocked.
class DatabaseKeyGate {
  DatabaseKeyGate._();

  static final DatabaseKeyGate instance = DatabaseKeyGate._();

  Future<void> unlock(Uint8List masterKey) async {}

  Future<void> replaceKey(Uint8List masterKey) async {}

  void lock() {}
}
