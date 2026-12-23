import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_theme.dart';
import '../../l10n/app_strings.dart';
import '../../security/password_policy.dart';
import '../../security/vault_controller.dart';
import '../../security/vault_models.dart';
import '../vault/recovery_key_dialog.dart';
import 'restore_onboarding_screen.dart';
import 'vault_scaffold.dart';
import 'vault_widgets.dart';

class CreateVaultScreen extends ConsumerStatefulWidget {
  const CreateVaultScreen({super.key});

  @override
  ConsumerState<CreateVaultScreen> createState() => _CreateVaultScreenState();
}

class _CreateVaultScreenState extends ConsumerState<CreateVaultScreen> {
  final _formKey = GlobalKey<FormState>();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  bool _obscure = true;
  bool _accepted = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) {
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    if (!_accepted) {
      setState(() {
        _error = AppStrings.tr(
          'Confirme que entendeu como funciona a recuperação.',
        );
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final creation = await ref
          .read(vaultControllerProvider.notifier)
          .createVault(password: _passwordController.text);
      if (!mounted) {
        creation.masterKey.fillRange(0, creation.masterKey.length, 0);
        return;
      }
      final confirmed = await showRecoveryKeyDialog(
        context,
        recoveryKey: creation.recoveryKey,
      );
      if (!confirmed || !mounted) {
        creation.masterKey.fillRange(0, creation.masterKey.length, 0);
        return;
      }
      await ref
          .read(vaultControllerProvider.notifier)
          .adoptVault(
            metadata: creation.metadata,
            masterKey: creation.masterKey,
          );
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível criar o cofre: {error}',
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
    final palette = context.palette;
    final password = _passwordController.text;
    return VaultPageScaffold(
      eyebrow: context.tr('Novo cofre'),
      title: context.tr('Proteja suas notas'),
      description: context.tr(
        'Crie a senha que desbloqueia este aparelho e embrulha a chave mestra dos backups. Ela não é enviada para lugar nenhum.',
      ),
      footer: Text(
        context.tr(
          'Sem a senha e sem a chave de recuperação, nem nós conseguimos abrir seus backups. É o preço — e a garantia — da criptografia de ponta a ponta.',
        ),
        style: context.texts.bodySmall?.copyWith(
          color: palette.inkMuted,
          height: 1.5,
        ),
      ),
      form: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextFormField(
              controller: _passwordController,
              obscureText: _obscure,
              enabled: !_busy,
              autofocus: true,
              textInputAction: TextInputAction.next,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: context.tr('Senha do cofre'),
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _obscure = !_obscure),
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
              validator: (value) {
                return PasswordPolicy.validateNewPassword(
                  value ?? '',
                  minLengthMessage: 'Use pelo menos 12 caracteres.',
                );
              },
            ),
            const SizedBox(height: 10),
            _PasswordStrength(password: password),
            const SizedBox(height: 14),
            TextFormField(
              controller: _confirmController,
              obscureText: _obscure,
              enabled: !_busy,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: context.tr('Confirmar senha'),
                prefixIcon: const Icon(Icons.lock_reset_outlined),
              ),
              validator: (value) {
                if (value != _passwordController.text) {
                  return context.tr('As senhas não coincidem.');
                }
                return null;
              },
            ),
            const SizedBox(height: 16),
            Material(
              color: Colors.transparent,
              child: CheckboxListTile(
                value: _accepted,
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _accepted = value ?? false;
                        if (_accepted) {
                          _error = null;
                        }
                      }),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(
                  context.tr(
                    'Entendo que preciso guardar a chave de recuperação.',
                  ),
                  style: context.texts.bodySmall?.copyWith(height: 1.4),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              VaultErrorBanner(message: _error!),
            ],
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _busy ? null : _submit,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.shield_outlined, size: 19),
              label: Text(
                _busy
                    ? context.tr('Criando cofre…')
                    : context.tr('Criar meu cofre'),
              ),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (context) => const RestoreOnboardingScreen(),
                      ),
                    ),
              icon: const Icon(Icons.settings_backup_restore, size: 16),
              label: Text(context.tr('Já tenho um backup')),
            ),
          ],
        ),
      ),
    );
  }
}

class _PasswordStrength extends StatelessWidget {
  const _PasswordStrength({required this.password});

  final String password;

  int get _score {
    if (password.isEmpty) {
      return 0;
    }
    var score = 0;
    if (password.length >= 8) {
      score++;
    }
    if (password.length >= 12) {
      score++;
    }
    final hasVariety =
        RegExp(r'[A-Z]').hasMatch(password) &&
            RegExp(r'[a-z]').hasMatch(password) &&
            RegExp(r'[0-9]').hasMatch(password) ||
        password.length >= 16;
    if (hasVariety) {
      score++;
    }
    return score;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final score = _score;
    final labels = [
      context.tr('Muito curta'),
      context.tr('Razoável'),
      context.tr('Boa'),
      context.tr('Forte'),
    ];
    final colors = [
      Theme.of(context).colorScheme.error,
      palette.accent,
      const Color(0xFF739E63),
      const Color(0xFF3E7C58),
    ];
    return Row(
      children: [
        for (var index = 1; index <= 3; index++) ...[
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              height: 4,
              margin: const EdgeInsets.only(right: 6),
              decoration: BoxDecoration(
                color: index <= score ? colors[score] : palette.divider,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ],
        const SizedBox(width: 4),
        Text(
          password.isEmpty
              ? context.tr('Mínimo de 12 caracteres')
              : labels[score],
          style: context.texts.bodySmall?.copyWith(
            fontSize: 11,
            color: password.isEmpty ? palette.inkMuted : colors[score],
          ),
        ),
      ],
    );
  }
}
