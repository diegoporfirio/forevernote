import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/services/reminders/local_notification_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_scheduler.dart';
import 'package:forevernote/services/reminders/reminder_service.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

class _NoteOnlyScheduler implements ReminderScheduler, NoteReminderCanceler {
  @override
  bool get supportsBackgroundScheduling => true;

  int cancelAllCalls = 0;
  int cancelAllNoteRemindersCalls = 0;
  final List<int> scheduled = [];

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  @override
  Future<void> initialize() async {}

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  }) async {
    scheduled.add(reminder.id);
  }

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {
    cancelAllCalls++;
  }

  @override
  Future<void> cancelAllNoteReminders() async {
    cancelAllNoteRemindersCalls++;
  }
}

class _LegacyScheduler implements ReminderScheduler {
  @override
  bool get supportsBackgroundScheduling => true;

  int cancelAllCalls = 0;

  @override
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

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
  Future<void> cancelAll() async {
    cancelAllCalls++;
  }
}

void main() {
  setUpAll(tz_data.initializeTimeZones);
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test('notification payloads and IDs are parsed deterministically', () {
    expect(habitIdFromPayload('habit:abc-123'), 'abc-123');
    expect(habitIdFromPayload('  habit:abc-123  '), 'abc-123');
    expect(habitIdFromPayload('habit:   '), isNull);
    expect(habitIdFromPayload('note:12'), isNull);
    expect(habitIdFromPayload(null), isNull);

    final id = habitNotificationId('abc-123', 0);
    expect(id, habitNotificationId('abc-123', 0));
    expect(id, greaterThanOrEqualTo(1000000000));
    expect(id, lessThanOrEqualTo(2147483647));
    expect(habitNotificationId('abc-123', 1), isNot(id));
    expect(
      habitNotificationId('abc-123', 1),
      isNot(habitNotificationId('abc-123', 2)),
    );
    expect(habitNotificationId('other-habit', 0), isNot(id));
  });

  test('habit notification body hides the habit name unless opted in', () {
    expect(
      habitNotificationBody(title: 'Beber água', showContent: false),
      'Hora de registrar seus hábitos no ForeverNote.',
    );
    expect(
      habitNotificationBody(title: 'Beber água', showContent: true),
      'Hábito: Beber água',
    );
    expect(
      habitNotificationBody(title: '   ', showContent: true),
      'Hora de registrar seus hábitos no ForeverNote.',
    );
  });

  test('next reminder time finds the next local occurrence', () {
    final location = tz.getLocation('America/Sao_Paulo');
    final now = tz.TZDateTime(location, 2026, 12, 27, 10, 30); // Sunday

    final laterToday = nextHabitReminderTime(now: now, hour: 12, minute: 0);
    expect(laterToday, tz.TZDateTime(location, 2026, 12, 27, 12, 0));

    final tomorrow = nextHabitReminderTime(now: now, hour: 9, minute: 0);
    expect(tomorrow, tz.TZDateTime(location, 2026, 12, 28, 9, 0));

    final monday = nextHabitReminderTime(
      now: now,
      hour: 9,
      minute: 0,
      weekday: 1,
    );
    expect(monday, tz.TZDateTime(location, 2026, 12, 28, 9, 0));
    expect(monday.weekday, DateTime.monday);

    final nextSunday = nextHabitReminderTime(
      now: now,
      hour: 9,
      minute: 0,
      weekday: 7,
    );
    expect(nextSunday, tz.TZDateTime(location, 2027, 1, 3, 9, 0));
    expect(nextSunday.weekday, DateTime.sunday);
  });

  test('rescheduling note reminders cancels only note reminders when '
      'supported', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(title: 'Nota');
    await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 1)),
    );
    final scheduler = _NoteOnlyScheduler();
    final service = ReminderService(database: database, scheduler: scheduler);
    await service.rescheduleAll();
    expect(scheduler.cancelAllNoteRemindersCalls, 1);
    expect(scheduler.cancelAllCalls, 0);
    expect(scheduler.scheduled, hasLength(1));

    final legacy = _LegacyScheduler();
    await ReminderService(
      database: database,
      scheduler: legacy,
    ).rescheduleAll();
    expect(legacy.cancelAllCalls, 1);
  });
}
