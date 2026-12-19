import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../l10n/app_strings.dart';
import '../../services/service_providers.dart';
import '../../widgets/dialogs.dart';

Future<void> showReminderDialog(
  BuildContext context,
  WidgetRef ref,
  Note note,
) async {
  await showDialog<void>(
    context: context,
    builder: (context) => _ReminderDialog(note: note),
  );
}

class _ReminderDialog extends ConsumerStatefulWidget {
  const _ReminderDialog({required this.note});

  final Note note;

  @override
  ConsumerState<_ReminderDialog> createState() => _ReminderDialogState();
}

class _ReminderDialogState extends ConsumerState<_ReminderDialog> {
  late DateTime _when;
  final _message = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _when = DateTime(now.year, now.month, now.day, now.hour + 1, now.minute);
    if (_when.isBefore(now)) {
      _when = now.add(const Duration(hours: 1));
    }
  }

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _when,
      firstDate: now,
      lastDate: now.add(const Duration(days: 3650)),
    );
    if (date == null || !mounted) {
      return;
    }
    setState(() {
      _when = DateTime(
        date.year,
        date.month,
        date.day,
        _when.hour,
        _when.minute,
      );
    });
  }

  Future<void> _pickTime() async {
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_when),
    );
    if (time == null || !mounted) {
      return;
    }
    setState(() {
      _when = DateTime(
        _when.year,
        _when.month,
        _when.day,
        time.hour,
        time.minute,
      );
    });
  }

  Future<void> _save() async {
    if (!_when.isAfter(DateTime.now())) {
      setState(() => _error = context.tr('Escolha uma data futura.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(reminderServiceProvider)
          .create(
            noteId: widget.note.id,
            remindAt: _when,
            noteTitle: widget.note.title,
            message: _message.text.trim(),
          );
      if (mounted) {
        Navigator.of(context).pop();
        showAppSnack(context, context.tr('Lembrete criado.'));
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = AppStrings.tr(
            'Não foi possível criar o lembrete: {error}',
            args: {'error': error},
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final supportsBackground = ref
        .watch(reminderServiceProvider)
        .supportsBackgroundScheduling;
    return AlertDialog(
      title: Text(context.tr('Adicionar lembrete')),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              supportsBackground
                  ? context.tr(
                      'O aviso aparece no aparelho mesmo com o app fechado, quando as notificações estiverem permitidas.',
                    )
                  : context.tr(
                      'No navegador, os lembretes aparecem apenas enquanto o app estiver aberto. Notificações com o app fechado não são suportadas.',
                    ),
              style: context.texts.bodySmall?.copyWith(
                color: palette.inkMuted,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _pickDate,
                    icon: const Icon(Icons.calendar_today_outlined, size: 17),
                    label: Text(formatFullDate(_when)),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _busy ? null : _pickTime,
                  child: Text(
                    '${_when.hour.toString().padLeft(2, '0')}:'
                    '${_when.minute.toString().padLeft(2, '0')}',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _message,
              enabled: !_busy,
              maxLines: 2,
              decoration: InputDecoration(
                labelText: context.tr('Mensagem (opcional)'),
                hintText: context.tr('Ex.: revisar antes da reunião'),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  height: 1.4,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _save,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.notifications_active_outlined, size: 18),
          label: Text(context.tr('Salvar lembrete')),
        ),
      ],
    );
  }
}
