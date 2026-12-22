import 'dart:async';

/// Pinned SQLCipher / SQLite3MultipleCiphers codec parameters.
///
/// The codec strength of an existing database depends on these settings
/// matching the ones used when the database was created, and they are
/// not stored in the database file. Without pinning, a library upgrade
/// that changes compile-time defaults could silently weaken (or break)
/// the local encryption. The values below are SQLCipher 4 defaults,
/// which is what every ForeverNote encrypted database has ever been
/// created with; pinning them makes the parameters explicit and stable
/// across builds. They must be applied *before* `PRAGMA key` (and
/// before the first read) so an existing database is opened with the
/// codec parameters it was created with.
///
/// On a brand-new database, `cipher_page_size` is a creation-time
/// setting; on an existing one the pragma is ignored by the codec,
/// which reads the page size from the file header.
const List<String> pinnedCipherPragmas = [
  'PRAGMA cipher_compatibility = 4;',
  'PRAGMA cipher_page_size = 4096;',
  'PRAGMA kdf_iter = 256000;',
  "PRAGMA cipher_hmac_algorithm = 'HMAC_SHA512';",
  "PRAGMA cipher_kdf_algorithm = 'PBKDF2_HMAC_SHA512';",
];

/// Cipher configurations tried, in order, when opening an existing web
/// database.
///
/// New databases use the pinned SQLCipher 4 parameters above. Databases created
/// on the web before those parameters were pinned (0.22.9 and earlier) used
/// SQLite3MultipleCiphers' compile-time defaults instead, so opening them with
/// the pinned pragmas fails with "file is not a database". They must keep
/// opening with the legacy defaults (no pragmas) instead of locking the user
/// out of their vault.
const List<List<String>> webCipherOpenPragmas = [
  pinnedCipherPragmas,
  <String>[],
];

/// Applies [pinnedCipherPragmas] through [execute], in order.
void applyPinnedCipherPragmas(void Function(String sql) execute) {
  for (final pragma in pinnedCipherPragmas) {
    execute(pragma);
  }
}

/// Tries [tryOpen] with each configuration in [webCipherOpenPragmas] and
/// returns the first success, or rethrows the last error when all fail.
Future<T> openWithWebCipherFallback<T>(
  Future<T> Function(List<String> pragmas) tryOpen,
) async {
  Object? lastError;
  StackTrace? lastStackTrace;
  for (final pragmas in webCipherOpenPragmas) {
    try {
      return await tryOpen(pragmas);
    } catch (error, stackTrace) {
      lastError = error;
      lastStackTrace = stackTrace;
    }
  }
  final error = lastError;
  final stackTrace = lastStackTrace;
  if (error != null && stackTrace != null) {
    Error.throwWithStackTrace(error, stackTrace);
  }
  throw StateError(
    'Não foi possível abrir o banco criptografado do navegador.',
  );
}
