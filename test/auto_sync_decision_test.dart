import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/features/backup/auto_sync_scope.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_crypto.dart';

void main() {
  late VaultState vault;

  setUp(() async {
    final creation = await VaultCrypto(
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
    ).createVault(password: 'senha-auto');
    vault = VaultState(
      status: VaultStatus.unlocked,
      metadata: creation.metadata,
      masterKey: creation.masterKey,
    );
  });

  test('syncs when everything is ready', () {
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(),
        backup: const BackupState(configured: true, connected: true),
      ),
      isTrue,
    );
  });

  test(
    'does not sync when the vault, Drive, or the setting is unavailable',
    () {
      const settings = SyncSettings();
      const backup = BackupState(configured: true, connected: true);

      expect(
        AutoSyncScope.shouldSync(
          vault: const VaultState(status: VaultStatus.locked),
          settings: settings,
          backup: backup,
        ),
        isFalse,
      );
      expect(
        AutoSyncScope.shouldSync(
          vault: vault,
          settings: const SyncSettings(autoSyncOnOpen: false),
          backup: backup,
        ),
        isFalse,
      );
      expect(
        AutoSyncScope.shouldSync(
          vault: vault,
          settings: settings,
          backup: const BackupState(configured: true),
        ),
        isFalse,
      );
      expect(
        AutoSyncScope.shouldSync(
          vault: vault,
          settings: settings,
          backup: const BackupState(
            configured: true,
            connected: true,
            busy: true,
          ),
        ),
        isFalse,
      );
    },
  );

  test('does not repeat a sync within a minute', () {
    final now = DateTime.now();
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(),
        backup: BackupState(
          configured: true,
          connected: true,
          lastSyncAt: now.subtract(const Duration(seconds: 20)),
        ),
        now: now,
      ),
      isFalse,
    );
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(),
        backup: BackupState(
          configured: true,
          connected: true,
          lastSyncAt: now.subtract(const Duration(minutes: 2)),
        ),
        now: now,
      ),
      isTrue,
    );
  });

  test('honors the periodic interval and sync on change', () {
    const backup = BackupState(configured: true, connected: true);
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(autoSyncIntervalMinutes: 0),
        backup: backup,
        trigger: AutoSyncTrigger.periodic,
      ),
      isFalse,
    );
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(autoSyncIntervalMinutes: 5),
        backup: backup,
        trigger: AutoSyncTrigger.periodic,
      ),
      isTrue,
    );
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(autoSyncOnChange: false),
        backup: backup,
        trigger: AutoSyncTrigger.change,
      ),
      isFalse,
    );
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(autoSyncOnOpen: false),
        backup: backup,
        trigger: AutoSyncTrigger.change,
      ),
      isTrue,
    );
  });

  test('pending cloud bootstrap bypasses the one-minute interval', () {
    final now = DateTime.now();
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(),
        backup: BackupState(
          configured: true,
          connected: true,
          pendingChanges: true,
          lastSyncAt: now.subtract(const Duration(seconds: 5)),
        ),
        now: now,
      ),
      isTrue,
    );
  });

  test('change sync bypasses the one-minute open/resume interval', () {
    final now = DateTime.now();
    final recent = BackupState(
      configured: true,
      connected: true,
      lastSyncAt: now.subtract(const Duration(seconds: 20)),
    );
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(),
        backup: recent,
        now: now,
      ),
      isFalse,
    );
    expect(
      AutoSyncScope.shouldSync(
        vault: vault,
        settings: const SyncSettings(),
        backup: recent,
        trigger: AutoSyncTrigger.change,
        now: now,
      ),
      isTrue,
    );
  });

  test('tracks local writes during an active sync for a follow-up', () {
    final tracker = AutoSyncChangeTracker();
    tracker.recordLocalChange();
    tracker.beginSync();
    expect(tracker.syncing, isTrue);
    expect(tracker.endSync(), isFalse);
    expect(tracker.syncing, isFalse);

    tracker.beginSync();
    tracker.recordLocalChange();
    expect(tracker.endSync(), isTrue);
    expect(tracker.generation, 2);
  });
}
