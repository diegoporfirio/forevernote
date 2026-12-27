/// Pure habit schedule and consistency rules shared by the UI, reminders and
/// tests. Habit days are local calendar days. Fixed-day habits count only
/// scheduled weekdays; weekly-quota habits count check-ins per Monday–Sunday
/// week.
library;

/// Bitmask with every ISO weekday (Monday=1 .. Sunday=7) enabled.
const int allWeekdaysMask = 0x7F;

/// Normalizes a weekly quota (times per week). Null or non-positive values
/// keep the fixed-weekday schedule; values above 7 are capped at 7.
int? normalizeHabitWeeklyTarget(int? value) {
  if (value == null || value < 1) {
    return null;
  }
  return value > 7 ? 7 : value;
}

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

/// Monday of the local calendar week containing [day].
DateTime habitWeekStart(DateTime day) {
  final local = habitDayOf(day);
  return addHabitDays(local, -(local.weekday - 1));
}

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

int _weeklyDoneInWeek({
  required DateTime weekStart,
  required DateTime startDay,
  required DateTime todayDay,
  required Set<String> doneDays,
}) {
  var count = 0;
  for (var offset = 0; offset < 7; offset++) {
    final day = addHabitDays(weekStart, offset);
    if (day.isBefore(startDay) || day.isAfter(todayDay)) {
      continue;
    }
    if (doneDays.contains(habitDayKey(day))) {
      count++;
    }
  }
  return count;
}

HabitDayStatus habitDayStatusFor({
  required DateTime createdAt,
  required int weekdaysMask,
  required Set<String> doneDays,
  required DateTime day,
  required DateTime today,
  int? weeklyTarget,
}) {
  final startDay = habitDayOf(createdAt.toLocal());
  final target = habitDayOf(day);
  final todayDay = habitDayOf(today);
  if (target.isBefore(startDay)) {
    return HabitDayStatus.notStarted;
  }
  final quota = normalizeHabitWeeklyTarget(weeklyTarget);
  if (quota != null) {
    if (doneDays.contains(habitDayKey(target))) {
      return HabitDayStatus.done;
    }
    if (target == todayDay) {
      final weekDone = _weeklyDoneInWeek(
        weekStart: habitWeekStart(todayDay),
        startDay: startDay,
        todayDay: todayDay,
        doneDays: doneDays,
      );
      return weekDone >= quota ? HabitDayStatus.rest : HabitDayStatus.pending;
    }
    return HabitDayStatus.rest;
  }
  final mask = weekdaysMask == 0 ? allWeekdaysMask : weekdaysMask;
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
    this.weeklyTarget,
    this.currentWeekDone = 0,
    this.weeklyRemaining = 0,
    this.weeklyDaysLeft = 0,
  });

  final bool todayScheduled;
  final bool todayDone;

  /// Consecutive completed scheduled days (fixed-day habits) or consecutive
  /// met weeks (weekly-quota habits) ending at today (when already checked) or
  /// at the previous period, so an unchecked current period never breaks the
  /// streak before it ends.
  final int currentStreak;
  final int bestStreak;

  /// Completion rate over the last 30 days (0..1), or null when the habit has
  /// no eligible day/week window yet. Fixed-day habits weigh scheduled days;
  /// weekly-quota habits weigh completed weeks.
  final double? consistency30;
  final int windowDone;
  final int windowEligible;

  /// The most recent scheduled day before today was missed (fixed-day
  /// habits), or the previous week was not met (weekly-quota habits).
  final bool missedPreviousScheduled;

  /// The previous scheduled day was missed and today is scheduled and still
  /// unchecked (never miss twice), or the weekly quota now requires every
  /// remaining day of the week to be met.
  final bool needsNeverMissTwiceNudge;
  final List<HabitDayMark> last7Days;
  final int last7Done;
  final int last7Scheduled;

  /// Weekly quota (times per week), or null for fixed-weekday habits.
  final int? weeklyTarget;

  /// Check-ins in the current Monday–Sunday week.
  final int currentWeekDone;

  /// Check-ins still needed to meet the current week's quota (0 when met).
  final int weeklyRemaining;

  /// Days left in the current week, including today (1..7).
  final int weeklyDaysLeft;

  bool get isWeekly => weeklyTarget != null;

  bool get weeklyMet =>
      weeklyTarget != null && currentWeekDone >= weeklyTarget!;
}

