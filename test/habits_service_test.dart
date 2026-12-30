import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/habit_schedule.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/habits/habit_models.dart';
import 'package:forevernote/features/habits/habit_service.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';

class _FakeHabitScheduler implements HabitReminderScheduler {
  bool initialized = false;
  int permissionRequests = 0;
  int cancelAllCalls = 0;
  final List<String> scheduled = [];
  final List<String> cancelled = [];
  final List<bool> showContent = [];

  @override
  bool get supportsBackgroundScheduling => true;

  @override
  Stream<String> get habitTapHabitIds => const Stream<String>.empty();

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> requestPermissions() async {
    permissionRequests++;
  }

  @override
  Future<void> scheduleHabit(Habit habit, {bool showContent = false}) async {
    scheduled.add(habit.id);
    this.showContent.add(showContent);
  }

  @override
  Future<void> cancelHabit(String habitId) async {
    cancelled.add(habitId);
  }

  @override
  Future<void> cancelAllHabitReminders() async {
    cancelAllCalls++;
    scheduled.clear();
  }
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test(
    'enabling creates the habits notebook once and adopts an existing one',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final scheduler = _FakeHabitScheduler();
      final service = HabitService(database, reminderScheduler: scheduler);

      expect(await service.isEnabled(), isFalse);
      expect(await service.resolveNotebookId(), isNull);

      await service.setEnabled(true);
      expect(await service.isEnabled(), isTrue);
      final notebooks = await database.allNotebooks();
      final habitsNotebooks = notebooks
          .where((row) => row.name == 'Hábitos')
          .toList();
      expect(habitsNotebooks, hasLength(1));
      final notebookId = habitsNotebooks.single.id;
      expect(await service.resolveNotebookId(), notebookId);
      expect(scheduler.cancelAllCalls, 1);

      await service.setEnabled(true);
      expect(
        (await database.allNotebooks()).where((row) => row.name == 'Hábitos'),
        hasLength(1),
      );
      expect(await service.resolveNotebookId(), notebookId);

      await service.setEnabled(false);
      expect(await service.isEnabled(), isFalse);
      expect(
        (await database.allNotebooks()).where((row) => row.name == 'Hábitos'),
        hasLength(1),
      );
      expect(scheduler.cancelAllCalls, 3);
    },
  );

  test('habits synced without a local preference count as enabled until '
      'explicitly disabled', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    final service = HabitService(database, reminderScheduler: scheduler);
    await database.createHabit(title: 'Ler', now: DateTime(2026, 12, 27, 8));

    expect(await service.isEnabled(), isTrue);
    expect(await service.watchEnabled().first, isTrue);

    await service.setEnabled(false);
    expect(await service.isEnabled(), isFalse);
    expect(await service.watchEnabled().first, isFalse);

    await service.setEnabled(true);
    expect(await service.isEnabled(), isTrue);
    expect(await service.watchEnabled().first, isTrue);
  });

  test('enabling adopts an existing notebook named Hábitos', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final existingId = await database.createNotebook('Hábitos');
    final service = HabitService(
      database,
      reminderScheduler: _FakeHabitScheduler(),
    );

    final id = await service.ensureHabitsNotebook();

    expect(id, existingId);
    expect(
      (await database.allNotebooks()).where((row) => row.name == 'Hábitos'),
      hasLength(1),
    );
    expect(await service.resolveNotebookId(), existingId);
  });

  test(
    'habit CRUD persists plan fields, schedules and cancels reminders',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final scheduler = _FakeHabitScheduler();
      var now = DateTime(2026, 12, 27, 10);
      final service = HabitService(
        database,
        reminderScheduler: scheduler,
        now: () => now,
      );
      await service.setEnabled(true);
      scheduler
        ..scheduled.clear()
        ..cancelled.clear()
        ..showContent.clear();
      scheduler.permissionRequests = 0;

      final id = await service.createHabit(
        title: '  Beber água  ',
        kind: HabitKind.build,
        anchor: '  depois do café  ',
        minimumAction: ' 1 copo ',
        motivation: 'mais energia',
        ifThenPlan: '',
        reminderMinutes: 480,
        weekdays: 0,
      );
      var habit = (await database.getHabit(id))!;
      expect(habit.title, 'Beber água');
      expect(habit.kind, 'build');
      expect(habit.anchor, 'depois do café');
      expect(habit.minimumAction, '1 copo');
      expect(habit.motivation, 'mais energia');
      expect(habit.reminderMinutes, 480);
      expect(habit.weekdays, allWeekdaysMask);
      expect(habit.createdAt, now);
      expect(habit.updatedAt, now);
      expect(scheduler.permissionRequests, 1);
      expect(scheduler.scheduled, [id]);
      expect(scheduler.showContent, [isFalse]);

      await database.setSetting('reminderShowContent', 'true');
      now = DateTime(2026, 12, 27, 11);
      await service.updateHabit(
        id: id,
        title: 'Caminhar',
        kind: HabitKind.quit,
        anchor: '',
        minimumAction: '',
        motivation: '',
        ifThenPlan: 'Se chover, então caminho na esteira',
        reminderMinutes: 1260,
        weekdays: habitWeekdaysMask([1, 3, 5]),
      );
      habit = (await database.getHabit(id))!;
      expect(habit.title, 'Caminhar');
      expect(habit.kind, 'quit');
      expect(habit.ifThenPlan, 'Se chover, então caminho na esteira');
      expect(habit.reminderMinutes, 1260);
      expect(habit.weekdays, habitWeekdaysMask([1, 3, 5]));
      expect(habit.updatedAt, now);
      expect(scheduler.cancelled, contains(id));
      expect(scheduler.scheduled.last, id);
      expect(scheduler.showContent.last, isTrue);

      await service.archiveHabit(id);
      habit = (await database.getHabit(id))!;
      expect(habit.archivedAt, now);
      expect(scheduler.cancelled.last, id);
      final scheduledBeforeReactivate = scheduler.scheduled.length;
      await service.archiveHabit(id, archived: false);
      habit = (await database.getHabit(id))!;
      expect(habit.archivedAt, isNull);
      expect(scheduler.scheduled.length, scheduledBeforeReactivate + 1);

      // Clearing the reminder cancels the notification.
      await service.updateHabit(
        id: id,
        title: 'Caminhar',
        kind: HabitKind.build,
        anchor: '',
        minimumAction: '',
        motivation: '',
        ifThenPlan: '',
        reminderMinutes: null,
        weekdays: allWeekdaysMask,
      );
      expect(scheduler.cancelled.last, id);
      final scheduledAfterClear = scheduler.scheduled.length;
      await service.archiveHabit(id);
      await service.archiveHabit(id, archived: false);
      expect(scheduler.scheduled.length, scheduledAfterClear);

      // Disabled habit creation cancels rather than schedules.
      await service.setEnabled(false);
      final scheduledWhileDisabled = scheduler.scheduled.length;
      await service.createHabit(
        title: 'Sem lembrete ativo',
        kind: HabitKind.build,
        reminderMinutes: 600,
      );
      expect(scheduler.scheduled.length, scheduledWhileDisabled);
    },
  );

  test(
    'rescheduleReminders schedules only active timed habits when enabled',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final scheduler = _FakeHabitScheduler();
      final service = HabitService(database, reminderScheduler: scheduler);
      await service.setEnabled(true);
      scheduler
        ..scheduled.clear()
        ..cancelled.clear()
        ..showContent.clear()
        ..cancelAllCalls = 0;

      final active = await service.createHabit(
        title: 'Ativo',
        kind: HabitKind.build,
        reminderMinutes: 480,
      );
      final archived = await service.createHabit(
        title: 'Arquivado',
        kind: HabitKind.build,
        reminderMinutes: 480,
      );
      await service.createHabit(title: 'Sem horário', kind: HabitKind.build);
      await service.archiveHabit(archived);
      scheduler
        ..scheduled.clear()
        ..cancelled.clear()
        ..showContent.clear();

      await service.rescheduleReminders();
      expect(scheduler.cancelAllCalls, 1);
      expect(scheduler.scheduled, [active]);
      expect(scheduler.showContent, [isFalse]);

      await database.setSetting('reminderShowContent', 'true');
      await service.rescheduleReminders();
      expect(scheduler.scheduled, [active]);
      expect(scheduler.showContent.last, isTrue);

      await service.setEnabled(false);
      scheduler
        ..scheduled.clear()
        ..cancelAllCalls = 0;
      await service.rescheduleReminders();
      expect(scheduler.cancelAllCalls, 1);
      expect(scheduler.scheduled, isEmpty);
    },
  );

  test('weekly quota habits persist, normalize and keep reminders', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeHabitScheduler();
    final service = HabitService(database, reminderScheduler: scheduler);
    await service.setEnabled(true);
    scheduler.scheduled.clear();

    final id = await service.createHabit(
      title: 'Ler',
      kind: HabitKind.build,
      reminderMinutes: 480,
      weeklyTarget: 3,
    );
    var habit = (await database.getHabit(id))!;
    expect(habit.weeklyTarget, 3);
    expect(habit.weekdays, allWeekdaysMask);
    expect(scheduler.scheduled, [id]);

    await service.updateHabit(
      id: id,
      title: 'Ler',
      kind: HabitKind.build,
      anchor: '',
      minimumAction: '',
      motivation: '',
      ifThenPlan: '',
      reminderMinutes: 480,
      weekdays: habitWeekdaysMask([1, 3, 5]),
      weeklyTarget: 9,
    );
    habit = (await database.getHabit(id))!;
    expect(habit.weeklyTarget, 7);
    expect(habit.weekdays, habitWeekdaysMask([1, 3, 5]));

    // Zero disables the quota and restores the fixed-weekday schedule.
    await service.updateHabit(
      id: id,
      title: 'Ler',
      kind: HabitKind.build,
      anchor: '',
      minimumAction: '',
      motivation: '',
      ifThenPlan: '',
      reminderMinutes: null,
      weekdays: habitWeekdaysMask([1, 3, 5]),
      weeklyTarget: 0,
    );
    habit = (await database.getHabit(id))!;
    expect(habit.weeklyTarget, isNull);
  });

  test('weekly review shows weekly quota progress', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    var now = DateTime(2026, 12, 21, 8); // Monday
    final service = HabitService(
      database,
      reminderScheduler: _FakeHabitScheduler(),
      now: () => now,
    );
    await service.setEnabled(true);
    final id = await service.createHabit(
      title: 'Ler',
      kind: HabitKind.build,
      weeklyTarget: 3,
    );
    await service.setEntry(habitId: id, day: '2026-12-25', done: true);
    await service.setEntry(habitId: id, day: '2026-12-26', done: true);
    now = DateTime(2026, 12, 27, 20); // Sunday
    final weeklyId = await service.createReflectionNote(weekly: true);
    final weekly = (await database.getNote(weeklyId))!;
    expect(weekly.plainText, contains('Ler: 2/3 esta semana'));
    expect(weekly.plainText, contains('consistência 30d —'));
    expect(weekly.plainText, contains('sequência 0'));
  });

  test(
    'toggles habit entries per local day and preserves false values',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      var now = DateTime(2026, 12, 27, 9);
      final service = HabitService(
        database,
        reminderScheduler: _FakeHabitScheduler(),
        now: () => now,
      );
      final id = await service.createHabit(title: 'Ler', kind: HabitKind.build);

      expect(await service.toggleEntry(id, '2026-12-27'), isTrue);
      var entry = (await database.getHabitEntry(id, '2026-12-27'))!;
      expect(entry.done, isTrue);
      expect(entry.updatedAt, now);

      now = DateTime(2026, 12, 27, 9, 5);
      expect(await service.toggleEntry(id, '2026-12-27'), isFalse);
      entry = (await database.getHabitEntry(id, '2026-12-27'))!;
      expect(entry.done, isFalse);
      expect(entry.updatedAt, now);

      await service.setEntry(habitId: id, day: '2026-12-26', done: true);
      expect((await database.getHabitEntry(id, '2026-12-26'))!.done, isTrue);

      await database.clearAllData();
      expect(await database.allHabits(), isEmpty);
      expect(await database.allHabitEntries(), isEmpty);
      expect(await database.hasAnyUserData(), isFalse);
    },
  );

  test('reflection notes are created in the habits notebook with check-in '
      'context', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final now = DateTime(2026, 12, 27, 21, 30);
    final service = HabitService(
      database,
      reminderScheduler: _FakeHabitScheduler(),
      now: () => now,
    );
    await service.setEnabled(true);
    final notebookId = (await service.resolveNotebookId())!;
    final water = await service.createHabit(
      title: 'Beber água',
      kind: HabitKind.build,
      minimumAction: '1 copo',
    );
    await service.createHabit(
      title: 'Sem redes sociais',
      kind: HabitKind.quit,
      ifThenPlan: 'Se pegar o celular, então deixo longe',
    );
    await service.setEntry(habitId: water, day: '2026-12-27', done: true);

    final dailyId = await service.createReflectionNote();
    final daily = (await database.getNote(dailyId))!;
    expect(daily.notebookId, notebookId);
    expect(daily.title, 'Reflexão de hábitos — 27/12/2026');
    expect(daily.plainText, contains('Hábitos do dia'));
    expect(daily.plainText, contains('Beber água — feito'));
    expect(daily.plainText, contains('Sem redes sociais — pendente'));
    expect(daily.plainText, contains('O que funcionou'));
    expect(daily.plainText, contains('O que dificultou'));
    expect(daily.plainText, contains('Ajuste para amanhã'));
    expect(daily.content, contains('"header":2'));

    final weeklyId = await service.createReflectionNote(weekly: true);
    final weekly = (await database.getNote(weeklyId))!;
    expect(weekly.notebookId, notebookId);
    expect(weekly.title, 'Revisão da semana — 27/12/2026');
    expect(weekly.plainText, contains('Números da semana'));
    expect(weekly.plainText, contains('Beber água: 1/1 dias na semana'));
    expect(weekly.plainText, contains('consistência 30d 100%'));
    expect(weekly.plainText, contains('sequência 1'));
    expect(weekly.plainText, contains('O que ajudou'));
    expect(
      weekly.plainText,
      contains('Ajuste de ambiente para a próxima semana'),
    );
  });

  test('reflection note recreates a deleted habits notebook', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = HabitService(
      database,
      reminderScheduler: _FakeHabitScheduler(),
      now: () => DateTime(2026, 12, 27, 9),
    );
    await service.setEnabled(true);
    final firstNotebook = (await service.resolveNotebookId())!;
    await database.deleteNotebook(firstNotebook);
    expect(await service.resolveNotebookId(), isNull);

    final noteId = await service.createReflectionNote();
    final note = (await database.getNote(noteId))!;
    expect(note.notebookId, isNotNull);
    expect(note.notebookId, isNot(firstNotebook));
    expect(await service.resolveNotebookId(), note.notebookId);
  });
}
