import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers.dart';
import '../../security/vault_controller.dart';
import '../../services/maintenance/vault_operation_coordinator.dart';
import 'sync_status.dart';

enum AutoSyncTrigger { open, resume, periodic, change }

/// Runs background sync when the vault is unlocked and Drive is connected.
///
/// Sync is triggered when the app opens or resumes, periodically while the app
/// is open, and shortly after local changes are written to the database.
class AutoSyncScope extends ConsumerStatefulWidget {
  const AutoSyncScope({super.key, required this.child});

  final Widget child;

  static bool shouldSync({
    required VaultState vault,
    required SyncSettings? settings,
    required BackupState backup,
    AutoSyncTrigger trigger = AutoSyncTrigger.open,
    DateTime? now,
  }) {
    return _AutoSyncScopeState.shouldSync(
      vault: vault,
      settings: settings,
      backup: backup,
      trigger: trigger,
      now: now,
    );
  }

  @override
  ConsumerState<AutoSyncScope> createState() => _AutoSyncScopeState();
}

class _AutoSyncScopeState extends ConsumerState<AutoSyncScope> {
  static const Duration _minimumInterval = Duration(minutes: 1);
  static const Duration _changeDebounce = Duration(seconds: 20);

  late final AppLifecycleListener _lifecycle;
  VaultOperationCoordinator? _coordinator;
  Timer? _periodic;
  Timer? _debounce;
  StreamSubscription<Set<TableUpdate>>? _updates;
  bool _syncing = false;
  bool _scheduled = false;
  DateTime? _suppressChangesUntil;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
    _coordinator = ref.read(vaultOperationCoordinatorProvider);
    _coordinator!.deletionState.addListener(_onDeletionStateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _schedule(AutoSyncTrigger.open);
        _reschedulePeriodic();
        _syncListenerWithState();
      }
    });
  }

  @override
  void dispose() {
    _coordinator?.deletionState.removeListener(_onDeletionStateChanged);
    _periodic?.cancel();
    _debounce?.cancel();
    _updates?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  void _onDeletionStateChanged() {
    if (!mounted) {
      return;
    }
    if (ref.read(vaultOperationCoordinatorProvider).isDeleting) {
      _periodic?.cancel();
      _debounce?.cancel();
      return;
    }
    if (ref.read(vaultControllerProvider).isUnlocked) {
      _reschedulePeriodic();
    }
  }

  void _onLifecycleChanged(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _schedule(AutoSyncTrigger.resume);
      _reschedulePeriodic();
    }
  }

  void _schedule(AutoSyncTrigger trigger) {
    if (_scheduled) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) {
        _maybeSync(trigger);
      }
    });
  }

  static bool shouldSync({
    required VaultState vault,
    required SyncSettings? settings,
    required BackupState backup,
    AutoSyncTrigger trigger = AutoSyncTrigger.open,
    DateTime? now,
  }) {
    if (!vault.isUnlocked || vault.session == null) {
      return false;
    }
    if (settings == null) {
      return false;
    }
    switch (trigger) {
      case AutoSyncTrigger.open:
      case AutoSyncTrigger.resume:
        if (!settings.autoSyncOnOpen) {
          return false;
        }
      case AutoSyncTrigger.periodic:
        if (settings.autoSyncIntervalMinutes <= 0) {
          return false;
        }
      case AutoSyncTrigger.change:
        if (!settings.autoSyncOnChange) {
          return false;
        }
    }
    if (!backup.connected || backup.busy) {
      return false;
    }
    final lastSyncAt = backup.lastSyncAt;
    if (lastSyncAt != null &&
        (now ?? DateTime.now()).difference(lastSyncAt) < _minimumInterval) {
      return false;
    }
    return true;
  }

  Future<void> _maybeSync(AutoSyncTrigger trigger) async {
    if (_syncing || ref.read(vaultOperationCoordinatorProvider).isDeleting) {
      return;
    }
    if (ref.read(connectivityProvider).value == false) {
      return;
    }
    final vault = ref.read(vaultControllerProvider);
    final settings = ref.read(syncSettingsProvider).value;
    final backup = ref.read(backupControllerProvider);
    if (!shouldSync(
      vault: vault,
      settings: settings,
      backup: backup,
      trigger: trigger,
    )) {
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
      // Remote merges write to local tables; ignore those events so the UI
      // does not report the just-synced data as pending again.
      _suppressChangesUntil = DateTime.now().add(const Duration(seconds: 3));
      _debounce?.cancel();
      _reschedulePeriodic();
    }
  }

  void _reschedulePeriodic() {
    _periodic?.cancel();
    final settings = ref.read(syncSettingsProvider).value;
    final vault = ref.read(vaultControllerProvider);
    final backup = ref.read(backupControllerProvider);
    if (settings == null ||
        settings.autoSyncIntervalMinutes <= 0 ||
        !vault.isUnlocked ||
        !backup.connected) {
      return;
    }
    _periodic = Timer.periodic(
      Duration(minutes: settings.autoSyncIntervalMinutes),
      (_) => _maybeSync(AutoSyncTrigger.periodic),
    );
  }

  void _syncListenerWithState() {
    final unlocked = ref.read(vaultControllerProvider).isUnlocked;
    if (unlocked) {
      _startDatabaseListener();
    } else {
      _stopDatabaseListener();
    }
  }

  void _startDatabaseListener() {
    _updates ??= ref
        .read(databaseProvider)
        .tableUpdates()
        .listen((_) => _onLocalChange());
  }

  void _stopDatabaseListener() {
    _updates?.cancel();
    _updates = null;
  }

  void _onLocalChange() {
    if (_syncing ||
        ref.read(backupControllerProvider).busy ||
        ref.read(vaultOperationCoordinatorProvider).isDeleting) {
      return;
    }
    final suppressUntil = _suppressChangesUntil;
    if (suppressUntil != null && DateTime.now().isBefore(suppressUntil)) {
      return;
    }
    if (ref.read(vaultControllerProvider).isUnlocked) {
      ref.read(backupControllerProvider.notifier).markPendingChanges();
    }
    final settings = ref.read(syncSettingsProvider).value;
    if (settings == null || !settings.autoSyncOnChange) {
      return;
    }
    if (!ref.read(vaultControllerProvider).isUnlocked) {
      return;
    }
    if (!ref.read(backupControllerProvider).connected) {
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(_changeDebounce, () {
      _maybeSync(AutoSyncTrigger.change);
    });
  }

  @override
  Widget build(BuildContext context) {
    // Initializes the saved Drive session.
    ref.watch(backupControllerProvider.select((state) => state.connected));
    ref.watch(syncSettingsProvider);
    ref.listen<bool>(
      vaultControllerProvider.select((state) => state.isUnlocked),
      (previous, next) {
        if (next) {
          _syncListenerWithState();
          _schedule(AutoSyncTrigger.open);
          _reschedulePeriodic();
        } else {
          _stopDatabaseListener();
          _periodic?.cancel();
          _debounce?.cancel();
        }
      },
    );
    ref.listen(connectivityProvider, (previous, next) {
      final wasOffline = previous?.value == false;
      final isOnline = next.value ?? true;
      if (wasOffline && isOnline) {
        _schedule(AutoSyncTrigger.change);
      }
    });
    ref.listen<bool>(
      backupControllerProvider.select((state) => state.connected),
      (previous, next) {
        if (next) {
          _schedule(AutoSyncTrigger.open);
          _reschedulePeriodic();
        } else {
          _periodic?.cancel();
        }
      },
    );
    ref.listen<AsyncValue<SyncSettings>>(syncSettingsProvider, (
      previous,
      next,
    ) {
      _reschedulePeriodic();
    });
    return widget.child;
  }
}
