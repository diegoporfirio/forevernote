import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import '../../widgets/empty_state.dart';
import 'habit_editor_dialog.dart';
import 'habit_method_dialog.dart';
import 'habit_models.dart';
import 'habit_widgets.dart';

class HabitsManagerScreen extends ConsumerWidget {
  const HabitsManagerScreen({super.key});

  Future<void> _archive(
    BuildContext context,
    WidgetRef ref,
    Habit habit,
  ) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Arquivar hábito?'),
      message: context.tr(
        'Ele sai da página inicial, mas o histórico continua guardado no caderno.',
      ),
      confirmLabel: context.tr('Arquivar'),
      destructive: true,
    );
    if (!confirmed || !context.mounted) {
      return;
    }
    try {
      await ref.read(habitServiceProvider).archiveHabit(habit.id);
      if (context.mounted) {
        showAppSnack(context, context.tr('Hábito arquivado.'));
      }
    } catch (_) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível arquivar o hábito.'),
          error: true,
        );
      }
    }
  }

  Future<void> _reactivate(
    BuildContext context,
    WidgetRef ref,
    Habit habit,
  ) async {
    try {
      await ref
          .read(habitServiceProvider)
          .archiveHabit(habit.id, archived: false);
      if (context.mounted) {
        showAppSnack(context, context.tr('Hábito reativado.'));
      }
    } catch (_) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível reativar o hábito.'),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final habits = ref.watch(habitsProvider).value ?? const <Habit>[];
    final active = habits.where((row) => row.archivedAt == null).toList();
    final archived = habits.where((row) => row.archivedAt != null).toList();
    final enabled = ref.watch(habitsEnabledProvider).value ?? false;
    return Scaffold(
      key: const ValueKey('habits-manager-screen'),
      appBar: AppBar(
        leading: IconButton(
          tooltip: context.tr('Voltar'),
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          context.tr('Hábitos'),
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
        actions: [
          IconButton(
            tooltip: context.tr('Como funciona o método'),
            onPressed: () => showHabitMethodDialog(context),
            icon: const Icon(Icons.science_outlined, size: 20),
          ),
          const SizedBox(width: 6),
        ],
      ),
      floatingActionButton: enabled
          ? FloatingActionButton.extended(
              key: const ValueKey('habits-manager-add'),
              onPressed: () => showHabitEditorDialog(context, ref),
              icon: const Icon(Icons.add),
              label: Text(context.tr('Novo hábito')),
            )
          : null,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: habits.isEmpty
                ? EmptyState(
                    icon: Icons.fact_check_outlined,
                    title: context.tr('Nenhum hábito ainda'),
                    message: enabled
                        ? context.tr(
                            'Crie um hábito para acompanhar sua consistência na página inicial.',
                          )
                        : context.tr(
                            'Ative os hábitos em Configurações para começar.',
                          ),
                    action: enabled
                        ? FilledButton.icon(
                            onPressed: () =>
                                showHabitEditorDialog(context, ref),
                            icon: const Icon(Icons.add, size: 18),
                            label: Text(context.tr('Criar hábito')),
                          )
                        : null,
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 96),
                    children: [
                      if (active.isNotEmpty) ...[
                        _SectionLabel(
                          text: context.tr('Ativos'),
                          color: palette.inkMuted,
                        ),
                        for (final habit in active)
                          _HabitTile(
                            habit: habit,
                            onEdit: () => showHabitEditorDialog(
                              context,
                              ref,
                              habit: habit,
                            ),
                            onArchive: () => _archive(context, ref, habit),
                          ),
                      ],
                      if (archived.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _SectionLabel(
                          text: context.tr('Arquivados'),
                          color: palette.inkMuted,
                        ),
                        for (final habit in archived)
                          _HabitTile(
                            habit: habit,
                            archived: true,
                            onReactivate: () =>
                                _reactivate(context, ref, habit),
                          ),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8, top: 4),
      child: Text(
        text.toUpperCase(),
        style: context.texts.labelSmall?.copyWith(
          fontSize: 10,
          letterSpacing: 1.2,
          color: color,
        ),
      ),
    );
  }
}

class _HabitTile extends StatelessWidget {
  const _HabitTile({
    required this.habit,
    this.archived = false,
    this.onEdit,
    this.onArchive,
    this.onReactivate,
  });

  final Habit habit;
  final bool archived;
  final VoidCallback? onEdit;
  final VoidCallback? onArchive;
  final VoidCallback? onReactivate;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final kind = HabitKind.parse(habit.kind);
    final plan = habitPlanHint(context, habit);
    final subtitleParts = [
      habitKindLabel(context, kind),
      habitScheduleSummary(context, habit),
      if (plan.isNotEmpty) plan,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: palette.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: palette.divider),
        ),
        child: ListTile(
          key: ValueKey('habit-tile-${habit.id}'),
          contentPadding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
          leading: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: palette.surfaceMuted,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.divider),
            ),
            child: Icon(
              kind == HabitKind.quit
                  ? Icons.do_not_disturb_alt_outlined
                  : Icons.add_task_rounded,
              size: 18,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
          title: Text(
            habit.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            subtitleParts.join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.texts.bodySmall?.copyWith(
              color: palette.inkMuted,
              height: 1.35,
            ),
          ),
          onTap: archived ? null : onEdit,
          trailing: archived
              ? TextButton(
                  onPressed: onReactivate,
                  child: Text(context.tr('Reativar')),
                )
              : PopupMenuButton<String>(
                  tooltip: context.tr('Ações do hábito'),
                  onSelected: (value) {
                    if (value == 'edit') {
                      onEdit?.call();
                    } else if (value == 'archive') {
                      onArchive?.call();
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'edit',
                      child: Text(context.tr('Editar hábito')),
                    ),
                    PopupMenuItem(
                      value: 'archive',
                      child: Text(context.tr('Arquivar hábito')),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
