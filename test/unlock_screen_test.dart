import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/unlock_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/security/recovery_key.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:local_auth/local_auth.dart';

class _FakeVaultController extends VaultController {
  _FakeVaultController(
    this.initial, {
    this.biometricResult = false,
    List<Object> biometricErrors = const [],
    this.biometricGate,
    this.biometricGates,
    this.passwordError,
    this.recoveryError,
  }) : biometricErrors = List<Object>.of(biometricErrors);

  final VaultState initial;
  final bool biometricResult;
  final List<Object> biometricErrors;
  final Completer<bool>? biometricGate;
  final List<Completer<bool>>? biometricGates;
  Object? passwordError;
  Object? recoveryError;
  int biometricCalls = 0;
  int cancelBiometricCalls = 0;
  int passwordCalls = 0;

  @override
  void cancelPendingBiometricAttempt() {
    cancelBiometricCalls++;
  }

  int recoveryCalls = 0;
  String? lastPassword;
  String? lastRecoveryKey;

  @override
  VaultState build() => initial;

  @override
  Future<bool> unlockWithBiometrics() async {
    biometricCalls++;
    final gates = biometricGates;
    if (gates != null && gates.isNotEmpty) {
      return gates.removeAt(0).future;
    }
    if (biometricGate != null) {
      return biometricGate!.future;
    }
    if (biometricErrors.isNotEmpty) {
      throw biometricErrors.removeAt(0);
    }
    return biometricResult;
  }

