import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_area.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';

class _FakeVault extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('creates a note from a template', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => _FakeVault()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          supportedLocales: const [Locale('pt', 'BR')],
          locale: const Locale('pt', 'BR'),
          home: const Scaffold(body: NotesArea()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Novo a partir de modelo'));
    await tester.pumpAndSettle();
    expect(find.text('Reunião'), findsWidgets);

    await tester.tap(find.text('Reunião').first);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));

    final notes = await database.allNotes();
    expect(notes.any((note) => note.title == 'Reunião'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });

  testWidgets('edits a template name and title from the picker', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => _FakeVault()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          supportedLocales: const [Locale('pt', 'BR')],
          locale: const Locale('pt', 'BR'),
          home: const Scaffold(body: NotesArea()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Novo a partir de modelo'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Editar modelo').last);
    await tester.pumpAndSettle();

    expect(find.text('Editar modelo'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('template-editor-name')),
      'Reunião semanal',
    );
    await tester.enterText(
      find.byKey(const ValueKey('template-editor-title')),
      'Pauta da semana',
    );
    await tester.tap(find.byKey(const ValueKey('template-editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('Modelo atualizado.'), findsOneWidget);
    expect(find.text('Reunião semanal'), findsWidgets);
    final templates = await tester.runAsync(() => database.allTemplates());
    final updated = templates!.firstWhere(
      (row) => row.name == 'Reunião semanal',
    );
    expect(updated.title, 'Pauta da semana');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });
}
