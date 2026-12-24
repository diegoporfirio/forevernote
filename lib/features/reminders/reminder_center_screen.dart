import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../services/service_providers.dart';
import '../../widgets/dialogs.dart';
import '../home/home_providers.dart';
import '../notes/notes_providers.dart';
import '../notes/reminder_dialog.dart';

class ReminderCenterScreen extends ConsumerWidget {
  const ReminderCenterScreen({super.key});

  Future<void> _complete(
    BuildContext context,
    WidgetRef ref,
    Reminder reminder,
  ) async {
    try {
      await ref.read(reminderServiceProvider).complete(reminder);
      if (context.mounted) {
        showAppSnack(
          context,
          reminder.recurrence == 'none'
              ? context.tr('Lembrete concluído.')
              : context.tr('Próximo lembrete recorrente agendado.'),
        );
      }
    } catch (error) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível concluir o lembrete: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _delete(
    BuildContext context,
    WidgetRef ref,
    Reminder reminder,
  ) async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Excluir lembrete?'),
      message: context.tr('O lembrete será removido desta nota.'),
      confirmLabel: context.tr('Excluir'),
      destructive: true,
    );
    if (!confirmed) {
      return;
    }
    try {
      await ref.read(reminderServiceProvider).delete(reminder);
    } catch (error) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
      return;
    }
    if (context.mounted) {
      showAppSnack(context, context.tr('Lembrete excluído.'));
    }
  }

  Future<void> _snooze(
    BuildContext context,
    WidgetRef ref,
    Reminder reminder,
    String noteTitle,
    Duration duration,
  ) async {
    try {
      await ref
          .read(reminderServiceProvider)
          .snooze(reminder, duration: duration, noteTitle: noteTitle);
      if (context.mounted) {
        showAppSnack(context, context.tr('Lembrete adiado.'));
      }
    } catch (error) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível adiar o lembrete: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  Future<void> _snoozeTomorrow(
    BuildContext context,
    WidgetRef ref,
    Reminder reminder,
    String noteTitle,
  ) async {
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1, 9);
    try {
      await ref
          .read(reminderServiceProvider)
          .update(
            reminder: reminder,
            remindAt: tomorrow,
            message: reminder.message,
            noteTitle: noteTitle,
            recurrence: reminder.recurrence,
          );
      if (context.mounted) {
        showAppSnack(context, context.tr('Lembrete adiado.'));
      }
    } catch (error) {
      if (context.mounted) {
        showAppSnack(
          context,
          context.tr(
            'Não foi possível adiar o lembrete: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final reminders =
        ref.watch(allRemindersProvider).value ?? const <Reminder>[];
    final service = ref.watch(reminderServiceProvider);
    final now = DateTime.now();
    final pending = reminders
        .where((reminder) => !reminder.done)
        .toList(growable: false);
    final overdue = pending
        .where((reminder) => !reminder.remindAt.isAfter(now))
        .toList(growable: false);
    final upcoming = pending
        .where((reminder) => reminder.remindAt.isAfter(now))
        .toList(growable: false);

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: context.tr('Voltar'),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          context.tr('Central de lembretes'),
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
              children: [
                Container(
                  key: const ValueKey('reminder-capability'),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.divider),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        service.supportsBackgroundScheduling
                            ? Icons.notifications_active_outlined
                            : Icons.notifications_off_outlined,
                        size: 19,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          service.supportsBackgroundScheduling
                              ? context.tr(
                                  'Este aparelho agenda notificações do sistema; os lembretes aparecem mesmo com o app fechado quando a permissão está ativa.',
                                )
                              : context.tr(
                                  'Neste navegador os lembretes aparecem apenas com o app aberto. Notificações com o app fechado não são suportadas.',
                                ),
                          style: context.texts.bodySmall?.copyWith(
                            color: palette.inkMuted,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (pending.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 40),
                    child: Column(
                      children: [
                        Icon(
                          Icons.notifications_none_outlined,
                          size: 42,
                          color: palette.inkMuted,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          context.tr('Nenhum lembrete pendente'),
                          style: context.texts.titleMedium,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          context.tr(
                            'Crie um lembrete no editor de uma nota para vê-lo aqui.',
                          ),
                          textAlign: TextAlign.center,
                          style: context.texts.bodySmall?.copyWith(
                            color: palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (overdue.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _SectionTitle(
                    label: context.tr('Vencidos'),
                    count: overdue.length,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  for (final reminder in overdue)
                    _ReminderCenterTile(
                      reminder: reminder,
                      overdue: true,
                      onComplete: () => _complete(context, ref, reminder),
                      onDelete: () => _delete(context, ref, reminder),
                      onSnooze: (noteTitle) => _snooze(
                        context,
                        ref,
                        reminder,
                        noteTitle,
                        const Duration(minutes: 10),
                      ),
                      onSnoozeHour: (noteTitle) => _snooze(
                        context,
                        ref,
                        reminder,
                        noteTitle,
                        const Duration(hours: 1),
                      ),
                      onSnoozeTomorrow: (noteTitle) =>
                          _snoozeTomorrow(context, ref, reminder, noteTitle),
                    ),
                ],
                if (upcoming.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  _SectionTitle(
                    label: context.tr('Próximos'),
                    count: upcoming.length,
                  ),
                  for (final reminder in upcoming)
                    _ReminderCenterTile(
                      reminder: reminder,
                      overdue: false,
                      onComplete: () => _complete(context, ref, reminder),
                      onDelete: () => _delete(context, ref, reminder),
                      onSnooze: (noteTitle) => _snooze(
                        context,
                        ref,
                        reminder,
                        noteTitle,
                        const Duration(minutes: 10),
                      ),
                      onSnoozeHour: (noteTitle) => _snooze(
                        context,
                        ref,
                        reminder,
                        noteTitle,
                        const Duration(hours: 1),
                      ),
                      onSnoozeTomorrow: (noteTitle) =>
                          _snoozeTomorrow(context, ref, reminder, noteTitle),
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

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.label, required this.count, this.color});

  final String label;
  final int count;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
      child: Text(
        '$label ($count)',
        style: context.texts.labelLarge?.copyWith(
          color: color ?? palette.inkMuted,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

class _ReminderCenterTile extends ConsumerWidget {
  const _ReminderCenterTile({
    required this.reminder,
    required this.overdue,
    required this.onComplete,
    required this.onDelete,
    required this.onSnooze,
    required this.onSnoozeHour,
    required this.onSnoozeTomorrow,
  });

  final Reminder reminder;
  final bool overdue;
  final VoidCallback onComplete;
  final VoidCallback onDelete;
  final ValueChanged<String> onSnooze;
  final ValueChanged<String> onSnoozeHour;
  final ValueChanged<String> onSnoozeTomorrow;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final note = ref.watch(noteByIdProvider(reminder.noteId)).value;
    final title = note == null || note.title.trim().isEmpty
        ? context.tr('Sem título')
        : note.title;
    final recurrence = reminder.recurrence;
    final subtitleParts = <String>[
      formatFullDate(reminder.remindAt),
      if (recurrence != 'none') reminderRecurrenceLabel(context, recurrence),
      if (reminder.message.trim().isNotEmpty) reminder.message.trim(),
    ];
    void openNote() {
      ref.read(homeVisibleProvider.notifier).hideHome();
      ref.read(selectedNoteIdProvider.notifier).select(reminder.noteId);
      final wide = MediaQuery.sizeOf(context).width >= 760;
      context.go(wide ? '/' : '/note/${reminder.noteId}');
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Material(
        color: palette.surface,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: overdue
                  ? Theme.of(context).colorScheme.error.withValues(alpha: 0.35)
                  : palette.divider,
            ),
          ),
          child: ListTile(
            onTap: openNote,
            contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
            leading: Icon(
              overdue
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_outlined,
              color: overdue
                  ? Theme.of(context).colorScheme.error
                  : Theme.of(context).colorScheme.primary,
            ),
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.texts.titleSmall,
            ),
            subtitle: Text(
              subtitleParts.join(' • '),
              style: context.texts.bodySmall?.copyWith(color: palette.inkMuted),
            ),
            trailing: PopupMenuButton<String>(
              tooltip: context.tr('Ações do lembrete'),
              onSelected: (value) {
                switch (value) {
                  case 'open':
                    openNote();
                  case 'edit':
                    showEditReminderDialog(context, ref, reminder, title);
                  case 'snooze10':
                    onSnooze(title);
                  case 'snooze60':
                    onSnoozeHour(title);
                  case 'tomorrow':
                    onSnoozeTomorrow(title);
                  case 'complete':
                    onComplete();
                  case 'delete':
                    onDelete();
                }
              },
              itemBuilder: (context) => [
                PopupMenuItem(
                  value: 'open',
                  child: Text(context.tr('Abrir nota')),
                ),
                PopupMenuItem(
                  value: 'edit',
                  child: Text(context.tr('Editar lembrete')),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'complete',
                  child: Text(context.tr('Concluir')),
                ),
                PopupMenuItem(
                  value: 'snooze10',
                  child: Text(context.tr('Adiar 10 minutos')),
                ),
                PopupMenuItem(
                  value: 'snooze60',
                  child: Text(context.tr('Adiar 1 hora')),
                ),
                PopupMenuItem(
                  value: 'tomorrow',
                  child: Text(context.tr('Adiar para amanhã')),
                ),
                const PopupMenuDivider(),
                PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    context.tr('Excluir'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
