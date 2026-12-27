import 'dart:convert';

import '../../core/habit_schedule.dart';
import '../../core/non_fatal_errors.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../services/reminders/reminder_scheduler.dart';
import 'habit_models.dart';

/// Database-backed habit operations, notebook bootstrap, reminder syncing and
/// reflection note creation.
class HabitService {
  HabitService(
    this._database, {
    HabitReminderScheduler? reminderScheduler,
    DateTime Function()? now,
  }) : _reminderScheduler =
           reminderScheduler ?? const NoopHabitReminderScheduler(),
       now = now ?? DateTime.now;

  static const String enabledKey = 'habitsEnabled';
  static const String notebookSyncIdKey = 'habitsNotebookSyncId';
  static const String notebookColor = '#1F5C4D';

  final AppDatabase _database;
  final HabitReminderScheduler _reminderScheduler;
  final DateTime Function() now;

  Stream<bool> watchEnabled() {
    return _database.watchSetting(enabledKey).map((value) => value == 'true');
  }

  Future<bool> isEnabled() async {
    return await _database.getSetting(enabledKey) == 'true';
  }

  Future<void> _writeSetting(String key, String value) {
    return _database.runInternalWrite(() => _database.setSetting(key, value));
  }

  /// Enables or disables the optional habits feature. Enabling creates (or
  /// adopts) the "Hábitos" notebook; disabling keeps data and the notebook.
  Future<void> setEnabled(bool enabled) async {
    if (enabled) {
      await ensureHabitsNotebook();
      await _writeSetting(enabledKey, 'true');
      await rescheduleReminders();
      return;
    }
    await _writeSetting(enabledKey, 'false');
    try {
      await _reminderScheduler.cancelAllHabitReminders();
    } on Object catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'habit-reminders:disable',
        stackTrace: stackTrace,
      );
    }
  }

  /// Returns the linked habits notebook, creating or adopting one if needed.
  Future<int> ensureHabitsNotebook() async {
    final notebooks = await _database.allNotebooks();
    final linkedSyncId = await _database.getSetting(notebookSyncIdKey);
    if (linkedSyncId != null && linkedSyncId.isNotEmpty) {
      final localId = await _database.localIdForSyncId(
        'notebook',
        linkedSyncId,
      );
      if (localId != null && notebooks.any((row) => row.id == localId)) {
        return localId;
      }
    }
    final names = {'Hábitos', AppStrings.tr('Hábitos'), 'Habits'};
    for (final notebook in notebooks) {
      if (names.contains(notebook.name.trim())) {
        final syncId = await _database.ensureSyncId('notebook', notebook.id);
        await _writeSetting(notebookSyncIdKey, syncId);
        return notebook.id;
      }
    }
    final id = await _database.createNotebook(
      AppStrings.tr('Hábitos'),
      color: notebookColor,
    );
    final syncId = await _database.ensureSyncId('notebook', id);
    await _writeSetting(notebookSyncIdKey, syncId);
    return id;
  }

  /// Resolves the linked notebook without creating one.
  Future<int?> resolveNotebookId() async {
    final syncId = await _database.getSetting(notebookSyncIdKey);
    if (syncId == null || syncId.isEmpty) {
      return null;
    }
    final localId = await _database.localIdForSyncId('notebook', syncId);
    if (localId == null) {
      return null;
    }
    final notebooks = await _database.allNotebooks();
    return notebooks.any((row) => row.id == localId) ? localId : null;
  }

  Future<List<Habit>> activeHabits() async {
    final habits = await _database.allHabits();
    return habits.where((habit) => habit.archivedAt == null).toList();
  }

  Future<String> createHabit({
    required String title,
    required HabitKind kind,
    String anchor = '',
    String minimumAction = '',
    String motivation = '',
    String ifThenPlan = '',
    int? reminderMinutes,
    int weekdays = allWeekdaysMask,
    int? weeklyTarget,
  }) async {
    final id = await _database.createHabit(
      title: title,
      kind: kind.name,
      anchor: anchor,
      minimumAction: minimumAction,
      motivation: motivation,
      ifThenPlan: ifThenPlan,
      reminderMinutes: reminderMinutes,
      weekdays: weekdays == 0 ? allWeekdaysMask : weekdays,
      weeklyTarget: normalizeHabitWeeklyTarget(weeklyTarget),
      now: now(),
    );
    final habit = await _database.getHabit(id);
    if (habit != null) {
      await _syncHabitReminder(habit);
    }
    return id;
  }

  Future<void> updateHabit({
    required String id,
    required String title,
    required HabitKind kind,
    required String anchor,
    required String minimumAction,
    required String motivation,
    required String ifThenPlan,
    required int? reminderMinutes,
    required int weekdays,
    int? weeklyTarget,
  }) async {
    await _database.updateHabit(
      id: id,
      title: title,
      kind: kind.name,
      anchor: anchor,
      minimumAction: minimumAction,
      motivation: motivation,
      ifThenPlan: ifThenPlan,
      reminderMinutes: reminderMinutes,
      weekdays: weekdays == 0 ? allWeekdaysMask : weekdays,
      weeklyTarget: normalizeHabitWeeklyTarget(weeklyTarget),
      now: now(),
    );
    final habit = await _database.getHabit(id);
    if (habit != null) {
      await _syncHabitReminder(habit);
    }
  }

  Future<void> archiveHabit(String id, {bool archived = true}) async {
    await _database.setHabitArchived(id, archived: archived, now: now());
    final habit = await _database.getHabit(id);
    if (habit == null) {
      return;
    }
    if (archived) {
      try {
        await _reminderScheduler.cancelHabit(id);
      } on Object catch (error, stackTrace) {
        NonFatalErrors.report(
          error,
          context: 'habit-reminders:cancel',
          stackTrace: stackTrace,
        );
      }
    } else {
      await _syncHabitReminder(habit);
    }
  }

  Future<void> setEntry({
    required String habitId,
    required String day,
    required bool done,
  }) {
    return _database.setHabitEntry(
      habitId: habitId,
      day: day,
      done: done,
      updatedAt: now(),
    );
  }

  /// Toggles [habitId] on [day] and returns the resulting done state.
  Future<bool> toggleEntry(String habitId, String day) async {
    final existing = await _database.getHabitEntry(habitId, day);
    final next = !(existing?.done ?? false);
    await setEntry(habitId: habitId, day: day, done: next);
    return next;
  }

  Future<bool> _showReminderContent() async {
    try {
      return await _database.getSetting('reminderShowContent') == 'true';
    } on Object {
      return false;
    }
  }

  Future<void> _syncHabitReminder(Habit habit) async {
    try {
      final enabled = await isEnabled();
      if (!enabled ||
          habit.archivedAt != null ||
          habit.reminderMinutes == null) {
        await _reminderScheduler.cancelHabit(habit.id);
        return;
      }
      await _reminderScheduler.requestPermissions();
      await _reminderScheduler.cancelHabit(habit.id);
      await _reminderScheduler.scheduleHabit(
        habit,
        showContent: await _showReminderContent(),
      );
    } on Object catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'habit-reminders:schedule',
        stackTrace: stackTrace,
      );
    }
  }

  /// Reconciles OS habit notifications with the enabled flag and active
  /// habits. Called on unlock/resume and after feature changes.
  Future<void> rescheduleReminders() async {
    try {
      await _reminderScheduler.cancelAllHabitReminders();
      if (!await isEnabled()) {
        return;
      }
      final showContent = await _showReminderContent();
      for (final habit in await activeHabits()) {
        if (habit.reminderMinutes == null) {
          continue;
        }
        try {
          await _reminderScheduler.scheduleHabit(
            habit,
            showContent: showContent,
          );
        } on Object catch (error, stackTrace) {
          NonFatalErrors.report(
            error,
            context: 'habit-reminders:schedule-all',
            stackTrace: stackTrace,
          );
        }
      }
    } on Object catch (error, stackTrace) {
      NonFatalErrors.report(
        error,
        context: 'habit-reminders:reschedule',
        stackTrace: stackTrace,
      );
    }
  }

  /// Creates a reflection note inside the habits notebook. Weekly notes
  /// include the week's numbers per active habit.
  Future<int> createReflectionNote({bool weekly = false}) async {
    final notebookId = await ensureHabitsNotebook();
    final moment = now();
    final dateLabel = _formatDate(moment);
    final habits = await activeHabits();
    final entries = await _database.allHabitEntries();
    final dashboard = buildHabitDashboard(
      habits: habits,
      entries: entries,
      today: moment,
    );
    final ops = <Map<String, dynamic>>[];
    void addLine(String text) {
      ops.add({'insert': text});
    }

    void addHeading(String text) {
      ops.add({
        'insert': '$text\n',
        'attributes': {'header': 2},
      });
    }

    if (!weekly) {
      addLine(
        '${AppStrings.tr('Data: {date}', args: {'date': dateLabel})}\n\n',
      );
      addHeading(AppStrings.tr('Hábitos do dia'));
      if (dashboard.today.isEmpty) {
        addLine('${AppStrings.tr('Nenhum hábito programado para hoje.')}\n\n');
      } else {
        for (final entry in dashboard.today) {
          final status = entry.metrics.todayDone
              ? AppStrings.tr('feito')
              : AppStrings.tr('pendente');
          addLine('• ${entry.habit.title} — $status\n');
        }
        ops.add({'insert': '\n'});
      }
      addHeading(AppStrings.tr('O que funcionou'));
      addLine('- \n');
      addHeading(AppStrings.tr('O que dificultou'));
      addLine('- \n');
      addHeading(AppStrings.tr('Ajuste para amanhã'));
      addLine('- \n');
    } else {
      addLine(
        '${AppStrings.tr('Semana até {date}', args: {'date': dateLabel})}\n\n',
      );
      addHeading(AppStrings.tr('Números da semana'));
      if (dashboard.active.isEmpty) {
        addLine('${AppStrings.tr('Nenhum hábito ativo ainda.')}\n\n');
      } else {
        for (final entry in dashboard.active) {
          final metrics = entry.metrics;
          final percent = metrics.consistency30 == null
              ? '—'
              : '${(metrics.consistency30! * 100).round()}%';
          final progress = metrics.weeklyTarget != null
              ? AppStrings.tr(
                  '{done}/{target} esta semana',
                  args: {
                    'done': metrics.currentWeekDone,
                    'target': metrics.weeklyTarget,
                  },
                )
              : AppStrings.tr(
                  '{done}/{scheduled} dias na semana',
                  args: {
                    'done': metrics.last7Done,
                    'scheduled': metrics.last7Scheduled,
                  },
                );
          addLine(
            '• ${entry.habit.title}: $progress · '
            '${AppStrings.tr('consistência 30d {percent}', args: {'percent': percent})} · '
            '${AppStrings.tr('sequência {count}', args: {'count': metrics.currentStreak})}\n',
          );
        }
        ops.add({'insert': '\n'});
      }
      addHeading(AppStrings.tr('O que ajudou'));
      addLine('- \n');
      addHeading(AppStrings.tr('O que atrapalhou'));
      addLine('- \n');
      addHeading(AppStrings.tr('Ajuste de ambiente para a próxima semana'));
      addLine('- \n');
    }

    final title = weekly
        ? AppStrings.tr('Revisão da semana — {date}', args: {'date': dateLabel})
        : AppStrings.tr(
            'Reflexão de hábitos — {date}',
            args: {'date': dateLabel},
          );
    return _database.createNote(
      notebookId: notebookId,
      title: title,
      content: jsonEncode(ops),
      createdAt: moment,
      updatedAt: moment,
    );
  }

  String _formatDate(DateTime date) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.day)}/${two(date.month)}/${date.year}';
  }
}
