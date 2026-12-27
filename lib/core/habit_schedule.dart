/// Pure habit schedule and consistency rules shared by the UI, reminders and
/// tests. Habit days are local calendar days; only scheduled weekdays count.
library;

/// Bitmask with every ISO weekday (Monday=1 .. Sunday=7) enabled.
const int allWeekdaysMask = 0x7F;

int habitWeekdayBit(int weekday) => 1 << (weekday - 1);

bool habitWeekdayEnabled(int mask, int weekday) =>
    (mask & habitWeekdayBit(weekday)) != 0;

int habitWeekdaysMask(Iterable<int> weekdays) {
  var mask = 0;
  for (final weekday in weekdays) {
    if (weekday >= 1 && weekday <= 7) {
      mask |= habitWeekdayBit(weekday);
    }
  }
  return mask == 0 ? allWeekdaysMask : mask;
}

List<int> habitWeekdaysFromMask(int mask) {
  final effective = mask == 0 ? allWeekdaysMask : mask;
  return [
    for (var weekday = 1; weekday <= 7; weekday++)
      if (habitWeekdayEnabled(effective, weekday)) weekday,
  ];
}

bool isHabitScheduledOn(int weekdaysMask, DateTime day) {
  final mask = weekdaysMask == 0 ? allWeekdaysMask : weekdaysMask;
  return habitWeekdayEnabled(mask, day.weekday);
}

DateTime habitDayOf(DateTime date) => DateTime(date.year, date.month, date.day);

String habitDayKey(DateTime day) {
  final local = day.toLocal();
  final year = local.year.toString().padLeft(4, '0');
  final month = local.month.toString().padLeft(2, '0');
  final dayOfMonth = local.day.toString().padLeft(2, '0');
  return '$year-$month-$dayOfMonth';
}

DateTime? parseHabitDayKey(String key) {
  final parts = key.split('-');
  if (parts.length != 3) {
    return null;
  }
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) {
    return null;
  }
  return DateTime(year, month, day);
}

DateTime addHabitDays(DateTime day, int days) =>
    DateTime(day.year, day.month, day.day + days);

enum HabitDayStatus { done, missed, pending, rest, notStarted }

HabitDayStatus habitDayStatusFor({
  required DateTime createdAt,
  required int weekdaysMask,
  required Set<String> doneDays,
  required DateTime day,
  required DateTime today,
}) {
  final mask = weekdaysMask == 0 ? allWeekdaysMask : weekdaysMask;
  final startDay = habitDayOf(createdAt.toLocal());
  final target = habitDayOf(day);
  final todayDay = habitDayOf(today);
  if (target.isBefore(startDay)) {
    return HabitDayStatus.notStarted;
  }
  if (!isHabitScheduledOn(mask, target)) {
    return HabitDayStatus.rest;
  }
  if (doneDays.contains(habitDayKey(target))) {
    return HabitDayStatus.done;
  }
  return target == todayDay ? HabitDayStatus.pending : HabitDayStatus.missed;
}

class HabitDayMark {
  const HabitDayMark({required this.day, required this.status});

  final DateTime day;
  final HabitDayStatus status;

  String get key => habitDayKey(day);
}

class HabitMetrics {
  const HabitMetrics({
    required this.todayScheduled,
    required this.todayDone,
    required this.currentStreak,
    required this.bestStreak,
    required this.consistency30,
    required this.windowDone,
    required this.windowEligible,
    required this.missedPreviousScheduled,
    required this.needsNeverMissTwiceNudge,
    required this.last7Days,
    required this.last7Done,
    required this.last7Scheduled,
  });

  final bool todayScheduled;
  final bool todayDone;

  /// Consecutive completed scheduled days ending at today (when already
  /// checked) or at the previous scheduled day, so an unchecked current day
  /// never breaks the streak before it ends.
  final int currentStreak;
  final int bestStreak;

  /// Completion rate over the last 30 eligible days (0..1), or null when the
  /// habit has no eligible day window yet.
  final double? consistency30;
  final int windowDone;
  final int windowEligible;

  /// The most recent scheduled day before today was missed.
  final bool missedPreviousScheduled;

  /// The previous scheduled day was missed and today is scheduled and still
  /// unchecked: never miss twice.
  final bool needsNeverMissTwiceNudge;
  final List<HabitDayMark> last7Days;
  final int last7Done;
  final int last7Scheduled;
}

