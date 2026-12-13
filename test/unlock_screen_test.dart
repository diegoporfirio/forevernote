import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/unlock_screen.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:local_auth/local_auth.dart';

class _FakeVaultController extends VaultController {
  _FakeVaultController(this.initial);

  final VaultState initial;

  @override
  VaultState build() => initial;
}

VaultMetadata _metadata() {
  final wrapped = WrappedKey(
    nonce: Uint8List(12),
    cipherText: Uint8List(32),
    mac: Uint8List(16),
  );
  return VaultMetadata(
    version: 1,
    vaultId: 'test-vault',
    createdAt: DateTime.utc(2026, 1, 1),
    kdf: KdfParams(
      salt: Uint8List(16),
      memoryKib: 1024,
      iterations: 1,
      parallelism: 1,
      hashLength: 32,
    ),
    passwordKey: wrapped,
    recoveryKey: wrapped,
  );
}

VaultState _state(BiometricType type) {
  return VaultState(
    status: VaultStatus.locked,
    metadata: _metadata(),
    biometricsAvailable: true,
    biometricsEnabled: true,
    hasCachedKey: true,
    biometricType: type,
  );
}

Future<void> _pumpUnlock(WidgetTester tester, VaultState state) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        vaultControllerProvider.overrideWith(() => _FakeVaultController(state)),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const UnlockScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('offers password and Face ID on iOS', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await _pumpUnlock(tester, _state(BiometricType.face));
      expect(find.text('Senha do cofre'), findsOneWidget);
      expect(find.text('ou'), findsOneWidget);
      expect(find.text('Desbloquear com Face ID'), findsOneWidget);
      expect(
        find.text('Esqueci a senha — usar chave de recuperação'),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('offers fingerprint on Android', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await _pumpUnlock(tester, _state(BiometricType.fingerprint));
      expect(find.text('Desbloquear com digital'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('hides biometrics when quick unlock is unavailable', (
    tester,
  ) async {
    await _pumpUnlock(tester, const VaultState(status: VaultStatus.locked));

    expect(find.text('Desbloquear com digital'), findsNothing);
    expect(find.text('Desbloquear'), findsOneWidget);
  });
}
