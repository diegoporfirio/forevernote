import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/providers.dart';

void main() {
  test('persists the timeout and the lock-on-exit setting', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    final initial = await container.read(autoLockSettingsProvider.future);
    expect(initial.minutes, AutoLockSettingsController.defaultMinutes);
    expect(initial.lockOnBackground, isTrue);

    await container.read(autoLockSettingsProvider.notifier).setMinutes(5);
    await container
        .read(autoLockSettingsProvider.notifier)
        .setLockOnBackground(true);

    final stored = await database.getSetting('autoLockMinutes');
    final background = await database.getSetting('autoLockOnBackground');
    expect(stored, '5');
    expect(background, 'true');

    final updated = await container.read(autoLockSettingsProvider.future);
    expect(updated.minutes, 5);
    expect(updated.lockOnBackground, isTrue);
  });

  test('a change made before the initial load is not overwritten', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.setSetting('autoLockMinutes', '10');
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    await container.read(autoLockSettingsProvider.notifier).setMinutes(5);
    expect(await database.getSetting('autoLockMinutes'), '5');
    expect((await container.read(autoLockSettingsProvider.future)).minutes, 5);
  });
}
