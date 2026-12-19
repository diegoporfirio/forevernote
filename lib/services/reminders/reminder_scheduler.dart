import '../../data/app_database.dart';

/// Schedules local notifications for reminders.
abstract class ReminderScheduler {
  bool get supportsBackgroundScheduling => true;

  Future<void> initialize();

  Future<void> requestPermissions();

  Future<void> schedule(Reminder reminder, String noteTitle);

  Future<void> cancel(int reminderId);

  Future<void> cancelAll();
}

class NoopReminderScheduler implements ReminderScheduler {
  const NoopReminderScheduler();

  @override
  bool get supportsBackgroundScheduling => false;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> requestPermissions() async {}

  @override
  Future<void> schedule(Reminder reminder, String noteTitle) async {}

  @override
  Future<void> cancel(int reminderId) async {}

  @override
  Future<void> cancelAll() async {}
}
