import '../../data/app_database.dart';
import 'reminder_scheduler.dart';

class ReminderService {
  ReminderService({required this.database, required this.scheduler});

  final AppDatabase database;
  final ReminderScheduler scheduler;

  bool get supportsBackgroundScheduling =>
      scheduler.supportsBackgroundScheduling;

  Future<void> initialize() async {
    await scheduler.initialize();
    await rescheduleAll();
  }

  Future<void> rescheduleAll() async {
    await scheduler.cancelAll();
    final pending = await database.pendingReminders();
    for (final reminder in pending) {
      final note = await database.getNote(reminder.noteId);
      if (note == null) {
        await database.deleteReminder(reminder.id);
        continue;
      }
      await scheduler.schedule(reminder, note.title);
    }
  }

  Future<Reminder> create({
    required int noteId,
    required DateTime remindAt,
    required String noteTitle,
    String message = '',
  }) async {
    await scheduler.requestPermissions();
    final reminder = await database.createReminder(
      noteId: noteId,
      remindAt: remindAt,
      message: message,
    );
    await scheduler.schedule(reminder, noteTitle);
    return reminder;
  }

  Future<void> update({
    required Reminder reminder,
    required DateTime remindAt,
    required String message,
    required String noteTitle,
  }) async {
    await scheduler.cancel(reminder.id);
    await database.updateReminder(
      id: reminder.id,
      remindAt: remindAt,
      message: message,
    );
    await scheduler.schedule(
      Reminder(
        id: reminder.id,
        noteId: reminder.noteId,
        remindAt: remindAt,
        message: message,
        done: false,
        createdAt: reminder.createdAt,
      ),
      noteTitle,
    );
  }

  Future<void> complete(Reminder reminder) async {
    await scheduler.cancel(reminder.id);
    await database.setReminderDone(reminder.id, true);
  }

  Future<void> delete(Reminder reminder) async {
    await scheduler.cancel(reminder.id);
    await database.deleteReminder(reminder.id);
  }

  Future<List<Reminder>> dueNow() {
    return database.dueReminders(DateTime.now());
  }
}
