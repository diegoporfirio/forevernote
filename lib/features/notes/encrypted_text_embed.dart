import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../services/security/snippet_crypto.dart';
import '../../widgets/dialogs.dart';

const String encryptedTextEmbedType = 'encrypted_text';

class EncryptedTextEmbedBuilder extends EmbedBuilder {
  const EncryptedTextEmbedBuilder();

  @override
  String get key => encryptedTextEmbedType;

  @override
  bool get expanded => false;

  @override
  String toPlainText(dynamic node) => AppStrings.tr('[texto criptografado]');

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final raw = embedContext.node.value.data;
    EncryptedSnippetPayload? payload;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        payload = EncryptedSnippetPayload.fromJson(
          decoded.cast<String, dynamic>(),
        );
      }
    } on Object {
      payload = null;
    }

    if (payload == null) {
      return _EncryptedChip(
        label: AppStrings.tr('Texto criptografado inválido'),
        onTap: () => showAppSnack(
          context,
          AppStrings.tr('Texto criptografado inválido ou corrompido.'),
          error: true,
        ),
      );
    }

    final hint = payload.hint;
    return _EncryptedChip(
      label: hint.isEmpty
          ? AppStrings.tr('Texto criptografado')
          : AppStrings.tr('Texto criptografado • {hint}', args: {'hint': hint}),
      onTap: () => showDecryptSnippetDialog(
        context,
        payload!,
        onDecrypted: embedContext.readOnly
            ? null
            : (text) {
                final offset = embedContext.node.documentOffset;
                embedContext.controller.replaceText(
                  offset,
                  1,
                  text,
                  TextSelection.collapsed(offset: offset + text.length),
                );
              },
      ),
    );
  }
}

class _EncryptedChip extends StatelessWidget {
  const _EncryptedChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 1),
      child: Material(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.lock_outline,
                  size: 13,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<String?> showEncryptSnippetDialog(
  BuildContext context,
  QuillController controller, {
  SnippetCrypto? crypto,
  VoidCallback? onManageBackups,
}) async {
  final selection = controller.selection;
  if (!selection.isValid || selection.isCollapsed) {
    showAppSnack(
      context,
      context.tr('Selecione um texto para criptografar.'),
      error: true,
    );
    return null;
  }
  final start = selection.start;
  final length = selection.end - selection.start;
  if (start < 0 || length <= 0) {
    return null;
  }
  final plain = controller.document.toPlainText();
  if (start + length > plain.length) {
    return null;
  }
  final text = plain.substring(start, start + length);
  if (text.contains('\uFFFC')) {
    showAppSnack(
      context,
      context.tr('Selecione apenas texto, sem imagens ou anexos.'),
      error: true,
    );
    return null;
  }

  final payload = await showDialog<EncryptedSnippetPayload>(
    context: context,
    barrierDismissible: false,
    builder: (context) =>
        _EncryptSnippetDialog(text: text, crypto: crypto ?? SnippetCrypto()),
  );
  if (payload == null || !context.mounted) {
    return null;
  }
  controller.replaceText(
    start,
    length,
    BlockEmbed(encryptedTextEmbedType, jsonEncode(payload.toJson())),
    TextSelection.collapsed(offset: start + 1),
  );
  showAppSnack(
    context,
    context.tr(
      'Texto criptografado. Backups antigos ainda podem conter o texto.',
    ),
    actionLabel: onManageBackups == null
        ? null
        : context.tr('Gerenciar backups'),
    onAction: onManageBackups,
  );
  return text;
}

Future<void> showDecryptSnippetDialog(
  BuildContext context,
  EncryptedSnippetPayload payload, {
  SnippetCrypto? crypto,
  void Function(String text)? onDecrypted,
}) {
  return showDialog<void>(
    context: context,
    builder: (context) => _DecryptSnippetDialog(
      payload: payload,
      crypto: crypto ?? SnippetCrypto(),
      onDecrypted: onDecrypted,
    ),
  );
}

class _EncryptSnippetDialog extends StatefulWidget {
  const _EncryptSnippetDialog({required this.text, required this.crypto});

  final String text;
  final SnippetCrypto crypto;

  @override
  State<_EncryptSnippetDialog> createState() => _EncryptSnippetDialogState();
}

class _EncryptSnippetDialogState extends State<_EncryptSnippetDialog> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _hint = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    _hint.dispose();
    super.dispose();
  }

  Future<void> _encrypt() async {
    if (_busy) {
      return;
    }
    if (_password.text.length < 12) {
      setState(() => _error = context.tr('Use pelo menos 12 caracteres.'));
      return;
    }
    if (_password.text != _confirm.text) {
      setState(() => _error = context.tr('As senhas não coincidem.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final payload = await widget.crypto.encrypt(
        text: widget.text,
        password: _password.text,
        hint: _hint.text,
      );
      if (mounted) {
        Navigator.of(context).pop(payload);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = AppStrings.tr(
            'Não foi possível criptografar: {error}',
            args: {'error': error},
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      title: Text(context.tr('Criptografar trecho')),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                context.tr(
                  'O trecho será substituído por um bloco criptografado. Sem esta senha, o conteúdo não pode ser lido nem recuperado.',
                ),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                context.tr(
                  'Backups antigos (arquivos .fnec ou Google Drive) podem ainda conter este texto sem criptografia. Apague-os se precisar removê-lo.',
                ),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _password,
                obscureText: true,
                autofocus: true,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: context.tr('Senha do trecho'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _confirm,
                obscureText: true,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: context.tr('Confirmar senha do trecho'),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _hint,
                enabled: !_busy,
                maxLength: EncryptedSnippetPayload.maxHintLength,
                decoration: InputDecoration(
                  labelText: context.tr('Dica (opcional)'),
                  hintText: context.tr('Ex.: senha do banco'),
                ),
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    height: 1.4,
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _encrypt,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.lock_outline, size: 18),
          label: Text(context.tr('Criptografar')),
        ),
      ],
    );
  }
}