  @override
  Future<void> unlockWithPassword(String password) async {
    passwordCalls++;
    lastPassword = password;
    final error = passwordError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<void> unlockWithRecoveryKey(String recoveryKey) async {
    recoveryCalls++;
    lastRecoveryKey = recoveryKey;
    final error = recoveryError;
    if (error != null) {
      throw error;
    }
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
  List<Object> biometricErrors = const [],
  Completer<bool>? biometricGate,
  List<Completer<bool>>? biometricGates,
  Object? passwordError,
  Object? recoveryError,
  bool settleAutoPrompt = true,
}) async {
  final controller = _FakeVaultController(
    state,
    biometricResult: biometricResult,
    biometricErrors: biometricErrors,
    biometricGate: biometricGate,
    biometricGates: biometricGates,
    passwordError: passwordError,
    recoveryError: recoveryError,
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
  if (settleAutoPrompt) {
    // Auto-prompt is intentionally delayed slightly after resume.
    await tester.pump(const Duration(milliseconds: 450));
  }
  return controller;
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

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

  testWidgets('does not auto-prompt while inactive, prompts once on resume', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    // The first frame after returning from background can be drawn while
    // the activity is still inactive; BiometricPrompt must wait for resume.
    final controller = await _pumpUnlock(
      tester,
      _state(BiometricType.fingerprint),
      biometricResult: false,
      settleAutoPrompt: false,
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(controller.biometricCalls, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    expect(controller.biometricCalls, 1);

    await tester.pump(const Duration(milliseconds: 100));
    expect(controller.biometricCalls, 1);
  });

  testWidgets(
    'auto-prompts again after background but not after a system dialog',
    (tester) async {
      addTearDown(() {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
      });
      final controller = await _pumpUnlock(
        tester,
        _state(BiometricType.fingerprint),
        biometricResult: false,
      );
      expect(controller.biometricCalls, 1);

      // A system dialog (including the biometric prompt itself) only makes
      // the app inactive; returning from it must not re-prompt in a loop.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(controller.biometricCalls, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(controller.biometricCalls, 2);
    },
  );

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

  testWidgets('retries auto-prompt once after a transient biometric error', (
    tester,
  ) async {
    final controller = await _pumpUnlock(
      tester,
      _state(BiometricType.fingerprint),
      biometricResult: true,
      biometricErrors: [VaultUnlockException('temporário')],
      settleAutoPrompt: false,
    );
    expect(controller.biometricCalls, 0);

    await tester.pump(const Duration(milliseconds: 450));
    expect(controller.biometricCalls, 1);
    expect(find.text('temporário'), findsOneWidget);
    expect(find.text('Desbloquear com digital'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 650));
    expect(controller.biometricCalls, 2);
  });

  testWidgets('password remains usable while biometric prompt is pending', (
    tester,
  ) async {
    final gate = Completer<bool>();
    final controller = await _pumpUnlock(
      tester,
      _state(BiometricType.fingerprint),
      biometricGate: gate,
    );
    expect(controller.biometricCalls, 1);

    final passwordButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Desbloquear'),
    );
    expect(passwordButton.onPressed, isNotNull);

    await tester.enterText(find.byType(TextField), 'senha-enquanto-bio');
    await tester.tap(find.widgetWithText(FilledButton, 'Desbloquear'));
    await tester.pump();
    expect(controller.passwordCalls, 1);

    gate.complete(false);
    await tester.pump();
  });

  testWidgets('validates password and shows typed and generic unlock errors', (
    tester,
  ) async {
    final controller = await _pumpUnlock(
      tester,
      const VaultState(status: VaultStatus.locked),
    );

    await tester.tap(find.widgetWithText(FilledButton, 'Desbloquear'));
    await tester.pump();
    expect(find.text('Digite sua senha.'), findsOneWidget);
    expect(controller.passwordCalls, 0);

    controller.passwordError = VaultUnlockException('Senha incorreta.');
    await tester.enterText(find.byType(TextField), 'errada');
    await tester.tap(find.widgetWithText(FilledButton, 'Desbloquear'));
    await tester.pumpAndSettle();
    expect(controller.passwordCalls, 1);
    expect(controller.lastPassword, 'errada');
    expect(find.text('Senha incorreta.'), findsOneWidget);

    controller.passwordError = StateError('quebrou');
    await tester.enterText(find.byType(TextField), 'outra-senha');
    await tester.tap(find.widgetWithText(FilledButton, 'Desbloquear'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível desbloquear:'),
      findsOneWidget,
    );

    controller.passwordError = null;
    await tester.enterText(find.byType(TextField), 'senha-certa');
    await tester.tap(find.widgetWithText(FilledButton, 'Desbloquear'));
    await tester.pumpAndSettle();
    expect(controller.passwordCalls, 3);
    expect(controller.lastPassword, 'senha-certa');
  });

  testWidgets('recovery dialog validates, reports errors and unlocks', (
    tester,
  ) async {
    final validKey = RecoveryKey.format(
      RecoveryKey.encodeWithChecksum(
        List<int>.generate(32, (index) => (index * 13 + 7) % 256),
      ),
    );
    final controller = await _pumpUnlock(
      tester,
      const VaultState(status: VaultStatus.locked),
    );

    await tester.tap(find.text('Esqueci a senha — usar chave de recuperação'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    // Cancel closes the dialog without error.
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await tester.tap(find.text('Esqueci a senha — usar chave de recuperação'));
    await tester.pumpAndSettle();
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    final submit = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, 'Desbloquear'),
    );

    await tester.enterText(field, 'ABC');
    await tester.tap(submit);
    await tester.pump();
    expect(
      find.text('A chave parece incompleta. Confira os caracteres.'),
      findsOneWidget,
    );
    expect(controller.recoveryCalls, 0);

    controller.recoveryError = VaultUnlockException('Chave incorreta.');
    await tester.enterText(field, validKey);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(controller.recoveryCalls, 1);
    expect(controller.lastRecoveryKey, RecoveryKey.normalize(validKey));
    expect(find.text('Chave incorreta.'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    controller.recoveryError = StateError('falhou');
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(find.textContaining('Falha ao usar a chave:'), findsOneWidget);

    controller.recoveryError = null;
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(controller.recoveryCalls, 3);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets(
    'backgrounding a pending biometric prompt retries on resume and ignores the stale result',
    (tester) async {
      final gate1 = Completer<bool>();
      final gate2 = Completer<bool>();
      final controller = await _pumpUnlock(
        tester,
        _state(BiometricType.fingerprint),
        biometricGates: [gate1, gate2],
        settleAutoPrompt: false,
      );
      await tester.pump(const Duration(milliseconds: 450));
      expect(controller.biometricCalls, 1);
      expect(find.text('Desbloqueando…'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(find.text('Desbloqueando…'), findsNothing);
      expect(controller.cancelBiometricCalls, greaterThanOrEqualTo(1));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(controller.biometricCalls, 2);
      expect(find.text('Desbloqueando…'), findsOneWidget);

      // The abandoned prompt resolves after the new attempt started.
      gate1.complete(true);
      await tester.pump();
      expect(find.text('Desbloqueando…'), findsOneWidget);

      gate2.complete(true);
      await tester.pump();
      expect(find.text('Desbloqueando…'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );

  testWidgets('biometric timeout clears the spinner and does not auto-retry', (
    tester,
  ) async {
    final controller = await _pumpUnlock(
      tester,
      _state(BiometricType.fingerprint),
      biometricErrors: [
        const VaultBiometricTimeoutException(
          'O desbloqueio rápido demorou demais para responder.',
        ),
      ],
      settleAutoPrompt: false,
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(controller.biometricCalls, 1);
    expect(
      find.text('O desbloqueio rápido demorou demais para responder.'),
      findsOneWidget,
    );
    expect(find.text('Desbloqueando…'), findsNothing);

    // No automatic retry after a timeout; the user can tap manually.
    await tester.pump(const Duration(milliseconds: 800));
    expect(controller.biometricCalls, 1);
    await tester.ensureVisible(find.text('Desbloquear com digital'));
    await tester.pump();
    await tester.tap(find.text('Desbloquear com digital'));
    await tester.pump();
    expect(controller.biometricCalls, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });
}
