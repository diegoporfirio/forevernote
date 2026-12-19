import 'package:flutter/foundation.dart';

import '../../data/app_database.dart';
import 'reminder_scheduler.dart';

class ReminderService {
  ReminderService({
    required this.database,
    required this.scheduler,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  final AppDatabase database;
  final ReminderScheduler scheduler;
  final DateTime Function() now;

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
      try {
        await scheduler.schedule(reminder, note.title);
      } on Object catch (error) {
        if (kDebugMode) {
          debugPrint('Reminder ${reminder.id} could not be scheduled: $error');
        }
      }
    }
  }

  Future<Duration?> nextPendingDelay(DateTime now) async {
    final pending = await database.pendingReminders();
    return nextReminderDelay(pending, now);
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
    try {
      await scheduler.schedule(reminder, noteTitle);
    } catch (_) {
      await database.deleteReminder(reminder.id);
      rethrow;
    }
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
    try {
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
    } catch (_) {
      await scheduler.schedule(reminder, noteTitle).catchError((_) {});
      rethrow;
    }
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
    return database.dueReminders(now());
  }
}
