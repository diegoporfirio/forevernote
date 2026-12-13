import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/app_database.dart';
import '../../providers.dart';

/// High-level state of the cloud connection shown in the UI.
enum SyncPhase { localOnly, offline, pending, syncing, synced, error }

class SyncStatus {
  const SyncStatus({
    required this.phase,
    this.lastSyncAt,
    this.pendingChanges = false,
    this.conflicts = 0,
  });

  final SyncPhase phase;
  final DateTime? lastSyncAt;
  final bool pendingChanges;
  final int conflicts;

  bool get isSynced => phase == SyncPhase.synced;
}

bool _isOnline(List<ConnectivityResult> results) {
  return results.any((result) => result != ConnectivityResult.none);
}

/// Online/offline signal. Unknown or failing platforms are treated as online so
/// that a plugin failure never blocks sync.
final connectivityProvider = StreamProvider<bool>((ref) async* {
  final connectivity = Connectivity();
  try {
    yield _isOnline(await connectivity.checkConnectivity());
    yield* connectivity.onConnectivityChanged.map(_isOnline);
  } catch (_) {
    yield true;
  }
});

SyncStatus resolveSyncStatus({
  required bool configured,
  required bool connected,
  required bool online,
  required bool busy,
  required bool hasError,
  required bool pendingChanges,
  required DateTime? lastSyncAt,
}) {
  if (!configured || !connected) {
    return SyncStatus(
      phase: SyncPhase.localOnly,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
    );
  }
  if (!online) {
    return SyncStatus(
      phase: SyncPhase.offline,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
    );
  }
  if (busy) {
    return SyncStatus(
      phase: SyncPhase.syncing,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
    );
  }
  if (hasError) {
    return SyncStatus(
      phase: SyncPhase.error,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
    );
  }
  if (pendingChanges || lastSyncAt == null) {
    return SyncStatus(
      phase: SyncPhase.pending,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
    );
  }
  return SyncStatus(
    phase: SyncPhase.synced,
    lastSyncAt: lastSyncAt,
    pendingChanges: false,
  );
}

final syncStatusProvider = Provider<SyncStatus>((ref) {
  final backup = ref.watch(backupControllerProvider);
  final online = ref.watch(connectivityProvider).value ?? true;
  return resolveSyncStatus(
    configured: backup.configured,
    connected: backup.connected,
    online: online,
    busy: backup.busy,
    hasError: backup.error != null,
    pendingChanges: backup.pendingChanges,
    lastSyncAt: backup.lastSyncAt,
  );
});

enum NoteSyncPhase { localOnly, pending, synced }

NoteSyncPhase resolveNoteSyncPhase({
  required bool configured,
  required bool connected,
  required DateTime? lastSyncAt,
  required DateTime updatedAt,
}) {
  if (!configured || !connected) {
    return NoteSyncPhase.localOnly;
  }
  if (lastSyncAt == null || updatedAt.isAfter(lastSyncAt)) {
    return NoteSyncPhase.pending;
  }
  return NoteSyncPhase.synced;
}

/// Whether a single note is covered by the last successful cloud sync.
final noteSyncStatusProvider = Provider.family<NoteSyncPhase, Note>((
  ref,
  note,
) {
  final backup = ref.watch(backupControllerProvider);
  return resolveNoteSyncPhase(
    configured: backup.configured,
    connected: backup.connected,
    lastSyncAt: backup.lastSyncAt,
    updatedAt: note.updatedAt,
  );
});
