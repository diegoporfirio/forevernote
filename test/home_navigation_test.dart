import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/home/home_screen.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/features/notes/notes_area.dart';
import 'package:forevernote/features/shell/sidebar.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';

class _FakeScheduler implements ReminderScheduler {
  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  @override
  bool get supportsBackgroundScheduling => true;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {}

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {}
}

class _UnlockedVault extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

class _FakeBackup extends BackupController {
  @override
  BackupState build() => const BackupState(configured: false);
}

Future<ProviderContainer> _pumpApp(
  WidgetTester tester, {
  required AppDatabase database,
  Size size = const Size(1200, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      vaultControllerProvider.overrideWith(_UnlockedVault.new),
      backupControllerProvider.overrideWith(_FakeBackup.new),
      connectivityProvider.overrideWith((ref) => Stream<bool>.value(true)),
      reminderServiceProvider.overrideWithValue(
        ReminderService(database: database, scheduler: _FakeScheduler()),
      ),
    ],
  );
  addTearDown(container.dispose);
  final router = container.read(routerProvider);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _backgroundAndResume(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final inter = FontLoader('Inter')
      ..addFont(rootBundle.load('assets/fonts/Inter-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Inter-SemiBold.ttf'));
    await inter.load();
    final lora = FontLoader('Lora')
      ..addFont(rootBundle.load('assets/fonts/Lora-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Lora-Medium.ttf'))
      ..addFont(rootBundle.load('assets/fonts/Lora-SemiBold.ttf'));
    await lora.load();
  });
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test('home visibility defaults to true only for a fresh container', () {
    final first = ProviderContainer();
    addTearDown(first.dispose);
    expect(first.read(homeVisibleProvider), isTrue);
    first.read(homeVisibleProvider.notifier).hideHome();
    expect(first.read(homeVisibleProvider), isFalse);
    first.read(homeVisibleProvider.notifier).hideHome();
    expect(first.read(homeVisibleProvider), isFalse);
    first.read(homeVisibleProvider.notifier).showHome();
    expect(first.read(homeVisibleProvider), isTrue);

    final coldStart = ProviderContainer();
    addTearDown(coldStart.dispose);
    expect(coldStart.read(homeVisibleProvider), isTrue);
  });

  testWidgets(
    'cold start opens home and background resume keeps the open note',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final container = await _pumpApp(tester, database: database);

      expect(find.byKey(const ValueKey('home-screen')), findsOneWidget);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(NotesArea), findsNothing);
      expect(find.byType(Sidebar), findsOneWidget);

      final welcome = (await database.allNotes()).single;
      await tester.tap(find.byKey(ValueKey('home-recent-${welcome.id}')));
      await tester.pumpAndSettle();

      expect(container.read(homeVisibleProvider), isFalse);
      expect(container.read(selectedNoteIdProvider), welcome.id);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.byType(NotesArea), findsOneWidget);
      expect(find.byType(NoteEditorPanel), findsOneWidget);

      await _backgroundAndResume(tester);
      expect(container.read(homeVisibleProvider), isFalse);
      expect(container.read(selectedNoteIdProvider), welcome.id);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.byType(NotesArea), findsOneWidget);

      // Sidebar "Início" returns to home when the user asks for it.
      await tester.tap(find.text('Início'));
      await tester.pumpAndSettle();
      expect(container.read(homeVisibleProvider), isTrue);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(NotesArea), findsNothing);

      await _finish(tester);
    },
  );

  testWidgets('a fresh app session after disposal starts on home again', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final first = await _pumpApp(tester, database: database);
    first.read(homeVisibleProvider.notifier).hideHome();
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsNothing);
    await _finish(tester);

    await _pumpApp(tester, database: database);
    expect(find.byType(HomeScreen), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('sidebar notes navigation leaves home on narrow screens', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = await _pumpApp(
      tester,
      database: database,
      size: const Size(600, 900),
    );
    expect(find.byKey(const ValueKey('home-screen')), findsOneWidget);
    expect(find.byTooltip('Menu'), findsOneWidget);
    await tester.tap(find.byTooltip('Menu'));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expect(find.text('Início'), findsWidgets);
    await tester.tap(find.text('Todas as notas').last);
    await tester.pumpAndSettle();
    expect(container.read(homeVisibleProvider), isFalse);
    expect(find.byType(HomeScreen), findsNothing);
    await _finish(tester);
  });
}
