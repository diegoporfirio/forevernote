import 'package:flutter/material.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';

class ReminderBanner extends StatelessWidget {
  const ReminderBanner({
    super.key,
    required this.reminder,
    required this.onDone,
    required this.onDelete,
  });

  final Reminder reminder;
  final ValueChanged<Reminder> onDone;
  final ValueChanged<Reminder> onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      margin: const EdgeInsets.fromLTRB(32, 0, 32, 8),
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.divider),
      ),
      child: Row(
        children: [
          Icon(
            Icons.notifications_active_outlined,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  formatFullDate(reminder.remindAt),
                  style: context.texts.labelMedium,
                ),
                if (reminder.message.trim().isNotEmpty)
                  Text(
                    reminder.message,
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                    ),
                  ),
              ],
            ),
          ),
          TextButton(
            onPressed: () => onDone(reminder),
            child: Text(context.tr('Concluir')),
          ),
          IconButton(
            tooltip: context.tr('Remover lembrete'),
            onPressed: () => onDelete(reminder),
            icon: const Icon(Icons.close, size: 16),
          ),
        ],
      ),
    );
  }
}
