import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/vault/auto_lock_scope.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';

class _FakeVaultController extends VaultController {
  bool lockCalled = false;

  @override
  VaultState build() {
    return const VaultState(status: VaultStatus.unlocked);
  }

  @override
  void lock() {
    lockCalled = true;
    state = const VaultState(status: VaultStatus.locked);
  }
}

Future<void> _setLifecycle(WidgetTester tester, AppLifecycleState state) async {
  tester.binding.handleAppLifecycleStateChanged(state);
  await tester.pump();
}

void main() {
  testWidgets('locks the vault after the configured time', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '1');
    await database.setSetting('autoLockOnBackground', 'false');
    final fakeVault = _FakeVaultController();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
        ],
        child: const MaterialApp(
          home: AutoLockScope(child: Text('conteúdo do cofre')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('conteúdo do cofre'), findsOneWidget);
    expect(fakeVault.lockCalled, isFalse);

    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });

  testWidgets('keeps the vault open on background until the timeout elapses', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '5');
    await database.setSetting('autoLockOnBackground', 'false');
    final fakeVault = _FakeVaultController();
    var now = DateTime(2026, 1, 1, 12);
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
        ],
        child: MaterialApp(
          home: AutoLockScope(
            now: () => now,
            child: const Text('conteúdo do cofre'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await _setLifecycle(tester, AppLifecycleState.inactive);
    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.paused);
    expect(fakeVault.lockCalled, isFalse);

    now = now.add(const Duration(minutes: 2));
    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.inactive);
    await _setLifecycle(tester, AppLifecycleState.resumed);
    expect(fakeVault.lockCalled, isFalse);

    now = now.add(const Duration(minutes: 3));
    await tester.pump(const Duration(minutes: 3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('locks after the timeout spent in the background', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '5');
    await database.setSetting('autoLockOnBackground', 'false');
    final fakeVault = _FakeVaultController();
    var now = DateTime(2026, 1, 1, 12);
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
        ],
        child: MaterialApp(
          home: AutoLockScope(
            now: () => now,
            child: const Text('conteúdo do cofre'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await _setLifecycle(tester, AppLifecycleState.inactive);
    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.paused);

    now = now.add(const Duration(minutes: 6));
    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.inactive);
    await _setLifecycle(tester, AppLifecycleState.resumed);
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('locks immediately on background when explicitly enabled', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '10');
    await database.setSetting('autoLockOnBackground', 'true');
    final fakeVault = _FakeVaultController();
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
        ],
        child: const MaterialApp(
          home: AutoLockScope(child: Text('conteúdo do cofre')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await _setLifecycle(tester, AppLifecycleState.inactive);
    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.paused);
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
