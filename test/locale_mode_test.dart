import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/providers.dart';

void main() {
  test('persists the selected language mode', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    expect(
      await container.read(localeModeProvider.future),
      AppLocaleMode.system,
    );

    await container.read(localeModeProvider.notifier).setMode(AppLocaleMode.pt);
    expect(await database.getSetting('localeMode'), 'pt');
    expect(container.read(localeModeProvider).value, AppLocaleMode.pt);

    await container.read(localeModeProvider.notifier).setMode(AppLocaleMode.en);
    expect(await database.getSetting('localeMode'), 'en');
    expect(container.read(localeModeProvider).value, AppLocaleMode.en);
  });
}
