import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/habit_schedule.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import 'habit_actions.dart';
import 'habit_detail_sheet.dart';
import 'habit_editor_dialog.dart';
import 'habit_models.dart';
import 'habit_widgets.dart';

class HabitHomeCard extends ConsumerStatefulWidget {
  const HabitHomeCard({super.key});

  @override
  ConsumerState<HabitHomeCard> createState() => _HabitHomeCardState();
}

class _HabitHomeCardState extends ConsumerState<HabitHomeCard> {
  static const int _collapsedCount = 6;
  final Set<String> _busy = <String>{};
  bool _expanded = false;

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

  Future<void> _addHabit({HabitSuggestion? suggestion}) async {
    await showHabitEditorDialog(context, ref, suggestion: suggestion);
  }

  Future<void> _newNote() async {
    await HabitReflectionChoice.chooseAndCreate(ref, context);
  }

  Future<void> _openNotebook() async {
    try {
      final id = await ref.read(habitServiceProvider).ensureHabitsNotebook();
      if (!mounted) {
        return;
      }
      ref.read(notesFilterProvider.notifier).selectNotebook(id);
      ref.read(homeVisibleProvider.notifier).hideHome();
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível abrir o caderno de hábitos.'),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(habitsEnabledProvider).value ?? false;
    if (!enabled) {
      return const SizedBox.shrink();
    }
    final palette = context.palette;
    final dashboard = ref.watch(habitDashboardProvider);
    final visible = _expanded
        ? dashboard.today
        : dashboard.today.take(_collapsedCount).toList(growable: false);
    return Card(
      key: const ValueKey('home-habits-card'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.fact_check_outlined,
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr('Hábitos de hoje'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.labelLarge?.copyWith(
                      color: palette.inkMuted,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                if (dashboard.scheduledToday > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Text(
                      context.tr(
                        '{done} de {total}',
                        args: {
                          'done': dashboard.doneToday,
                          'total': dashboard.scheduledToday,
                        },
                      ),
                      key: const ValueKey('home-habits-progress'),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                IconButton(
                  key: const ValueKey('home-habits-new-note'),
                  tooltip: context.tr('Nova nota de hábitos'),
                  visualDensity: VisualDensity.compact,
                  onPressed: _newNote,
                  icon: const Icon(Icons.note_add_outlined, size: 19),
                ),
                IconButton(
                  key: const ValueKey('home-habits-add'),
                  tooltip: context.tr('Novo hábito'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _addHabit(),
                  icon: const Icon(Icons.add_circle_outline, size: 21),
                ),
                PopupMenuButton<String>(
                  key: const ValueKey('home-habits-menu'),
                  tooltip: context.tr('Mais ações'),
                  padding: EdgeInsets.zero,
                  onSelected: (value) {
                    switch (value) {
                      case 'manage':
                        context.push('/habits');
                      case 'notebook':
                        _openNotebook();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'manage',
                      child: Text(context.tr('Gerenciar hábitos')),
                    ),
                    PopupMenuItem(
                      value: 'notebook',
                      child: Text(context.tr('Abrir caderno de hábitos')),
                    ),
                  ],
                  icon: const Icon(Icons.more_vert, size: 19),
                ),
              ],
            ),
            if (dashboard.active.isEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8, top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr(
                        'Crie seu primeiro hábito e acompanhe a consistência aqui.',
                      ),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final suggestion in habitSuggestions(context))
                          ActionChip(
                            key: ValueKey(
                              'habit-suggestion-${suggestion.title}',
                            ),
                            label: Text(suggestion.title),
                            onPressed: () => _addHabit(suggestion: suggestion),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      key: const ValueKey('home-habits-create-first'),
                      onPressed: () => _addHabit(),
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(context.tr('Criar hábito')),
                    ),
                  ],
                ),
              )
            else if (dashboard.today.isEmpty)
              Padding(
                padding: const EdgeInsets.only(right: 8, top: 6, bottom: 4),
                child: Text(
                  context.tr('Nenhum hábito programado para hoje.'),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
              )
            else ...[
              const SizedBox(height: 2),
              for (final entry in visible)
                _HabitTodayRow(
                  key: ValueKey('home-habit-row-${entry.habit.id}'),
                  entry: entry,
                  busy: _busy.contains(entry.habit.id),
                  onToggle: () => _toggle(entry),
                  onOpenDetail: () => showHabitDetailSheet(
                    context,
                    ref,
                    habitId: entry.habit.id,
                  ),
                ),
              if (dashboard.today.length > _collapsedCount)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() => _expanded = !_expanded),
                    child: Text(
                      _expanded
                          ? context.tr('Mostrar menos')
                          : context.tr(
                              'Ver todos ({count})',
                              args: {'count': dashboard.today.length},
                            ),
                    ),
                  ),
                ),
            ],
            Padding(
              padding: const EdgeInsets.only(right: 8, top: 2),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  if (dashboard.overallConsistency30 != null)
                    Text(
                      context.tr(
                        'Consistência geral (30d): {percent}',
                        args: {
                          'percent': habitConsistencyLabel(
                            dashboard.overallConsistency30,
                          ),
                        },
                      ),
                      key: const ValueKey('home-habits-overall-consistency'),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11,
                      ),
                    ),
                  TextButton(
                    key: const ValueKey('home-habits-open-notebook'),
                    onPressed: _openNotebook,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(context.tr('Abrir caderno')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HabitTodayRow extends StatelessWidget {
  const _HabitTodayRow({
    super.key,
    required this.entry,
    required this.busy,
    required this.onToggle,
    required this.onOpenDetail,
  });

  final HabitDashboardEntry entry;
  final bool busy;
  final VoidCallback onToggle;
  final VoidCallback onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final habit = entry.habit;
    final metrics = entry.metrics;
    final planHint = habitPlanHint(context, habit);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HabitCheckButton(
          key: ValueKey('home-habit-check-${habit.id}'),
          checked: metrics.todayDone,
          busy: busy,
          tooltip: habitCheckTooltip(context, habit, metrics.todayDone),
          onPressed: onToggle,
        ),
        const SizedBox(width: 2),
        Expanded(
          child: InkWell(
            onTap: onOpenDetail,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    habit.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodyMedium?.copyWith(
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                      color: metrics.todayDone ? palette.inkMuted : palette.ink,
                    ),
                  ),
                  if (planHint.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      planHint,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                        fontSize: 11,
                        height: 1.3,
                      ),
                    ),
                  ],
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 10,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (metrics.isWeekly)
                        HabitQuotaProgress(metrics: metrics)
                      else
                        HabitWeekDots(metrics: metrics),
                      HabitStreakBadge(metrics: metrics, isQuit: entry.isQuit),
                      HabitConsistencyText(metrics: metrics),
                    ],
                  ),
                  if (metrics.needsNeverMissTwiceNudge) ...[
                    const SizedBox(height: 5),
                    if (metrics.isWeekly)
                      HabitQuotaNudgeHint(metrics: metrics)
                    else
                      const HabitNeverMissTwiceHint(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
