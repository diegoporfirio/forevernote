import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/services/reminders/local_notification_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';

class _FakeScheduler implements ReminderScheduler {
  _FakeScheduler({
    this.supportsBackgroundScheduling = true,
    this.failSchedule = false,
  });

  @override
  final bool supportsBackgroundScheduling;
  bool failSchedule;

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  bool initialized = false;
  bool permissionsRequested = false;
  final List<int> scheduled = [];
  final List<int> cancelled = [];
  final List<bool> shownContent = [];

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> requestPermissions() async {
    permissionsRequested = true;
  }

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {
    if (failSchedule) {
      throw const ReminderSchedulingException('notificações negadas');
    }
    scheduled.add(reminder.id);
    shownContent.add(showContent);
  }

  @override
  Future<void> cancel(int reminderId) async {
    cancelled.add(reminderId);
  }

  @override
  Future<void> cancelAll() async {
    scheduled.clear();
  }
}

void main() {
  test('reminder notifications hide content unless the user opts in', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    final noteId = await database.createNote(
      title: 'Segredo',
      content: '[{"insert":"texto\\n"}]',
    );

    await service.create(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 1)),
      noteTitle: 'Segredo',
      message: 'Detalhe privado',
    );
    expect(scheduler.shownContent, [isFalse]);

    await database.setSetting('reminderShowContent', 'true');
    await service.create(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 2)),
      noteTitle: 'Segredo',
      message: 'Detalhe privado',
    );
    expect(scheduler.shownContent, [isFalse, isTrue]);
  });

  test('creates, completes, deletes, and cascades reminders', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    final noteId = await database.createNote(
      title: 'Lembrar',
      content: '[{"insert":"texto\\n"}]',
    );

    final reminder = await service.create(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 1)),
      noteTitle: 'Lembrar',
      message: 'Revisar',
    );
    expect(scheduler.permissionsRequested, isTrue);
    expect(scheduler.scheduled, contains(reminder.id));
    expect((await database.watchReminders(noteId).first), hasLength(1));

    await service.complete(reminder);
    expect(scheduler.cancelled, contains(reminder.id));
    expect((await database.pendingReminders()), isEmpty);

    final second = await service.create(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 2)),
      noteTitle: 'Lembrar',
    );
    await service.delete(second);
    expect(scheduler.cancelled, contains(second.id));
    expect(await database.allReminders(), hasLength(1));

    await database.deleteNotePermanently(noteId);
    expect(await database.allReminders(), isEmpty);
  });

  test('returns due reminders and reschedules pending ones', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    final noteId = await database.createNote(
      title: 'Nota',
      content: '[{"insert":"texto\\n"}]',
    );

    final past = await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().subtract(const Duration(minutes: 5)),
      message: 'Vencido',
    );
    final future = await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 1)),
    );
    expect(
      (await database.dueReminders(DateTime.now())).map((row) => row.id),
      contains(past.id),
    );

    await service.rescheduleAll();
    expect(scheduler.scheduled, contains(future.id));
    expect(scheduler.scheduled, isNot(contains(past.id)));
    expect(service.supportsBackgroundScheduling, isTrue);
    final limited = ReminderService(
      database: database,
      scheduler: _FakeScheduler(supportsBackgroundScheduling: false),
    );
    expect(limited.supportsBackgroundScheduling, isFalse);
  });

  test('snapshots preserve reminders on restore', () async {
    final source = AppDatabase(NativeDatabase.memory());
    final target = AppDatabase(NativeDatabase.memory());
    addTearDown(source.close);
    addTearDown(target.close);

    final sourceNoteId = await source.createNote(
      title: 'Com lembrete',
      content: '[{"insert":"texto\\n"}]',
    );
    final reminder = await source.createReminder(
      noteId: sourceNoteId,
      remindAt: DateTime.utc(2027, 1, 1),
      message: 'Revisar',
      recurrence: 'monthly',
    );

    final snapshot = await SnapshotDocument.capture(source);
    expect(snapshot.reminders, hasLength(1));
    await snapshot.restoreInto(target);

    final restored = await target.allReminders();
    expect(restored, hasLength(1));
    expect(restored.single.id, reminder.id);
    expect(restored.single.message, 'Revisar');
    expect(restored.single.recurrence, 'monthly');
    expect(restored.single.updatedAt, isNotNull);
    final sourceSyncId = (await source.allSyncIds()).firstWhere(
      (row) => row.entity == 'reminder' && row.localId == reminder.id,
    );
    final restoredSyncId = (await target.allSyncIds()).firstWhere(
      (row) => row.entity == 'reminder' && row.localId == restored.single.id,
    );
    expect(restoredSyncId.syncId, sourceSyncId.syncId);
  });

  test(
    'reports schedule failures and rolls back the created reminder',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final scheduler = _FakeScheduler(failSchedule: true);
      final service = ReminderService(database: database, scheduler: scheduler);
      final noteId = await database.createNote(
        title: 'Falha ao agendar',
        content: '[{"insert":"texto\\n"}]',
      );

      await expectLater(
        service.create(
          noteId: noteId,
          remindAt: DateTime.now().add(const Duration(hours: 1)),
          noteTitle: 'Falha ao agendar',
        ),
        throwsA(isA<ReminderSchedulingException>()),
      );
      expect(await database.allReminders(), isEmpty);
    },
  );

  test('parses reminder notification payloads safely', () {
    expect(reminderNoteIdFromPayload('note:42'), 42);
    expect(reminderNoteIdFromPayload(' note:7 '), 7);
    expect(reminderNoteIdFromPayload('note:0'), isNull);
    expect(reminderNoteIdFromPayload('note:abc'), isNull);
    expect(reminderNoteIdFromPayload('other:1'), isNull);
    expect(reminderNoteIdFromPayload(null), isNull);
  });

  test('computes the delay to the next future reminder', () {
    final now = DateTime(2026, 12, 19, 10);
    Reminder reminder(int id, DateTime at, {bool done = false}) => Reminder(
      id: id,
      noteId: 1,
      remindAt: at,
      message: '',
      done: done,
      recurrence: 'none',
      createdAt: now,
    );
    expect(nextReminderDelay(const [], now), isNull);
    expect(
      nextReminderDelay([
        reminder(1, now.subtract(const Duration(minutes: 5))),
        reminder(2, now.add(const Duration(days: 1)), done: true),
      ], now),
      isNull,
    );
    expect(
      nextReminderDelay([
        reminder(1, now.add(const Duration(hours: 3))),
        reminder(2, now.add(const Duration(minutes: 15))),
      ], now),
      const Duration(minutes: 15),
    );
  });

  test(
    'recurring reminders reschedule on completion and clamp months',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final scheduler = _FakeScheduler();
      final fixedNow = DateTime(2026, 12, 19, 10);
      final service = ReminderService(
        database: database,
        scheduler: scheduler,
        now: () => fixedNow,
      );
      final noteId = await database.createNote(
        title: 'Recorrente',
        content: '[{"insert":"texto\\n"}]',
      );
      final reminder = await service.create(
        noteId: noteId,
        remindAt: fixedNow.add(const Duration(hours: 1)),
        noteTitle: 'Recorrente',
        recurrence: 'daily',
      );
      expect(reminder.recurrence, 'daily');

      await service.complete(reminder);
      final pending = await database.pendingReminders();
      expect(pending, hasLength(1));
      expect(pending.single.recurrence, 'daily');
      expect(pending.single.remindAt.isAfter(reminder.remindAt), isTrue);
      expect(scheduler.cancelled, contains(reminder.id));
      expect(scheduler.scheduled.where((id) => id == reminder.id).length, 2);

      expect(
        nextReminderOccurrence(DateTime(2026, 1, 31, 9), 'monthly'),
        DateTime(2026, 2, 28, 9),
      );
      expect(
        nextReminderOccurrence(DateTime(2026, 1, 1), 'weekly'),
        DateTime(2026, 1, 8),
      );
      expect(nextReminderOccurrence(DateTime(2026, 1, 1), 'none'), isNull);
    },
  );

  test('failed reminder update rolls back the database row', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    final noteId = await database.createNote(
      title: 'Lembrar',
      content: '[{"insert":"texto\\n"}]',
    );
    final rawOriginal = DateTime.now().add(const Duration(hours: 2));
    final original = DateTime(
      rawOriginal.year,
      rawOriginal.month,
      rawOriginal.day,
      rawOriginal.hour,
      rawOriginal.minute,
      rawOriginal.second,
    );
    final reminder = await service.create(
      noteId: noteId,
      remindAt: original,
      noteTitle: 'Lembrar',
      message: 'Original',
    );
    scheduler.failSchedule = true;
    await expectLater(
      service.update(
        reminder: reminder,
        remindAt: original.add(const Duration(days: 1)),
        message: 'Alterado',
        noteTitle: 'Lembrar',
      ),
      throwsA(isA<ReminderSchedulingException>()),
    );
    final stored = (await database.allReminders()).single;
    expect(stored.remindAt, original);
    expect(stored.message, 'Original');
  });

  test('recurrence preserves wall-clock time and handles far-past start', () {
    final now = DateTime(2026, 12, 21, 10);
    final nextDaily = nextReminderOccurrence(
      DateTime(2024, 1, 1, 9),
      'daily',
      now: now,
    );
    expect(nextDaily, isNotNull);
    expect(nextDaily!.isAfter(now), isTrue);
    expect(nextDaily.hour, 9);
    expect(nextDaily.minute, 0);

    final nextWeekly = nextReminderOccurrence(
      DateTime(2026, 12, 7, 8, 30),
      'weekly',
      now: now,
    );
    expect(nextWeekly, DateTime(2026, 12, 28, 8, 30));

    final farMonthly = nextReminderOccurrence(
      DateTime(2000, 1, 31, 9),
      'monthly',
      now: now,
    );
    expect(farMonthly, isNotNull);
    expect(farMonthly!.isAfter(now), isTrue);
    expect(farMonthly.hour, 9);

    expect(nextReminderOccurrence(DateTime(2026, 1, 1), 'yearly'), isNull);
    expect(nextReminderOccurrence(DateTime(2026, 1, 1), ''), isNull);
  });

  test('snoozing and editing reminders updates time and recurrence', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final fixedNow = DateTime(2026, 12, 19, 10);
    final service = ReminderService(
      database: database,
      scheduler: scheduler,
      now: () => fixedNow,
    );
    final noteId = await database.createNote(
      title: 'Nota',
      content: '[{"insert":"texto\\n"}]',
    );
    final reminder = await service.create(
      noteId: noteId,
      remindAt: fixedNow.add(const Duration(hours: 2)),
      noteTitle: 'Nota',
      message: 'Revisar',
    );
    await service.snooze(
      reminder,
      duration: const Duration(minutes: 15),
      noteTitle: 'Nota',
    );
    var pending = await database.pendingReminders();
    expect(pending.single.remindAt, fixedNow.add(const Duration(minutes: 15)));

    await service.update(
      reminder: pending.single,
      remindAt: fixedNow.add(const Duration(days: 1)),
      message: 'Revisar depois',
      noteTitle: 'Nota',
      recurrence: 'weekly',
    );
    pending = await database.pendingReminders();
    expect(pending.single.recurrence, 'weekly');
    expect(pending.single.message, 'Revisar depois');
    expect(pending.single.remindAt, fixedNow.add(const Duration(days: 1)));
  });

  test('notification body hides content unless explicitly shown', () {
    expect(
      reminderNotificationBody(
        message: 'Detalhe privado',
        noteTitle: 'Segredo',
        showContent: false,
      ),
      AppStrings.tr('Você tem um lembrete no ForeverNote.'),
    );
    expect(
      reminderNotificationBody(
        message: 'Detalhe privado',
        noteTitle: 'Segredo',
        showContent: true,
      ),
      'Detalhe privado',
    );
    expect(
      reminderNotificationBody(
        message: '  ',
        noteTitle: 'Segredo',
        showContent: true,
      ),
      'Segredo',
    );
  });

  test('rescheduleAll skips overdue reminders and trashed notes', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final scheduler = _FakeScheduler();
    final fixedNow = DateTime(2026, 12, 19, 10);
    final service = ReminderService(
      database: database,
      scheduler: scheduler,
      now: () => fixedNow,
    );

    final activeNote = await database.createNote(title: 'Ativa');
    final trashedNote = await database.createNote(title: 'Na lixeira');
    await database.setTrashed(trashedNote, true);

    final overdue = await database.createReminder(
      noteId: activeNote,
      remindAt: fixedNow.subtract(const Duration(minutes: 10)),
    );
    final trashedFuture = await database.createReminder(
      noteId: trashedNote,
      remindAt: fixedNow.add(const Duration(hours: 2)),
    );
    final activeFuture = await database.createReminder(
      noteId: activeNote,
      remindAt: fixedNow.add(const Duration(hours: 3)),
    );

    await service.rescheduleAll();
    expect(scheduler.scheduled, [activeFuture.id]);
    expect(scheduler.scheduled, isNot(contains(overdue.id)));
    expect(scheduler.scheduled, isNot(contains(trashedFuture.id)));
  });
}
