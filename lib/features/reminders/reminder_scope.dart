import 'dart:async';

import 'package:drift/drift.dart' show TableUpdate;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../security/vault_controller.dart';
import '../../services/service_providers.dart';
import '../notes/notes_providers.dart';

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
  Timer? _dueTimer;
  StreamSubscription<Set<TableUpdate>>? _reminderUpdates;
  StreamSubscription<int>? _noteTaps;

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
    _stopRuntime();
    _lifecycle.dispose();
    super.dispose();
  }

  void _stopRuntime() {
    _dueTimer?.cancel();
    _dueTimer = null;
    _reminderUpdates?.cancel();
    _reminderUpdates = null;
    _noteTaps?.cancel();
    _noteTaps = null;
  }

  Future<void> _initialize() async {
    if (_initializing || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    _initializing = true;
    _subscribeNoteTaps();
    _subscribeReminderUpdates();
    try {
      await ref.read(reminderServiceProvider).initialize();
      await _checkDue();
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Reminder initialization failed: $error');
      }
    } finally {
      _initializing = false;
    }
  }

  void _subscribeNoteTaps() {
    _noteTaps ??= ref
        .read(reminderServiceProvider)
        .scheduler
        .noteTapNoteIds
        .listen(_handleNoteTap);
  }

  void _subscribeReminderUpdates() {
    final database = ref.read(databaseProvider);
    _reminderUpdates ??= database.tableUpdates().listen((updates) {
      if (updates.any(
        (update) => update.table == database.reminders.actualTableName,
      )) {
        _checkDue();
      }
    });
  }

  void _handleNoteTap(int noteId) {
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    ref.read(selectedNoteIdProvider.notifier).select(noteId);
    context.go('/note/$noteId');
  }

  Future<void> _refreshNextDue() async {
    _dueTimer?.cancel();
    _dueTimer = null;
    if (!mounted || !ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    final service = ref.read(reminderServiceProvider);
    final delay = await service.nextPendingDelay(service.now());
    if (!mounted || delay == null) {
      return;
    }
    final safeDelay = delay < const Duration(milliseconds: 250)
        ? const Duration(milliseconds: 250)
        : delay;
    _dueTimer = Timer(safeDelay, () {
      if (mounted) {
        _checkDue();
      }
    });
  }

  Future<void> _checkDue() async {
    if (_showing || !mounted) {
      return;
    }
    if (!ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    final due = await ref.read(reminderServiceProvider).dueNow();
    if (!mounted) {
      return;
    }
    if (due.isEmpty) {
      await _refreshNextDue();
      return;
    }
    _showing = true;
    try {
      final entries = <_DueReminder>[];
      for (final reminder in due) {
        final note = await ref.read(databaseProvider).getNote(reminder.noteId);
        if (note != null) {
          entries.add(_DueReminder(reminder: reminder, note: note));
        }
      }
      if (entries.isEmpty || !mounted) {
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
    } finally {
      _showing = false;
      if (mounted) {
        await _refreshNextDue();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _initialize();
        } else {
          _stopRuntime();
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
