import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_config.dart';
import '../../l10n/app_strings.dart';
import '../../core/formatting.dart';
import '../../providers.dart';
import '../../services/maintenance/vault_operation_coordinator.dart';

/// Saves an encrypted `.fnec` snapshot to the chosen folder while the vault is
/// unlocked, at most once per day when automatic backup is enabled.
class FileBackupScope extends ConsumerStatefulWidget {
  const FileBackupScope({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<FileBackupScope> createState() => _FileBackupScopeState();
}

class _FileBackupScopeState extends ConsumerState<FileBackupScope> {
  Timer? _timer;
  bool _running = false;
  VaultOperationCoordinator? _coordinator;

  @override
  void initState() {
    super.initState();
    _coordinator = ref.read(vaultOperationCoordinatorProvider);
    _coordinator!.deletionState.addListener(_onDeletionStateChanged);
    _startTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeBackup());
  }

  @override
  void dispose() {
    _coordinator?.deletionState.removeListener(_onDeletionStateChanged);
    _timer?.cancel();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(hours: 6), (_) => _maybeBackup());
  }

  void _onDeletionStateChanged() {
    if (!mounted) {
      return;
    }
    if (ref.read(vaultOperationCoordinatorProvider).isDeleting) {
      _timer?.cancel();
      return;
    }
    if (ref.read(vaultControllerProvider).isUnlocked) {
      _startTimer();
    }
  }

  Future<void> _maybeBackup() async {
    if (_running || ref.read(vaultOperationCoordinatorProvider).isDeleting) {
      return;
    }
    final vault = ref.read(vaultControllerProvider);
    final session = vault.session;
    if (!vault.isUnlocked || session == null) {
      return;
    }
    final settings = ref.read(fileBackupSettingsProvider).value;
    if (settings == null) {
      return;
    }
    final service = ref.read(fileBackupServiceProvider);
    if (!service.supportsFolder) {
      return;
    }
    final now = DateTime.now();
    if (!shouldRunAutoBackup(
      auto: settings.auto,
      folder: settings.folder,
      lastBackupAt: settings.lastBackupAt,
      now: now,
    )) {
      return;
    }
    _running = true;
    try {
      await ref
          .read(vaultOperationCoordinatorProvider)
          .runExclusive<void>(
            kind: VaultOperationKind.backup,
            action: (token) async {
              token.throwIfCancelled();
              final operation = ref.read(operationInProgressProvider.notifier);
              operation.set(true);
              try {
                final controller = ref.read(backupControllerProvider.notifier);
                final bytes = controller.buildBackupStream(session);
                await service.saveStream(
                  folder: settings.folder!,
                  fileName:
                      '${AppConfig.backupFilePrefix}-${timestampForFile(now)}.fnec',
                  bytes: bytes,
                  bookmark: settings.bookmark,
                );
                token.throwIfCancelled();
              } finally {
                operation.set(false);
              }
            },
          );
      await ref.read(fileBackupSettingsProvider.notifier).markBackup(now);
    } catch (error) {
      // Automatic backups must never break the app, but the failure must be
      // visible in the backup screen instead of being silently swallowed.
      if (kDebugMode) {
        debugPrint('Automatic file backup failed: $error');
      }
      if (mounted) {
        await ref
            .read(fileBackupSettingsProvider.notifier)
            .markError(
              AppStrings.tr(
                'Falha no backup automático na pasta: {error}',
                args: {'error': error},
              ),
            );
      }
    } finally {
      _running = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _maybeBackup();
        }
      },
    );
    ref.listen(fileBackupSettingsProvider, (previous, next) {
      if (next.hasValue) {
        _maybeBackup();
      }
    });
    return widget.child;
  }
}
