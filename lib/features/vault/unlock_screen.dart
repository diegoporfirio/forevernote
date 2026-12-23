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
  bool _passwordBusy = false;
  bool _biometricBusy = false;
  bool _autoPromptedInForeground = false;
  int _autoRetriesRemaining = 1;
  int _biometricUiToken = 0;
  Timer? _autoPromptTimer;
  String? _error;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    _scheduleAutoPrompt();
  }

  @override
  void dispose() {
    _autoPromptTimer?.cancel();
    _lifecycle.dispose();
    _passwordController.dispose();
    _passwordFocusNode.dispose();
    super.dispose();
  }

  bool get _isResumed {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _scheduleAutoPrompt();
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        // A foreground session ended: allow auto-prompt again when the app
        // becomes visible. "inactive" is not reset because it also fires
        // for system dialogs (including the biometric prompt itself).
        _autoPromptedInForeground = false;
        _autoRetriesRemaining = 1;
        _autoPromptTimer?.cancel();
        // A system biometric prompt cannot complete reliably across a
        // background round trip. Abandon the pending UI state and cancel the
        // native prompt so a new attempt can start cleanly on resume.
        _biometricUiToken++;
        ref
            .read(vaultControllerProvider.notifier)
            .cancelPendingBiometricAttempt();
        if (_biometricBusy && mounted) {
          setState(() => _biometricBusy = false);
        }
      case AppLifecycleState.inactive:
        break;
    }
  }

  void _scheduleAutoPrompt({
    Duration delay = const Duration(milliseconds: 400),
  }) {
    if (!mounted ||
        _autoPromptedInForeground ||
        _passwordBusy ||
        _biometricBusy ||
        !_isResumed) {
      return;
    }
    if (!ref.read(vaultControllerProvider).canQuickUnlock) {
      return;
    }
    _autoPromptTimer?.cancel();
    // Wait for the returning Activity/window to settle before requesting
    // BiometricPrompt; requesting too early can surface ERROR_NOT_AVAILABLE
    // (14) or leave the native biometric read pending on some devices.
    _autoPromptTimer = Timer(delay, () {
      if (mounted) {
        _maybeAutoPrompt();
      }
    });
  }

  void _maybeAutoPrompt() {
    if (!mounted ||
        _autoPromptedInForeground ||
        _passwordBusy ||
        _biometricBusy ||
        !_isResumed) {
      return;
    }
    final vault = ref.read(vaultControllerProvider);
    if (!vault.canQuickUnlock) {
      return;
    }
    _autoPromptedInForeground = true;
    unawaited(_unlockWithBiometrics(auto: true));
  }

  void _scheduleAutoRetryIfUseful() {
    if (!mounted ||
        _passwordBusy ||
        _biometricBusy ||
        !_isResumed ||
        _autoRetriesRemaining <= 0) {
      return;
    }
    if (!ref.read(vaultControllerProvider).canQuickUnlock) {
      return;
    }
    _autoRetriesRemaining--;
    _autoPromptedInForeground = false;
    _scheduleAutoPrompt(delay: const Duration(milliseconds: 600));
  }

  Future<void> _unlockWithPassword() async {
    if (_passwordBusy) {
      return;
    }
    if (_passwordController.text.isEmpty) {
      setState(() => _error = AppStrings.tr('Digite sua senha.'));
      return;
    }
    FocusScope.of(context).unfocus();
    _autoPromptTimer?.cancel();
    _biometricUiToken++;
    setState(() {
      _passwordBusy = true;
      _biometricBusy = false;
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
        setState(() => _passwordBusy = false);
      }
    }
  }

  Future<void> _unlockWithBiometrics({bool auto = false}) async {
    if (_biometricBusy || _passwordBusy) {
      return;
    }
    final token = ++_biometricUiToken;
    setState(() {
      _biometricBusy = true;
      _error = null;
    });
    var retryAuto = false;
    try {
      final unlocked = await ref
          .read(vaultControllerProvider.notifier)
          .unlockWithBiometrics();
      if (token != _biometricUiToken || !mounted) {
        return;
      }
      if (!unlocked && auto) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && token == _biometricUiToken) {
            _passwordFocusNode.requestFocus();
          }
        });
      }
    } on VaultUnlockException catch (error) {
      if (token != _biometricUiToken || !mounted) {
        return;
      }
      setState(() => _error = error.message);
      // A timed-out native read may still be pending; do not start another
      // automatic attempt until the user explicitly retries or types the
      // password.
      retryAuto = auto && error is! VaultBiometricTimeoutException;
    } catch (error) {
      if (token != _biometricUiToken || !mounted) {
        return;
      }
      setState(
        () => _error = AppStrings.tr(
          'Desbloqueio rápido indisponível: {error}',
          args: {'error': error},
        ),
      );
      retryAuto = auto;
    } finally {
      if (mounted && token == _biometricUiToken) {
        setState(() => _biometricBusy = false);
      }
      if (retryAuto && token == _biometricUiToken) {
        _scheduleAutoRetryIfUseful();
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
              onPressed: _passwordBusy ? null : _unlockWithPassword,
              icon: _passwordBusy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.lock_open_outlined, size: 19),
              label: Text(
                _passwordBusy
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
                onPressed: _passwordBusy || _biometricBusy
                    ? null
                    : _unlockWithBiometrics,
                icon: _biometricBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(_biometricIcon(vault.biometricType), size: 20),
                label: Text(
                  _biometricBusy
                      ? context.tr('Desbloqueando…')
                      : _biometricLabel(context, vault.biometricType),
                ),
              ),
            ],
            const SizedBox(height: 14),
            TextButton(
              onPressed: _passwordBusy ? null : _openRecoveryDialog,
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
