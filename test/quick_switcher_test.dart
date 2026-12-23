import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/quick_switcher_dialog.dart';
import 'package:forevernote/providers.dart';
import 'package:go_router/go_router.dart';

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

  testWidgets('quick switcher searches content, shows empty state and closes', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.createNote(
      title: '',
      content: '[{"insert":"papagaio no corpo\\n"}]',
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
    expect(find.text('Sem título'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('quick-switcher-field')),
      'papagaio',
    );
    await tester.pump();
    expect(find.text('Sem título'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('quick-switcher-field')),
      'inexistente',
    );
    await tester.pump();
    expect(find.text('Nenhuma nota encontrada.'), findsOneWidget);

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('quick-switcher-field')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets(
    'quick switcher submits first match and navigates on narrow screens',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final target = await database.createNote(
        title: 'Nota alvo',
        content: '[{"insert":"conteúdo exclusivo\\n"}]',
      );
      await database.createNote(
        title: 'Outra nota',
        content: '[{"insert":"outro texto\\n"}]',
      );
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => showQuickSwitcherDialog(context, ref),
                  child: const Text('buscar'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/note/:id',
            builder: (context, state) =>
                Scaffold(body: Text('nota ${state.pathParameters['id']}')),
          ),
        ],
      );
      addTearDown(router.dispose);
      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(database)],
          child: Consumer(
            builder: (context, ref, _) {
              container = ProviderScope.containerOf(context);
              return MaterialApp.router(
                theme: AppTheme.light(),
                locale: const Locale('pt', 'BR'),
                supportedLocales: const [
                  Locale('pt', 'BR'),
                  Locale('en', 'US'),
                ],
                localizationsDelegates: const [
                  GlobalMaterialLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                ],
                routerConfig: router,
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('buscar'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('quick-switcher-field')),
        'exclusivo',
      );
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(container.read(selectedNoteIdProvider), target);
      expect(find.text('nota $target'), findsOneWidget);
      expect(find.byKey(const ValueKey('quick-switcher-field')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 10));
    },
  );
}
