import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/web_database_bootstrap_policy.dart';
import 'package:forevernote/data/web_database_name.dart';

void main() {
  test('opens the vault-scoped database when it already exists', () {
    final scoped = scopedWebDatabaseName('vault-b');
    expect(
      planWebBootstrap(
        scopedName: scoped,
        databases: {scoped, migratedWebDatabaseName, legacyWebDatabaseName},
      ),
      WebBootstrapPlan.openScoped,
    );
  });

  test('opens a fresh scoped database when nothing exists yet', () {
    final scoped = scopedWebDatabaseName('vault-b');
    expect(
      planWebBootstrap(scopedName: scoped, databases: const {}),
      WebBootstrapPlan.openFresh,
    );
    expect(
      planWebBootstrap(scopedName: null, databases: const {}),
      WebBootstrapPlan.openFresh,
    );
  });

  test(
    'never falls back to plaintext migration while a migrated database exists',
    () {
      final scoped = scopedWebDatabaseName('vault-b');
      final plan = planWebBootstrap(
        scopedName: scoped,
        databases: {migratedWebDatabaseName, legacyWebDatabaseName},
      );
      expect(plan, WebBootstrapPlan.openMigrated);
    },
  );

  test('opens a legacy database when no migrated one exists', () {
    expect(
      planWebBootstrap(
        scopedName: scopedWebDatabaseName('vault-b'),
        databases: {legacyWebDatabaseName},
      ),
      WebBootstrapPlan.openLegacy,
    );
  });

  test('a migrated database rejecting the current key is left untouched', () {
    expect(
      migratedOpenFailureAction(scopedName: scopedWebDatabaseName('vault-b')),
      MigratedOpenFailureAction.openVaultDatabase,
    );
    expect(
      migratedOpenFailureAction(scopedName: null),
      MigratedOpenFailureAction.rethrowError,
    );
  });

  test('failed migration only deletes a database it created', () {
    expect(canDeleteMigratedDatabaseOnFailure(existedBefore: false), isTrue);
    expect(canDeleteMigratedDatabaseOnFailure(existedBefore: true), isFalse);
  });
}
