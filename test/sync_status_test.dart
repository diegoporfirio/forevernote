import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/features/backup/sync_status.dart';

void main() {
  final lastSync = DateTime.utc(2026, 12, 13, 12);

  test('resolves the global sync phase in priority order', () {
    expect(
      resolveSyncStatus(
        configured: false,
        connected: false,
        online: true,
        busy: false,
        hasError: false,
        pendingChanges: false,
        lastSyncAt: null,
      ).phase,
      SyncPhase.localOnly,
    );
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: false,
        busy: false,
        hasError: true,
        pendingChanges: true,
        lastSyncAt: lastSync,
      ).phase,
      SyncPhase.offline,
    );
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: true,
        busy: true,
        hasError: true,
        pendingChanges: true,
        lastSyncAt: lastSync,
      ).phase,
      SyncPhase.syncing,
    );
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: true,
        busy: false,
        hasError: true,
        pendingChanges: false,
        lastSyncAt: lastSync,
      ).phase,
      SyncPhase.error,
    );
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: true,
        busy: false,
        hasError: false,
        pendingChanges: true,
        lastSyncAt: lastSync,
      ).phase,
      SyncPhase.pending,
    );
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: true,
        busy: false,
        hasError: false,
        pendingChanges: false,
        lastSyncAt: lastSync,
      ).phase,
      SyncPhase.synced,
    );
  });

  test('a connected vault without a sync is pending', () {
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: true,
        busy: false,
        hasError: false,
        pendingChanges: false,
        lastSyncAt: null,
      ).phase,
      SyncPhase.pending,
    );
  });

  test('resolves sync progress while busy', () {
    final status = resolveSyncStatus(
      configured: true,
      connected: true,
      online: true,
      busy: true,
      hasError: false,
      pendingChanges: false,
      lastSyncAt: lastSync,
      progress: 0.42,
    );
    expect(status.phase, SyncPhase.syncing);
    expect(status.progress, 0.42);
    expect(
      resolveSyncStatus(
        configured: true,
        connected: true,
        online: true,
        busy: false,
        hasError: false,
        pendingChanges: false,
        lastSyncAt: lastSync,
        progress: 0.42,
      ).progress,
      isNull,
    );
  });

  test('resolves a note against the last sync time', () {
    expect(
      resolveNoteSyncPhase(
        configured: true,
        connected: true,
        lastSyncAt: lastSync,
        updatedAt: lastSync.subtract(const Duration(minutes: 1)),
      ),
      NoteSyncPhase.synced,
    );
    expect(
      resolveNoteSyncPhase(
        configured: true,
        connected: true,
        lastSyncAt: lastSync,
        updatedAt: lastSync.add(const Duration(minutes: 1)),
      ),
      NoteSyncPhase.pending,
    );
    expect(
      resolveNoteSyncPhase(
        configured: false,
        connected: false,
        lastSyncAt: lastSync,
        updatedAt: lastSync,
      ),
      NoteSyncPhase.localOnly,
    );
  });
}
