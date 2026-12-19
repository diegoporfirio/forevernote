import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/backup/auto_sync_scope.dart';
import 'package:forevernote/features/backup/backup_controller.dart';
import 'package:forevernote/features/backup/sync_status.dart';
import 'package:forevernote/features/settings/settings_providers.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UnlockedVaultController extends VaultController {
  _UnlockedVaultController(this.session);

  final VaultSession session;

  @override
  VaultState build() => VaultState(
    status: VaultStatus.unlocked,
    metadata: session.metadata,
    masterKey: session.masterKey,
  );
}

class _ImmediateSyncSettings extends SyncSettingsController {
  @override
  Future<SyncSettings> build() async => const SyncSettings();
}

class _PausedBackupController extends BackupController {
  final Completer<void> release = Completer<void>();
  int syncCalls = 0;

  @override
  BackupState build() {
    return const BackupState(configured: true, connected: true);
  }

  @override
  Future<bool> syncNow(VaultSession session) async {
    syncCalls++;
    if (syncCalls == 1) {
      await release.future;
    }
    state = state.copyWith(lastSyncAt: DateTime.now(), pendingChanges: false);
    return true;
  }

  @override
  void markPendingChanges() {
    if (!state.pendingChanges) {
      state = state.copyWith(pendingChanges: true);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  test('localTableUpdates excludes writes inside runInternalWrite', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final events = <int>[];
    final subscription = database.localTableUpdates().listen(
      (_) => events.add(events.length + 1),
    );
    addTearDown(subscription.cancel);

    await database.runInternalWrite(
      () => database.createNote(
        title: 'Interna',
        content: '[{"insert":"sync\\n"}]',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);

    await database.createNote(
      title: 'Local',
      content: '[{"insert":"usuário\\n"}]',
    );
    await Future<void>.delayed(Duration.zero);
    expect(events, isNotEmpty);
  });

  testWidgets('a local write during sync schedules a follow-up sync', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final session = VaultSession(
      metadata: VaultMetadata(
        version: 1,
        vaultId: 'teste-sync',
        createdAt: DateTime.now(),
        kdf: KdfParams(
          salt: Uint8List(16),
          memoryKib: 1024,
          iterations: 1,
          parallelism: 1,
          hashLength: 32,
        ),
        passwordKey: WrappedKey(
          nonce: Uint8List(12),
          cipherText: Uint8List(32),
          mac: Uint8List(16),
        ),
        recoveryKey: WrappedKey(
          nonce: Uint8List(12),
          cipherText: Uint8List(32),
          mac: Uint8List(16),
        ),
      ),
      masterKey: Uint8List(32),
    );
    final backup = _PausedBackupController();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          backupControllerProvider.overrideWith(() => backup),
          syncSettingsProvider.overrideWith(_ImmediateSyncSettings.new),
          connectivityProvider.overrideWith((ref) => Stream<bool>.value(true)),
          vaultControllerProvider.overrideWith(
            () => _UnlockedVaultController(session),
          ),
        ],
        child: const MaterialApp(home: AutoSyncScope(child: SizedBox.shrink())),
      ),
    );

    for (var attempt = 0; attempt < 20 && backup.syncCalls == 0; attempt++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(backup.syncCalls, 1);

    await tester.runAsync(
      () => database.createNote(
        title: 'Editada durante o sync',
        content: '[{"insert":"durante\\n"}]',
      ),
    );
    await tester.pump();
    expect(backup.state.pendingChanges, isFalse);

    backup.release.complete();
    await tester.pump();
    await tester.pump();
    expect(backup.state.pendingChanges, isTrue);
    expect(backup.syncCalls, 1);

    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(backup.syncCalls, 2);
    expect(backup.state.pendingChanges, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
