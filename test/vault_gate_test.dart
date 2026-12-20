import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/vault/vault_gate.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';

VaultMetadata _testMetadata() {
  return VaultMetadata(
    version: 1,
    vaultId: 'teste',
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
  );
}

VaultState _unlockedState() {
  return VaultState(
    status: VaultStatus.unlocked,
    metadata: _testMetadata(),
    masterKey: Uint8List(32),
  );
}

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() => _unlockedState();
}

class _ErrorVaultController extends VaultController {
  int retries = 0;

  @override
  VaultState build() => const VaultState(
    status: VaultStatus.error,
    errorMessage: 'Falha ao ler o armazenamento seguro',
  );

  @override
  Future<void> reload() async {
    retries++;
  }
}

class _SwitchableVaultController extends VaultController {
  @override
  VaultState build() => _unlockedState();

  void lockNow() {
    state = VaultState(status: VaultStatus.locked, metadata: state.metadata);
  }
}

void main() {
  testWidgets('shows the content after the local database opens', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: VaultGate(child: const Text('conteúdo liberado')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('conteúdo liberado'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('removes unlocked content on the first frame after locking', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _SwitchableVaultController();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => controller),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: VaultGate(child: const Text('conteúdo liberado')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('conteúdo liberado'), findsOneWidget);

    controller.lockNow();
    await tester.pump();
    expect(find.text('conteúdo liberado'), findsNothing);
  });

  testWidgets('shows a recoverable error instead of vault creation', (
    tester,
  ) async {
    final controller = _ErrorVaultController();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(() => controller),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: const VaultGate(child: Text('conteúdo')),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Falha ao ler o armazenamento seguro'), findsOneWidget);
    expect(find.text('Proteja suas notas'), findsNothing);
    await tester.tap(find.text('Tentar novamente'));
    await tester.pump();
    expect(controller.retries, 1);
  });
}
