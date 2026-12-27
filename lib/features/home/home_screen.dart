import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../widgets/dialogs.dart';
import '../backup/sync_status_widgets.dart';
import '../habits/habit_home_card.dart';
import '../notes/notes_actions.dart';
import '../notes/quick_switcher_dialog.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({
    super.key,
    this.showSidebarButton = false,
    this.onOpenSidebar,
  });

  final bool showSidebarButton;
  final VoidCallback? onOpenSidebar;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  void _openNote(int noteId) {
    ref.read(homeVisibleProvider.notifier).hideHome();
    ref.read(selectedNoteIdProvider.notifier).select(noteId);
    if (MediaQuery.sizeOf(context).width < 760) {
      unawaited(context.push('/note/$noteId'));
    }
  }

  void _openAllNotes() {
    ref.read(notesFilterProvider.notifier).showAll();
    ref.read(homeVisibleProvider.notifier).hideHome();
  }

  void _openBackup() {
    unawaited(context.push('/backup'));
  }

  void _openReminders() {
    unawaited(context.push('/reminders'));
  }

  String _greeting(BuildContext context) {
    final hour = DateTime.now().hour;
    if (hour < 12) {
      return context.tr('Bom dia');
    }
    if (hour < 18) {
      return context.tr('Boa tarde');
    }
    return context.tr('Boa noite');
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tasks = ref.watch(homeTasksProvider).value ?? const <HomeTask>[];
    final reminders =
        ref.watch(allRemindersProvider).value ?? const <Reminder>[];
    final recent = ref.watch(homeRecentNotesProvider).value ?? const <Note>[];
    final now = DateTime.now();
    final pendingReminders =
        reminders.where((reminder) => !reminder.done).toList(growable: false)
          ..sort((a, b) {
            final aOverdue = !a.remindAt.isAfter(now);
            final bOverdue = !b.remindAt.isAfter(now);
            if (aOverdue != bOverdue) {
              return aOverdue ? -1 : 1;
            }
            return a.remindAt.compareTo(b.remindAt);
          });

    return Container(
      key: const ValueKey('home-screen'),
      color: palette.paper,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final horizontalPadding = width >= 900 ? 40.0 : 20.0;
            return SingleChildScrollView(
              key: const ValueKey('home-scroll'),
              padding: EdgeInsets.fromLTRB(
                horizontalPadding,
                20,
                horizontalPadding,
                40,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1040),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.showSidebarButton)
                            Padding(
                              padding: const EdgeInsets.only(right: 4, top: 2),
                              child: IconButton(
                                tooltip: context.tr('Menu'),
                                onPressed: widget.onOpenSidebar,
                                icon: const Icon(Icons.menu, size: 21),
                              ),
                            ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _greeting(context),
                                  style: context.texts.labelLarge?.copyWith(
                                    color: palette.accent,
                                    fontSize: 12,
                                    letterSpacing: 0.6,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  formatHomeDate(DateTime.now()),
                                  style: context.texts.headlineMedium?.copyWith(
                                    fontSize: width < 520 ? 24 : 30,
                                    height: 1.15,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: context.tr('Ir para a nota'),
                            onPressed: () =>
                                showQuickSwitcherDialog(context, ref),
                            icon: const Icon(Icons.search, size: 20),
                          ),
                          IconButton(
                            tooltip: context.tr('Nova nota'),
                            onPressed: () => createNewNote(ref, context),
                            icon: const Icon(
                              Icons.add_circle_outline,
                              size: 22,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      const _HomeHabitsSlot(),
                      _QuickNoteCard(onOpenNote: _openNote),
                      const SizedBox(height: 18),
                      _buildStats(
                        context,
                        maxWidth: width,
                        onOpenAllNotes: _openAllNotes,
                        onOpenBackup: _openBackup,
                      ),
                      if (tasks.isNotEmpty || pendingReminders.isNotEmpty) ...[
                        const SizedBox(height: 18),
                        LayoutBuilder(
                          builder: (context, sectionConstraints) {
                            final showTasks = tasks.isNotEmpty;
                            final showReminders = pendingReminders.isNotEmpty;
                            final twoColumns =
                                showTasks &&
                                showReminders &&
                                sectionConstraints.maxWidth >= 700;
                            final tasksCard = _TasksCard(
                              tasks: tasks,
                              onOpenNote: _openNote,
                            );
                            final remindersCard = _RemindersCard(
                              reminders: pendingReminders.take(3).toList(),
                              totalCount: pendingReminders.length,
                              onOpenNote: _openNote,
                              onOpenAll: _openReminders,
                            );
                            if (twoColumns) {
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(child: tasksCard),
                                  const SizedBox(width: 16),
                                  Expanded(child: remindersCard),
                                ],
                              );
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (showTasks) tasksCard,
                                if (showTasks && showReminders)
                                  const SizedBox(height: 16),
                                if (showReminders) remindersCard,
                              ],
                            );
                          },
                        ),
                      ],
                      if (recent.isNotEmpty) ...[
                        const SizedBox(height: 28),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                context.tr('Recentes'),
                                style: context.texts.titleLarge?.copyWith(
                                  fontSize: 20,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: _openAllNotes,
                              child: Text(context.tr('Todas as notas')),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        LayoutBuilder(
                          builder: (context, recentConstraints) {
                            final twoColumns =
                                recentConstraints.maxWidth >= 640;
                            final cardWidth = twoColumns
                                ? (recentConstraints.maxWidth - 12) / 2
                                : recentConstraints.maxWidth;
                            return Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              children: [
                                for (final note in recent)
                                  SizedBox(
                                    width: cardWidth,
                                    child: _RecentNoteCard(
                                      note: note,
                                      onTap: () => _openNote(note.id),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStats(
    BuildContext context, {
    required double maxWidth,
    required VoidCallback onOpenAllNotes,
    required VoidCallback onOpenBackup,
  }) {
    final noteCount = ref.watch(homeNoteCountProvider).value ?? 0;
    final backup = ref.watch(backupControllerProvider);
    final totalBackupBytes = backup.spaceSnapshotBytes + backup.spaceDeltaBytes;
    final backupValue = backup.connected
        ? (totalBackupBytes > 0
              ? formatBytes(totalBackupBytes)
              : context.tr('Nenhum backup ainda'))
        : context.tr('Somente local');
    final backupHint = backup.connected && backup.lastBackupAt != null
        ? context.tr(
            'Último: {time}',
            args: {'time': formatNoteTimestamp(backup.lastBackupAt!)},
          )
        : null;
    final items = [
      _StatItem(
        key: const ValueKey('home-stat-notes'),
        icon: Icons.notes_outlined,
        label: noteCount == 1 ? context.tr('Nota') : context.tr('Notas'),
        value: '$noteCount',
        onTap: onOpenAllNotes,
      ),
      _StatItem(
        key: const ValueKey('home-stat-backup'),
        icon: backup.connected
            ? Icons.cloud_done_outlined
            : Icons.cloud_off_outlined,
        label: context.tr('Backup'),
        value: backupValue,
        hint: backupHint,
        onTap: onOpenBackup,
      ),
      _StatItem(
        key: const ValueKey('home-stat-sync'),
        icon: Icons.sync_outlined,
        label: context.tr('Sincronização'),
        content: const Align(
          alignment: Alignment.centerLeft,
          child: SyncStatusChip(compact: true),
        ),
        onTap: onOpenBackup,
      ),
    ];
    if (maxWidth >= 620) {
      return Card(
        child: IntrinsicHeight(
          child: Row(
            children: [
              Expanded(child: items[0]),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: context.palette.divider,
              ),
              Expanded(child: items[1]),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: context.palette.divider,
              ),
              Expanded(child: items[2]),
            ],
          ),
        ),
      );
    }
    final divider = Divider(
      height: 1,
      thickness: 1,
      color: context.palette.divider,
    );
    return Card(
      child: Column(children: [items[0], divider, items[1], divider, items[2]]),
    );
  }
}

class _HomeHabitsSlot extends ConsumerWidget {
  const _HomeHabitsSlot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(habitsEnabledProvider).value ?? false;
    if (!enabled) {
      return const SizedBox.shrink();
    }
    return const Padding(
      padding: EdgeInsets.only(bottom: 18),
      child: HabitHomeCard(),
    );
  }
}

class _QuickNoteCard extends ConsumerStatefulWidget {
  const _QuickNoteCard({required this.onOpenNote});

  final ValueChanged<int> onOpenNote;

  @override
  ConsumerState<_QuickNoteCard> createState() => _QuickNoteCardState();
}

class _QuickNoteCardState extends ConsumerState<_QuickNoteCard> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _saveShortcut() {
    unawaited(_save());
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    final text = _controller.text.trim();
    if (text.isEmpty) {
      return;
    }
    setState(() => _saving = true);
    try {
      final id = await ref
          .read(quickCaptureServiceProvider)
          .capture(text: text);
      if (!mounted) {
        return;
      }
      _controller.clear();
      setState(() => _saving = false);
      _focusNode.requestFocus();
      showAppSnack(
        context,
        context.tr('Nota rápida criada.'),
        actionLabel: context.tr('Abrir'),
        onAction: () {
          if (mounted) {
            widget.onOpenNote(id);
          }
        },
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() => _saving = false);
      showAppSnack(
        context,
        context.tr('Não foi possível salvar a nota rápida.'),
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true):
            _saveShortcut,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true):
            _saveShortcut,
      },
      child: Card(
        key: const ValueKey('home-quick-note'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.edit_note_outlined,
                    size: 19,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    context.tr('Nota rápida'),
                    style: context.texts.labelLarge?.copyWith(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('home-quick-note-field'),
                controller: _controller,
                focusNode: _focusNode,
                enabled: !_saving,
                minLines: 2,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: context.tr('O que você quer lembrar?'),
                  filled: true,
                  fillColor: palette.surfaceMuted.withValues(alpha: 0.55),
                ),
              ),
              const SizedBox(height: 10),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (context, value, _) {
                  final canSave = !_saving && value.text.trim().isNotEmpty;
                  return Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.icon(
                      key: const ValueKey('home-quick-note-save'),
                      onPressed: canSave ? _saveShortcut : null,
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bolt_outlined, size: 18),
                      label: Text(context.tr('Salvar nota')),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatItem extends StatelessWidget {
  const _StatItem({
    super.key,
    required this.icon,
    required this.label,
    this.value,
    this.content,
    this.hint,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final String? value;
  final Widget? content;
  final String? hint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final body = Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: palette.inkMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    fontSize: 11.5,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 4),
                if (content != null)
                  content!
                else
                  Text(
                    value ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.titleMedium?.copyWith(fontSize: 15.5),
                  ),
                if (hint != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    hint!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
    if (onTap == null) {
      return body;
    }
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: body,
    );
  }
}

class _TasksCard extends ConsumerStatefulWidget {
  const _TasksCard({required this.tasks, required this.onOpenNote});

  final List<HomeTask> tasks;
  final ValueChanged<int> onOpenNote;

  @override
  ConsumerState<_TasksCard> createState() => _TasksCardState();
}

class _TasksCardState extends ConsumerState<_TasksCard> {
  static const int _collapsedCount = 5;
  final Set<String> _busy = <String>{};
  bool _expanded = false;

  Future<void> _complete(HomeTask task) async {
    final key = '${task.noteId}:${task.lineIndex}';
    if (_busy.contains(key)) {
      return;
    }
    setState(() => _busy.add(key));
    try {
      final done = await ref
          .read(homeChecklistServiceProvider)
          .completeTask(task);
      if (!done && mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível atualizar a tarefa.'),
          error: true,
        );
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          context.tr('Não foi possível atualizar a tarefa.'),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy.remove(key));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final tasks = widget.tasks;
    final visible = _expanded
        ? tasks
        : tasks.take(_collapsedCount).toList(growable: false);
    return Card(
      key: const ValueKey('home-tasks-card'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.checklist_rounded,
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Text(
                  context.tr('Tarefas'),
                  style: context.texts.labelLarge?.copyWith(
                    color: palette.inkMuted,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final task in visible)
              _TaskRow(
                key: ValueKey('home-task-${task.noteId}-${task.lineIndex}'),
                task: task,
                busy: _busy.contains('${task.noteId}:${task.lineIndex}'),
                onComplete: () => _complete(task),
                onOpenNote: () => widget.onOpenNote(task.noteId),
              ),
            if (tasks.length > _collapsedCount)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Text(
                    _expanded
                        ? context.tr('Mostrar menos')
                        : context.tr(
                            'Ver todas ({count})',
                            args: {'count': tasks.length},
                          ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.task,
    required this.busy,
    required this.onComplete,
    required this.onOpenNote,
  });

  final HomeTask task;
  final bool busy;
  final VoidCallback onComplete;
  final VoidCallback onOpenNote;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 44,
          height: 44,
          child: Checkbox(
            key: ValueKey(
              'home-task-checkbox-${task.noteId}-${task.lineIndex}',
            ),
            value: false,
            onChanged: busy ? null : (_) => onComplete(),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: InkWell(
            onTap: onOpenNote,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodyMedium?.copyWith(height: 1.3),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    task.noteTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _RemindersCard extends ConsumerWidget {
  const _RemindersCard({
    required this.reminders,
    required this.totalCount,
    required this.onOpenNote,
    required this.onOpenAll,
  });

  final List<Reminder> reminders;
  final int totalCount;
  final ValueChanged<int> onOpenNote;
  final VoidCallback onOpenAll;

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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final now = DateTime.now();
    return Card(
      key: const ValueKey('home-reminders-card'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.notifications_none_outlined,
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    context.tr('Lembretes'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.labelLarge?.copyWith(
                      color: palette.inkMuted,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: onOpenAll,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 36),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                  ),
                  child: Text(
                    context.tr(
                      'Ver todos ({count})',
                      args: {'count': totalCount},
                    ),
                  ),
                ),
              ],
            ),
            for (final reminder in reminders)
              _ReminderRow(
                key: ValueKey('home-reminder-${reminder.id}'),
                reminder: reminder,
                overdue: !reminder.remindAt.isAfter(now),
                onOpenNote: () => onOpenNote(reminder.noteId),
                onComplete: () => _complete(context, ref, reminder),
              ),
          ],
        ),
      ),
    );
  }
}

class _ReminderRow extends ConsumerWidget {
  const _ReminderRow({
    super.key,
    required this.reminder,
    required this.overdue,
    required this.onOpenNote,
    required this.onComplete,
  });

  final Reminder reminder;
  final bool overdue;
  final VoidCallback onOpenNote;
  final VoidCallback onComplete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final note = ref.watch(noteByIdProvider(reminder.noteId)).value;
    final title = note == null || note.title.trim().isEmpty
        ? context.tr('Sem título')
        : note.title.trim();
    final subtitleParts = <String>[
      if (overdue) context.tr('Vencido'),
      formatReminderDue(reminder.remindAt),
      if (reminder.message.trim().isNotEmpty) reminder.message.trim(),
    ];
    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: onOpenNote,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
              child: Row(
                children: [
                  Icon(
                    overdue
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_outlined,
                    size: 18,
                    color: overdue
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitleParts.join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.bodySmall?.copyWith(
                            color: overdue
                                ? Theme.of(context).colorScheme.error
                                : palette.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        IconButton(
          tooltip: context.tr('Concluir'),
          onPressed: onComplete,
          icon: const Icon(Icons.check_circle_outline_rounded, size: 19),
        ),
      ],
    );
  }
}

class _RecentNoteCard extends StatelessWidget {
  const _RecentNoteCard({required this.note, required this.onTap});

  final Note note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final title = note.title.trim().isEmpty
        ? context.tr('Sem título')
        : note.title.trim();
    final preview = notePreview(note.plainText, maxLength: 110);
    return Card(
      key: ValueKey('home-recent-${note.id}'),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.titleMedium?.copyWith(
                        fontFamily: 'Lora',
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                  ),
                  if (note.isPinned)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Icon(
                        Icons.push_pin_outlined,
                        size: 14,
                        color: palette.inkMuted,
                      ),
                    ),
                ],
              ),
              if (preview.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                    height: 1.4,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                formatNoteTimestamp(note.updatedAt),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
