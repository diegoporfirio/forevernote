import 'web_database_name.dart';

/// First step when opening the local encrypted database on the web.
enum WebBootstrapPlan {
  /// A database scoped to the current vault already exists.
  openScoped,

  /// An encrypted database from the legacy plaintext migration exists.
  openMigrated,

  /// Only the legacy single-vault database exists.
  openLegacy,

  /// No matching local database exists yet; create the current vault's one.
  openFresh,
}

/// Decides which local database the web bootstrap should try to open.
///
/// When an encrypted migrated database exists, the bootstrap must never fall
/// through to a plaintext migration: another vault may own that database and
/// a plaintext migration would attempt to open (and previously delete) it.
WebBootstrapPlan planWebBootstrap({
  required String? scopedName,
  required Set<String> databases,
}) {
  if (scopedName != null && databases.contains(scopedName)) {
    return WebBootstrapPlan.openScoped;
  }
  if (databases.contains(migratedWebDatabaseName)) {
    return WebBootstrapPlan.openMigrated;
  }
  if (databases.contains(legacyWebDatabaseName)) {
    return WebBootstrapPlan.openLegacy;
  }
  return WebBootstrapPlan.openFresh;
}

/// Action when the migrated database exists but cannot be opened with the
/// current vault's key.
enum MigratedOpenFailureAction { rethrowError, openVaultDatabase }

MigratedOpenFailureAction migratedOpenFailureAction({
  required String? scopedName,
}) {
  // With vault metadata present, a migrated database that rejects the current
  // key belongs to another vault (or is damaged). Leave it untouched and open
  // the current vault's own scoped database.
  return scopedName == null
      ? MigratedOpenFailureAction.rethrowError
      : MigratedOpenFailureAction.openVaultDatabase;
}

/// A failed migration may only delete the encrypted database it created.
///
/// A database that already existed before the migration belongs to another
/// vault (or to a previous valid migration) and must never be removed.
bool canDeleteMigratedDatabaseOnFailure({required bool existedBefore}) =>
    !existedBefore;
