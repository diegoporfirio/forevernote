import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';

class ReminderSchedulingException implements Exception {
  const ReminderSchedulingException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Extracts a note id from the notification payload `note:<id>`.
int? reminderNoteIdFromPayload(String? payload) {
  if (payload == null) {
    return null;
  }
  final trimmed = payload.trim();
  if (!trimmed.startsWith('note:')) {
    return null;
  }
  final id = int.tryParse(trimmed.substring('note:'.length));
  return id != null && id > 0 ? id : null;
}

/// Calculates the next occurrence of a recurring reminder.
DateTime? nextReminderOccurrence(
  DateTime from,
  String recurrence, {
  DateTime? now,
}) {
  if (recurrence == 'none' || recurrence.isEmpty) {
    return null;
  }
  DateTime step(DateTime current) {
    switch (recurrence) {
      case 'daily':
        return current.add(const Duration(days: 1));
      case 'weekly':
        return current.add(const Duration(days: 7));
      case 'monthly':
        final targetMonth = current.month + 1;
        final targetYear = current.year + (targetMonth - 1) ~/ 12;
        final month = (targetMonth - 1) % 12 + 1;
        final lastDay = DateTime(targetYear, month + 1, 0).day;
        return DateTime(
          targetYear,
          month,
          current.day > lastDay ? lastDay : current.day,
          current.hour,
          current.minute,
          current.second,
          current.millisecond,
          current.microsecond,
        );
      default:
        return current;
    }
  }

  var next = step(from);
  final limit = now;
  if (limit == null) {
    return next;
  }
  var guard = 0;
  while (!next.isAfter(limit) && guard < 1000) {
    next = step(next);
    guard++;
  }
  return next;
}

/// Time until the next future reminder, or null when there is none.
Duration? nextReminderDelay(Iterable<Reminder> reminders, DateTime now) {
  Duration? shortest;
  for (final reminder in reminders) {
    if (reminder.done || !reminder.remindAt.isAfter(now)) {
      continue;
    }
    final delay = reminder.remindAt.difference(now);
    if (shortest == null || delay < shortest) {
      shortest = delay;
    }
  }
  return shortest;
}

ReminderSchedulingException reminderScheduleError(Object error) {
  return ReminderSchedulingException(
    AppStrings.tr(
      'Não foi possível agendar a notificação: {error}',
      args: {'error': error},
    ),
  );
}

/// Schedules local notifications for reminders.
abstract class ReminderScheduler {
  bool get supportsBackgroundScheduling => true;

  /// Note ids from tapped reminder notifications.
  Stream<int> get noteTapNoteIds => const Stream<int>.empty();

  Future<void> initialize();

  Future<void> requestPermissions();

  /// [showContent] controls whether the note title/reminder text may appear
  /// in the notification. Defaults to false so lock-screen notifications
  /// never leak note content unless the user opted in.
  Future<void> schedule(
    Reminder reminder,
    String noteTitle, {
    bool showContent = false,
  });

  Future<void> cancel(int reminderId);

  Future<void> cancelAll();
}

class NoopReminderScheduler implements ReminderScheduler {
  const NoopReminderScheduler();

  @override
  bool get supportsBackgroundScheduling => false;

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
  Future<void> cancelAll() async {}
}
