import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/habit_schedule.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/habits/habit_notebook_header.dart';
import 'package:forevernote/features/habits/habit_service.dart';
import 'package:forevernote/features/habits/habits_manager_screen.dart';
import 'package:forevernote/features/home/home_screen.dart';
import 'package:forevernote/features/settings/settings_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:intl/date_symbol_data_local.dart';

class _FakeBackupController extends BackupController {
  @override
  BackupState build() => const BackupState(configured: false);
}

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}

class _FakeHabitScheduler implements HabitReminderScheduler {
  int permissionRequests = 0;
  int cancelAllCalls = 0;
  final List<String> scheduled = [];

  @override
  bool get supportsBackgroundScheduling => true;

  @override
  Stream<String> get habitTapHabitIds => const Stream<String>.empty();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> requestPermissions() async {
    permissionRequests++;
  }

  @override
  Future<void> scheduleHabit(Habit habit, {bool showContent = false}) async {
    scheduled.add(habit.id);
  }

  @override
  Future<void> cancelHabit(String habitId) async {}

  @override
  Future<void> cancelAllHabitReminders() async {
    cancelAllCalls++;
  }
}

Widget _app(Widget child, {Locale locale = const Locale('pt', 'BR')}) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: locale,
    supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    home: child,
  );
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required AppDatabase database,
  required Widget Function() home,
  required _FakeHabitScheduler scheduler,
  Size size = const Size(1100, 1200),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      backupControllerProvider.overrideWith(_FakeBackupController.new),
      vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
      connectivityProvider.overrideWith((ref) => Stream<bool>.value(true)),
      habitReminderSchedulerProvider.overrideWithValue(scheduler),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: _app(home())),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 50));
}

