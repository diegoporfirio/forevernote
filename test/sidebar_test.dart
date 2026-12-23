import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/shell/sidebar.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:go_router/go_router.dart';

class _FakeBackupController extends BackupController {
  _FakeBackupController(this.initial);
  final BackupState initial;

  @override
  BackupState build() => initial;
}

class _FakeVaultController extends VaultController {
  int lockCalls = 0;

  @override
  VaultState build() => const VaultState(
    status: VaultStatus.unlocked,
    biometricsAvailable: false,
  );

  @override
  void lock() {
    lockCalls++;
  }
}

Future<
  ({GoRouter router, _FakeVaultController vault, int Function() navigated})
>
_pumpSidebar(
  WidgetTester tester, {
  required AppDatabase database,
  BackupState backup = const BackupState(configured: false),
  int navigated = 0,
}) async {
  tester.view.physicalSize = const Size(800, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final vault = _FakeVaultController();
  var navCount = navigated;
  final router = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) =>
            Scaffold(body: Sidebar(onNavigated: () => navCount++)),
      ),
      GoRoute(
        path: '/reminders',
        builder: (context, state) =>
            const Scaffold(body: Text('Reminders route')),
      ),
      GoRoute(
        path: '/backup',
        builder: (context, state) => const Scaffold(body: Text('Backup route')),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) =>
            const Scaffold(body: Text('Settings route')),
      ),
      GoRoute(
        path: '/note/:id',
        builder: (context, state) =>
            Scaffold(body: Text('Note ${state.pathParameters['id']}')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        backupControllerProvider.overrideWith(
          () => _FakeBackupController(backup),
        ),
        vaultControllerProvider.overrideWith(() => vault),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (router: router, vault: vault, navigated: () => navCount);
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('renders sections, changes filters and creates a note', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final database = AppDatabase(NativeDatabase.memory());
    final notebookId = await database.createNotebook('Trabalho');
    final tag = await database.ensureTag('urgente');
    late ProviderContainer container;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: Consumer(
              builder: (context, ref, child) {
                container = ProviderScope.containerOf(context);
                return const Sidebar();
              },
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          backupControllerProvider.overrideWith(
            () => _FakeBackupController(
              const BackupState(configured: true, connected: false),
            ),
          ),
          vaultControllerProvider.overrideWith(_FakeVaultController.new),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Todas as notas'), findsOneWidget);
    expect(find.text('Fixadas'), findsOneWidget);
    expect(find.text('Lixeira'), findsOneWidget);
    expect(find.text('Captura rápida'), findsOneWidget);
    expect(find.text('Lembretes'), findsOneWidget);
    expect(find.text('Exportar notas'), findsOneWidget);
    expect(find.text('Trabalho'), findsOneWidget);
    expect(find.text('# urgente'), findsOneWidget);
    expect(find.text('Backup criptografado'), findsOneWidget);
    expect(find.text('Ainda não configurado'), findsOneWidget);

    await tester.tap(find.text('Fixadas'));
    await tester.pump();
    expect(container.read(notesFilterProvider).view, NotesView.pinned);
    await tester.tap(find.text('Lixeira'));
    await tester.pump();
    expect(container.read(notesFilterProvider).view, NotesView.trash);
    await tester.tap(find.text('Todas as notas'));
    await tester.pump();
    expect(container.read(notesFilterProvider).view, NotesView.all);

    await tester.tap(find.text('Trabalho'));
    await tester.pump();
    expect(container.read(notesFilterProvider).notebookId, notebookId);
    await tester.tap(find.text('# urgente'));
    await tester.pump();
    expect(container.read(notesFilterProvider).tagId, tag.id);

    await tester.tap(find.text('Nova nota'));
    await tester.pumpAndSettle();
    final notes = await database.allNotes();
    expect(notes.any((note) => note.title.isEmpty), isTrue);
    expect(container.read(selectedNoteIdProvider), isNotNull);
    // Creating a note clears hiding filters.
    expect(container.read(notesFilterProvider).view, NotesView.all);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('creates, renames, selects and deletes notebooks and tags', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final database = AppDatabase(NativeDatabase.memory());
    await database.createNotebook('Original');
    final tag = await database.ensureTag('antiga');
    late ProviderContainer container;
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => Scaffold(
            body: Consumer(
              builder: (context, ref, child) {
                container = ProviderScope.containerOf(context);
                return const Sidebar();
              },
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          backupControllerProvider.overrideWith(
            () => _FakeBackupController(const BackupState(configured: false)),
          ),
          vaultControllerProvider.overrideWith(_FakeVaultController.new),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Create notebook.
    await tester.tap(find.byTooltip('Adicionar').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Projetos');
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();
    final created = (await database.allNotebooks()).firstWhere(
      (row) => row.name == 'Projetos',
    );
    expect(container.read(notesFilterProvider).notebookId, created.id);

    // Rename notebook.
    await tester.tap(find.byTooltip('Opções do caderno').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Renomear'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Projetos 2026');
    await tester.tap(find.text('Renomear'));
    await tester.pumpAndSettle();
    expect(
      (await database.allNotebooks()).any((row) => row.name == 'Projetos 2026'),
      isTrue,
    );

    // Delete notebook and clear active filter.
    await tester.tap(find.byTooltip('Opções do caderno').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excluir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excluir caderno'));
    await tester.pumpAndSettle();
    expect(
      (await database.allNotebooks()).any((row) => row.name == 'Projetos 2026'),
      isFalse,
    );
    expect(container.read(notesFilterProvider).notebookId, isNull);

    // Create tag.
    await tester.tap(find.byTooltip('Adicionar').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'nova');
    await tester.tap(find.text('Confirmar'));
    await tester.pumpAndSettle();
    final createdTag = (await database.allTags()).firstWhere(
      (row) => row.name == 'nova',
    );
    expect(container.read(notesFilterProvider).tagId, createdTag.id);

    // Delete existing tag chip via its delete button; clears filter.
    await tester.tap(find.text('# antiga'));
    await tester.pump();
    expect(container.read(notesFilterProvider).tagId, tag.id);
    await tester.tap(find.byTooltip('Excluir tag').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excluir'));
    await tester.pumpAndSettle();
    expect(
      (await database.allTags()).any((row) => row.name == 'antiga'),
      isFalse,
    );
    expect(container.read(notesFilterProvider).tagId, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('opens dialogs and navigates to reminders, backup and settings', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final result = await _pumpSidebar(tester, database: database);

    await tester.tap(find.text('Captura rápida'));
    await tester.pumpAndSettle();
    expect(find.text('Captura rápida'), findsWidgets);
    expect(find.text('Capturar'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Exportar notas'));
    await tester.pumpAndSettle();
    expect(find.text('Exportar notas'), findsWidgets);
    await tester.tap(find.text('Cancelar').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Lembretes'));
    await tester.pumpAndSettle();
    expect(find.text('Reminders route'), findsOneWidget);
    expect(result.navigated(), 1);
    result.router.go('/');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Backup criptografado'));
    await tester.pumpAndSettle();
    expect(find.text('Backup route'), findsOneWidget);

    result.router.go('/');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Configurações'));
    await tester.pumpAndSettle();
    expect(find.text('Settings route'), findsOneWidget);
    expect(result.navigated(), greaterThanOrEqualTo(2));

    result.router.go('/');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trancar'));
    await tester.pump();
    expect(result.vault.lockCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
