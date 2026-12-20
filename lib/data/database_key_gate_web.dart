import 'dart:async';
import 'dart:typed_data';

import 'database_key_derivation.dart';
import 'database_key_store.dart';

/// Keys used to open the database on the web.
class WebDatabaseKeys {
  const WebDatabaseKeys({required this.openKey, this.rekeyTo});

  /// Key used to open the database now.
  final String openKey;

  /// When not null, the database was opened with a legacy key and must be
  /// re-encrypted with this key derived from the vault.
  final String? rekeyTo;
}

/// Provides the database key only after the vault is unlocked.
///
/// On the web there is no Keychain: persisting the key (even "encrypted" by the
/// browser) would allow opening the database without the password. That is why
/// the key is derived from the master key and kept only in memory.
class DatabaseKeyGate {
  DatabaseKeyGate._();

  static final DatabaseKeyGate instance = DatabaseKeyGate._();

  Completer<WebDatabaseKeys> _completer = Completer<WebDatabaseKeys>();
  Future<void>? _unlocking;
  int _generation = 0;

  Future<WebDatabaseKeys> get keys => _completer.future;

  bool get isUnlocked => _completer.isCompleted;

  Future<void> unlock(Uint8List masterKey) {
    if (_completer.isCompleted) {
      return Future<void>.value();
    }
    return _unlocking ??= _deriveAndComplete(masterKey, _generation);
  }

  /// Clears the in-memory database key after locking the vault.
  void lock() {
    _generation++;
    _completer = Completer<WebDatabaseKeys>();
    _unlocking = null;
  }

  Future<void> _deriveAndComplete(Uint8List masterKey, int generation) async {
    final derived = await deriveWebDatabaseKey(masterKey);
    // Old installations stored a random key in the browser. It is
    // used once to open the existing database and re-encrypt it with the
    // key derived from the vault; afterwards it is deleted.
    final legacy = await const DatabaseKeyStore().readStoredEncoded();
    final legacyHex = legacyWebKeyHex(legacy);
    if (generation != _generation || _completer.isCompleted) {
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