HabitMetrics _computeWeeklyHabitMetrics({
  required DateTime startDay,
  required Set<String> doneDays,
  required DateTime todayDay,
  required int target,
}) {
  bool doneOn(DateTime day) => doneDays.contains(habitDayKey(day));

  final todayInRange = !todayDay.isBefore(startDay);
  final currentWeekStart = habitWeekStart(todayDay);
  final firstWeekStart = habitWeekStart(startDay);

  int weekDone(DateTime weekStart) => _weeklyDoneInWeek(
    weekStart: weekStart,
    startDay: startDay,
    todayDay: todayDay,
    doneDays: doneDays,
  );

  bool weekMet(DateTime weekStart) => weekDone(weekStart) >= target;

  final currentWeekDone = weekDone(currentWeekStart);
  final currentWeekMet = currentWeekDone >= target;
  final todayDone = todayInRange && doneOn(todayDay);
  // Once the week's quota is met, the remaining days are rest days: the habit
  // leaves today's list unless it was checked in today.
  final todayScheduled = todayInRange && (todayDone || !currentWeekMet);

  var currentStreak = 0;
  if (todayInRange) {
    var cursor = currentWeekMet
        ? currentWeekStart
        : addHabitDays(currentWeekStart, -7);
    while (!cursor.isBefore(firstWeekStart)) {
      if (!weekMet(cursor)) {
        break;
      }
      currentStreak++;
      cursor = addHabitDays(cursor, -7);
    }
  }

  var bestStreak = 0;
  var running = 0;
  if (todayInRange) {
    var cursor = firstWeekStart;
    while (!cursor.isAfter(currentWeekStart)) {
      if (weekMet(cursor)) {
        running++;
        if (running > bestStreak) {
          bestStreak = running;
        }
      } else if (cursor != currentWeekStart) {
        running = 0;
      }
      cursor = addHabitDays(cursor, 7);
    }
  }

  // The 30-day window weighs completed weeks. The in-progress week only counts
  // once met, and a partial creation week only counts when met, so a habit
  // created mid-week is not penalized for an impossible first week.
  final windowStart = addHabitDays(todayDay, -29);
  var windowDone = 0;
  var windowEligible = 0;
  if (todayInRange) {
    var week = firstWeekStart;
    while (!week.isAfter(currentWeekStart)) {
      final weekEnd = addHabitDays(week, 6);
      if (!weekEnd.isBefore(windowStart)) {
        final met = weekMet(week);
        final isCurrent = week == currentWeekStart;
        final isPartialCreation =
            week == firstWeekStart && startDay.isAfter(week);
        final eligible = met || (!isCurrent && !isPartialCreation);
        if (eligible) {
          windowEligible++;
          if (met) {
            windowDone++;
          }
        }
      }
      week = addHabitDays(week, 7);
    }
  }
  final consistency30 = windowEligible > 0 ? windowDone / windowEligible : null;

  final previousWeekStart = addHabitDays(currentWeekStart, -7);
  final missedPrevious =
      todayInRange &&
      !previousWeekStart.isBefore(firstWeekStart) &&
      !weekMet(previousWeekStart);

  final weeklyDaysLeft = todayInRange ? 8 - todayDay.weekday : 0;
  final weeklyRemaining = currentWeekMet || !todayInRange
      ? 0
      : target - currentWeekDone;
  final needsNudge =
      todayInRange &&
      !currentWeekMet &&
      weeklyRemaining > 0 &&
      weeklyRemaining >= weeklyDaysLeft;

  final last7Days = <HabitDayMark>[];
  var last7Done = 0;
  var last7Active = 0;
  for (var offset = 6; offset >= 0; offset--) {
    final day = addHabitDays(todayDay, -offset);
    final HabitDayStatus status;
    if (day.isBefore(startDay)) {
      status = HabitDayStatus.notStarted;
    } else if (doneOn(day)) {
      status = HabitDayStatus.done;
    } else if (day == todayDay) {
      status = currentWeekMet ? HabitDayStatus.rest : HabitDayStatus.pending;
    } else {
      status = HabitDayStatus.rest;
    }
    last7Days.add(HabitDayMark(day: day, status: status));
    if (status != HabitDayStatus.notStarted) {
      last7Active++;
    }
    if (status == HabitDayStatus.done) {
      last7Done++;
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
    needsNeverMissTwiceNudge: needsNudge,
    last7Days: last7Days,
    last7Done: last7Done,
    last7Scheduled: last7Active,
    weeklyTarget: target,
    currentWeekDone: currentWeekDone,
    weeklyRemaining: weeklyRemaining,
    weeklyDaysLeft: weeklyDaysLeft,
  );
}

/// Computes streaks and consistency for one habit.
HabitMetrics computeHabitMetrics({
  required DateTime createdAt,
  required int weekdaysMask,
  required Set<String> doneDays,
  required DateTime today,
  int? weeklyTarget,
}) {
  final quota = normalizeHabitWeeklyTarget(weeklyTarget);
  final habitStartDay = habitDayOf(createdAt.toLocal());
  final habitToday = habitDayOf(today);
  if (quota != null) {
    return _computeWeeklyHabitMetrics(
      startDay: habitStartDay,
      doneDays: doneDays,
      todayDay: habitToday,
      target: quota,
    );
  }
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
