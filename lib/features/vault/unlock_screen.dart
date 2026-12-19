import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_auth/local_auth.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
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
  final _passwordFocusNode = FocusNode();
  bool _obscure = true;
  bool _busy = false;
  bool _autoPrompted = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _autoPrompted) {
        return;
      }
      final vault = ref.read(vaultControllerProvider);
      if (!vault.canQuickUnlock) {
        return;
      }
      _autoPrompted = true;
      unawaited(_unlockWithBiometrics(auto: true));
    });
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _passwordFocusNode.dispose();
    super.dispose();
  }

  Future<void> _unlockWithPassword() async {
    if (_passwordController.text.isEmpty) {
      setState(() => _error = AppStrings.tr('Digite sua senha.'));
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
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível desbloquear: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _unlockWithBiometrics({bool auto = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final unlocked = await ref
          .read(vaultControllerProvider.notifier)
          .unlockWithBiometrics();
      if (!unlocked && auto && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _passwordFocusNode.requestFocus();
          }
        });
      }
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Desbloqueio rápido indisponível: {error}',
            args: {'error': error},
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  String _biometricLabel(BuildContext context, BiometricType? type) {
    return switch (type) {
      BiometricType.face =>
        defaultTargetPlatform == TargetPlatform.iOS
            ? context.tr('Desbloquear com Face ID')
            : context.tr('Desbloquear com reconhecimento facial'),
      BiometricType.fingerprint => context.tr('Desbloquear com digital'),
      BiometricType.iris => context.tr('Desbloquear com íris'),
      _ => context.tr('Desbloquear com biometria'),
    };
  }

  IconData _biometricIcon(BiometricType? type) {
    return switch (type) {
      BiometricType.face => Icons.face_retouching_natural,
      BiometricType.iris => Icons.visibility_outlined,
      _ => Icons.fingerprint,
    };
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
      eyebrow: context.tr('Cofre trancado'),
      title: context.tr('Bem-vindo de volta'),
      description: context.tr(
        'Suas notas estão neste aparelho. Desbloqueie o cofre para abrir a chave que protege os backups.',
      ),
      footer: Row(
        children: [
          Icon(Icons.lock_outline, size: 14, color: palette.inkMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              context.tr('A senha nunca é enviada para a internet.'),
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
              focusNode: _passwordFocusNode,
              obscureText: _obscure,
              autofocus: !vault.canQuickUnlock,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _unlockWithPassword(),
              decoration: InputDecoration(
                labelText: context.tr('Senha do cofre'),
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  tooltip: _obscure
                      ? context.tr('Mostrar senha')
                      : context.tr('Ocultar senha'),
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
              label: Text(
                _busy
                    ? context.tr('Desbloqueando…')
                    : context.tr('Desbloquear'),
              ),
            ),
            if (vault.canQuickUnlock) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: Divider(color: palette.divider)),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      context.tr('ou'),
                      style: context.texts.bodySmall?.copyWith(
                        color: palette.inkMuted,
                      ),
                    ),
                  ),
                  Expanded(child: Divider(color: palette.divider)),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _unlockWithBiometrics,
                icon: Icon(_biometricIcon(vault.biometricType), size: 20),
                label: Text(_biometricLabel(context, vault.biometricType)),
              ),
            ],
            const SizedBox(height: 14),
            TextButton(
              onPressed: _busy ? null : _openRecoveryDialog,
              child: Text(
                context.tr('Esqueci a senha — usar chave de recuperação'),
              ),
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
        () => _error = AppStrings.tr(
          'A chave parece incompleta. Confira os caracteres.',
        ),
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
        setState(
          () => _error = AppStrings.tr(
            'Falha ao usar a chave: {error}',
            args: {'error': error},
          ),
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
    return AlertDialog(
      title: Text(context.tr('Chave de recuperação')),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr(
                'Cole a chave que você guardou quando criou o cofre. Hífens e espaços são ignorados.',
              ),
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
              decoration: InputDecoration(
                labelText: context.tr('Chave de recuperação'),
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
          child: Text(context.tr('Cancelar')),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(context.tr('Desbloquear')),
        ),
      ],
    );
  }
}
