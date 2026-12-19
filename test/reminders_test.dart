import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';

class _FakeScheduler implements ReminderScheduler {
  _FakeScheduler({
    this.supportsBackgroundScheduling = true,
    this.failSchedule = false,
  });

  @override
  final bool supportsBackgroundScheduling;
  final bool failSchedule;

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  bool initialized = false;
  bool permissionsRequested = false;
  final List<int> scheduled = [];
  final List<int> cancelled = [];

  @override
  Future<void> initialize() async {
    initialized = true;
  }

  @override
  Future<void> requestPermissions() async {
    permissionsRequested = true;
  }

  @override
  Future<void> schedule(Reminder reminder, String noteTitle) async {
    if (failSchedule) {
      throw const ReminderSchedulingException('notificações negadas');
    }
    scheduled.add(reminder.id);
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
    expect(scheduler.scheduled, contains(past.id));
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
    );

    final snapshot = await SnapshotDocument.capture(source);
    expect(snapshot.reminders, hasLength(1));
    await snapshot.restoreInto(target);

    final restored = await target.allReminders();
    expect(restored, hasLength(1));
    expect(restored.single.id, reminder.id);
    expect(restored.single.message, 'Revisar');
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
}
