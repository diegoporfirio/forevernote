import '../../core/non_fatal_errors.dart';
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

  /// Privacy opt-in for showing note title/reminder text in notifications.
  /// Defaults to false (generic notification body) and fails closed.
  Future<bool> _showReminderContent() async {
    try {
      return await database.getSetting('reminderShowContent') == 'true';
    } catch (_) {
      return false;
    }
  }

  Future<void> initialize() async {
    await scheduler.initialize();
    await rescheduleAll();
  }

  Future<void> rescheduleAll() async {
    final current = scheduler;
    if (current is NoteReminderCanceler) {
      await (current as NoteReminderCanceler).cancelAllNoteReminders();
    } else {
      await current.cancelAll();
    }
    final showContent = await _showReminderContent();
    final pending = await database.pendingReminders();
    final currentTime = now();
    for (final reminder in pending) {
      final note = await database.getNote(reminder.noteId);
      if (note == null) {
        await database.deleteReminder(reminder.id);
        continue;
      }
      // Trashed notes must not keep firing notifications, and overdue
      // reminders are surfaced in-app by ReminderScope without re-firing OS
      // alerts on every unlock.
      if (note.isTrashed || !reminder.remindAt.isAfter(currentTime)) {
        continue;
      }
      try {
        await scheduler.schedule(
          reminder,
          note.title,
          showContent: showContent,
        );
      } on Object catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'reminder-schedule',
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<void> cancelForNote(int noteId) async {
    final rows = await database.watchReminders(noteId).first;
    for (final reminder in rows) {
      await scheduler.cancel(reminder.id);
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
    String recurrence = 'none',
  }) async {
    await scheduler.requestPermissions();
    final reminder = await database.createReminder(
      noteId: noteId,
      remindAt: remindAt,
      message: message,
      recurrence: recurrence,
    );
    try {
      await scheduler.schedule(
        reminder,
        noteTitle,
        showContent: await _showReminderContent(),
      );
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
    String? recurrence,
  }) async {
    final showContent = await _showReminderContent();
    final next = Reminder(
      id: reminder.id,
      noteId: reminder.noteId,
      remindAt: remindAt,
      message: message,
      done: false,
      recurrence: recurrence ?? reminder.recurrence,
      createdAt: reminder.createdAt,
      updatedAt: DateTime.now(),
    );
    var dbUpdated = false;
    try {
      await database.updateReminder(
        id: reminder.id,
        remindAt: remindAt,
        message: message,
        recurrence: recurrence,
      );
      dbUpdated = true;
      await scheduler.cancel(reminder.id);
      await scheduler.schedule(next, noteTitle, showContent: showContent);
    } catch (_) {
      if (dbUpdated) {
        // Keep database and notification in sync: restore the previous row
        // if the new notification could not be scheduled.
        try {
          await database.updateReminder(
            id: reminder.id,
            remindAt: reminder.remindAt,
            message: reminder.message,
            recurrence: reminder.recurrence,
          );
        } catch (_) {
          // Preserve the original scheduling error.
        }
      }
      try {
        await scheduler.cancel(reminder.id);
        await scheduler.schedule(reminder, noteTitle, showContent: showContent);
      } catch (_) {
        // Best effort restoration of the previous notification.
      }
      rethrow;
    }
  }

  Future<void> complete(Reminder reminder) async {
    final next = reminder.done
        ? null
        : nextReminderOccurrence(
            reminder.remindAt,
            reminder.recurrence,
            now: now(),
          );
    if (next != null) {
      final note = await database.getNote(reminder.noteId);
      if (note != null) {
        await update(
          reminder: reminder,
          remindAt: next,
          message: reminder.message,
          noteTitle: note.title,
          recurrence: reminder.recurrence,
        );
        return;
      }
    }
    await scheduler.cancel(reminder.id);
    await database.setReminderDone(reminder.id, true);
  }

  Future<void> snooze(
    Reminder reminder, {
    required Duration duration,
    required String noteTitle,
  }) {
    return update(
      reminder: reminder,
      remindAt: now().add(duration),
      message: reminder.message,
      noteTitle: noteTitle,
    );
  }

  Future<void> delete(Reminder reminder) async {
    await scheduler.cancel(reminder.id);
    await database.deleteReminder(reminder.id);
  }

  Future<List<Reminder>> dueNow() {
    return database.dueReminders(now());
  }
}
