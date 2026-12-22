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
    this.progress,
  });

  final SyncPhase phase;
  final DateTime? lastSyncAt;
  final bool pendingChanges;
  final int conflicts;

  /// Progress (0.0 to 1.0) of the current sync/backup operation, when known.
  final double? progress;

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
  int conflicts = 0,
  double? progress,
}) {
  if (!configured || !connected) {
    return SyncStatus(
      phase: SyncPhase.localOnly,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
      conflicts: conflicts,
    );
  }
  if (!online) {
    return SyncStatus(
      phase: SyncPhase.offline,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
      conflicts: conflicts,
    );
  }
  if (busy) {
    return SyncStatus(
      phase: SyncPhase.syncing,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
      conflicts: conflicts,
      progress: progress?.clamp(0.0, 1.0),
    );
  }
  if (hasError) {
    return SyncStatus(
      phase: SyncPhase.error,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
      conflicts: conflicts,
    );
  }
  if (pendingChanges || lastSyncAt == null) {
    return SyncStatus(
      phase: SyncPhase.pending,
      lastSyncAt: lastSyncAt,
      pendingChanges: pendingChanges,
      conflicts: conflicts,
    );
  }
  return SyncStatus(
    phase: SyncPhase.synced,
    lastSyncAt: lastSyncAt,
    pendingChanges: false,
    conflicts: conflicts,
  );
}

final syncStatusProvider = Provider<SyncStatus>((ref) {
  final backup = ref.watch(backupControllerProvider);
  final online = ref.watch(connectivityProvider).value ?? true;
  final conflicts = ref.watch(unresolvedConflictCountProvider).value ?? 0;
  return resolveSyncStatus(
    configured: backup.configured,
    connected: backup.connected,
    online: online,
    busy: backup.busy,
    hasError: backup.error != null,
    pendingChanges: backup.pendingChanges,
    lastSyncAt: backup.lastSyncAt,
    conflicts: conflicts,
    progress: backup.progress,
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
final noteSyncStatusProvider = Provider.autoDispose.family<NoteSyncPhase, Note>(
  (ref, note) {
    final backup = ref.watch(backupControllerProvider);
    return resolveNoteSyncPhase(
      configured: backup.configured,
      connected: backup.connected,
      lastSyncAt: backup.lastSyncAt,
      updatedAt: note.updatedAt,
    );
  },
);
