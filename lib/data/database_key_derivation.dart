import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Derives the local database key on the web from the vault master key.
///
/// The key is never persisted: it only exists in memory after the vault is
/// unlocked. Without the password (or the recovery key), the encrypted database
/// in the browser cannot be opened.
Future<String> deriveWebDatabaseKey(Uint8List masterKey) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final sourceKey = SecretKey(masterKey);
  try {
    final derived = await hkdf.deriveKey(
      secretKey: sourceKey,
      info: utf8.encode('forevernote:web-database-key:v1'),
    );
    try {
      final bytes = Uint8List.fromList(await derived.extractBytes());
      try {
        return bytes
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join();
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    } finally {
      derived.destroy();
    }
  } finally {
    sourceKey.destroy();
  }
}

/// Converts the old web key (base64) to the hexadecimal format used
/// by SQLite. Returns `null` if the value does not represent 32 bytes.
String? legacyWebKeyHex(String? encoded) {
  if (encoded == null || encoded.isEmpty) {
    return null;
  }
  try {
    final bytes = base64Decode(encoded);
    if (bytes.length != 32) {
      return null;
    }
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  } on FormatException {
    return null;
  }
}
