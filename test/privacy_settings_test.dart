import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/settings/settings_screen.dart';
import 'package:forevernote/providers.dart';

class _FakeVault extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

void main() {
  test('blocks screenshots by default and persists the toggle', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);

    final initial = await container.read(privacySettingsProvider.future);
    expect(initial.blockScreenshots, isTrue);

    await container
        .read(privacySettingsProvider.notifier)
        .setBlockScreenshots(false);

    expect(
      await database.getSetting(PrivacySettingsController.blockScreenshotsKey),
      'false',
    );
    final updated = await container.read(privacySettingsProvider.future);
    expect(updated.blockScreenshots, isFalse);
  });

  testWidgets('Settings shows the screenshot switch on Android', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final database = AppDatabase(NativeDatabase.memory());
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(database),
            vaultControllerProvider.overrideWith(() => _FakeVault()),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.scrollUntilVisible(find.text('Block screenshots'), 300);
      await tester.ensureVisible(find.text('Block screenshots'));
      await tester.pumpAndSettle();
      expect(find.text('Block screenshots'), findsOneWidget);

      final tileRow = find
          .ancestor(
            of: find.text('Block screenshots'),
            matching: find.byType(Row),
          )
          .first;
      final toggle = find.descendant(
        of: tileRow,
        matching: find.byType(Switch),
      );
      expect(tester.widget<Switch>(toggle).value, isTrue);

      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        await tester.runAsync(
          () => database.getSetting(
            PrivacySettingsController.blockScreenshotsKey,
          ),
        ),
        'false',
      );
      expect(tester.widget<Switch>(toggle).value, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(database.close);
    }
  });
}
