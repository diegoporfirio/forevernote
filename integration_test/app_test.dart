import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/app.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_storage.dart';
import 'package:integration_test/integration_test.dart';

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 90),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 120));
    if (finder.evaluate().isNotEmpty) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }
  fail('Tempo esgotado esperando: $finder');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('creates a vault, unlocks it, and creates a note', (
    tester,
  ) async {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    final storage = VaultStorage(namespace: 'forevernote.test.vault');
    await storage.clearMetadata();
    await storage.clearCachedMasterKey();
    await storage.setBiometricsEnabled(false);
    addTearDown(() async {
      await storage.clearMetadata();
      await storage.clearCachedMasterKey();
      await storage.setBiometricsEnabled(false);
    });

    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('localeMode', 'pt');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultStorageProvider.overrideWithValue(storage),
        ],
        child: const ForeverNoteApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Proteja suas notas'), findsOneWidget);

    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'senha-de-teste-123');
    await tester.enterText(fields.at(1), 'senha-de-teste-123');
    await _tapVisible(tester, find.byType(Checkbox).first);
    await _tapVisible(tester, find.text('Criar meu cofre'));
    await _pumpUntilFound(tester, find.text('Guarde sua chave de recuperação'));

    final dialogCheckbox = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(Checkbox),
    );
    await _tapVisible(tester, dialogCheckbox);
    await tester.pump(const Duration(milliseconds: 300));
    final continueButton = find.widgetWithText(FilledButton, 'Continuar');
    if (tester.widget<FilledButton>(continueButton).onPressed == null) {
      await _tapVisible(tester, dialogCheckbox);
    }
    await _tapVisible(tester, continueButton);
    await _pumpUntilFound(tester, find.text('Todas as notas'));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Bem-vindo ao ForeverNote'), findsWidgets);

    await _tapVisible(tester, find.byTooltip('Nova nota').first);
    await _pumpUntilFound(tester, find.text('Sem título'));

    await tester.pump(const Duration(seconds: 1));

    // On narrow screens the editor is pushed as a full page; go back and open
    // the drawer before reaching the backup entry in the sidebar.
    final backButton = find.byIcon(Icons.arrow_back);
    if (backButton.evaluate().isNotEmpty) {
      await _tapVisible(tester, backButton);
      await tester.pump(const Duration(milliseconds: 500));
    }
    final menuButton = find.byTooltip('Menu');
    if (menuButton.evaluate().isNotEmpty) {
      await _tapVisible(tester, menuButton);
      await tester.pump(const Duration(milliseconds: 500));
    }

    await _tapVisible(tester, find.text('Backup criptografado'));
    await _pumpUntilFound(tester, find.text('Backup em arquivo'));
    expect(find.text('Backup em arquivo'), findsOneWidget);
    expect(find.text('Google Drive'), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    await tester.runAsync(database.close);
  });
}
