import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/vault/auto_lock_scope.dart';
import 'package:forevernote/providers.dart';

class _FakeOperationController extends OperationFlagController {
  _FakeOperationController(this._initial);

  final bool _initial;

  @override
  bool build() => _initial;
}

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

  testWidgets('locks when the operation ends while still in background', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '10');
    await database.setSetting('autoLockOnBackground', 'true');
    final fakeVault = _FakeVaultController();
    final fakeOperation = _FakeOperationController(true);
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
          operationInProgressProvider.overrideWith(() => fakeOperation),
        ],
        child: const MaterialApp(
          home: AutoLockScope(child: Text('conteúdo do cofre')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // Backgrounded during a long operation: grace applies, no lock yet.
    await _setLifecycle(tester, AppLifecycleState.hidden);
    await tester.pump(const Duration(minutes: 1));
    expect(fakeVault.lockCalled, isFalse);

    // Operation finishes while still backgrounded: lock now, without
    // waiting for the 5-minute hard cap.
    fakeOperation.set(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('does not lock when the operation ends in foreground', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '10');
    await database.setSetting('autoLockOnBackground', 'true');
    final fakeVault = _FakeVaultController();
    final fakeOperation = _FakeOperationController(true);
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
          operationInProgressProvider.overrideWith(() => fakeOperation),
        ],
        child: const MaterialApp(
          home: AutoLockScope(child: Text('conteúdo do cofre')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    fakeOperation.set(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('does not lock on inactivity while an operation is running', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '1');
    await database.setSetting('autoLockOnBackground', 'false');
    final fakeVault = _FakeVaultController();
    final fakeOperation = _FakeOperationController(false);
    addTearDown(() => tester.runAsync(database.close));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
          operationInProgressProvider.overrideWith(() => fakeOperation),
        ],
        child: const MaterialApp(
          home: AutoLockScope(child: Text('conteúdo do cofre')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.pump(const Duration(seconds: 30));
    fakeOperation.set(true);
    await tester.pump();
    await tester.pump(const Duration(minutes: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isFalse);

    // Finishing in the foreground restarts the idle countdown.
    fakeOperation.set(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isFalse);
    await tester.pump(const Duration(minutes: 1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('background hard cap never closes the database mid-operation', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await database.setSetting('autoLockMinutes', '10');
    await database.setSetting('autoLockOnBackground', 'true');
    final fakeVault = _FakeVaultController();
    final fakeOperation = _FakeOperationController(true);
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => fakeVault),
          operationInProgressProvider.overrideWith(() => fakeOperation),
        ],
        child: const MaterialApp(
          home: AutoLockScope(child: Text('conteúdo do cofre')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await _setLifecycle(tester, AppLifecycleState.hidden);
    await tester.pump(const Duration(minutes: 6));
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isFalse);

    fakeOperation.set(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fakeVault.lockCalled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
