import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/file_backup_settings.dart';
import 'package:forevernote/providers.dart';

void main() {
  final now = DateTime.utc(2026, 12, 13, 12);

  test('decides when an automatic folder backup is due', () {
    expect(
      shouldRunAutoBackup(
        auto: false,
        folder: '/tmp/backups',
        lastBackupAt: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldRunAutoBackup(
        auto: true,
        folder: null,
        lastBackupAt: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldRunAutoBackup(
        auto: true,
        folder: '  ',
        lastBackupAt: null,
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldRunAutoBackup(
        auto: true,
        folder: '/tmp/backups',
        lastBackupAt: null,
        now: now,
      ),
      isTrue,
    );
    expect(
      shouldRunAutoBackup(
        auto: true,
        folder: '/tmp/backups',
        lastBackupAt: now.subtract(const Duration(hours: 23)),
        now: now,
      ),
      isFalse,
    );
    expect(
      shouldRunAutoBackup(
        auto: true,
        folder: '/tmp/backups',
        lastBackupAt: now.subtract(const Duration(hours: 25)),
        now: now,
      ),
      isTrue,
    );
  });

  test('persists the folder, automatic flag, and last backup time', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    await container.read(fileBackupSettingsProvider.future);
    final controller = container.read(fileBackupSettingsProvider.notifier);

    await controller.setFolder('/tmp/forevernote-backups');
    await controller.setAuto(true);
    await controller.markBackup(now);

    final settings = container.read(fileBackupSettingsProvider).value;
    expect(settings?.folder, '/tmp/forevernote-backups');
    expect(settings?.auto, isTrue);
    expect(settings?.lastBackupAt, now);
    expect(
      await database.getSetting('backupFolderPath'),
      '/tmp/forevernote-backups',
    );
    expect(await database.getSetting('backupFolderAuto'), 'true');
  });

  test('persists the macOS bookmark and clears errors after success', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    await container.read(fileBackupSettingsProvider.future);
    final controller = container.read(fileBackupSettingsProvider.notifier);
    await controller.setFolder('/tmp/forevernote', bookmark: 'Ym9va21hcms=');
    await controller.markError('Falha no backup automático');
    var settings = container.read(fileBackupSettingsProvider).value!;
    expect(settings.bookmark, 'Ym9va21hcms=');
    expect(settings.lastError, 'Falha no backup automático');
    expect(await database.getSetting('backupFolderBookmark'), 'Ym9va21hcms=');

    final reloaded = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(reloaded.dispose);
    final loaded = await reloaded.read(fileBackupSettingsProvider.future);
    expect(loaded.bookmark, 'Ym9va21hcms=');
    expect(loaded.lastError, 'Falha no backup automático');

    await controller.markBackup(now);
    settings = container.read(fileBackupSettingsProvider).value!;
    expect(settings.lastError, isNull);
    expect(settings.lastBackupAt, now);
    expect(await database.getSetting('backupFolderLastError'), '');
  });
}
