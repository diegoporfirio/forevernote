import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/habit_schedule.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/habits/habit_models.dart';

Set<String> _keys(Iterable<DateTime> days) => days.map(habitDayKey).toSet();

HabitEntry _entry(String habitId, DateTime day, bool done) {
  return HabitEntry(
    habitId: habitId,
    day: habitDayKey(day),
    done: done,
    updatedAt: day,
  );
}

Habit _habit({
  required String id,
  required DateTime createdAt,
  int weekdays = allWeekdaysMask,
  int? weeklyTarget,
  DateTime? archivedAt,
  String title = 'Hábito',
}) {
  return Habit(
    id: id,
    title: title,
    kind: 'build',
    anchor: '',
    minimumAction: '',
    motivation: '',
    ifThenPlan: '',
    reminderMinutes: null,
    weekdays: weekdays,
    weeklyTarget: weeklyTarget,
    sortOrder: 1,
    createdAt: createdAt,
    updatedAt: createdAt,
    archivedAt: archivedAt,
  );
}

void main() {
  test('day keys and weekday masks round-trip', () {
    final day = DateTime(2026, 12, 27);
    final key = habitDayKey(day);
    expect(key, '2026-12-27');
    expect(parseHabitDayKey(key), DateTime(2026, 12, 27));
    expect(parseHabitDayKey('invalid'), isNull);
    expect(habitDayKey(DateTime(2026, 1, 5)), '2026-01-05');

    final mask = habitWeekdaysMask([1, 3, 5]);
    expect(mask, habitWeekdayBit(1) | habitWeekdayBit(3) | habitWeekdayBit(5));
    expect(habitWeekdaysFromMask(mask), [1, 3, 5]);
    expect(isHabitScheduledOn(mask, DateTime(2026, 12, 21)), isTrue); // Mon
    expect(isHabitScheduledOn(mask, DateTime(2026, 12, 22)), isFalse); // Tue
    expect(habitWeekdaysMask(const []), allWeekdaysMask);
    expect(habitWeekdaysFromMask(0), [1, 2, 3, 4, 5, 6, 7]);
  });

  test('daily habit: streak continues while today is pending and misses do '
      'not erase consistency', () {
    final today = DateTime(2026, 12, 27);
    final start = DateTime(2026, 12, 17);
    final done = <DateTime>[
      for (var day = 17; day <= 23; day++) DateTime(2026, 12, day),
      DateTime(2026, 12, 25),
      DateTime(2026, 12, 26),
    ];
    final metrics = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys(done),
      today: today,
    );

    expect(metrics.todayScheduled, isTrue);
    expect(metrics.todayDone, isFalse);
    expect(metrics.currentStreak, 2);
    expect(metrics.bestStreak, 7);
    expect(metrics.missedPreviousScheduled, isFalse);
    expect(metrics.needsNeverMissTwiceNudge, isFalse);
    expect(metrics.windowEligible, 10);
    expect(metrics.windowDone, 9);
    expect(metrics.consistency30, closeTo(0.9, 1e-9));
    expect(metrics.last7Days, hasLength(7));
    expect(metrics.last7Days.map((mark) => mark.status).toList(), [
      HabitDayStatus.done,
      HabitDayStatus.done,
      HabitDayStatus.done,
      HabitDayStatus.missed,
      HabitDayStatus.done,
      HabitDayStatus.done,
      HabitDayStatus.pending,
    ]);
    expect(metrics.last7Done, 5);
    expect(metrics.last7Scheduled, 7);

    final doneToday = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: {..._keys(done), habitDayKey(today)},
      today: today,
    );
    expect(doneToday.todayDone, isTrue);
    expect(doneToday.currentStreak, 3);
    expect(doneToday.bestStreak, 7);
    expect(doneToday.windowEligible, 11);
    expect(doneToday.windowDone, 10);
    expect(doneToday.consistency30, closeTo(10 / 11, 1e-9));
  });

  test('missed previous day triggers the never-miss-twice nudge', () {
    final today = DateTime(2026, 12, 27);
    final start = DateTime(2026, 12, 20);
    final done = <DateTime>[
      for (var day = 20; day <= 25; day++) DateTime(2026, 12, day),
    ];
    final metrics = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys(done),
      today: today,
    );
    expect(metrics.todayScheduled, isTrue);
    expect(metrics.todayDone, isFalse);
    expect(metrics.currentStreak, 0);
    expect(metrics.bestStreak, 6);
    expect(metrics.missedPreviousScheduled, isTrue);
    expect(metrics.needsNeverMissTwiceNudge, isTrue);
    expect(metrics.windowEligible, 7);
    expect(metrics.windowDone, 6);
    expect(metrics.consistency30, closeTo(6 / 7, 1e-9));

    // Marking today recovers with a streak of 1 and turns the nudge off.
    final recovered = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: {..._keys(done), habitDayKey(today)},
      today: today,
    );
    expect(recovered.currentStreak, 1);
    expect(recovered.needsNeverMissTwiceNudge, isFalse);
    expect(recovered.windowEligible, 8);
    expect(recovered.windowDone, 7);
  });

  test('habit created today has no consistency until there is history', () {
    final today = DateTime(2026, 12, 27);
    final pending = computeHabitMetrics(
      createdAt: today,
      weekdaysMask: allWeekdaysMask,
      doneDays: const {},
      today: today,
    );
    expect(pending.todayScheduled, isTrue);
    expect(pending.todayDone, isFalse);
    expect(pending.currentStreak, 0);
    expect(pending.bestStreak, 0);
    expect(pending.consistency30, isNull);
    expect(pending.windowEligible, 0);
    expect(pending.last7Days.first.status, HabitDayStatus.notStarted);
    expect(pending.last7Days.last.status, HabitDayStatus.pending);

    final doneToday = computeHabitMetrics(
      createdAt: today,
      weekdaysMask: allWeekdaysMask,
      doneDays: {habitDayKey(today)},
      today: today,
    );
    expect(doneToday.currentStreak, 1);
    expect(doneToday.bestStreak, 1);
    expect(doneToday.windowEligible, 1);
    expect(doneToday.windowDone, 1);
    expect(doneToday.consistency30, 1);
  });

  test('weekday schedule ignores rest days for streak and consistency', () {
    final start = DateTime(2026, 12, 21); // Monday
    final mask = habitWeekdaysMask([1, 3, 5]); // Mon, Wed, Fri
    final friday = DateTime(2026, 12, 25);
    final done = [DateTime(2026, 12, 21), DateTime(2026, 12, 23)];

    final pendingFriday = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: mask,
      doneDays: _keys(done),
      today: friday,
    );
    expect(pendingFriday.todayScheduled, isTrue);
    expect(pendingFriday.currentStreak, 2);
    expect(pendingFriday.bestStreak, 2);
    expect(pendingFriday.windowEligible, 2);
    expect(pendingFriday.windowDone, 2);
    expect(pendingFriday.consistency30, 1);
    expect(pendingFriday.last7Days.map((mark) => mark.status).toList(), [
      HabitDayStatus.notStarted, // Sat 19
      HabitDayStatus.notStarted, // Sun 20
      HabitDayStatus.done, // Mon 21
      HabitDayStatus.rest, // Tue 22
      HabitDayStatus.done, // Wed 23
      HabitDayStatus.rest, // Thu 24
      HabitDayStatus.pending, // Fri 25
    ]);
    expect(pendingFriday.last7Done, 2);
    expect(pendingFriday.last7Scheduled, 3);

    final doneFriday = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: mask,
      doneDays: {..._keys(done), habitDayKey(friday)},
      today: friday,
    );
    expect(doneFriday.currentStreak, 3);
    expect(doneFriday.consistency30, 1);

    final saturday = DateTime(2026, 12, 26);
    final restDay = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: mask,
      doneDays: {..._keys(done), habitDayKey(friday)},
      today: saturday,
    );
    expect(restDay.todayScheduled, isFalse);
    expect(restDay.currentStreak, 3);
    expect(restDay.consistency30, 1);

    // Monday missed, Wednesday pending: rest Tuesday does not hide the miss.
    final wednesday = DateTime(2026, 12, 23);
    final missedMonday = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: mask,
      doneDays: const {},
      today: wednesday,
    );
    expect(missedMonday.missedPreviousScheduled, isTrue);
    expect(missedMonday.needsNeverMissTwiceNudge, isTrue);
    expect(missedMonday.currentStreak, 0);
    expect(missedMonday.consistency30, 0);
  });

  test('dashboard filters active habits, schedules today, and weights '
      'overall consistency', () {
    final today = DateTime(2026, 12, 27); // Sunday
    final start = DateTime(2026, 12, 25);
    final daily = _habit(id: 'daily', createdAt: start, title: 'Diário');
    final weekdaysOnly = _habit(
      id: 'weekdays',
      createdAt: DateTime(2026, 12, 21),
      weekdays: habitWeekdaysMask([1, 2, 3, 4, 5]),
      title: 'Semana',
    );
    final archived = _habit(
      id: 'archived',
      createdAt: start,
      archivedAt: DateTime(2026, 12, 26),
      title: 'Arquivado',
    );
    final entries = [
      _entry('daily', DateTime(2026, 12, 25), true),
      _entry('daily', DateTime(2026, 12, 26), true),
      _entry('daily', DateTime(2026, 12, 27), true),
      _entry('daily', DateTime(2026, 12, 24), false),
      _entry('weekdays', DateTime(2026, 12, 21), true),
      _entry('weekdays', DateTime(2026, 12, 22), true),
      _entry('weekdays', DateTime(2026, 12, 23), false),
      _entry('archived', DateTime(2026, 12, 26), true),
    ];
    final dashboard = buildHabitDashboard(
      habits: [daily, weekdaysOnly, archived],
      entries: entries,
      today: today,
    );
    expect(dashboard.active.map((entry) => entry.habit.id), [
      'daily',
      'weekdays',
    ]);
    // Sunday: only the daily habit is scheduled today.
    expect(dashboard.today.map((entry) => entry.habit.id), ['daily']);
    expect(dashboard.scheduledToday, 1);
    expect(dashboard.doneToday, 1);
    expect(dashboard.hasPendingToday, isFalse);
    // Daily: 3/3 (window ends today because today is done).
    // Weekdays: eligible 21,22,23,24,25; done 2 -> 2/5.
    expect(dashboard.overallConsistency30, closeTo(5 / 8, 1e-9));

    final empty = buildHabitDashboard(
      habits: const [],
      entries: const [],
      today: today,
    );
    expect(empty.active, isEmpty);
    expect(empty.overallConsistency30, isNull);
    expect(empty.scheduledToday, 0);
  });

  test('weekly quota normalizes and finds Monday week start', () {
    expect(normalizeHabitWeeklyTarget(null), isNull);
    expect(normalizeHabitWeeklyTarget(0), isNull);
    expect(normalizeHabitWeeklyTarget(-2), isNull);
    expect(normalizeHabitWeeklyTarget(1), 1);
    expect(normalizeHabitWeeklyTarget(4), 4);
    expect(normalizeHabitWeeklyTarget(9), 7);

    // 2026-12-27 is a Sunday; its Monday is 2026-12-21.
    expect(habitWeekStart(DateTime(2026, 12, 27)), DateTime(2026, 12, 21));
    expect(habitWeekStart(DateTime(2026, 12, 21)), DateTime(2026, 12, 21));
    expect(habitWeekStart(DateTime(2026, 12, 23)), DateTime(2026, 12, 21));
  });

  test('weekly quota meets the goal with any days of the week', () {
    final start = DateTime(2026, 12, 21); // Monday
    final wednesday = DateTime(2026, 12, 23);
    final midWeek = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 21), DateTime(2026, 12, 23)]),
      today: wednesday,
      weeklyTarget: 3,
    );
    expect(midWeek.isWeekly, isTrue);
    expect(midWeek.todayScheduled, isTrue);
    expect(midWeek.todayDone, isTrue);
    expect(midWeek.currentWeekDone, 2);
    expect(midWeek.weeklyRemaining, 1);
    expect(midWeek.weeklyDaysLeft, 5); // Wed..Sun
    expect(midWeek.needsNeverMissTwiceNudge, isFalse);
    expect(midWeek.currentStreak, 0);
    expect(midWeek.bestStreak, 0);
    expect(midWeek.consistency30, isNull);
    expect(midWeek.last7Days.map((mark) => mark.status).toList(), [
      HabitDayStatus.notStarted, // Thu 17
      HabitDayStatus.notStarted, // Fri 18
      HabitDayStatus.notStarted, // Sat 19
      HabitDayStatus.notStarted, // Sun 20
      HabitDayStatus.done, // Mon 21
      HabitDayStatus.rest, // Tue 22
      HabitDayStatus.done, // Wed 23
    ]);

    final sunday = DateTime(2026, 12, 27);
    final pendingSunday = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 21), DateTime(2026, 12, 23)]),
      today: sunday,
      weeklyTarget: 3,
    );
    expect(pendingSunday.todayScheduled, isTrue);
    expect(pendingSunday.todayDone, isFalse);
    expect(pendingSunday.currentWeekDone, 2);
    expect(pendingSunday.weeklyRemaining, 1);
    expect(pendingSunday.weeklyDaysLeft, 1);
    expect(pendingSunday.needsNeverMissTwiceNudge, isTrue);
    expect(pendingSunday.consistency30, isNull);
    expect(pendingSunday.last7Days.last.status, HabitDayStatus.pending);

    final met = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([
        DateTime(2026, 12, 21),
        DateTime(2026, 12, 23),
        DateTime(2026, 12, 25),
      ]),
      today: sunday,
      weeklyTarget: 3,
    );
    expect(met.weeklyMet, isTrue);
    expect(met.todayScheduled, isFalse); // goal met earlier: Sunday is rest
    expect(met.todayDone, isFalse);
    expect(met.currentStreak, 1);
    expect(met.bestStreak, 1);
    expect(met.consistency30, 1);
    expect(met.weeklyRemaining, 0);
    expect(met.needsNeverMissTwiceNudge, isFalse);
    expect(met.last7Days.last.status, HabitDayStatus.rest);

    // Meeting the goal on the same day keeps that day visible and checked.
    final metToday = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 21), DateTime(2026, 12, 22)]),
      today: DateTime(2026, 12, 22),
      weeklyTarget: 2,
    );
    expect(metToday.todayDone, isTrue);
    expect(metToday.todayScheduled, isTrue);
    expect(metToday.currentStreak, 1);
    expect(metToday.consistency30, 1);

    final metBefore = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 21), DateTime(2026, 12, 22)]),
      today: DateTime(2026, 12, 23),
      weeklyTarget: 2,
    );
    expect(metBefore.todayScheduled, isFalse);
    expect(metBefore.todayDone, isFalse);
    expect(metBefore.currentStreak, 1);
    expect(metBefore.consistency30, 1);
  });

  test('weekly quota streaks span met weeks and skip in-progress ones', () {
    final start = DateTime(2026, 12, 14); // Monday
    final saturday = DateTime(2026, 12, 26);
    // Week Dec 14-20 met (2/2); current week (Dec 21-27) has 1/2 so far.
    final metrics = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([
        DateTime(2026, 12, 14),
        DateTime(2026, 12, 15),
        DateTime(2026, 12, 21),
      ]),
      today: saturday,
      weeklyTarget: 2,
    );
    expect(metrics.todayScheduled, isTrue);
    expect(metrics.todayDone, isFalse);
    expect(metrics.currentWeekDone, 1);
    expect(metrics.weeklyRemaining, 1);
    expect(metrics.weeklyDaysLeft, 2); // Sat..Sun
    expect(metrics.needsNeverMissTwiceNudge, isFalse);
    expect(metrics.currentStreak, 1);
    expect(metrics.bestStreak, 1);
    expect(metrics.missedPreviousScheduled, isFalse);
    expect(metrics.consistency30, 1);
    expect(metrics.windowEligible, 1);
    expect(metrics.windowDone, 1);

    // Previous week missed: streak breaks and the miss is flagged.
    final missed = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 14), DateTime(2026, 12, 21)]),
      today: saturday,
      weeklyTarget: 2,
    );
    expect(missed.currentStreak, 0);
    expect(missed.bestStreak, 0);
    expect(missed.missedPreviousScheduled, isTrue);
    expect(missed.consistency30, 0);
    expect(missed.windowEligible, 1);

    // Meeting both weeks gives a two-week streak.
    final twoWeeks = computeHabitMetrics(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([
        DateTime(2026, 12, 14),
        DateTime(2026, 12, 15),
        DateTime(2026, 12, 21),
        DateTime(2026, 12, 26),
      ]),
      today: saturday,
      weeklyTarget: 2,
    );
    expect(twoWeeks.currentStreak, 2);
    expect(twoWeeks.bestStreak, 2);
    expect(twoWeeks.consistency30, 1);
  });

  test(
    'weekly quota nudge appears only when every remaining day is needed',
    () {
      final start = DateTime(2026, 12, 21); // Monday
      final saturday = DateTime(2026, 12, 26);
      final crunch = computeHabitMetrics(
        createdAt: start,
        weekdaysMask: allWeekdaysMask,
        doneDays: _keys([DateTime(2026, 12, 21)]),
        today: saturday,
        weeklyTarget: 3,
      );
      expect(crunch.weeklyRemaining, 2);
      expect(crunch.weeklyDaysLeft, 2);
      expect(crunch.needsNeverMissTwiceNudge, isTrue);

      final comfortable = computeHabitMetrics(
        createdAt: start,
        weekdaysMask: allWeekdaysMask,
        doneDays: _keys([DateTime(2026, 12, 21), DateTime(2026, 12, 22)]),
        today: saturday,
        weeklyTarget: 3,
      );
      expect(comfortable.weeklyRemaining, 1);
      expect(comfortable.weeklyDaysLeft, 2);
      expect(comfortable.needsNeverMissTwiceNudge, isFalse);
    },
  );

  test('weekly quota creation week only counts once the goal is met', () {
    // Created Wednesday, target 2: met in the partial first week.
    final createdMidWeek = DateTime(2026, 12, 16); // Wednesday
    final metFirstWeek = computeHabitMetrics(
      createdAt: createdMidWeek,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 18), DateTime(2026, 12, 19)]),
      today: DateTime(2026, 12, 21), // Monday of the next week
      weeklyTarget: 2,
    );
    expect(metFirstWeek.currentStreak, 1);
    expect(metFirstWeek.bestStreak, 1);
    expect(metFirstWeek.consistency30, 1);

    // A partial first week that was not met is not penalized.
    final unmetFirstWeek = computeHabitMetrics(
      createdAt: createdMidWeek,
      weekdaysMask: allWeekdaysMask,
      doneDays: _keys([DateTime(2026, 12, 18)]),
      today: DateTime(2026, 12, 21),
      weeklyTarget: 2,
    );
    expect(unmetFirstWeek.currentStreak, 0);
    expect(unmetFirstWeek.bestStreak, 0);
    expect(unmetFirstWeek.consistency30, isNull);
    expect(unmetFirstWeek.windowEligible, 0);
  });

  test('weekly quota day statuses stay neutral except done and today', () {
    final start = DateTime(2026, 12, 21); // Monday
    final today = DateTime(2026, 12, 23); // Wednesday
    final doneDays = _keys([DateTime(2026, 12, 21), DateTime(2026, 12, 22)]);
    HabitDayStatus status(DateTime day, {int? target = 3}) => habitDayStatusFor(
      createdAt: start,
      weekdaysMask: allWeekdaysMask,
      doneDays: doneDays,
      day: day,
      today: today,
      weeklyTarget: target,
    );

    expect(status(DateTime(2026, 12, 20)), HabitDayStatus.notStarted);
    expect(status(DateTime(2026, 12, 21)), HabitDayStatus.done);
    expect(status(DateTime(2026, 12, 22)), HabitDayStatus.done);
    expect(status(today), HabitDayStatus.pending);
    expect(status(DateTime(2026, 12, 24)), HabitDayStatus.rest);
    // Quota 2 already met on Tuesday: today becomes a rest day.
    expect(status(today, target: 2), HabitDayStatus.rest);
  });

  test('dashboard handles weekly quota habits on today list and '
      'consistency', () {
    final today = DateTime(2026, 12, 23); // Wednesday
    final start = DateTime(2026, 12, 21);
    final met = _habit(
      id: 'met',
      createdAt: start,
      weeklyTarget: 2,
      title: 'Meta batida',
    );
    final pending = _habit(
      id: 'pending',
      createdAt: start,
      weeklyTarget: 3,
      title: 'Meta pendente',
    );
    final dashboard = buildHabitDashboard(
      habits: [met, pending],
      entries: [
        _entry('met', DateTime(2026, 12, 21), true),
        _entry('met', DateTime(2026, 12, 22), true),
        _entry('pending', DateTime(2026, 12, 21), true),
      ],
      today: today,
    );
    // The met habit left today's list; the pending one is due today.
    expect(dashboard.today.map((entry) => entry.habit.id), ['pending']);
    expect(dashboard.scheduledToday, 1);
    expect(dashboard.doneToday, 0);
    expect(dashboard.hasPendingToday, isTrue);
    // Only the met habit contributes an eligible week to the overall rate.
    expect(dashboard.overallConsistency30, 1);
  });
}
