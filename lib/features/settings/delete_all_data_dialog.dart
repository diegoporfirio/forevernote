import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../services/maintenance/delete_all_data_service.dart';

Future<bool> showDeleteAllDataDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => const _DeleteAllDataDialog(),
  );
  return result ?? false;
}

class _DeleteAllDataDialog extends ConsumerStatefulWidget {
  const _DeleteAllDataDialog();

  @override
  ConsumerState<_DeleteAllDataDialog> createState() =>
      _DeleteAllDataDialogState();
}

class _DeleteAllDataDialogState extends ConsumerState<_DeleteAllDataDialog> {
  final _confirmation = TextEditingController();
  bool _busy = false;
  bool _deleteCloud = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _deleteCloud = ref.read(backupControllerProvider).connected;
    _confirmation.addListener(_onConfirmationChanged);
  }

  void _onConfirmationChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _confirmation.removeListener(_onConfirmationChanged);
    _confirmation.dispose();
    super.dispose();
  }

  bool get _canDelete =>
      !_busy && _confirmation.text == DeleteAllDataService.confirmationWord;

  Future<void> _delete() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final operation = ref.read(operationInProgressProvider.notifier);
    operation.set(true);
    try {
      await DeleteAllDataService(
        database: ref.read(databaseProvider),
        drive: ref.read(googleDriveServiceProvider),
        vaultStorage: ref.read(vaultStorageProvider),
        coordinator: ref.read(vaultOperationCoordinatorProvider),
        reminderScheduler: ref.read(reminderSchedulerProvider),
      ).deleteEverything(
        confirmation: _confirmation.text,
        deleteCloud: _deleteCloud,
      );
      await ref.read(vaultControllerProvider.notifier).deleteVault();
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = AppStrings.tr(
            'Não foi possível apagar tudo: {error}',
            args: {'error': error},
          );
        });
      }
    } finally {
      operation.set(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final scheme = Theme.of(context).colorScheme;
    final backup = ref.watch(backupControllerProvider);
    final drive = ref.watch(googleDriveServiceProvider);
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        icon: Icon(
          Icons.delete_forever_outlined,
          color: scheme.error,
          size: 32,
        ),
        title: Text(context.tr('Apagar todos os dados?')),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.tr(
                    'Isto apaga permanentemente todas as notas, cadernos, tags, anexos, ajustes, o cofre e suas chaves. Não pode ser desfeito.',
                  ),
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: scheme.error.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.warning_amber_rounded, color: scheme.error),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          context.tr(
                            'Se o Google Drive estiver conectado, a pasta ForeverNote e todos os backups na nuvem também serão apagados permanentemente.',
                          ),
                          style: context.texts.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                if (drive.isConfigured)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _deleteCloud,
                    onChanged: backup.connected && !_busy
                        ? (value) => setState(() => _deleteCloud = value)
                        : null,
                    title: Text(
                      context.tr('Apagar também os backups do Google Drive'),
                    ),
                    subtitle: Text(
                      backup.connected
                          ? context.tr('A pasta ForeverNote será removida.')
                          : context.tr(
                              'Conecte o Google Drive primeiro para apagar os backups na nuvem.',
                            ),
                    ),
                  )
                else
                  Text(
                    context.tr(
                      'O Google Drive não está configurado; apenas os dados locais serão apagados.',
                    ),
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                    ),
                  ),
                const SizedBox(height: 14),
                TextField(
                  controller: _confirmation,
                  enabled: !_busy,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(
                    labelText: context.tr('Digite DELETE para confirmar'),
                    helperText: context.tr('Use letras maiúsculas.'),
                    border: const OutlineInputBorder(),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(color: scheme.error, height: 1.4),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: Text(context.tr('Cancelar')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
            ),
            onPressed: _canDelete ? _delete : null,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(context.tr('Apagar tudo')),
          ),
        ],
      ),
    );
  }
}
