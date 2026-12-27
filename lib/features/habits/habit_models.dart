import '../../core/habit_schedule.dart';
import '../../data/app_database.dart';

/// Whether a habit is something to build or something to quit.
enum HabitKind {
  build,
  quit;

  static HabitKind parse(String? raw) {
    return raw == quit.name ? quit : build;
  }
}

class HabitDashboardEntry {
  const HabitDashboardEntry({required this.habit, required this.metrics});

  final Habit habit;
  final HabitMetrics metrics;

  HabitKind get kind => HabitKind.parse(habit.kind);
  bool get isQuit => kind == HabitKind.quit;
}

class HabitDashboardData {
  const HabitDashboardData({
    required this.active,
    required this.today,
    required this.overallConsistency30,
    required this.doneToday,
    required this.scheduledToday,
  });

  static const empty = HabitDashboardData(
    active: [],
    today: [],
    overallConsistency30: null,
    doneToday: 0,
    scheduledToday: 0,
  );

  final List<HabitDashboardEntry> active;
  final List<HabitDashboardEntry> today;
  final double? overallConsistency30;
  final int doneToday;
  final int scheduledToday;

  bool get hasPendingToday => scheduledToday > doneToday;
}

/// Builds the dashboard view: active habits, today's scheduled habits and
/// the overall 30-day consistency across active habits with history.
HabitDashboardData buildHabitDashboard({
  required List<Habit> habits,
  required List<HabitEntry> entries,
  required DateTime today,
}) {
  final doneByHabit = <String, Set<String>>{};
  for (final entry in entries) {
    if (!entry.done) {
      continue;
    }
    doneByHabit.putIfAbsent(entry.habitId, () => <String>{}).add(entry.day);
  }
  final active = <HabitDashboardEntry>[];
  final todayEntries = <HabitDashboardEntry>[];
  var doneToday = 0;
  var scheduledToday = 0;
  var totalDone = 0;
  var totalEligible = 0;
  for (final habit in habits) {
    if (habit.archivedAt != null) {
      continue;
    }
    final metrics = computeHabitMetrics(
      createdAt: habit.createdAt,
      weekdaysMask: habit.weekdays,
      doneDays: doneByHabit[habit.id] ?? const <String>{},
      today: today,
      weeklyTarget: habit.weeklyTarget,
    );
    final entry = HabitDashboardEntry(habit: habit, metrics: metrics);
    active.add(entry);
    if (metrics.todayScheduled) {
      todayEntries.add(entry);
      scheduledToday++;
      if (metrics.todayDone) {
        doneToday++;
      }
    }
    if (metrics.windowEligible > 0) {
      totalDone += metrics.windowDone;
      totalEligible += metrics.windowEligible;
    }
  }
  return HabitDashboardData(
    active: active,
    today: todayEntries,
    overallConsistency30: totalEligible > 0 ? totalDone / totalEligible : null,
    doneToday: doneToday,
    scheduledToday: scheduledToday,
  );
}
