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
        .setLockOnBackground(false);

    final stored = await database.getSetting('autoLockMinutes');
    final background = await database.getSetting('autoLockOnBackground');
    expect(stored, '5');
    expect(background, 'false');

    final updated = await container.read(autoLockSettingsProvider.future);
    expect(updated.minutes, 5);
    expect(updated.lockOnBackground, isFalse);
  });
}
