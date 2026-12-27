import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/habit_schedule.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import 'habit_actions.dart';
import 'habit_detail_sheet.dart';
import 'habit_models.dart';
import 'habit_widgets.dart';

/// Compact version of today's habits shown at the top of the habits notebook.
class HabitsNotebookHeader extends ConsumerStatefulWidget {
  const HabitsNotebookHeader({super.key});

  @override
  ConsumerState<HabitsNotebookHeader> createState() =>
      _HabitsNotebookHeaderState();
}

class _HabitsNotebookHeaderState extends ConsumerState<HabitsNotebookHeader> {
  final Set<String> _busy = <String>{};

  Future<void> _toggle(HabitDashboardEntry entry) async {
    final habit = entry.habit;
    if (_busy.contains(habit.id)) {
      return;
    }
    setState(() => _busy.add(habit.id));
    final todayKey = habitDayKey(ref.read(habitsTodayProvider));
    try {
      await ref.read(habitServiceProvider).toggleEntry(habit.id, todayKey);
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível atualizar o hábito.'),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy.remove(habit.id));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(habitsEnabledProvider).value ?? false;
    if (!enabled) {
      return const SizedBox.shrink();
    }
    final filter = ref.watch(notesFilterProvider);
    final notebookId = ref.watch(habitsNotebookIdProvider).value;
    if (notebookId == null ||
        filter.view != NotesView.all ||
        filter.notebookId != notebookId ||
        filter.query.isNotEmpty) {
      return const SizedBox.shrink();
    }
    final palette = context.palette;
    final dashboard = ref.watch(habitDashboardProvider);
    return Container(
      key: const ValueKey('notebook-habits-header'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: palette.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.fact_check_outlined,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.tr('Hábitos de hoje'),
                  style: context.texts.labelLarge?.copyWith(
                    fontSize: 12,
                    color: palette.inkMuted,
                  ),
                ),
              ),
              if (dashboard.scheduledToday > 0)
                Padding(
                  padding: const EdgeInsets.only(right: 2),
                  child: Text(
                    context.tr(
                      '{done} de {total}',
                      args: {
                        'done': dashboard.doneToday,
                        'total': dashboard.scheduledToday,
                      },
                    ),
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                      fontSize: 11,
                    ),
                  ),
                ),
              IconButton(
                key: const ValueKey('notebook-habits-weekly-note'),
                tooltip: context.tr('Revisão da semana'),
                visualDensity: VisualDensity.compact,
                onPressed: () => createHabitReflectionNoteAndOpen(
                  ref,
                  context,
                  weekly: true,
                ),
                icon: const Icon(Icons.calendar_view_week_outlined, size: 17),
              ),
              TextButton.icon(
                key: const ValueKey('notebook-habits-new-note'),
                onPressed: () => createHabitReflectionNoteAndOpen(ref, context),
                icon: const Icon(Icons.note_add_outlined, size: 16),
                label: Text(context.tr('Nova nota')),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
          ),
          if (dashboard.active.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 2, 8, 2),
              child: Text(
                context.tr('Crie um hábito na página inicial.'),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                ),
              ),
            )
          else if (dashboard.today.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 2, 8, 2),
              child: Text(
                context.tr('Nenhum hábito programado para hoje.'),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                ),
              ),
            )
          else
            for (final entry in dashboard.today)
              Row(
                children: [
                  HabitCheckButton(
                    key: ValueKey('notebook-habit-check-${entry.habit.id}'),
                    checked: entry.metrics.todayDone,
                    busy: _busy.contains(entry.habit.id),
                    tooltip: habitCheckTooltip(
                      context,
                      entry.habit,
                      entry.metrics.todayDone,
                    ),
                    size: 22,
                    onPressed: () => _toggle(entry),
                  ),
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => showHabitDetailSheet(
                        context,
                        ref,
                        habitId: entry.habit.id,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          entry.habit.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.bodySmall?.copyWith(
                            color: entry.metrics.todayDone
                                ? palette.inkMuted
                                : palette.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Text(
                      habitConsistencyLabel(entry.metrics.consistency30),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
        ],
      ),
    );
  }
}
