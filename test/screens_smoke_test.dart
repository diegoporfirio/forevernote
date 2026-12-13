import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/backup_screen.dart';
import 'package:forevernote/features/import/import_screen.dart';
import 'package:forevernote/features/settings/settings_screen.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';

class _FakeVault extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

Future<void> _pumpScreen(
  WidgetTester tester,
  Widget screen, {
  required AppDatabase database,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        vaultControllerProvider.overrideWith(() => _FakeVault()),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: screen),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('telas de backup, importação e configurações renderizam', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());

    await _pumpScreen(tester, const BackupScreen(), database: database);
    expect(find.text('Backup'), findsOneWidget);
    expect(find.text('Google Drive'), findsOneWidget);

    await _pumpScreen(tester, const ImportScreen(), database: database);
    expect(find.text('Importar notas'), findsOneWidget);
    expect(find.text('Evernote (.enex)'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('HTML (.html)'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('HTML (.html)'), findsOneWidget);

    await _pumpScreen(tester, const SettingsScreen(), database: database);
    expect(find.text('Configurações'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Bloquear automaticamente'), 300);
    expect(find.text('Bloquear automaticamente'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });
}
