import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_providers.dart';
import 'package:forevernote/features/notes/quick_switcher_dialog.dart';
import 'package:forevernote/providers.dart';

void main() {
  testWidgets('quick switcher filters notes and opens the selected note', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final alpha = await database.createNote(
      title: 'Alpha Projeto',
      content: '[{"insert":"conteúdo alpha\\n"}]',
    );
    await database.createNote(
      title: 'Beta Diário',
      content: '[{"insert":"conteúdo beta\\n"}]',
    );
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showQuickSwitcherDialog(context, ref),
                child: const Text('buscar'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('buscar'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('quick-switcher-field')),
      'alpha',
    );
    await tester.pump();
    expect(find.text('Alpha Projeto'), findsOneWidget);
    expect(find.text('Beta Diário'), findsNothing);
    await tester.tap(find.text('Alpha Projeto'));
    await tester.pumpAndSettle();
    expect(container.read(selectedNoteIdProvider), alpha);
    expect(find.byKey(const ValueKey('quick-switcher-field')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
