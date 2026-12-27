import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/habit_schedule.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import 'habit_models.dart';

String habitKindLabel(BuildContext context, HabitKind kind) {
  return kind == HabitKind.quit
      ? context.tr('Deixar hábito')
      : context.tr('Criar hábito');
}

List<String> habitWeekdayShortLabels(BuildContext context) => [
  context.tr('Seg'),
  context.tr('Ter'),
  context.tr('Qua'),
  context.tr('Qui'),
  context.tr('Sex'),
  context.tr('Sáb'),
  context.tr('Dom'),
];

String habitScheduleSummary(BuildContext context, Habit habit) {
  final labels = habitWeekdayShortLabels(context);
  final weekdays = habitWeekdaysFromMask(habit.weekdays);
  final daysLabel = weekdays.length == 7
      ? context.tr('Todos os dias')
      : weekdays.map((weekday) => labels[weekday - 1]).join(', ');
  final target = normalizeHabitWeeklyTarget(habit.weeklyTarget);
  final base = target != null
      ? context.tr('{count}x por semana', args: {'count': target})
      : daysLabel;
  final minutes = habit.reminderMinutes;
  if (minutes == null) {
    return base;
  }
  String two(int value) => value.toString().padLeft(2, '0');
  final time = '${two(minutes ~/ 60)}:${two(minutes % 60)}';
  final reminder = context.tr('lembrete às {time}', args: {'time': time});
  if (target != null && weekdays.length != 7) {
    return '$base · $reminder '
        '(${weekdays.map((weekday) => labels[weekday - 1]).join(', ')})';
  }
  return '$base · $reminder';
}

String habitConsistencyLabel(double? value) {
  if (value == null) {
    return '—';
  }
  return '${(value * 100).round()}%';
}

/// Short plan hint shown under the habit title: anchor and minimum action for
/// build habits, if-then plan first for quit habits.
String habitPlanHint(BuildContext context, Habit habit) {
  final kind = HabitKind.parse(habit.kind);
  final parts = <String>[];
  if (kind == HabitKind.quit) {
    if (habit.ifThenPlan.trim().isNotEmpty) {
      parts.add(habit.ifThenPlan.trim());
    } else if (habit.anchor.trim().isNotEmpty) {
      parts.add(habit.anchor.trim());
    } else if (habit.minimumAction.trim().isNotEmpty) {
      parts.add(habit.minimumAction.trim());
    }
    return parts.join(' · ');
  }
  if (habit.anchor.trim().isNotEmpty) {
    parts.add(habit.anchor.trim());
  }
  if (habit.minimumAction.trim().isNotEmpty) {
    parts.add(
      context.tr(
        'Mínimo: {action}',
        args: {'action': habit.minimumAction.trim()},
      ),
    );
  }
  return parts.join(' · ');
}

String habitCheckTooltip(BuildContext context, Habit habit, bool done) {
  final kind = HabitKind.parse(habit.kind);
  if (kind == HabitKind.quit) {
    return done
        ? context.tr('Desmarcar hoje')
        : context.tr('Marcar hoje sem repetir o hábito');
  }
  return done
      ? context.tr('Desmarcar hoje')
      : context.tr('Marcar como feito hoje');
}

Color habitStatusColor(BuildContext context, HabitDayStatus status) {
  final scheme = Theme.of(context).colorScheme;
  final palette = context.palette;
  return switch (status) {
    HabitDayStatus.done => scheme.primary,
    HabitDayStatus.missed => scheme.error.withValues(alpha: 0.65),
    HabitDayStatus.pending => scheme.primary.withValues(alpha: 0.35),
    HabitDayStatus.rest => palette.divider,
    HabitDayStatus.notStarted => palette.divider.withValues(alpha: 0.35),
  };
}

class HabitWeekDots extends StatelessWidget {
  const HabitWeekDots({super.key, required this.metrics, this.size = 8});

