import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/providers.dart';

void main() {
  test('persiste sincronização ao abrir e retenção de backups', () async {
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

    expect(await database.getSetting('autoSyncOnOpen'), 'false');
    expect(await database.getSetting('autoSyncOnChange'), 'false');
    expect(await database.getSetting('autoSyncIntervalMinutes'), '15');
    expect(await database.getSetting('deltaRetentionDays'), '90');
    expect(await database.getSetting('syncIntegrityCheck'), 'false');
    expect(await database.getSetting('backupRetentionCount'), '5');

    final updated = await container.read(syncSettingsProvider.future);
    expect(updated.autoSyncOnOpen, isFalse);
    expect(updated.autoSyncOnChange, isFalse);
    expect(updated.autoSyncIntervalMinutes, 15);
    expect(updated.deltaRetentionDays, 90);
    expect(updated.syncIntegrityCheck, isFalse);
    expect(updated.backupRetention, 5);
  });
}
