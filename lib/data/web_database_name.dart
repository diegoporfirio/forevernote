/// IndexedDB database names used by the web build.
const String legacyWebDatabaseName = 'forevernote';

/// Database created by migrating an old plaintext database.
///
/// It has a separate name so the original database is only deleted after
/// the encrypted copy has been restored and verified.
const String migratedWebDatabaseName = 'forevernote.encrypted';

String scopedWebDatabaseName(String vaultId) =>
    '$legacyWebDatabaseName.vault.${Uri.encodeComponent(vaultId)}';

/// Whether [name] belongs to ForeverNote's local web databases.
bool isForeverNoteWebDatabase(String name) =>
    name == legacyWebDatabaseName ||
    name == migratedWebDatabaseName ||
    name.startsWith('$legacyWebDatabaseName.vault.');
