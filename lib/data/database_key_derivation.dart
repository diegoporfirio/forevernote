import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Deriva a chave do banco local no web a partir da chave mestra do cofre.
///
/// A chave nunca é persistida: ela só existe em memória depois que o cofre é
/// desbloqueado. Sem a senha (ou a chave de recuperação), o banco cifrado no
/// navegador não pode ser aberto.
Future<String> deriveWebDatabaseKey(Uint8List masterKey) async {
  final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final derived = await hkdf.deriveKey(
    secretKey: SecretKey(masterKey),
    info: utf8.encode('forevernote:web-database-key:v1'),
  );
  final bytes = await derived.extractBytes();
  return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

/// Converte a chave antiga do web (base64) para o formato hexadecimal usado
/// pelo SQLite. Retorna `null` se o valor não representar 32 bytes.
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
