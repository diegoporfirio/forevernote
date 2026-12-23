import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/settings/settings_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/recovery_key.dart';
import 'package:forevernote/security/vault_models.dart';

class _FakeVault extends VaultController {
  _FakeVault(this.initial);

  final VaultState initial;
  Object? passwordError;
  Object? recoveryError;
  final List<bool> biometricChanges = [];
  final List<Map<String, String>> passwordChanges = [];
  final List<String> recoveryPreparations = [];
  final List<String> recoveryCommits = [];
  int locks = 0;

  @override
  VaultState build() => initial;

  @override
  Future<void> setBiometricsEnabled(bool enabled) async {
    biometricChanges.add(enabled);
  }

  @override
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    passwordChanges.add({'current': currentPassword, 'new': newPassword});
    final failure = passwordError;
    if (failure != null) {
      throw failure;
    }
  }

  @override
  Future<PendingRecoveryKey> prepareRecoveryKeyRegeneration({
    required String currentPassword,
  }) async {
    recoveryPreparations.add(currentPassword);
    final failure = recoveryError;
    if (failure != null) {
      throw failure;
    }
    final key = RecoveryKey.format(
      RecoveryKey.encodeWithChecksum(
        List<int>.generate(32, (index) => (index * 17 + 3) % 256),
      ),
    );
    return PendingRecoveryKey(metadata: _metadata(), recoveryKey: key);
  }

  @override
  Future<String> commitRecoveryKeyRegeneration(
    PendingRecoveryKey pending,
  ) async {
    recoveryCommits.add(pending.recoveryKey);
    return pending.recoveryKey;
  }

  @override
  void lock() {
    locks++;
  }
}

class _FakeBackup extends BackupController {
  @override
  BackupState build() => const BackupState(configured: false);
}

