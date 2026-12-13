import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../security/vault_controller.dart';

/// Dispara uma sincronização ao abrir o app/retomar, se houver uma sessão do
/// Drive conectada e a opção estiver ativa.
class AutoSyncScope extends ConsumerStatefulWidget {
  const AutoSyncScope({super.key, required this.child});

  final Widget child;

  static bool shouldSync({
    required VaultState vault,
    required SyncSettings? settings,
    required BackupState backup,
    DateTime? now,
  }) {
    return _AutoSyncScopeState.shouldSync(
      vault: vault,
      settings: settings,
      backup: backup,
      now: now,
    );
  }

  @override
  ConsumerState<AutoSyncScope> createState() => _AutoSyncScopeState();
}

class _AutoSyncScopeState extends ConsumerState<AutoSyncScope> {
  late final AppLifecycleListener _lifecycle;
  bool _syncing = false;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _maybeSync();
      }
    });
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _schedule();
    }
  }

  void _schedule() {
    if (_scheduled) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) {
        _maybeSync();
      }
    });
  }

  static bool shouldSync({
    required VaultState vault,
    required SyncSettings? settings,
    required BackupState backup,
    DateTime? now,
  }) {
    if (!vault.isUnlocked || vault.session == null) {
      return false;
    }
    if (settings == null || !settings.autoSyncOnOpen) {
      return false;
    }
    if (!backup.connected || backup.busy) {
      return false;
    }
    final lastSyncAt = backup.lastSyncAt;
    if (lastSyncAt != null &&
        (now ?? DateTime.now()).difference(lastSyncAt) <
            const Duration(minutes: 1)) {
      return false;
    }
    return true;
  }

  Future<void> _maybeSync() async {
    if (_syncing) {
      return;
    }
    final vault = ref.read(vaultControllerProvider);
    final settings = ref.read(syncSettingsProvider).value;
    final backup = ref.read(backupControllerProvider);
    if (!shouldSync(vault: vault, settings: settings, backup: backup)) {
      return;
    }
    final session = vault.session;
    if (session == null) {
      return;
    }

    _syncing = true;
    try {
      await ref.read(backupControllerProvider.notifier).syncNow(session);
    } finally {
      _syncing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Garante que o BackupController inicialize a sessão salva do Drive.
    ref.watch(backupControllerProvider.select((state) => state.connected));
    ref.watch(syncSettingsProvider);
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _schedule();
        }
      },
    );
    ref.listen<bool>(
      backupControllerProvider.select((state) => state.connected),
      (previous, next) {
        if (next) {
          _schedule();
        }
      },
    );
    ref.listen<AsyncValue<SyncSettings>>(syncSettingsProvider, (
      previous,
      next,
    ) {
      if (next.value?.autoSyncOnOpen == true) {
        _schedule();
      }
    });
    return widget.child;
  }
}
