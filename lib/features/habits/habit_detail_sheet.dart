import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/habit_schedule.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import 'habit_editor_dialog.dart';
import 'habit_models.dart';
import 'habit_widgets.dart';

Future<void> showHabitDetailSheet(
  BuildContext context,
  WidgetRef ref, {
  required String habitId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: context.palette.surface,
    builder: (context) => _HabitDetailSheet(habitId: habitId),
  );
}

class _HabitDetailSheet extends ConsumerStatefulWidget {
  const _HabitDetailSheet({required this.habitId});

  final String habitId;

  @override
  ConsumerState<_HabitDetailSheet> createState() => _HabitDetailSheetState();
}

class _HabitDetailSheetState extends ConsumerState<_HabitDetailSheet> {
  final Set<String> _busyDays = <String>{};

  Future<void> _toggleDay(Habit habit, String day, bool currentDone) async {
    if (_busyDays.contains(day)) {
      return;
    }
    setState(() => _busyDays.add(day));
    try {
      await ref
          .read(habitServiceProvider)
          .setEntry(habitId: habit.id, day: day, done: !currentDone);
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
        setState(() => _busyDays.remove(day));
      }
    }
  }

  Future<void> _edit(Habit habit) async {
    await showHabitEditorDialog(context, ref, habit: habit);
  }

  Future<void> _archive(Habit habit) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Arquivar hábito?'),
      message: context.tr(
        'Ele sai da página inicial, mas o histórico continua guardado no caderno.',
      ),
      confirmLabel: context.tr('Arquivar'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await ref.read(habitServiceProvider).archiveHabit(habit.id);
      if (mounted) {
        showAppSnack(context, context.tr('Hábito arquivado.'));
        Navigator.of(context).pop();
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível arquivar o hábito.'),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final habits = ref.watch(habitsProvider).value ?? const <Habit>[];
    final entries =
        ref.watch(habitEntriesProvider).value ?? const <HabitEntry>[];
    final today = ref.watch(habitsTodayProvider);
    Habit? habit;
    for (final row in habits) {
      if (row.id == widget.habitId) {
        habit = row;
        break;
      }
    }
    if (habit == null) {
      return const SizedBox.shrink();
    }
    final activeHabit = habit;
    final doneDays = {
      for (final entry in entries)
        if (entry.habitId == habit.id && entry.done) entry.day,
    };
    final metrics = computeHabitMetrics(
      createdAt: habit.createdAt,
      weekdaysMask: habit.weekdays,
      doneDays: doneDays,
      today: today,
      weeklyTarget: habit.weeklyTarget,
    );
    final kind = HabitKind.parse(habit.kind);
    final startDay = habitDayOf(habit.createdAt.toLocal());
    final days = [
      for (var offset = 29; offset >= 0; offset--)
        addHabitDays(habitDayOf(today), -offset),
    ];
    HabitDayStatus statusFor(DateTime day) => habitDayStatusFor(
      createdAt: activeHabit.createdAt,
      weekdaysMask: activeHabit.weekdays,
      doneDays: doneDays,
      day: day,
      today: today,
      weeklyTarget: activeHabit.weeklyTarget,
    );
    final isWeekly = activeHabit.weeklyTarget != null;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(22, 0, 22, 20 + bottomInset),
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: palette.surfaceMuted,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: palette.divider),
                      ),
                      child: Icon(
                        kind == HabitKind.quit
                            ? Icons.do_not_disturb_alt_outlined
                            : Icons.add_task_rounded,
                        size: 20,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            habit.title,
                            style: context.texts.titleLarge?.copyWith(
                              fontSize: 20,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${habitKindLabel(context, kind)} · '
                            '${habitScheduleSummary(context, habit)}',
                            style: context.texts.bodySmall?.copyWith(
                              color: palette.inkMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('Fechar'),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (habit.anchor.trim().isNotEmpty ||
                    habit.minimumAction.trim().isNotEmpty ||
                    habit.motivation.trim().isNotEmpty ||
                    habit.ifThenPlan.trim().isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: palette.surfaceMuted.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: palette.divider),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (habit.anchor.trim().isNotEmpty)
                          _PlanLine(
                            label: context.tr('Âncora'),
                            value: habit.anchor.trim(),
                          ),
                        if (habit.minimumAction.trim().isNotEmpty)
                          _PlanLine(
                            label: context.tr('Versão mínima'),
                            value: habit.minimumAction.trim(),
                          ),
                        if (habit.motivation.trim().isNotEmpty)
                          _PlanLine(
                            label: context.tr('Por que importa'),
                            value: habit.motivation.trim(),
                          ),
                        if (habit.ifThenPlan.trim().isNotEmpty)
                          _PlanLine(
                            label: context.tr('Se…, então…'),
                            value: habit.ifThenPlan.trim(),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                Row(
                  children: [
                    Expanded(
                      child: _MetricBox(
                        label: context.tr('Sequência'),
                        value: '${metrics.currentStreak}',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _MetricBox(
                        label: context.tr('Melhor'),
                        value: '${metrics.bestStreak}',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _MetricBox(
                        label: context.tr('Consistência 30d'),
                        value: habitConsistencyLabel(metrics.consistency30),
                      ),
                    ),
                  ],
                ),
                if (metrics.isWeekly) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: HabitQuotaProgress(metrics: metrics),
                  ),
                ],
                const SizedBox(height: 18),
                Text(
                  context.tr('Últimos 30 dias'),
                  style: context.texts.titleSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr(
                    'Toque em um dia para corrigir uma marcação. Dias de descanso ficam apagados.',
                  ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final day in days)
                      _DayCell(
                        key: ValueKey('habit-day-${habitDayKey(day)}'),
                        day: day,
                        status: statusFor(day),
                        enabled: !day.isBefore(startDay),
                        allowRestTap: isWeekly,
                        busy: _busyDays.contains(habitDayKey(day)),
                        onTap: () {
                          final status = statusFor(day);
                          if (status == HabitDayStatus.notStarted) {
                            return;
                          }
                          if (!isWeekly &&
                              status != HabitDayStatus.done &&
                              status != HabitDayStatus.missed &&
                              status != HabitDayStatus.pending) {
                            return;
                          }
                          _toggleDay(
                            activeHabit,
                            habitDayKey(day),
                            status == HabitDayStatus.done,
                          );
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.end,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _archive(activeHabit),
                      icon: const Icon(Icons.archive_outlined, size: 18),
                      label: Text(context.tr('Arquivar hábito')),
                    ),
                    FilledButton.icon(
                      onPressed: () => _edit(activeHabit),
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: Text(context.tr('Editar hábito')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlanLine extends StatelessWidget {
  const _PlanLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: context.texts.bodySmall?.copyWith(
                color: palette.inkMuted,
                fontWeight: FontWeight.w600,
              ),
            ),
            TextSpan(
              text: value,
              style: context.texts.bodySmall?.copyWith(color: palette.ink),
            ),
          ],
        ),
      ),
    );
  }
}

class _MetricBox extends StatelessWidget {
  const _MetricBox({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.divider),
      ),
      child: Column(
        children: [
          Text(value, style: context.texts.titleLarge?.copyWith(fontSize: 20)),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.texts.bodySmall?.copyWith(
              color: palette.inkMuted,
              fontSize: 10.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    super.key,
    required this.day,
    required this.status,
    required this.enabled,
    this.allowRestTap = false,
    required this.busy,
    required this.onTap,
  });

  final DateTime day;
  final HabitDayStatus status;
  final bool enabled;
  final bool allowRestTap;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final canToggle =
        enabled &&
        (status == HabitDayStatus.done ||
            status == HabitDayStatus.missed ||
            status == HabitDayStatus.pending ||
            (allowRestTap && status == HabitDayStatus.rest));
    final color = habitStatusColor(context, status);
    final filled =
        status == HabitDayStatus.done || status == HabitDayStatus.missed;
    return Tooltip(
      message:
          '${day.day.toString().padLeft(2, '0')}/${day.month.toString().padLeft(2, '0')}',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: canToggle ? onTap : null,
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled ? color.withValues(alpha: 0.18) : Colors.transparent,
            border: Border.all(
              color:
                  status == HabitDayStatus.notStarted ||
                      status == HabitDayStatus.rest
                  ? color.withValues(alpha: 0.45)
                  : color,
              width: 1.2,
            ),
          ),
          child: busy
              ? const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                )
              : status == HabitDayStatus.done
              ? Icon(Icons.check, size: 15, color: color)
              : status == HabitDayStatus.missed
              ? Icon(Icons.close, size: 13, color: color)
              : null,
        ),
      ),
    );
  }
}
