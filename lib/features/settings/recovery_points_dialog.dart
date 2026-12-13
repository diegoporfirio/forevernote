import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/backup/recovery_point_service.dart';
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
      title: const Text('Pontos de recuperação'),
      content: SizedBox(
        width: 540,
        child: points.isEmpty
            ? Text(
                'Ainda não há pontos de recuperação. Eles são criados '
                'automaticamente antes de sincronizações e restaurações que '
                'podem alterar muitas notas.',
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
                      title: Text(point.reason),
                      subtitle: Text(
                        '${formatFullDate(point.createdAt)} • '
                        '${point.noteCount} nota(s), '
                        '${point.attachmentCount} anexo(s)',
                        style: context.texts.bodySmall?.copyWith(
                          color: palette.inkMuted,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: () => _restore(context, ref, point),
                            child: const Text('Restaurar'),
                          ),
                          IconButton(
                            tooltip: 'Apagar ponto',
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
          child: const Text('Fechar'),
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
      title: 'Restaurar este ponto?',
      message:
          'O estado atual será guardado em um novo ponto de recuperação antes '
          'da restauração.',
      confirmLabel: 'Restaurar',
    );
    if (!confirmed) {
      return;
    }
    try {
      await RecoveryPointService(ref.read(databaseProvider)).restore(point);
      navigator.pop();
      messenger?.showSnackBar(
        SnackBar(content: Text('Ponto restaurado: ${point.reason}.')),
      );
    } catch (error) {
      messenger?.showSnackBar(
        SnackBar(content: Text('Não foi possível restaurar: $error')),
      );
    }
  }
}
