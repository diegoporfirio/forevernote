import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/settings/settings_screen.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

VaultMetadata _metadata(String vaultId) => VaultMetadata(
  version: 1,
  vaultId: vaultId,
  createdAt: DateTime.utc(2026, 1, 1),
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

class _FakeRegenerateVault extends VaultController {
  _FakeRegenerateVault(this.gate);

  final Completer<void>? gate;
  int prepareCalls = 0;
  int commitCalls = 0;
  PendingRecoveryKey? pending;

  @override
  VaultState build() => VaultState(
    status: VaultStatus.unlocked,
    metadata: _metadata('vault-test'),
    masterKey: Uint8List(32),
  );

  @override
  Future<PendingRecoveryKey> prepareRecoveryKeyRegeneration({
    required String currentPassword,
  }) async {
    prepareCalls++;
    final wait = gate;
    if (wait != null) {
      await wait.future;
    }
    final result = PendingRecoveryKey(
      metadata: _metadata('vault-test'),
      recoveryKey: 'NOVA-CHAVE-SECRETA-1234-5678',
    );
    pending = result;
    return result;
  }

  @override
  Future<String> commitRecoveryKeyRegeneration(
    PendingRecoveryKey pending,
  ) async {
    commitCalls++;
    state = VaultState(
      status: VaultStatus.unlocked,
      metadata: pending.metadata,
      masterKey: state.masterKey,
    );
    return pending.recoveryKey;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'recovery key regeneration blocks dismissal and commits only after confirm',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final gate = Completer<void>();
      final vault = _FakeRegenerateVault(gate);
      tester.view.physicalSize = const Size(1000, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(database),
            vaultControllerProvider.overrideWith(() => vault),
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
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.scrollUntilVisible(
        find.text('Gerar nova chave de recuperação'),
        300,
      );
      await tester.ensureVisible(find.text('Gerar nova chave de recuperação'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Gerar nova chave de recuperação'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final passwordField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(passwordField, 'senha-correta');
      await tester.tap(find.text('Gerar chave'));
      await tester.pump();

      expect(vault.prepareCalls, 1);
      expect(vault.commitCalls, 0);

      // Back must not close the dialog while the key is being prepared.
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      gate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('NOVA-CHAVE-SECRETA-1234-5678'), findsOneWidget);
      expect(vault.commitCalls, 0);

      // Back must not dismiss the new key before the user confirms it.
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('NOVA-CHAVE-SECRETA-1234-5678'), findsOneWidget);
      expect(vault.commitCalls, 0);

      await tester.tap(find.byType(Checkbox));
      await tester.pump();
      await tester.tap(find.text('Continuar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(vault.commitCalls, 1);
      expect(find.text('NOVA-CHAVE-SECRETA-1234-5678'), findsNothing);
      expect(find.text('Gerar chave'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );
}
