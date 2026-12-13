import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../security/vault_controller.dart';
import '../../services/service_providers.dart';

/// Initializes reminders after the vault unlocks and shows due reminders.
class ReminderScope extends ConsumerStatefulWidget {
  const ReminderScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ReminderScope> createState() => _ReminderScopeState();
}

class _ReminderScopeState extends ConsumerState<ReminderScope> {
  late final AppLifecycleListener _lifecycle;
  bool _initializing = false;
  bool _showing = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onStateChange: (state) {
        if (state == AppLifecycleState.resumed) {
          _checkDue();
        }
      },
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initialize();
      }
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    if (_initializing || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    _initializing = true;
    try {
      await ref.read(reminderServiceProvider).initialize();
      await _checkDue();
    } finally {
      _initializing = false;
    }
  }

  Future<void> _checkDue() async {
    if (_showing || !mounted) {
      return;
    }
    if (!ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    final due = await ref.read(reminderServiceProvider).dueNow();
    if (due.isEmpty || !mounted) {
      return;
    }
    _showing = true;
    final entries = <_DueReminder>[];
    for (final reminder in due) {
      final note = await ref.read(databaseProvider).getNote(reminder.noteId);
      if (note != null) {
        entries.add(_DueReminder(reminder: reminder, note: note));
      }
    }
    if (entries.isEmpty || !mounted) {
      _showing = false;
      return;
    }
    final complete = await showDialog<bool>(
      context: context,
      builder: (context) => _DueRemindersDialog(entries: entries),
    );
    if (complete == true) {
      for (final entry in entries) {
        await ref.read(reminderServiceProvider).complete(entry.reminder);
      }
    }
    _showing = false;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _initialize();
        }
      },
    );
    return widget.child;
  }
}

class _DueReminder {
  const _DueReminder({required this.reminder, required this.note});

  final Reminder reminder;
  final Note note;
}

class _DueRemindersDialog extends StatelessWidget {
  const _DueRemindersDialog({required this.entries});

  final List<_DueReminder> entries;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      title: Text(context.tr('Lembretes vencidos')),
      content: SizedBox(
        width: 520,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 420),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: entries.length,
            separatorBuilder: (context, index) =>
                Divider(height: 1, color: palette.divider),
            itemBuilder: (context, index) {
              final entry = entries[index];
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.notifications_active_outlined,
                  color: Theme.of(context).colorScheme.primary,
                ),
                title: Text(
                  entry.note.title.trim().isEmpty
                      ? context.tr('Sem título')
                      : entry.note.title,
                ),
                subtitle: Text(
                  [
                    if (entry.reminder.message.trim().isNotEmpty)
                      entry.reminder.message,
                    formatFullDate(entry.reminder.remindAt),
                  ].join(' • '),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
              );
            },
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.tr('Fechar')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(context.tr('Concluir todos')),
        ),
      ],
    );
  }
}
