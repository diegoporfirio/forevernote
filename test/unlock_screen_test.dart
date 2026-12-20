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
  _FakeVaultController(this.initial, {this.biometricResult = false});

  final VaultState initial;
  final bool biometricResult;
  int biometricCalls = 0;

  @override
  VaultState build() => initial;

  @override
  Future<bool> unlockWithBiometrics() async {
    biometricCalls++;
    return biometricResult;
  }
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
      memoryKib: 16 * 1024,
      iterations: 2,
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

Future<_FakeVaultController> _pumpUnlock(
  WidgetTester tester,
  VaultState state, {
  bool biometricResult = false,
}) async {
  final controller = _FakeVaultController(
    state,
    biometricResult: biometricResult,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [vaultControllerProvider.overrideWith(() => controller)],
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
  return controller;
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
    final controller = await _pumpUnlock(
      tester,
      const VaultState(status: VaultStatus.locked),
    );

    expect(controller.biometricCalls, 0);
    expect(find.text('Desbloquear com digital'), findsNothing);
    expect(find.text('Desbloquear'), findsOneWidget);
  });

  testWidgets('requests biometrics once as soon as the unlock screen opens', (
    tester,
  ) async {
    final controller = await _pumpUnlock(
      tester,
      _state(BiometricType.fingerprint),
      biometricResult: true,
    );

    expect(controller.biometricCalls, 1);
    expect(find.text('Desbloquear com digital'), findsOneWidget);
  });

  testWidgets('manual biometric button still works after a cancelled prompt', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final controller = await _pumpUnlock(
        tester,
        _state(BiometricType.fingerprint),
      );
      expect(controller.biometricCalls, 1);
      expect(
        find.text('Não foi possível confirmar sua identidade.'),
        findsNothing,
      );

      final password = tester.widget<TextField>(find.byType(TextField));
      expect(password.focusNode?.hasFocus, isTrue);

      await tester.tap(find.text('Desbloquear com digital'));
      await tester.pumpAndSettle();
      expect(controller.biometricCalls, 2);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