  final HabitMetrics metrics;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final mark in metrics.last7Days)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color:
                    mark.status == HabitDayStatus.pending ||
                        mark.status == HabitDayStatus.notStarted
                    ? Colors.transparent
                    : habitStatusColor(context, mark.status),
                border: Border.all(
                  color: habitStatusColor(context, mark.status),
                  width: 1.2,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Weekly quota progress: one dot per required check-in plus `done/target`.
class HabitQuotaProgress extends StatelessWidget {
  const HabitQuotaProgress({super.key, required this.metrics});

  final HabitMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final target = metrics.weeklyTarget;
    if (target == null) {
      return const SizedBox.shrink();
    }
    final done = metrics.currentWeekDone.clamp(0, target).toInt();
    final scheme = Theme.of(context).colorScheme;
    final palette = context.palette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < target; index++)
          Padding(
            padding: const EdgeInsets.only(right: 3),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: index < done ? scheme.primary : Colors.transparent,
                border: Border.all(
                  color: index < done
                      ? scheme.primary
                      : palette.inkMuted.withValues(alpha: 0.5),
                  width: 1.2,
                ),
              ),
            ),
          ),
        const SizedBox(width: 3),
        Text(
          context.tr(
            '{done}/{target} esta semana',
            args: {'done': done, 'target': target},
          ),
          style: context.texts.bodySmall?.copyWith(
            fontSize: 11,
            color: palette.inkMuted,
          ),
        ),
      ],
    );
  }
}

class HabitStreakBadge extends StatelessWidget {
  const HabitStreakBadge({
    super.key,
    required this.metrics,
    required this.isQuit,
  });

  final HabitMetrics metrics;
  final bool isQuit;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final streak = metrics.currentStreak;
    final String label;
    if (streak == 0) {
      label = context.tr('Sem sequência');
    } else if (metrics.isWeekly) {
      label = context.tr(
        '{count} semana(s) seguida(s)',
        args: {'count': streak},
      );
    } else if (isQuit) {
      label = context.tr('{count} dia(s) sem', args: {'count': streak});
    } else {
      label = context.tr('{count} dia(s) seguidos', args: {'count': streak});
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          streak > 0
              ? Icons.local_fire_department_outlined
              : Icons.local_fire_department_outlined,
          size: 13,
          color: streak > 0 ? palette.accent : palette.inkMuted,
        ),
        const SizedBox(width: 3),
        Text(
          label,
          style: context.texts.bodySmall?.copyWith(
            fontSize: 11,
            color: streak > 0 ? palette.ink : palette.inkMuted,
          ),
        ),
      ],
    );
  }
}

class HabitConsistencyText extends StatelessWidget {
  const HabitConsistencyText({super.key, required this.metrics});

  final HabitMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Text(
      context.tr(
        'Consistência 30d: {percent}',
        args: {'percent': habitConsistencyLabel(metrics.consistency30)},
      ),
      style: context.texts.bodySmall?.copyWith(
        fontSize: 11,
        color: palette.inkMuted,
      ),
    );
  }
}

class HabitNeverMissTwiceHint extends StatelessWidget {
  const HabitNeverMissTwiceHint({super.key});

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.lightbulb_outline, size: 14, color: palette.accent),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            context.tr(
              'Você falhou no último dia — faça a versão mínima hoje para não falhar duas vezes.',
            ),
            style: context.texts.bodySmall?.copyWith(
              fontSize: 11,
              color: palette.accent,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }
}

class HabitQuotaNudgeHint extends StatelessWidget {
  const HabitQuotaNudgeHint({super.key, required this.metrics});

  final HabitMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.lightbulb_outline, size: 14, color: palette.accent),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            context.tr(
              'Faltam {count} para a meta desta semana — restam {days} dia(s).',
              args: {
                'count': metrics.weeklyRemaining,
                'days': metrics.weeklyDaysLeft,
              },
            ),
            style: context.texts.bodySmall?.copyWith(
              fontSize: 11,
              color: palette.accent,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }
}

class HabitCheckButton extends StatelessWidget {
  const HabitCheckButton({
    super.key,
    required this.checked,
    required this.busy,
    required this.onPressed,
    required this.tooltip,
    this.size = 26,
  });

  final bool checked;
  final bool busy;
  final VoidCallback onPressed;
  final String tooltip;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        checked: checked,
        label: tooltip,
        child: SizedBox(
          width: 44,
          height: 44,
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: busy ? null : onPressed,
            child: Center(
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      checked
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked,
                      size: size,
                      color: checked
                          ? scheme.primary
                          : context.palette.inkMuted,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
