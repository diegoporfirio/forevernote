import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../core/formatting.dart';
import '../../l10n/app_strings.dart';
import '../../data/app_database.dart';
import '../../providers.dart';
import '../../services/backup/recovery_point_service.dart';
import '../../services/maintenance/vault_operation_coordinator.dart';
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

class _RecoveryPointsDialog extends ConsumerStatefulWidget {
  const _RecoveryPointsDialog();

  @override
  ConsumerState<_RecoveryPointsDialog> createState() =>
      _RecoveryPointsDialogState();
}

class _RecoveryPointsDialogState extends ConsumerState<_RecoveryPointsDialog> {
  bool _busy = false;

  Future<void> _restore(RecoveryPointMetadata point) async {
    if (_busy) {
      return;
    }
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Restaurar este ponto?'),
      message: context.tr(
        'O estado atual será guardado em um novo ponto de recuperação antes da restauração.',
      ),
      confirmLabel: context.tr('Restaurar'),
    );
    if (!confirmed || !mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      final coordinator = ref.read(vaultOperationCoordinatorProvider);
      await coordinator.runExclusive<void>(
        kind: VaultOperationKind.restore,
        action: (token) async {
          token.throwIfCancelled();
          final database = ref.read(databaseProvider);
          final full = await database.getRecoveryPoint(point.id);
          if (full == null) {
            throw StateError(
              AppStrings.tr('Ponto de recuperação não encontrado.'),
            );
          }
          await RecoveryPointService(database).restore(full);
          token.throwIfCancelled();
          try {
            await ref.read(searchIndexServiceProvider).rebuildAfterRestore();
          } catch (_) {
            // The recovery point was restored; search can be rebuilt later.
          }
          token.throwIfCancelled();
          try {
            await ref.read(reminderServiceProvider).rescheduleAll();
          } catch (_) {
            // Reminders are restored; notification scheduling is best effort.
          }
          try {
            await ref.read(habitServiceProvider).rescheduleReminders();
          } catch (_) {
            // Habits are restored; notification scheduling is best effort.
          }
        },
      );
      if (!mounted) {
        return;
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
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(RecoveryPointMetadata point) async {
    if (_busy) {
      return;
    }
    final confirmed = await showConfirmDialog(
      context,
      title: context.tr('Apagar ponto de recuperação?'),
      message: context.tr('O ponto será removido permanentemente.'),
      confirmLabel: context.tr('Apagar'),
      destructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(databaseProvider).deleteRecoveryPoint(point.id);
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível apagar o ponto: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final points = ref.watch(recoveryPointsProvider).value ?? const [];
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(context.tr('Pontos de recuperação')),
        content: SizedBox(
          width: 540,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              if (points.isEmpty)
                Text(
                  context.tr(
                    'Ainda não há pontos de recuperação. Eles são criados automaticamente antes de sincronizações e restaurações que podem alterar muitas notas.',
                  ),
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                    height: 1.5,
                  ),
                )
              else
                ConstrainedBox(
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
                              onPressed: _busy ? null : () => _restore(point),
                              child: Text(context.tr('Restaurar')),
                            ),
                            IconButton(
                              tooltip: context.tr('Apagar ponto'),
                              icon: const Icon(Icons.delete_outline, size: 20),
                              onPressed: _busy ? null : () => _delete(point),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: Text(context.tr('Fechar')),
          ),
        ],
      ),
    );
  }
}
