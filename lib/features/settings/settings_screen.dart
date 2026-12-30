import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/app_config.dart';
import '../../core/app_theme.dart';
import '../../core/non_fatal_errors.dart';
import '../../core/platform_support.dart';
import '../../l10n/app_strings.dart';
import '../../providers.dart';
import '../../security/password_policy.dart';
import 'delete_all_data_dialog.dart';
import 'recovery_points_dialog.dart';
import '../../security/vault_models.dart';
import '../../widgets/dialogs.dart';
import '../vault/recovery_key_dialog.dart';
import '../backup/selective_export_dialog.dart';
import '../habits/habit_method_dialog.dart';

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
              ? context.tr('Desbloqueio rápido ativado.')
              : context.tr('Desbloqueio rápido desativado.'),
        );
      }
    } on VaultUnlockException catch (error) {
      if (context.mounted) {
        showAppSnack(context, AppStrings.tr(error.message), error: true);
      }
    } catch (_) {
      if (context.mounted) {
        showAppSnack(
          context,
          value
              ? context.tr('Não foi possível ativar o desbloqueio rápido.')
              : context.tr('Não foi possível desativar o desbloqueio rápido.'),
          error: true,
        );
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
    final privacy =
        ref.watch(privacySettingsProvider).value ?? const PrivacySettings();
    final syncSettings =
        ref.watch(syncSettingsProvider).value ?? const SyncSettings();
    final habitsEnabled = ref.watch(habitsEnabledProvider).value ?? false;

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
          tooltip: context.tr('Voltar'),
        ),
        title: Text(
          context.tr('Configurações'),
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
                  context.tr('Ajustes do aplicativo'),
                  style: context.texts.displaySmall?.copyWith(
                    fontFamily: 'Lora',
                    fontSize: 32,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  context.tr('Aparência, segurança do cofre e backups.'),
                  style: context.texts.bodyMedium?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
                const SizedBox(height: 28),
                _SettingsSection(
                  title: context.tr('Aparência'),
                  children: const [_AppearanceSection(), _LanguageSection()],
                ),
                const SizedBox(height: 24),
                _SettingsSection(
                  title: context.tr('Hábitos'),
                  children: [
                    _HabitEnableTile(enabled: habitsEnabled),
                    if (habitsEnabled)
                      _SettingsTile(
                        icon: Icons.checklist_rtl,
                        title: context.tr('Gerenciar hábitos'),
                        subtitle: context.tr(
                          'Criar, editar, arquivar e configurar lembretes.',
                        ),
                        onTap: () => context.push('/habits'),
                      ),
                    if (habitsEnabled)
                      _SettingsTile(
                        icon: Icons.science_outlined,
                        title: context.tr('Como funciona o método'),
                        subtitle: context.tr(
                          'Âncora, versão mínima, consistência e revisão.',
                        ),
                        onTap: () => showHabitMethodDialog(context),
                      ),
                  ],
                ),
                const SizedBox(height: 24),
                _SettingsSection(
                  title: context.tr('Cofre e segurança'),
                  children: [
                    if (supportsBiometricQuickUnlock)
                      _SettingsTile(
                        icon: Icons.fingerprint,
                        title: context.tr('Desbloqueio rápido'),
                        subtitle: vault.biometricsAvailable
                            ? context.tr(
                                'A chave fica no armazenamento seguro do sistema.',
                              )
                            : context.tr(
                                'Biometria indisponível neste aparelho.',
                              ),
                        trailing: Switch(
                          value: vault.biometricsEnabled,
                          onChanged:
                              (vault.biometricsAvailable ||
                                  vault.biometricsEnabled)
                              ? (value) =>
                                    _toggleBiometrics(context, ref, value)
                              : null,
                        ),
                      ),
                    if (supportsScreenCaptureBlocking)
                      _SettingsTile(
                        icon: Icons.no_photography_outlined,
                        title: context.tr('Bloquear capturas de tela'),
                        subtitle: context.tr(
                          'Impede prints e miniaturas no seletor de apps no Android.',
                        ),
                        trailing: Switch(
                          value: privacy.blockScreenshots,
                          onChanged: (value) => ref
                              .read(privacySettingsProvider.notifier)
                              .setBlockScreenshots(value),
                        ),
                      ),
                    _SettingsTile(
                      icon: Icons.notifications_active_outlined,
                      title: context.tr('Mostrar texto dos lembretes'),
                      subtitle: context.tr(
                        'Exibe o título da nota, o texto do lembrete e o nome do hábito nas notificações. Desativado, apenas um aviso genérico é mostrado.',
                      ),
                      trailing: Switch(
                        value: privacy.showReminderContent,
                        onChanged: (value) => ref
                            .read(privacySettingsProvider.notifier)
                            .setShowReminderContent(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.timer_outlined,
                      title: context.tr('Bloquear automaticamente'),
                      subtitle: autoLock.minutes <= 0
                          ? context.tr(
                              'Desativado. O cofre só tranca manualmente.',
                            )
                          : context.tr(
                              'Após {time} sem atividade.',
                              args: {'time': _autoLockLabel(autoLock.minutes)},
                            ),
                      trailing: PopupMenuButton<int>(
                        tooltip: context.tr('Tempo de bloqueio'),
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
                      title: context.tr('Bloquear ao sair do app'),
                      subtitle: context.tr(
                        'Na hora, ao minimizar ou trocar de aba.',
                      ),
                      trailing: Switch(
                        value: autoLock.lockOnBackground,
                        onChanged: (value) => ref
                            .read(autoLockSettingsProvider.notifier)
                            .setLockOnBackground(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.password_outlined,
                      title: context.tr('Alterar senha do cofre'),
                      subtitle: context.tr(
                        'Só re-embrulha a chave mestra; não recriptografa os backups.',
                      ),
                      onTap: () => _showChangePassword(context, ref),
                    ),
                    _SettingsTile(
                      icon: Icons.key_outlined,
                      title: context.tr('Gerar nova chave de recuperação'),
                      subtitle: context.tr(
                        'A chave anterior deixa de funcionar.',
                      ),
                      onTap: () => _showRegenerateRecovery(context, ref),
                    ),
                    _SettingsTile(
                      icon: Icons.lock_outline,
                      title: context.tr('Trancar agora'),
                      subtitle: context.tr(
                        'Remove a chave da memória até o próximo login.',
                      ),
                      onTap: () {
                        context.go('/');
                        ref.read(vaultControllerProvider.notifier).lock();
                      },
                    ),
                    if (kDebugMode)
                      _SettingsTile(
                        icon: Icons.bug_report_outlined,
                        title: context.tr(
                          'Erros não fatais suprimidos nesta sessão',
                        ),
                        subtitle: '${NonFatalErrors.suppressedCount}',
                      ),
                  ],
                ),
                const SizedBox(height: 24),
                _SettingsSection(
                  title: context.tr('Dados'),
                  children: [
                    _SettingsTile(
                      icon: Icons.sync_outlined,
                      title: context.tr('Sincronizar ao abrir'),
                      subtitle: context.tr(
                        'Requer Google Drive conectado e faz um sync ao desbloquear/retomar.',
                      ),
                      trailing: Switch(
                        value: syncSettings.autoSyncOnOpen,
                        onChanged: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setAutoSyncOnOpen(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.sync_alt_outlined,
                      title: context.tr('Sincronizar após alterações'),
                      subtitle: context.tr(
                        'Envia as mudanças locais após alguns segundos.',
                      ),
                      trailing: Switch(
                        value: syncSettings.autoSyncOnChange,
                        onChanged: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setAutoSyncOnChange(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.verified_outlined,
                      title: context.tr('Verificar rollback'),
                      subtitle: context.tr(
                        'Recusa sincronizar se a nuvem parecer mais antiga.',
                      ),
                      trailing: Switch(
                        value: syncSettings.syncIntegrityCheck,
                        onChanged: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setSyncIntegrityCheck(value),
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.timer_outlined,
                      title: context.tr('Sincronizar enquanto aberto'),
                      subtitle: syncSettings.autoSyncIntervalMinutes <= 0
                          ? context.tr('Desativado.')
                          : context.tr(
                              'A cada {minutes} minuto(s).',
                              args: {
                                'minutes': syncSettings.autoSyncIntervalMinutes,
                              },
                            ),
                      trailing: PopupMenuButton<int>(
                        tooltip: context.tr('Intervalo de sincronização'),
                        onSelected: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setAutoSyncInterval(value),
                        itemBuilder: (context) => [
                          for (final value in const [1, 5, 15, 30, 60, 0])
                            PopupMenuItem(
                              value: value,
                              child: Text(_intervalLabel(value)),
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
                                _intervalLabel(
                                  syncSettings.autoSyncIntervalMinutes,
                                ),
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
                      icon: Icons.inventory_2_outlined,
                      title: context.tr('Manter backups'),
                      subtitle: syncSettings.backupRetention <= 0
                          ? context.tr('Nunca apagar snapshots completos.')
                          : context.tr(
                              'Últimos {count} snapshots completos.',
                              args: {'count': syncSettings.backupRetention},
                            ),
                      trailing: PopupMenuButton<int>(
                        tooltip: context.tr('Retenção de backups'),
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
                      icon: Icons.history_outlined,
                      title: context.tr('Manter deltas de sincronização'),
                      subtitle: syncSettings.deltaRetentionDays <= 0
                          ? context.tr('Nunca apagar deltas.')
                          : context.tr(
                              'Deltas cobertos por um snapshot e com mais de {days} dias.',
                              args: {'days': syncSettings.deltaRetentionDays},
                            ),
                      trailing: PopupMenuButton<int>(
                        tooltip: context.tr('Retenção de deltas'),
                        onSelected: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setDeltaRetention(value),
                        itemBuilder: (context) => [
                          for (final value in const [7, 30, 90, 0])
                            PopupMenuItem(
                              value: value,
                              child: Text(_deltaRetentionLabel(value)),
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
                                _deltaRetentionLabel(
                                  syncSettings.deltaRetentionDays,
                                ),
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
                      icon: Icons.cloud_download_outlined,
                      title: context.tr('Cache local de anexos'),
                      subtitle: syncSettings.blobCacheLimitMb <= 0
                          ? context.tr(
                              'Sem limite: anexos baixados ficam no aparelho.',
                            )
                          : context.tr(
                              'Anexos e imagens sob demanda até {mb} MB; os mais antigos são baixados de novo quando abertos.',
                              args: {'mb': syncSettings.blobCacheLimitMb},
                            ),
                      trailing: PopupMenuButton<int>(
                        tooltip: context.tr('Limite do cache de anexos'),
                        onSelected: (value) => ref
                            .read(syncSettingsProvider.notifier)
                            .setBlobCacheLimitMb(value),
                        itemBuilder: (context) => [
                          for (final value in const [
                            256,
                            512,
                            1024,
                            2048,
                            4096,
                            0,
                          ])
                            PopupMenuItem(
                              value: value,
                              child: Text(_cacheLimitLabel(value)),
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
                                _cacheLimitLabel(syncSettings.blobCacheLimitMb),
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
                      icon: Icons.document_scanner_outlined,
                      title: context.tr('Reindexar PDFs e imagens'),
                      subtitle: context.tr(
                        'Atualiza o texto pesquisável dos anexos.',
                      ),
                      onTap: () {
                        unawaited(
                          ref
                              .read(searchIndexServiceProvider)
                              .reindexAll()
                              .catchError((Object error) {
                                if (context.mounted) {
                                  showAppSnack(
                                    context,
                                    context.tr(
                                      'Não foi possível reindexar: {error}',
                                      args: {'error': error},
                                    ),
                                    error: true,
                                  );
                                }
                              }),
                        );
                        showAppSnack(
                          context,
                          context.tr('Reindexação iniciada.'),
                        );
                      },
                    ),
                    _SettingsTile(
                      icon: Icons.restore_outlined,
                      title: context.tr('Pontos de recuperação'),
                      subtitle: context.tr(
                        'Desfaça uma sincronização ou restauração inesperada.',
                      ),
                      onTap: () => showRecoveryPointsDialog(context, ref),
                    ),
                    _SettingsTile(
                      icon: Icons.notifications_outlined,
                      title: context.tr('Central de lembretes'),
                      subtitle: context.tr(
                        'Próximos, vencidos, adiar, editar e recorrência.',
                      ),
                      onTap: () => context.push('/reminders'),
                    ),
                    _SettingsTile(
                      icon: Icons.cloud_outlined,
                      title: context.tr('Backup criptografado'),
                      subtitle: backup.lastBackupAt == null
                          ? context.tr('Google Drive ou arquivo local.')
                          : context.tr(
                              'Último backup: {date}',
                              args: {'date': _formatDate(backup.lastBackupAt!)},
                            ),
                      onTap: () => context.push('/backup'),
                    ),
                    _SettingsTile(
                      icon: Icons.storage_outlined,
                      title: context.tr('Gerenciador de armazenamento'),
                      subtitle: context.tr(
                        'Maiores notas/anexos, duplicados, mídia órfã e limpeza da lixeira.',
                      ),
                      onTap: () => context.push('/storage'),
                    ),
                    _SettingsTile(
                      icon: Icons.ios_share_outlined,
                      title: context.tr('Exportar por caderno ou seleção'),
                      subtitle: context.tr(
                        'Backup .fnec seletivo ou ZIP com Markdown/HTML e anexos.',
                      ),
                      onTap: () => showSelectiveExportDialog(
                        context,
                        ref,
                        initialNotebookId: ref
                            .read(notesFilterProvider)
                            .notebookId,
                      ),
                    ),
                    _SettingsTile(
                      icon: Icons.file_download_outlined,
                      title: context.tr('Importar notas'),
                      subtitle: context.tr(
                        'Evernote (.enex), Markdown (.md), HTML (.html) e Word (.docx).',
                      ),
                      onTap: () => context.push('/import'),
                    ),
                    _SettingsTile(
                      icon: Icons.delete_forever_outlined,
                      title: context.tr('Apagar todos os dados'),
                      subtitle: context.tr(
                        'Remove notas, cofre, chaves e backups na nuvem.',
                      ),
                      danger: true,
                      onTap: () => _deleteEverything(context, ref),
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
                              context.tr('Como a criptografia funciona'),
                              style: context.texts.titleSmall,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              context.tr(
                                'A chave mestra nasce aleatória no seu aparelho e é '
                                'embrulhada com Argon2id + AES-256-GCM. Os backups saem '
                                'daqui selados e o Google vê apenas bytes ilegíveis. '
                                'No Android, iOS, macOS e Windows o banco local usa '
                                'SQLCipher com uma chave guardada pelo sistema. No web, '
                                'o banco usa SQLite3MultipleCiphers com chave derivada '
                                'da senha do cofre e mantida só em memória. O bloqueio '
                                'automático remove a chave mestra da memória.',
                              ),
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
      return AppStrings.tr('Nunca');
    }
    return AppStrings.tr('{count} backups', args: {'count': value});
  }

  String _deltaRetentionLabel(int days) {
    if (days <= 0) {
      return AppStrings.tr('Nunca');
    }
    return AppStrings.tr('{count} dias', args: {'count': days});
  }

  String _cacheLimitLabel(int mb) {
    if (mb <= 0) {
      return AppStrings.tr('Sem limite');
    }
    if (mb >= 1024 && mb % 1024 == 0) {
      final gb = mb ~/ 1024;
      return AppStrings.tr('{gb} GB', args: {'gb': gb});
    }
    return AppStrings.tr('{mb} MB', args: {'mb': mb});
  }

  String _intervalLabel(int minutes) {
    if (minutes <= 0) {
      return AppStrings.tr('Desativado');
    }
    if (minutes == 1) {
      return AppStrings.tr('1 minuto');
    }
    return AppStrings.tr('{count} minutos', args: {'count': minutes});
  }

  String _autoLockLabel(int minutes) {
    if (minutes <= 0) {
      return AppStrings.tr('Nunca');
    }
    if (minutes == 1) {
      return AppStrings.tr('1 minuto');
    }
    if (minutes < 60) {
      return AppStrings.tr('{count} minutos', args: {'count': minutes});
    }
    final hours = minutes ~/ 60;
    return hours == 1
        ? AppStrings.tr('1 hora')
        : AppStrings.tr('{count} horas', args: {'count': hours});
  }

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.day)}/${two(local.month)}/${local.year} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _deleteEverything(BuildContext context, WidgetRef ref) async {
    final deleted = await showDeleteAllDataDialog(context, ref);
    if (!deleted || !context.mounted) {
      return;
    }
    showAppSnack(context, context.tr('Todos os dados foram apagados.'));
    context.go('/');
  }

  Future<void> _showChangePassword(BuildContext context, WidgetRef ref) async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (context) => const _ChangePasswordDialog(),
    );
    if (changed == true && context.mounted) {
      showAppSnack(
        context,
        context.tr(
          'Senha alterada. Faça um novo backup para atualizar o vault.json.',
        ),
      );
    }
  }

  Future<void> _showRegenerateRecovery(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const _RegenerateRecoveryDialog(),
    );
    if (changed == true && context.mounted) {
      showAppSnack(
        context,
        context.tr(
          'Guarde a nova chave. Faça um novo backup para atualizar o cofre no Drive.',
        ),
      );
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
    if (_busy) {
      return;
    }
    final policyError = PasswordPolicy.validateNewPassword(
      _next.text,
      minLengthMessage: 'A nova senha precisa de pelo menos 12 caracteres.',
    );
    if (policyError != null) {
      setState(() => _error = policyError);
      return;
    }
    if (_next.text != _confirm.text) {
      setState(() => _error = AppStrings.tr('As senhas novas não coincidem.'));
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
        setState(
          () => _error = AppStrings.tr(
            'Não foi possível alterar a senha: {error}',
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
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(context.tr('Alterar senha')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: _current,
                  obscureText: true,
                  enabled: !_busy,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: context.tr('Senha atual'),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _next,
                  obscureText: true,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: context.tr('Nova senha'),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _confirm,
                  obscureText: true,
                  enabled: !_busy,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: context.tr('Confirmar nova senha'),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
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
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(context.tr('Alterar')),
          ),
        ],
      ),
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
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final notifier = ref.read(vaultControllerProvider.notifier);
    try {
      final pending = await notifier.prepareRecoveryKeyRegeneration(
        currentPassword: _password.text,
      );
      if (!mounted) {
        // Nothing was committed yet; the previous recovery key remains valid.
        return;
      }
      final confirmed = await showRecoveryKeyDialog(
        context,
        recoveryKey: pending.recoveryKey,
        title: context.tr('Nova chave de recuperação'),
      );
      if (!confirmed) {
        if (mounted) {
          setState(
            () => _error = AppStrings.tr(
              'Confirme que guardou a nova chave para concluir a alteração.',
            ),
          );
        }
        return;
      }
      await notifier.commitRecoveryKeyRegeneration(pending);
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
            'Não foi possível gerar a chave: {error}',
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
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(context.tr('Nova chave de recuperação')),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  context.tr(
                    'A chave atual será invalidada. Informe sua senha para confirmar.',
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _password,
                  obscureText: true,
                  autofocus: true,
                  enabled: !_busy,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: context.tr('Senha do cofre'),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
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
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(context.tr('Gerar chave')),
          ),
        ],
      ),
    );
  }
}

class _HabitEnableTile extends ConsumerStatefulWidget {
  const _HabitEnableTile({required this.enabled});

  final bool enabled;

  @override
  ConsumerState<_HabitEnableTile> createState() => _HabitEnableTileState();
}

class _HabitEnableTileState extends ConsumerState<_HabitEnableTile> {
  bool _busy = false;

  Future<void> _toggle(bool value) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref.read(habitServiceProvider).setEnabled(value);
      if (mounted) {
        showAppSnack(
          context,
          value
              ? context.tr('Hábitos habilitados.')
              : context.tr('Hábitos desabilitados.'),
        );
      }
    } catch (_) {
      if (mounted) {
        showAppSnack(
          context,
          value
              ? context.tr('Não foi possível habilitar os hábitos.')
              : context.tr('Não foi possível desabilitar os hábitos.'),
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
    return _SettingsTile(
      icon: Icons.fact_check_outlined,
      title: context.tr('Habilitar hábitos'),
      subtitle: widget.enabled
          ? context.tr('Hábitos de hoje ficam no topo da página inicial.')
          : context.tr(
              'Ative para criar o caderno Hábitos e acompanhar hábitos na página inicial.',
            ),
      trailing: Switch(
        key: const ValueKey('habits-enabled-switch'),
        value: widget.enabled,
        onChanged: _busy ? null : _toggle,
      ),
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
      segments: [
        ButtonSegment(
          value: ThemeMode.system,
          icon: Icon(Icons.brightness_auto_outlined, size: 16),
          label: Text(context.tr('Sistema')),
        ),
        ButtonSegment(
          value: ThemeMode.light,
          icon: Icon(Icons.light_mode_outlined, size: 16),
          label: Text(context.tr('Claro')),
        ),
        ButtonSegment(
          value: ThemeMode.dark,
          icon: Icon(Icons.dark_mode_outlined, size: 16),
          label: Text(context.tr('Escuro')),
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
              Text(context.tr('Tema'), style: context.texts.titleSmall),
              const SizedBox(height: 2),
              Text(
                context.tr('Claro, escuro ou acompanhar o sistema.'),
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

class _LanguageSection extends ConsumerWidget {
  const _LanguageSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final mode = ref.watch(localeModeProvider).value ?? AppLocaleMode.system;
    String label(AppLocaleMode value) => switch (value) {
      AppLocaleMode.system => context.tr('Sistema'),
      AppLocaleMode.en => 'English',
      AppLocaleMode.pt => 'Português',
    };

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const _SectionIcon(icon: Icons.translate_outlined),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.tr('Idioma'), style: context.texts.titleSmall),
                const SizedBox(height: 2),
                Text(
                  context.tr(
                    'Padrão do sistema; escolha um idioma para fixar.',
                  ),
                  style: context.texts.bodySmall?.copyWith(
                    color: palette.inkMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          PopupMenuButton<AppLocaleMode>(
            tooltip: context.tr('Idioma'),
            onSelected: (value) =>
                ref.read(localeModeProvider.notifier).setMode(value),
            itemBuilder: (context) => [
              for (final value in AppLocaleMode.values)
                PopupMenuItem(value: value, child: Text(label(value))),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: palette.surfaceMuted,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: palette.divider),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label(mode),
                    style: context.texts.bodySmall?.copyWith(fontSize: 11),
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
        ],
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
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool danger;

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
            _SectionIcon(
              icon: icon,
              color: danger ? Theme.of(context).colorScheme.error : null,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: context.texts.titleSmall?.copyWith(
                      color: danger
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                  ),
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
  const _SectionIcon({required this.icon, this.color});

  final IconData icon;
  final Color? color;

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
      child: Icon(icon, size: 17, color: color ?? palette.inkMuted),
    );
  }
}