class _DecryptSnippetDialog extends StatefulWidget {
  const _DecryptSnippetDialog({
    required this.payload,
    required this.crypto,
    this.onDecrypted,
  });

  final EncryptedSnippetPayload payload;
  final SnippetCrypto crypto;
  final void Function(String text)? onDecrypted;

  @override
  State<_DecryptSnippetDialog> createState() => _DecryptSnippetDialogState();
}

class _DecryptSnippetDialogState extends State<_DecryptSnippetDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _decrypted;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _decrypt() async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final text = await widget.crypto.decrypt(
        payload: widget.payload,
        password: _password.text,
      );
      if (!mounted) {
        return;
      }
      final onDecrypted = widget.onDecrypted;
      if (onDecrypted != null) {
        onDecrypted(text);
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _busy = false;
        _decrypted = text;
      });
    } on SnippetException catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.message;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = AppStrings.tr(
            'Não foi possível descriptografar: {error}',
            args: {'error': error},
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final hint = widget.payload.hint;
    return AlertDialog(
      title: Text(context.tr('Texto criptografado')),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (hint.isNotEmpty)
              Text(
                context.tr('Dica: {hint}', args: {'hint': hint}),
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                ),
              ),
            if (_decrypted == null) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _password,
                obscureText: true,
                autofocus: true,
                enabled: !_busy,
                onSubmitted: (_) => _decrypt(),
                decoration: InputDecoration(
                  labelText: context.tr('Senha do trecho'),
                ),
              ),
            ] else ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: palette.surfaceMuted,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  _decrypted!,
                  style: context.texts.bodyMedium?.copyWith(height: 1.45),
                ),
              ),
            ],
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
          child: Text(context.tr('Fechar')),
        ),
        if (_decrypted == null)
          FilledButton(
            onPressed: _busy ? null : _decrypt,
            child: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(context.tr('Descriptografar')),
          )
        else
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.tr('Concluir')),
          ),
      ],
    );
  }
}