VaultMetadata _metadata() {
  final wrapped = WrappedKey(
    nonce: Uint8List(12),
    cipherText: Uint8List(32),
    mac: Uint8List(16),
  );
  return VaultMetadata(
    version: 1,
    vaultId: 'cofre-settings',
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

Future<ProviderContainer> _pumpSettings(
  WidgetTester tester, {
  required AppDatabase database,
  required _FakeVault vault,
}) async {
  tester.view.physicalSize = const Size(900, 3000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final container = ProviderContainer(
    overrides: [
      databaseProvider.overrideWithValue(database),
      vaultControllerProvider.overrideWith(() => vault),
      backupControllerProvider.overrideWith(_FakeBackup.new),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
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
  await tester.pumpAndSettle();
  return container;
}

Finder _switchFor(String title) {
  final row = find.ancestor(of: find.text(title), matching: find.byType(Row));
  return find.descendant(of: row.first, matching: find.byType(Switch));
}

Future<void> _ensure(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 300);
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('updates theme, language, security and sync preferences', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final vault = _FakeVault(
      const VaultState(
        status: VaultStatus.unlocked,
        biometricsAvailable: true,
        biometricsEnabled: false,
      ),
    );
    try {
      final container = await _pumpSettings(
        tester,
        database: database,
        vault: vault,
      );

      // Theme selector.
      await tester.tap(find.text('Escuro'));
      await tester.pumpAndSettle();
      expect(container.read(themeModeProvider), ThemeMode.dark);
      expect(await database.getSetting('themeMode'), 'dark');

      // Language selector.
      await tester.tap(find.byTooltip('Idioma'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Português').last);
      await tester.pumpAndSettle();
      expect(
        (await container.read(localeModeProvider.future)),
        AppLocaleMode.pt,
      );
      expect(await database.getSetting('localeMode'), 'pt');

      // Biometrics toggle.
      await tester.tap(_switchFor('Desbloqueio rápido'));
      await tester.pumpAndSettle();
      expect(vault.biometricChanges, [true]);

      // Reminder content privacy toggle.
      await tester.tap(_switchFor('Mostrar texto dos lembretes'));
      await tester.pumpAndSettle();
      expect(await database.getSetting('reminderShowContent'), 'true');

      // Auto-lock timeout menu and lock-on-background toggle.
      await tester.tap(find.byTooltip('Tempo de bloqueio'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('30 minutos').last);
      await tester.pumpAndSettle();
      expect(container.read(autoLockSettingsProvider).value?.minutes, 30);
      expect(await database.getSetting('autoLockMinutes'), '30');

      await tester.tap(_switchFor('Bloquear ao sair do app'));
      await tester.pumpAndSettle();
      expect(
        container.read(autoLockSettingsProvider).value?.lockOnBackground,
        isFalse,
      );
      expect(await database.getSetting('autoLockOnBackground'), 'false');

      // Sync toggles.
      await _ensure(tester, find.text('Sincronizar ao abrir'));
      await tester.tap(_switchFor('Sincronizar ao abrir'));
      await tester.pumpAndSettle();
      expect(await database.getSetting('autoSyncOnOpen'), 'false');

      await _ensure(tester, find.text('Sincronizar após alterações'));
      await tester.tap(_switchFor('Sincronizar após alterações'));
      await tester.pumpAndSettle();
      expect(await database.getSetting('autoSyncOnChange'), 'false');

      await _ensure(tester, find.text('Verificar rollback'));
      await tester.tap(_switchFor('Verificar rollback'));
      await tester.pumpAndSettle();
      expect(await database.getSetting('syncIntegrityCheck'), 'false');

      // Sync interval, retentions and cache limit menus.
      await _ensure(tester, find.byTooltip('Intervalo de sincronização'));
      await tester.tap(find.byTooltip('Intervalo de sincronização'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15 minutos').last);
      await tester.pumpAndSettle();
      expect(await database.getSetting('autoSyncIntervalMinutes'), '15');

      await _ensure(tester, find.byTooltip('Retenção de backups'));
      await tester.tap(find.byTooltip('Retenção de backups'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('10 backups').last);
      await tester.pumpAndSettle();
      expect(await database.getSetting('backupRetentionCount'), '10');

      await _ensure(tester, find.byTooltip('Retenção de deltas'));
      await tester.tap(find.byTooltip('Retenção de deltas'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('90 dias').last);
      await tester.pumpAndSettle();
      expect(await database.getSetting('deltaRetentionDays'), '90');

      await _ensure(tester, find.byTooltip('Limite do cache de anexos'));
      await tester.tap(find.byTooltip('Limite do cache de anexos'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 GB').last);
      await tester.pumpAndSettle();
      expect(await database.getSetting('blobCacheLimitMb'), '2048');
      expect(
        container.read(syncSettingsProvider).value?.blobCacheLimitMb,
        2048,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('validates and submits password change and recovery dialogs', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final vault = _FakeVault(const VaultState(status: VaultStatus.unlocked));
    await _pumpSettings(tester, database: database, vault: vault);

    await _ensure(tester, find.text('Alterar senha do cofre'));
    await tester.tap(find.text('Alterar senha do cofre'));
    await tester.pumpAndSettle();
    expect(find.text('Alterar senha'), findsOneWidget);

    final current = find.widgetWithText(TextField, 'Senha atual');
    final next = find.widgetWithText(TextField, 'Nova senha');
    final confirm = find.widgetWithText(TextField, 'Confirmar nova senha');
    await tester.enterText(current, 'senha-atual');
    await tester.enterText(next, 'curta');
    await tester.enterText(confirm, 'curta');
    await tester.tap(find.widgetWithText(FilledButton, 'Alterar'));
    await tester.pumpAndSettle();
    expect(
      find.text('A nova senha precisa de pelo menos 12 caracteres.'),
      findsOneWidget,
    );

    await tester.enterText(next, 'senha-nova-forte');
    await tester.enterText(confirm, 'diferente');
    await tester.tap(find.widgetWithText(FilledButton, 'Alterar'));
    await tester.pumpAndSettle();
    expect(find.text('As senhas novas não coincidem.'), findsOneWidget);

    await tester.enterText(confirm, 'senha-nova-forte');
    vault.passwordError = VaultUnlockException('Senha atual incorreta.');
    await tester.tap(find.widgetWithText(FilledButton, 'Alterar'));
    await tester.pumpAndSettle();
    expect(find.text('Senha atual incorreta.'), findsOneWidget);

    vault.passwordError = null;
    await tester.tap(find.widgetWithText(FilledButton, 'Alterar'));
    await tester.pumpAndSettle();
    expect(find.text('Alterar senha'), findsNothing);
    expect(vault.passwordChanges.last['current'], 'senha-atual');
    expect(vault.passwordChanges.last['new'], 'senha-nova-forte');
    expect(
      find.text(
        'Senha alterada. Faça um novo backup para atualizar o vault.json.',
      ),
      findsOneWidget,
    );

    // Recovery key regeneration error and cancel.
    await _ensure(tester, find.text('Gerar nova chave de recuperação'));
    await tester.tap(find.text('Gerar nova chave de recuperação'));
    await tester.pumpAndSettle();
    expect(find.text('Nova chave de recuperação'), findsOneWidget);
    vault.recoveryError = VaultUnlockException('Senha inválida.');
    await tester.enterText(
      find.widgetWithText(TextField, 'Senha do cofre'),
      'senha-errada',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Gerar chave'));
    await tester.pumpAndSettle();
    expect(vault.recoveryPreparations, ['senha-errada']);
    expect(find.text('Senha inválida.'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Nova chave de recuperação'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });
}