/// Computes streaks and consistency for one habit.
HabitMetrics computeHabitMetrics({
  required DateTime createdAt,
  required int weekdaysMask,
  required Set<String> doneDays,
  required DateTime today,
}) {
  final mask = weekdaysMask == 0 ? allWeekdaysMask : weekdaysMask;
  final todayDay = habitDayOf(today);
  final startDay = habitDayOf(createdAt.toLocal());

  bool scheduled(DateTime day) => isHabitScheduledOn(mask, day);
  bool doneOn(DateTime day) => doneDays.contains(habitDayKey(day));

  final todayScheduled = scheduled(todayDay) && !todayDay.isBefore(startDay);
  final todayDone = todayScheduled && doneOn(todayDay);

  DateTime? previousScheduledBefore(DateTime day) {
    var cursor = addHabitDays(day, -1);
    while (!cursor.isBefore(startDay)) {
      if (scheduled(cursor)) {
        return cursor;
      }
      cursor = addHabitDays(cursor, -1);
    }
    return null;
  }

  final previousScheduled = previousScheduledBefore(todayDay);
  final missedPrevious =
      previousScheduled != null && !doneOn(previousScheduled);

  DateTime? streakAnchor;
  if (todayScheduled && todayDone) {
    streakAnchor = todayDay;
  } else if (previousScheduled != null) {
    streakAnchor = previousScheduled;
  }

  var currentStreak = 0;
  if (streakAnchor != null) {
    var cursor = streakAnchor;
    while (!cursor.isBefore(startDay)) {
      if (!scheduled(cursor)) {
        cursor = addHabitDays(cursor, -1);
        continue;
      }
      if (!doneOn(cursor)) {
        break;
      }
      currentStreak++;
      cursor = addHabitDays(cursor, -1);
    }
  }

  var bestStreak = 0;
  var running = 0;
  if (!startDay.isAfter(todayDay)) {
    var cursor = startDay;
    while (!cursor.isAfter(todayDay)) {
      if (!scheduled(cursor)) {
        cursor = addHabitDays(cursor, 1);
        continue;
      }
      if (doneOn(cursor)) {
        running++;
        if (running > bestStreak) {
          bestStreak = running;
        }
      } else if (cursor != todayDay) {
        running = 0;
      }
      cursor = addHabitDays(cursor, 1);
    }
  }

  final consistencyEnd = todayScheduled && todayDone
      ? todayDay
      : addHabitDays(todayDay, -1);
  double? consistency30;
  var windowDone = 0;
  var windowEligible = 0;
  if (!consistencyEnd.isBefore(startDay)) {
    var windowStart = addHabitDays(consistencyEnd, -29);
    if (windowStart.isBefore(startDay)) {
      windowStart = startDay;
    }
    var cursor = windowStart;
    while (!cursor.isAfter(consistencyEnd)) {
      if (scheduled(cursor)) {
        windowEligible++;
        if (doneOn(cursor)) {
          windowDone++;
        }
      }
      cursor = addHabitDays(cursor, 1);
    }
    if (windowEligible > 0) {
      consistency30 = windowDone / windowEligible;
    }
  }

  final last7Days = <HabitDayMark>[];
  var last7Done = 0;
  var last7Scheduled = 0;
  for (var offset = 6; offset >= 0; offset--) {
    final day = addHabitDays(todayDay, -offset);
    final HabitDayStatus status;
    if (day.isBefore(startDay)) {
      status = HabitDayStatus.notStarted;
    } else if (!scheduled(day)) {
      status = HabitDayStatus.rest;
    } else if (doneOn(day)) {
      status = HabitDayStatus.done;
    } else if (day == todayDay) {
      status = HabitDayStatus.pending;
    } else {
      status = HabitDayStatus.missed;
    }
    last7Days.add(HabitDayMark(day: day, status: status));
    if (status == HabitDayStatus.done) {
      last7Done++;
      last7Scheduled++;
    } else if (status == HabitDayStatus.missed ||
        status == HabitDayStatus.pending) {
      last7Scheduled++;
    }
  }

  return HabitMetrics(
    todayScheduled: todayScheduled,
    todayDone: todayDone,
    currentStreak: currentStreak,
    bestStreak: bestStreak,
    consistency30: consistency30,
    windowDone: windowDone,
    windowEligible: windowEligible,
    missedPreviousScheduled: missedPrevious,
    needsNeverMissTwiceNudge: todayScheduled && !todayDone && missedPrevious,
    last7Days: last7Days,
    last7Done: last7Done,
    last7Scheduled: last7Scheduled,
  );
}
