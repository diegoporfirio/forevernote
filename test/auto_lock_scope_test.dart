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
}
