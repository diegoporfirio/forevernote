import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_config.dart';
import '../../core/platform_support.dart';
import '../../l10n/app_strings.dart';
import '../../data/database_maintenance.dart';
import '../../providers.dart';
import '../../widgets/app_logo.dart';
import '../../widgets/dialogs.dart';
import '../habits/habit_reminder_scope.dart';
import '../reminders/reminder_scope.dart';
import '../notes/quick_capture_scope.dart';
import 'create_vault_screen.dart';
import 'unlock_screen.dart';

/// Decides what to show before releasing the app: onboarding, unlock, or
/// the content of the current route.
class VaultGate extends ConsumerWidget {
  const VaultGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vault = ref.watch(vaultControllerProvider);
    final database = ref.watch(databaseReadyProvider);
    final content = switch (vault.status) {
      VaultStatus.loading => const _VaultSplash(),
      VaultStatus.absent => const CreateVaultScreen(),
      VaultStatus.error => _VaultStorageFailure(
        message:
            vault.errorMessage ??
            context.tr('Não foi possível ler os dados do cofre.'),
        onRetry: () => ref.read(vaultControllerProvider.notifier).reload(),
      ),
      VaultStatus.locked => const UnlockScreen(),
      VaultStatus.unlocked => switch (database) {
        AsyncLoading() => const _VaultSplash(),
        AsyncError(:final error) => _DatabaseFailure(
          error: error,
          onRetry: () => ref.invalidate(databaseReadyProvider),
        ),
        _ => QuickCaptureScope(
          child: ReminderScope(child: HabitReminderScope(child: child)),
        ),
      },
    };
    final keyed = KeyedSubtree(key: ValueKey(vault.status), child: content);
    // Never cross-fade out of the unlocked content: when the vault locks, the
    // notes must disappear on the first frame instead of lingering during a
    // fade transition over the unlock screen.
    if (vault.status != VaultStatus.unlocked) {
      return keyed;
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 260),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      child: keyed,
    );
  }
}

class _VaultStorageFailure extends StatelessWidget {
  const _VaultStorageFailure({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 40),
                const SizedBox(height: 16),
                Text(
                  context.tr('Não foi possível ler os dados do cofre'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                SelectableText(
                  message,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                Text(
                  context.tr(
                    'Nenhum dado foi apagado. Verifique o armazenamento seguro ou restaure um backup.',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(context.tr('Tentar novamente')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DatabaseFailure extends StatelessWidget {
  const _DatabaseFailure({required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 40),
                const SizedBox(height: 16),
                Text(
                  context.tr('Não foi possível abrir o cofre local'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                SelectableText(
                  '$error',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                Text(
                  context.tr(
                    'Nenhum dado foi apagado. Verifique a senha do cofre ou restaure um backup criptografado.',
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.icon(
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh, size: 18),
                      label: Text(context.tr('Tentar novamente')),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _reset(context),
                      icon: Icon(
                        isWeb
                            ? Icons.delete_outline
                            : Icons.restore_page_outlined,
                        size: 18,
                      ),
                      label: Text(
                        isWeb
                            ? context.tr('Apagar banco local e recarregar')
                            : context.tr('Recriar banco local'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _reset(BuildContext context) async {
    final confirmed = await showConfirmDialog(
      context,
      title: isWeb
          ? context.tr('Apagar o banco local?')
          : context.tr('Recriar banco local?'),
      message: isWeb
          ? context.tr(
              'As notas armazenadas neste navegador serão apagadas. Os backups no Google Drive não são afetados. Depois de recarregar, você pode restaurar um backup.',
            )
          : context.tr(
              'O arquivo atual do banco local será movido para uma cópia de segurança na pasta de dados e um novo banco vazio será criado. Os backups no Google Drive não são afetados. Depois, você poderá desbloquear e sincronizar ou restaurar um backup (.fnec).',
            ),
      confirmLabel: isWeb
          ? context.tr('Apagar')
          : context.tr('Recriar banco local'),
      destructive: isWeb,
    );
    if (!confirmed) {
      return;
    }
    if (isWeb) {
      await resetLocalDatabaseAndReload();
    } else {
      await archiveAndResetLocalDatabase();
      onRetry();
    }
  }
}

class _VaultSplash extends StatelessWidget {
  const _VaultSplash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppMark(size: 64, radius: 18),
            const SizedBox(height: 22),
            Text(
              AppConfig.appName,
              style: Theme.of(context).textTheme.headlineMedium
                  ?.copyWith(fontFamily: 'Lora', fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 18),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
      ),
    );
  }
}