HabitService _service(AppDatabase database, _FakeHabitScheduler scheduler) {
  return HabitService(database, reminderScheduler: scheduler);
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting();
  });
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('home card stays hidden until habits are enabled', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    expect(find.byKey(const ValueKey('home-habits-card')), findsNothing);
    await _finish(tester);
  });

  testWidgets('settings toggle enables habits, creates the notebook and '
      'shows the method dialog', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      size: const Size(900, 3000),
      home: () => const SettingsScreen(),
    );
    expect(find.text('Habilitar hábitos'), findsOneWidget);
    final toggle = find.byKey(const ValueKey('habits-enabled-switch'));
    expect(tester.widget<Switch>(toggle).value, isFalse);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(await database.getSetting('habitsEnabled'), 'true');
    expect(
      (await database.allNotebooks()).where((row) => row.name == 'Hábitos'),
      hasLength(1),
    );
    expect(tester.widget<Switch>(toggle).value, isTrue);
    expect(find.text('Gerenciar hábitos'), findsOneWidget);
    expect(find.text('Como funciona o método'), findsOneWidget);

    await tester.tap(find.text('Como funciona o método'));
    await tester.pumpAndSettle();
    expect(find.text('Âncora'), findsOneWidget);
    expect(find.text('Meta semanal'), findsWidgets);
    expect(find.text('Não falhe duas vezes'), findsOneWidget);
    await tester.tap(find.text('Entendi'));
    await tester.pumpAndSettle();

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(await database.getSetting('habitsEnabled'), 'false');
    expect(scheduler.cancelAllCalls, greaterThan(0));
    // Disabling keeps the notebook and history.
    expect(
      (await database.allNotebooks()).where((row) => row.name == 'Hábitos'),
      hasLength(1),
    );
    await _finish(tester);
  });

  testWidgets('home card appears for synced habits without a local '
      'preference and hides after explicit disable', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.createHabit(
      title: 'Beber água',
      kind: 'build',
      anchor: 'depois do café',
      now: DateTime.now(),
    );
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    expect(find.byKey(const ValueKey('home-habits-card')), findsOneWidget);
    expect(find.text('Beber água'), findsOneWidget);

    await database.setSetting('habitsEnabled', 'false');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-habits-card')), findsNothing);

    await database.setSetting('habitsEnabled', 'true');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-habits-card')), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('home card lists today habits, toggles them and shows '
      'consistency', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    final id = await database.createHabit(
      title: 'Beber água',
      kind: 'build',
      anchor: 'depois do café',
      minimumAction: '1 copo',
      now: DateTime.now(),
    );
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    expect(find.byKey(const ValueKey('home-habits-card')), findsOneWidget);
    expect(find.text('Hábitos de hoje'), findsOneWidget);
    expect(find.text('Beber água'), findsOneWidget);
    expect(find.text('depois do café · Mínimo: 1 copo'), findsOneWidget);
    expect(find.text('0 de 1'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('home-habit-check-$id')));
    await tester.pumpAndSettle();
    final todayKey = habitDayKey(DateTime.now());
    expect((await database.getHabitEntry(id, todayKey))?.done, isTrue);
    expect(find.text('1 de 1'), findsOneWidget);
    expect(find.text('Consistência geral (30d): 100%'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('home-habit-check-$id')));
    await tester.pumpAndSettle();
    expect((await database.getHabitEntry(id, todayKey))?.done, isFalse);
    expect(find.text('0 de 1'), findsOneWidget);
    await _finish(tester);
  });

  testWidgets('empty card suggests habits and prefills the editor', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    expect(
      find.text('Crie seu primeiro hábito e acompanhe a consistência aqui.'),
      findsOneWidget,
    );
    expect(find.text('Beber mais água'), findsOneWidget);
    expect(find.text('Caminhar 10 minutos'), findsOneWidget);
    expect(find.text('Dormir mais cedo'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('habit-suggestion-Beber mais água')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Novo hábito'), findsOneWidget);
    final titleField = tester.widget<TextFormField>(
      find.byKey(const ValueKey('habit-title-field')),
    );
    expect(titleField.controller?.text, 'Beber mais água');

    await tester.tap(find.byKey(const ValueKey('habit-save-button')));
    await tester.pumpAndSettle();
    final habits = await database.allHabits();
    expect(habits, hasLength(1));
    expect(habits.single.title, 'Beber mais água');
    expect(habits.single.anchor, 'depois do café da manhã');
    expect(habits.single.minimumAction, '1 copo de água');
    expect(find.text('Novo hábito'), findsNothing);
    expect(find.text('Beber mais água'), findsWidgets);
    await _finish(tester);
  });

  testWidgets('editor validates, supports weekdays and reminder options', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    await tester.tap(find.byKey(const ValueKey('home-habits-add')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('habit-save-button')));
    await tester.pumpAndSettle();
    expect(find.text('Dê um nome ao hábito.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('habit-title-field')),
      'Meditar',
    );
    await tester.enterText(
      find.byKey(const ValueKey('habit-anchor-field')),
      'depois de acordar',
    );
    await tester.enterText(
      find.byKey(const ValueKey('habit-minimum-field')),
      '2 minutos',
    );
    // Remove Monday from the default all-days selection.
    await tester.tap(find.byKey(const ValueKey('habit-weekday-1')));
    await tester.tap(find.byKey(const ValueKey('habit-more-options')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('habit-reminder-switch')));
    await tester.pumpAndSettle();
    expect(find.text('Às 08:00'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('habit-save-button')));
    await tester.pumpAndSettle();
    final habit = (await database.allHabits()).single;
    expect(habit.title, 'Meditar');
    expect(habit.anchor, 'depois de acordar');
    expect(habit.minimumAction, '2 minutos');
    expect(habit.reminderMinutes, 480);
    expect(habit.weekdays, habitWeekdaysMask([2, 3, 4, 5, 6, 7]));
    expect(scheduler.permissionRequests, 1);
    expect(scheduler.scheduled, [habit.id]);
    await _finish(tester);
  });

  testWidgets('editor creates a weekly quota habit and home card tracks it', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      size: const Size(1000, 1800),
      home: () => const Scaffold(body: HomeScreen()),
    );
    await tester.tap(find.byKey(const ValueKey('home-habits-add')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('habit-title-field')),
      'Ler',
    );
    await tester.tap(find.text('Meta semanal'));
    await tester.pumpAndSettle();
    expect(find.text('3x por semana'), findsOneWidget);
    expect(find.byKey(const ValueKey('habit-weekday-1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('habit-weekly-target-plus')));
    await tester.pumpAndSettle();
    expect(find.text('4x por semana'), findsOneWidget);

    // Weekly reminder days are validated when the reminder is enabled.
    await tester.tap(find.byKey(const ValueKey('habit-more-options')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('habit-reminder-switch')));
    await tester.pumpAndSettle();
    expect(find.text('Dias do lembrete'), findsOneWidget);
    for (var weekday = 1; weekday <= 7; weekday++) {
      await tester.tap(find.byKey(ValueKey('habit-weekday-$weekday')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const ValueKey('habit-save-button')));
    await tester.pumpAndSettle();
    expect(find.text('Escolha pelo menos um dia.'), findsOneWidget);
    expect(await database.allHabits(), isEmpty);
    await tester.tap(find.byKey(const ValueKey('habit-weekday-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('habit-save-button')));
    await tester.pumpAndSettle();

    final habit = (await database.allHabits()).single;
    expect(habit.title, 'Ler');
    expect(habit.weeklyTarget, 4);
    expect(habit.weekdays, habitWeekdayBit(1));
    expect(habit.reminderMinutes, 480);
    expect(scheduler.scheduled, [habit.id]);
    expect(find.text('0/4 esta semana'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('home-habit-check-${habit.id}')));
    await tester.pumpAndSettle();
    expect(find.text('1/4 esta semana'), findsOneWidget);
    expect(
      (await database.getHabitEntry(
        habit.id,
        habitDayKey(DateTime.now()),
      ))?.done,
      isTrue,
    );
    await _finish(tester);
  });

  testWidgets('weekly quota detail keeps rest days editable for backfill', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(today.year, today.month, today.day - 1);
    final id = await database.createHabit(
      title: 'Alongar',
      weeklyTarget: 2,
      now: DateTime(today.year, today.month, today.day - 2, 9),
    );
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    await tester.tap(find.text('Alongar'));
    await tester.pumpAndSettle();
    expect(find.text('Últimos 30 dias'), findsOneWidget);
    expect(find.textContaining('2x por semana'), findsOneWidget);
    expect(find.text('0/2 esta semana'), findsWidgets);

    final yesterdayKey = habitDayKey(yesterday);
    await tester.tap(find.byKey(ValueKey('habit-day-$yesterdayKey')));
    await tester.pumpAndSettle();
    expect((await database.getHabitEntry(id, yesterdayKey))?.done, isTrue);
    final sameWeek = !yesterday.isBefore(habitWeekStart(today));
    expect(find.text('${sameWeek ? 1 : 0}/2 esta semana'), findsWidgets);
    await _finish(tester);
  });

  testWidgets('new note dialog creates daily reflection and weekly review in '
      'the habits notebook', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    final notebookId = await _service(
      database,
      scheduler,
    ).ensureHabitsNotebook();
    await database.createHabit(title: 'Alongar', now: DateTime.now());
    final container = await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );

    await tester.tap(find.byKey(const ValueKey('home-habits-new-note')));
    await tester.pumpAndSettle();
    expect(find.text('Nova nota de hábitos'), findsOneWidget);
    expect(find.text('Reflexão de hoje'), findsOneWidget);
    expect(find.text('Revisão da semana'), findsOneWidget);

    await tester.tap(find.text('Reflexão de hoje'));
    await tester.pumpAndSettle();
    var notes = await database.allNotes();
    final daily = notes.firstWhere(
      (note) => note.title.startsWith('Reflexão de hábitos —'),
    );
    expect(daily.notebookId, notebookId);
    expect(daily.plainText, contains('O que funcionou'));
    expect(daily.plainText, contains('Alongar — pendente'));
    expect(container.read(homeVisibleProvider), isFalse);
    expect(container.read(selectedNoteIdProvider), daily.id);

    await tester.tap(find.byKey(const ValueKey('home-habits-new-note')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Revisão da semana'));
    await tester.pumpAndSettle();
    notes = await database.allNotes();
    final weekly = notes.firstWhere(
      (note) => note.title.startsWith('Revisão da semana —'),
    );
    expect(weekly.notebookId, notebookId);
    expect(weekly.plainText, contains('Números da semana'));
    expect(weekly.plainText, contains('Alongar: 0/1 dias na semana'));
    await _finish(tester);
  });

  testWidgets('habits notebook header shows today checklist and creates a '
      'reflection note', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    final service = _service(database, scheduler);
    final notebookId = await service.ensureHabitsNotebook();
    final id = await database.createHabit(
      title: 'Beber água',
      now: DateTime.now(),
    );
    final container = await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () =>
          const Scaffold(body: Column(children: [HabitsNotebookHeader()])),
    );
    // Not selected yet: header stays hidden.
    expect(find.byKey(const ValueKey('notebook-habits-header')), findsNothing);

    container.read(notesFilterProvider.notifier).selectNotebook(notebookId);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('notebook-habits-header')),
      findsOneWidget,
    );
    expect(find.text('0 de 1'), findsOneWidget);
    expect(find.text('Beber água'), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('notebook-habit-check-$id')));
    await tester.pumpAndSettle();
    expect(
      (await database.getHabitEntry(id, habitDayKey(DateTime.now())))?.done,
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey('notebook-habits-new-note')));
    await tester.pumpAndSettle();
    final notes = await database.allNotes();
    expect(
      notes.where(
        (note) =>
            note.notebookId == notebookId &&
            note.title.startsWith('Reflexão de hábitos —'),
      ),
      hasLength(1),
    );

    await tester.tap(find.byKey(const ValueKey('notebook-habits-weekly-note')));
    await tester.pumpAndSettle();
    final weekly = (await database.allNotes()).where(
      (note) =>
          note.notebookId == notebookId &&
          note.title.startsWith('Revisão da semana —'),
    );
    expect(weekly, hasLength(1));
    await _finish(tester);
  });

  testWidgets('habit detail backfills past days and archives the habit', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    final now = DateTime.now();
    final id = await database.createHabit(
      title: 'Ler',
      now: DateTime(now.year, now.month, now.day - 2, 9),
    );
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      home: () => const Scaffold(body: HomeScreen()),
    );
    await tester.tap(find.text('Ler'));
    await tester.pumpAndSettle();
    expect(find.text('Últimos 30 dias'), findsOneWidget);
    expect(find.text('Sequência'), findsOneWidget);

    final yesterdayKey = habitDayKey(
      DateTime(now.year, now.month, now.day - 1),
    );
    await tester.tap(find.byKey(ValueKey('habit-day-$yesterdayKey')));
    await tester.pumpAndSettle();
    expect((await database.getHabitEntry(id, yesterdayKey))?.done, isTrue);

    await tester.tap(find.text('Arquivar hábito'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Arquivar'));
    await tester.pumpAndSettle();
    expect((await database.getHabit(id))?.archivedAt, isNotNull);
    expect(find.byKey(ValueKey('home-habit-row-$id')), findsNothing);
    await _finish(tester);
  });

  testWidgets('manager screen lists active and archived habits and '
      'reactivates them', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    final activeId = await database.createHabit(title: 'Ativo');
    final archivedId = await database.createHabit(title: 'Arquivado');
    await database.setHabitArchived(archivedId, archived: true);
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      size: const Size(900, 1000),
      home: () => const HabitsManagerScreen(),
    );
    expect(find.text('ATIVOS'), findsOneWidget);
    expect(find.text('ARQUIVADOS'), findsOneWidget);
    expect(find.text('Ativo'), findsOneWidget);
    expect(find.text('Arquivado'), findsOneWidget);
    expect(find.byKey(ValueKey('habit-tile-$activeId')), findsOneWidget);

    await tester.tap(find.text('Reativar'));
    await tester.pumpAndSettle();
    expect((await database.getHabit(archivedId))?.archivedAt, isNull);
    expect(find.text('ARQUIVADOS'), findsNothing);
    await _finish(tester);
  });

  testWidgets('habits card and editor fit narrow phone widths', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    await database.setSetting('habitsEnabled', 'true');
    await database.createHabit(
      title: 'Beber bastante água todos os dias',
      anchor: 'depois do café da manhã',
      minimumAction: '1 copo de água',
      now: DateTime.now(),
    );
    await _pump(
      tester,
      database: database,
      scheduler: scheduler,
      size: const Size(360, 800),
      home: () => const Scaffold(body: HomeScreen()),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('home-habits-card')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('home-habits-add')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Novo hábito'), findsOneWidget);
    await _finish(tester);
  });
}
