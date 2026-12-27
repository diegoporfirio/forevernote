import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_providers.dart';
import '../../data/app_database.dart';
import '../../services/service_providers.dart';
import '../notes/notes_providers.dart';
import 'habit_models.dart';
import 'habit_service.dart';

final habitServiceProvider = Provider<HabitService>((ref) {
  return HabitService(
    ref.watch(databaseProvider),
    reminderScheduler: ref.watch(habitReminderSchedulerProvider),
  );
});

final habitsEnabledProvider = StreamProvider<bool>((ref) {
  return ref.watch(habitServiceProvider).watchEnabled();
});

final habitsProvider = StreamProvider<List<Habit>>((ref) {
  return ref.watch(databaseProvider).watchHabits(includeArchived: true);
});

final habitEntriesProvider = StreamProvider<List<HabitEntry>>((ref) {
  return ref.watch(databaseProvider).watchAllHabitEntries();
});

/// Current local calendar day. [HabitReminderScope] invalidates it when the
/// app resumes so today's checklist rolls over after midnight.
final habitsTodayProvider = Provider<DateTime>((ref) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day);
});

final habitDashboardProvider = Provider<HabitDashboardData>((ref) {
  final habits = ref.watch(habitsProvider).value ?? const <Habit>[];
  final entries = ref.watch(habitEntriesProvider).value ?? const <HabitEntry>[];
  final today = ref.watch(habitsTodayProvider);
  return buildHabitDashboard(habits: habits, entries: entries, today: today);
});

final habitsNotebookSyncIdProvider = StreamProvider<String?>((ref) {
  return ref
      .watch(databaseProvider)
      .watchSetting(HabitService.notebookSyncIdKey);
});

final habitsNotebookIdProvider = FutureProvider<int?>((ref) async {
  final syncId = await ref.watch(habitsNotebookSyncIdProvider.future);
  if (syncId == null || syncId.isEmpty) {
    return null;
  }
  final notebooks = await ref.watch(notebooksProvider.future);
  final localId = await ref
      .read(databaseProvider)
      .localIdForSyncId('notebook', syncId);
  if (localId == null || !notebooks.any((row) => row.id == localId)) {
    return null;
  }
  return localId;
});
