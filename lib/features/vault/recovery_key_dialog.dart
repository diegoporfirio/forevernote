import 'dart:async';
import 'dart:convert';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../widgets/dialogs.dart';

/// Shows the recovery key a single time and requires confirmation.
Future<bool> showRecoveryKeyDialog(
  BuildContext context, {
  required String recoveryKey,
  bool canDismiss = false,
  String? title,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) {
      return _RecoveryKeyDialog(
        recoveryKey: recoveryKey,
        canDismiss: canDismiss,
        title: title ?? context.tr('Guarde sua chave de recuperação'),
      );
    },
  );
  return result ?? false;
}

class _RecoveryKeyDialog extends StatefulWidget {
  const _RecoveryKeyDialog({
    required this.recoveryKey,
    required this.canDismiss,
    required this.title,
  });

  final String recoveryKey;
  final bool canDismiss;
  final String title;

  @override
  State<_RecoveryKeyDialog> createState() => _RecoveryKeyDialogState();
}

class _RecoveryKeyDialogState extends State<_RecoveryKeyDialog> {
  bool _confirmed = false;
  Timer? _clipboardClearTimer;

  @override
  void dispose() {
    _clipboardClearTimer?.cancel();
    // Closing the dialog must not leave the recovery key on the clipboard
    // until the 30 second timer would have fired.
    unawaited(_clearClipboardIfStillKey(widget.recoveryKey));
    super.dispose();
  }

  Future<void> _clearClipboardIfStillKey(String recoveryKey) async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (data?.text == recoveryKey) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } catch (_) {
      // Clipboard access is best effort.
    }
  }

  Future<void> _copy() async {
    final recoveryKey = widget.recoveryKey;
    try {
      await Clipboard.setData(ClipboardData(text: recoveryKey));
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível concluir a ação: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
      return;
    }
    // The recovery key must not sit in the clipboard indefinitely (other
    // apps and clipboard history can read it). Clear it after a short
    // window, but only if nothing else has replaced it since.
    _clipboardClearTimer?.cancel();
    _clipboardClearTimer = Timer(const Duration(seconds: 30), () async {
      await _clearClipboardIfStillKey(recoveryKey);
    });
    if (mounted) {
      showAppSnack(context, context.tr('Chave copiada.'));
    }
  }

  Future<void> _save() async {
    final content = AppStrings.tr(
      'ForeverNote — chave de recuperação\n'
      '==================================\n'
      '{key}\n\n'
      'Sem esta chave e sem a senha do cofre, os backups não podem ser recuperados.\n'
      'Guarde este arquivo em um lugar seguro, fora do Google Drive.\n',
      args: {'key': widget.recoveryKey},
    );
    try {
      final location = await FileSaver.instance.saveAs(
        name: AppStrings.tr('forevernote-recovery-key'),
        bytes: utf8.encode(content),
        fileExtension: 'txt',
        mimeType: MimeType.text,
      );
      if (mounted && location != null) {
        showAppSnack(context, context.tr('Chave salva.'));
      }
    } catch (error) {
      if (mounted) {
        showAppSnack(
          context,
          AppStrings.tr(
            'Não foi possível salvar: {error}',
            args: {'error': error},
          ),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return PopScope(
      canPop: widget.canDismiss,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.key_outlined,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(widget.title)),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  context.tr(
                    'Esta é a única forma de recuperar seus backups se você esquecer a senha. O ForeverNote não guarda essa chave em lugar nenhum.',
                  ),
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 18),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: palette.divider),
                    ),
                    child: QrImageView(
                      data: widget.recoveryKey,
                      version: QrVersions.auto,
                      size: 190,
                      backgroundColor: Colors.white,
                      eyeStyle: const QrEyeStyle(
                        eyeShape: QrEyeShape.square,
                        color: Colors.black,
                      ),
                      dataModuleStyle: const QrDataModuleStyle(
                        dataModuleShape: QrDataModuleShape.square,
                        color: Colors.black,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: palette.surfaceMuted,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: palette.divider),
                  ),
                  child: SelectableText(
                    widget.recoveryKey,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 13,
                      height: 1.6,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: _copy,
                      icon: const Icon(Icons.copy_all_outlined, size: 18),
                      label: Text(context.tr('Copiar')),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _save,
                      icon: const Icon(Icons.download_outlined, size: 18),
                      label: Text(context.tr('Salvar .txt')),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Material(
                  color: Colors.transparent,
                  child: CheckboxListTile(
                    value: _confirmed,
                    onChanged: (value) =>
                        setState(() => _confirmed = value ?? false),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(
                      context.tr('Guardei a chave em um lugar seguro.'),
                      style: context.texts.bodyMedium,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (widget.canDismiss)
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(context.tr('Fechar')),
            ),
          FilledButton(
            onPressed: _confirmed
                ? () => Navigator.of(context).pop(true)
                : null,
            child: Text(context.tr('Continuar')),
          ),
        ],
      ),
    );
  }
}
