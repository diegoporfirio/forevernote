import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/backup/recovery_point_service.dart';
import '../../services/service_providers.dart';
import '../../widgets/dialogs.dart';

Future<void> showRecoveryPointsDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  await showDialog<void>(
    context: context,
    builder: (context) => const _RecoveryPointsDialog(),
  );
}

class _RecoveryPointsDialog extends ConsumerWidget {
  const _RecoveryPointsDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final points = ref.watch(recoveryPointsProvider).value ?? const [];
    return AlertDialog(
      title: Text(context.tr('Pontos de recuperação')),
      content: SizedBox(
        width: 540,
        child: points.isEmpty
            ? Text(
                context.tr(
                  'Ainda não há pontos de recuperação. Eles são criados automaticamente antes de sincronizações e restaurações que podem alterar muitas notas.',
                ),
                style: context.texts.bodyMedium?.copyWith(
                  color: palette.inkMuted,
                  height: 1.5,
                ),
              )
            : ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 430),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: points.length,
                  separatorBuilder: (context, index) =>
                      Divider(height: 1, color: palette.divider),
                  itemBuilder: (context, index) {
                    final point = points[index];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr(point.reason)),
                      subtitle: Text(
                        '${formatFullDate(point.createdAt)} • '
                        '${context.tr('{notes} nota(s), {attachments} anexo(s)', args: {'notes': point.noteCount, 'attachments': point.attachmentCount})}',
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: () => _restore(context, ref, point),
                            child: Text(context.tr('Restaurar')),
                          ),
                          IconButton(
                            tooltip: context.tr('Apagar ponto'),
                            icon: const Icon(Icons.delete_outline, size: 20),
                            onPressed: () => ref
                                .read(databaseProvider)
                                .deleteRecoveryPoint(point.id),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('Fechar')),
        ),
      ],
    );
  }

  Future<void> _restore(
    BuildContext context,
    WidgetRef ref,
    RecoveryPoint point,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Restaurar este ponto?'),
      message: context.tr(
        'O estado atual será guardado em um novo ponto de recuperação antes da restauração.',
      ),
      confirmLabel: context.tr('Restaurar'),
    );
    if (!confirmed) {
      return;
    }
    try {
      await RecoveryPointService(ref.read(databaseProvider)).restore(point);
      try {
        await ref.read(searchIndexServiceProvider).rebuildAfterRestore();
      } catch (_) {
        // The recovery point was restored; search can be rebuilt later.
      }
      try {
        await ref.read(reminderServiceProvider).rescheduleAll();
      } catch (_) {
        // Reminders are restored; notification scheduling is best effort.
      }
      navigator.pop();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.tr(
              'Ponto restaurado: {reason}.',
              args: {'reason': point.reason},
            ),
          ),
        ),
      );
    } catch (error) {
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            AppStrings.tr(
              'Não foi possível restaurar: {error}',
              args: {'error': error},
            ),
          ),
        ),
      );
    }
  }
}
