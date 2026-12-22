import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/providers.dart';

void main() {
  test('persists sync on open and backup retention', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    final initial = await container.read(syncSettingsProvider.future);
    expect(initial.autoSyncOnOpen, isTrue);
    expect(initial.autoSyncOnChange, isTrue);
    expect(initial.autoSyncIntervalMinutes, 5);
    expect(initial.backupRetention, 20);
    expect(initial.deltaRetentionDays, 30);
    expect(initial.syncIntegrityCheck, isTrue);
    expect(initial.blobCacheLimitMb, 1024);

    await container
        .read(syncSettingsProvider.notifier)
        .setAutoSyncOnOpen(false);
    await container
        .read(syncSettingsProvider.notifier)
        .setAutoSyncOnChange(false);
    await container.read(syncSettingsProvider.notifier).setAutoSyncInterval(15);
    await container.read(syncSettingsProvider.notifier).setDeltaRetention(90);
    await container
        .read(syncSettingsProvider.notifier)
        .setSyncIntegrityCheck(false);
    await container.read(syncSettingsProvider.notifier).setBackupRetention(5);
    await container
        .read(syncSettingsProvider.notifier)
        .setBlobCacheLimitMb(512);

    expect(await database.getSetting('autoSyncOnOpen'), 'false');
    expect(await database.getSetting('autoSyncOnChange'), 'false');
    expect(await database.getSetting('autoSyncIntervalMinutes'), '15');
    expect(await database.getSetting('deltaRetentionDays'), '90');
    expect(await database.getSetting('syncIntegrityCheck'), 'false');
    expect(await database.getSetting('backupRetentionCount'), '5');
    expect(await database.getSetting('blobCacheLimitMb'), '512');

    final updated = await container.read(syncSettingsProvider.future);
    expect(updated.autoSyncOnOpen, isFalse);
    expect(updated.autoSyncOnChange, isFalse);
    expect(updated.autoSyncIntervalMinutes, 15);
    expect(updated.deltaRetentionDays, 90);
    expect(updated.syncIntegrityCheck, isFalse);
    expect(updated.backupRetention, 5);
    expect(updated.blobCacheLimitMb, 512);
  });

  test('preference writes do not emit local changes for sync', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    await container.read(syncSettingsProvider.future);
    await container.read(autoLockSettingsProvider.future);
    await container.read(privacySettingsProvider.future);
    final localeSub = container.listen(localeModeProvider, (_, _) {});
    addTearDown(localeSub.close);

    final updates = <Set<TableUpdate>>[];
    final subscription = database.localTableUpdates().listen(updates.add);
    addTearDown(subscription.cancel);

    await container
        .read(syncSettingsProvider.notifier)
        .setAutoSyncOnOpen(false);
    await container.read(autoLockSettingsProvider.notifier).setMinutes(5);
    await container
        .read(privacySettingsProvider.notifier)
        .setBlockScreenshots(false);
    await container.read(themeModeProvider.notifier).setMode(ThemeMode.dark);
    await container.read(localeModeProvider.notifier).setMode(AppLocaleMode.en);
    await Future<void>.delayed(Duration.zero);

    expect(updates, isEmpty);
    expect(await database.getSetting('themeMode'), 'dark');
    expect(await database.getSetting('autoSyncOnOpen'), 'false');
  });
}
