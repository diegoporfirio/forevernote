import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/vault/vault_gate.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() {
    return VaultState(
      status: VaultStatus.unlocked,
      metadata: VaultMetadata(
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
      ),
      masterKey: Uint8List(32),
    );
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
}
