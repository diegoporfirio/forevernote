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
  if (recurrence != 'daily' &&
      recurrence != 'weekly' &&
      recurrence != 'monthly') {
    return null;
  }

  DateTime addCalendarDays(DateTime current, int days) {
    return DateTime(
      current.year,
      current.month,
      current.day + days,
      current.hour,
      current.minute,
      current.second,
      current.millisecond,
      current.microsecond,
    );
  }

  DateTime nextMonth(DateTime current) {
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
  }

  DateTime? step(DateTime current) {
    switch (recurrence) {
      case 'daily':
        return addCalendarDays(current, 1);
      case 'weekly':
        return addCalendarDays(current, 7);
      case 'monthly':
        return nextMonth(current);
    }
    return null;
  }

  var next = step(from);
  if (next == null) {
    return null;
  }
  final limit = now;
  if (limit == null || next.isAfter(limit)) {
    return next;
  }

  // Skip long stretches arithmetically instead of stepping one occurrence at
  // a time (so a reminder older than ~3 years still finds its next future
  // date), then verify with at most one extra step.
  if (recurrence == 'daily' || recurrence == 'weekly') {
    final unit = recurrence == 'daily' ? 1 : 7;
    final approxDays = limit.difference(from).inDays;
    if (approxDays > 2 * unit) {
      var steps = approxDays ~/ unit - 1;
      if (steps < 1) {
        steps = 1;
      }
      DateTime candidate = from;
      var used = 0;
      while (used < steps) {
        final jump = (steps - used) > 1000000 ? 1000000 : (steps - used);
        candidate = addCalendarDays(candidate, jump * unit);
        used += jump;
      }
      next = candidate;
      while (!next!.isAfter(limit)) {
        final following = step(next);
        if (following == null) {
          return null;
        }
        next = following;
      }
      return next;
    }
  }
  // Monthly sequences can shift earlier each month (Jan 31 -> Feb 28 ->
  // Mar 28), so step month by month with a generous bounded guard.
  var guard = 0;
  while (!next!.isAfter(limit) && guard < 10000) {
    final following = step(next);
    if (following == null) {
      return null;
    }
    next = following;
    guard++;
  }
  if (!next.isAfter(limit)) {
    return null;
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
