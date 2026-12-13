import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_config.dart';
import '../../core/app_theme.dart';
import '../../core/platform_support.dart';
import '../../providers.dart';
import 'recovery_points_dialog.dart';
import '../../security/vault_controller.dart';
import '../../security/vault_models.dart';
import '../../widgets/dialogs.dart';
import '../vault/recovery_key_dialog.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  Future<void> _toggleBiometrics(
    BuildContext context,
    WidgetRef ref,
    bool value,
  ) async {
    try {
      await ref
          .read(vaultControllerProvider.notifier)
          .setBiometricsEnabled(value);
      if (context.mounted) {
        showAppSnack(
          context,
          value
              ? 'Desbloqueio rápido ativado.'
              : 'Desbloqueio rápido desativado.',
        );
      }
    } on VaultUnlockException catch (error) {
      if (context.mounted) {
        showAppSnack(context, error.message, error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final vault = ref.watch(vaultControllerProvider);
    final backup = ref.watch(backupControllerProvider);
    final autoLock =
        ref.watch(autoLockSettingsProvider).value ?? const AutoLockSettings();
    final syncSettings =
        ref.watch(syncSettingsProvider).value ?? const SyncSettings();

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
          tooltip: 'Voltar',
        ),
        title: Text(
          'Configurações',
          style: context.texts.titleLarge?.copyWith(fontSize: 20),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
              children: [
                Text(
                  'Ajustes do aplicativo',
                  style: context.texts.displaySmall?.copyWith(
                    fontFamily: 'Lora',
                    fontSize: 32,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Aparência, segurança do cofre e backups.',
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(height: 28),
                _SettingsSection(
                  title: 'Aparência',
                  children: const [_AppearanceSection()],
                ),
                const SizedBox(height: 24),
                _SettingsSection(
                  title: 'Cofre e segurança',
                  children: [
                    if (supportsLocalBiometrics)
                      _SettingsTile(
                        icon: Icons.fingerprint,
                        title: 'Desbloqueio rápido',
                        subtitle: vault.biometricsAvailable
                            ? 'A chave fica no armazenamento seguro do sistema.'
                            : 'Biometria indisponível neste aparelho.',
                        trailing: Switch(
                          value: vault.biometricsEnabled,
                          onChanged: vault.biometricsAvailable
                              ? (value) =>
                                    _toggleBiometrics(context, ref, value)
                              : null,
                        ),
                      ),
                    _SettingsTile(
                      icon: Icons.timer_outlined,
                      title: 'Bloquear automaticamente',
                      subtitle: autoLock.minutes <= 0
                          ? 'Desativado. O cofre só tranca manualmente.'
                          : 'Após ${_autoLockLabel(autoLock.minutes)} sem atividade.',
                      trailing: PopupMenuButton<int>(
                        tooltip: 'Tempo de bloqueio',
                        onSelected: (value) => ref
                            .read(autoLockSettingsProvider.notifier)
                            .setMinutes(value),
                        itemBuilder: (context) => [
                          for (final value in const [1, 5, 10, 15, 30, 60, 0])
                            PopupMenuItem(
                              value: value,
                              child: Text(_autoLockLabel(value)),
                            ),
                        ],
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: palette.surfaceMuted,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: palette.divider),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _autoLockLabel(autoLock.minutes),
                                style: context.texts.bodySmall?.copyWith(
                                  fontSize: 11,
                                ),
                              ),
                              Icon(
                                Icons.arrow_drop_down,
                                size: 16,
                                color: palette.inkMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.logout_outlined,
                      title: 'Bloquear ao sair do app',
                      subtitle: 'Ao minimizar ou trocar de aba.',
                      trailing: Switch(
                        value: autoLock.lockOnBackground,
                        onChanged: (value) => ref
                            .read(autoLockSettingsProvider.notifier)
                            .setLockOnBackground(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.password_outlined,
                      title: 'Alterar senha do cofre',
                      subtitle: 'Só re-embrulha a chave mestra; não recriptografa os backups.',
                      onTap: () => _showChangePassword(context, ref),
                    ),
                    _SettingsTile(
                      icon: Icons.key_outlined,
                      title: 'Gerar nova chave de recuperação',
                      subtitle: 'A chave anterior deixa de funcionar.',
                      onTap: () => _showRegenerateRecovery(context, ref),
                    ),
                    _SettingsTile(
                      icon: Icons.lock_outline,
                      title: 'Trancar agora',
                      subtitle:
                          'Remove a chave da memória até o próximo login.',
                      onTap: () {
                        context.go('/');
                        ref.read(vaultControllerProvider.notifier).lock();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                _SettingsSection(
                  title: 'Dados',
                  children: [
                    _SettingsTile(
                      icon: Icons.sync_outlined,
                      title: 'Sincronizar ao abrir',
                      subtitle: 'Requer Google Drive conectado e faz um sync ao desbloquear/retomar.',
                      trailing: Switch(
                        value: syncSettings.autoSyncOnOpen,
                        onChanged: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setAutoSyncOnOpen(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.inventory_2_outlined,
                      title: 'Manter backups',
                      subtitle: syncSettings.backupRetention <= 0
                          ? 'Nunca apagar snapshots completos.'
                          : 'Últimos ${syncSettings.backupRetention} snapshots completos.',
                      trailing: PopupMenuButton<int>(
                        tooltip: 'Retenção de backups',
                        onSelected: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setBackupRetention(value),
                        itemBuilder: (context) => [
                          for (final value in const [5, 10, 20, 50, 100, 0])
                            PopupMenuItem(
                              value: value,
                              child: Text(_retentionLabel(value)),
                            ),
                        ],
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: palette.surfaceMuted,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: palette.divider),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _retentionLabel(syncSettings.backupRetention),
                                style: context.texts.bodySmall?.copyWith(
                                  fontSize: 11,
                                ),
                              ),
                              Icon(
                                Icons.arrow_drop_down,
                                size: 16,
                                color: palette.inkMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.restore_outlined,
                      title: 'Pontos de recuperação',
                      subtitle: 'Desfaça uma sincronização ou restauração inesperada.',
                      onTap: () => showRecoveryPointsDialog(context, ref),
                    ),
                    _SettingsTile(
                      icon: Icons.cloud_outlined,
                      title: 'Backup criptografado',
                      subtitle: backup.lastBackupAt == null
                          ? 'Google Drive ou arquivo local.'
                          : 'Último backup: ${_formatDate(backup.lastBackupAt!)}',
                      onTap: () => context.push('/backup'),
                    ),
                    _SettingsTile(
                      icon: Icons.file_download_outlined,
                      title: 'Importar notas',
                      subtitle:
                          'Evernote (.enex), Markdown (.md) e HTML (.html).',
                      onTap: () => context.push('/import'),
                    ),
                  ],
                ),
                const SizedBox(height: 24),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: palette.divider),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        size: 20,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Como a criptografia funciona',
                              style: context.texts.titleSmall,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'A chave mestra nasce aleatória no seu aparelho e é '
                              'embrulhada com Argon2id + AES-256-GCM. Os backups saem '
                              'daqui selados e o Google vê apenas bytes ilegíveis. '
                              'No Android, iOS, macOS e Windows o banco local usa '
                              'SQLCipher com uma chave guardada pelo sistema. No web, '
                              'o banco usa SQLite3MultipleCiphers com chave derivada '
                              'da senha do cofre e mantida só em memória. O bloqueio '
                              'automático remove a chave mestra da memória.',
                              style: context.texts.bodySmall?.copyWith(
                                color: palette.inkMuted,
                                height: 1.55,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Center(
                  child: Text(
                    '${AppConfig.appName} ${AppConfig.appVersion} • $platformName',
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                      letterSpacing: 0.2,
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

  String _retentionLabel(int value) {
    if (value <= 0) {
      return 'Nunca';
    }
    return '$value backups';
  }

  String _autoLockLabel(int minutes) {
    if (minutes <= 0) {
      return 'Nunca';
    }
    if (minutes == 1) {
      return '1 minuto';
    }
    if (minutes < 60) {
      return '$minutes minutos';
    }
    final hours = minutes ~/ 60;
    return hours == 1 ? '1 hora' : '$hours horas';
  }

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _showChangePassword(BuildContext context, WidgetRef ref) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (context) => const _ChangePasswordDialog(),
    );
    if (changed == true && context.mounted) {
      showAppSnack(
        context,
        'Senha alterada. Faça um novo backup para atualizar o vault.json.',
      );
    }
  }

  Future<void> _showRegenerateRecovery(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => const _RegenerateRecoveryDialog(),
    );
    if (result != null && context.mounted) {
      await showRecoveryKeyDialog(context, recoveryKey: result);
      if (context.mounted) {
        showAppSnack(
          context,
          'Guarde a nova chave. Faça um novo backup para atualizar o cofre no Drive.',
        );
      }
    }
  }
}

class _ChangePasswordDialog extends ConsumerStatefulWidget {
  const _ChangePasswordDialog();

  @override
  ConsumerState<_ChangePasswordDialog> createState() =>
      _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends ConsumerState<_ChangePasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_next.text.length < 8) {
      setState(
        () => _error = 'A nova senha precisa de pelo menos 8 caracteres.',
      );
      return;
    }
    if (_next.text != _confirm.text) {
      setState(() => _error = 'As senhas novas não coincidem.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(vaultControllerProvider.notifier)
          .changePassword(
            currentPassword: _current.text,
            newPassword: _next.text,
          );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Não foi possível alterar a senha: $error');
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
      title: const Text('Alterar senha'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _current,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Senha atual'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _next,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Nova senha'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _confirm,
              obscureText: true,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: 'Confirmar nova senha',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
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
              : const Text('Alterar'),
        ),
      ],
    );
  }
}

class _RegenerateRecoveryDialog extends ConsumerStatefulWidget {
  const _RegenerateRecoveryDialog();

  @override
  ConsumerState<_RegenerateRecoveryDialog> createState() =>
      _RegenerateRecoveryDialogState();
}

class _RegenerateRecoveryDialogState
    extends ConsumerState<_RegenerateRecoveryDialog> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final key = await ref
          .read(vaultControllerProvider.notifier)
          .regenerateRecoveryKey(currentPassword: _password.text);
      if (mounted) {
        Navigator.of(context).pop(key);
      }
    } on VaultUnlockException catch (error) {
      if (mounted) {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Não foi possível gerar a chave: $error');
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
      title: const Text('Nova chave de recuperação'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'A chave atual será invalidada. Informe sua senha para confirmar.',
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _password,
              obscureText: true,
              autofocus: true,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(labelText: 'Senha do cofre'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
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
              : const Text('Gerar chave'),
        ),
      ],
    );
  }
}

class _AppearanceSection extends ConsumerWidget {
  const _AppearanceSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final themeMode = ref.watch(themeModeProvider);
    final selector = SegmentedButton<ThemeMode>(
      segments: const [
        ButtonSegment(
          value: ThemeMode.system,
          icon: Icon(Icons.brightness_auto_outlined, size: 16),
          label: Text('Sistema'),
        ),
        ButtonSegment(
          value: ThemeMode.light,
          icon: Icon(Icons.light_mode_outlined, size: 16),
          label: Text('Claro'),
        ),
        ButtonSegment(
          value: ThemeMode.dark,
          icon: Icon(Icons.dark_mode_outlined, size: 16),
          label: Text('Escuro'),
        ),
      ],
      selected: {themeMode},
      onSelectionChanged: (selection) {
        ref.read(themeModeProvider.notifier).setMode(selection.first);
      },
    );
    final title = Row(
      children: [
        const _SectionIcon(icon: Icons.palette_outlined),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Tema', style: context.texts.titleSmall),
              const SizedBox(height: 2),
              Text(
                'Claro, escuro ou acompanhar o sistema.',
                style: context.texts.bodySmall?.copyWith(
                  color: palette.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 540) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(height: 12),
                SizedBox(width: double.infinity, child: selector),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: title),
              const SizedBox(width: 12),
              selector,
            ],
          );
        },
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            title.toUpperCase(),
            style: context.texts.labelSmall?.copyWith(
              fontSize: 10,
              letterSpacing: 1.2,
              color: palette.inkMuted,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: palette.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: palette.divider),
          ),
          child: Column(
            children: [
              for (var index = 0; index < children.length; index++) ...[
                if (index > 0)
                  Divider(height: 1, indent: 54, color: palette.divider),
                children[index],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            _SectionIcon(icon: icon),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.texts.titleSmall),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: context.texts.bodySmall?.copyWith(
                      color: palette.inkMuted,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 12),
              trailing!,
            ] else if (onTap != null)
              Icon(Icons.chevron_right, size: 18, color: palette.inkMuted),
          ],
        ),
      ),
    );
  }
}

class _SectionIcon extends StatelessWidget {
  const _SectionIcon({required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: palette.surfaceMuted,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.divider),
      ),
      child: Icon(icon, size: 17, color: palette.inkMuted),
    );
  }
}
