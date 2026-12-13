import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../security/recovery_key.dart';
import '../../security/vault_controller.dart';
import '../../security/vault_models.dart';
import 'vault_scaffold.dart';
import 'vault_widgets.dart';

class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key});

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen> {
  final _passwordController = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _unlockWithPassword() async {
    if (_passwordController.text.isEmpty) {
      setState(() => _error = 'Digite sua senha.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(vaultControllerProvider.notifier)
          .unlockWithPassword(_passwordController.text);
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Não foi possível desbloquear: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _unlockWithBiometrics() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(vaultControllerProvider.notifier).unlockWithBiometrics();
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Desbloqueio rápido indisponível: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openRecoveryDialog() async {
    final unlocked = await showDialog<bool>(
      context: context,
      builder: (context) => const _RecoveryUnlockDialog(),
    );
    if (unlocked != true && mounted) {
      setState(() => _error = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final vault = ref.watch(vaultControllerProvider);
    return VaultPageScaffold(
      eyebrow: 'Cofre trancado',
      title: 'Bem-vindo de volta',
      description:
          'Suas notas estão neste aparelho. Desbloqueie o cofre para abrir '
          'a chave que protege os backups.',
      footer: Row(
        children: [
          Icon(Icons.lock_outline, size: 14, color: palette.inkMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'A senha nunca é enviada para a internet.',
              style: context.texts.bodySmall?.copyWith(color: palette.inkMuted),
            ),
          ),
        ],
      ),
      form: AutofillGroup(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _passwordController,
              obscureText: _obscure,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _unlockWithPassword(),
              decoration: InputDecoration(
                labelText: 'Senha do cofre',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  tooltip: _obscure ? 'Mostrar senha' : 'Ocultar senha',
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              VaultErrorBanner(message: _error!),
            ],
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _busy ? null : _unlockWithPassword,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.lock_open_outlined, size: 19),
              label: Text(_busy ? 'Desbloqueando…' : 'Desbloquear'),
            ),
            if (vault.canQuickUnlock) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _busy ? null : _unlockWithBiometrics,
                icon: const Icon(Icons.fingerprint, size: 20),
                label: const Text('Desbloquear com biometria'),
              ),
            ],
            const SizedBox(height: 14),
            TextButton(
              onPressed: _busy ? null : _openRecoveryDialog,
              child: const Text('Esqueci a senha — usar chave de recuperação'),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecoveryUnlockDialog extends ConsumerStatefulWidget {
  const _RecoveryUnlockDialog();

  @override
  ConsumerState<_RecoveryUnlockDialog> createState() =>
      _RecoveryUnlockDialogState();
}

class _RecoveryUnlockDialogState extends ConsumerState<_RecoveryUnlockDialog> {
  final _controller = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final raw = RecoveryKey.normalize(_controller.text);
    if (!RecoveryKey.isValid(raw)) {
      setState(
        () => _error = 'A chave parece incompleta. Confira os caracteres.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(vaultControllerProvider.notifier)
          .unlockWithRecoveryKey(raw);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Falha ao usar a chave: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Chave de recuperação'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Cole a chave que você guardou quando criou o cofre. '
              'Hífens e espaços são ignorados.',
              style: context.texts.bodyMedium?.copyWith(
                color: context.palette.inkMuted,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLines: 3,
              minLines: 2,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              decoration: const InputDecoration(
                labelText: 'Chave de recuperação',
                hintText: 'XXXX-XXXX-XXXX-…',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              VaultErrorBanner(message: _error!),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Desbloquear'),
        ),
      ],
    );
  }
}
