import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/vault/privacy_shield.dart';
import 'package:forevernote/providers.dart';

class _FakeScreenSecurity implements ScreenSecurity {
  final List<bool> calls = [];

  @override
  Future<void> setSecure(bool enabled) async {
    calls.add(enabled);
  }
}

Future<void> _setLifecycle(WidgetTester tester, AppLifecycleState state) async {
  tester.binding.handleAppLifecycleStateChanged(state);
  await tester.pump();
}

void main() {
  testWidgets('covers content outside the foreground and applies FLAG_SECURE', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final security = _FakeScreenSecurity();
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          screenSecurityProvider.overrideWithValue(security),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const PrivacyShield(child: Text('conteúdo secreto')),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('conteúdo secreto'), findsOneWidget);
    expect(find.byKey(PrivacyShield.coverKey), findsNothing);
    expect(security.calls, [true]);

    await _setLifecycle(tester, AppLifecycleState.inactive);
    expect(find.byKey(PrivacyShield.coverKey), findsOneWidget);
    expect(find.text('Protected content'), findsOneWidget);

    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.paused);
    expect(find.byKey(PrivacyShield.coverKey), findsOneWidget);

    await _setLifecycle(tester, AppLifecycleState.hidden);
    await _setLifecycle(tester, AppLifecycleState.inactive);
    await _setLifecycle(tester, AppLifecycleState.resumed);
    expect(find.byKey(PrivacyShield.coverKey), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PrivacyShield)),
    );
    await container
        .read(privacySettingsProvider.notifier)
        .setBlockScreenshots(false);
    await tester.pump();
    expect(security.calls, [true, false]);
    expect(
      await database.getSetting(PrivacySettingsController.blockScreenshotsKey),
      'false',
    );
  });

  testWidgets('does not cover UnlockScreen when vault is already locked', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final security = _FakeScreenSecurity();
    addTearDown(() async {
      await _setLifecycle(tester, AppLifecycleState.resumed);
      await tester.runAsync(database.close);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          screenSecurityProvider.overrideWithValue(security),
          vaultControllerProvider.overrideWith(_LockedVaultController.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const PrivacyShield(child: Text('tela de desbloqueio')),
        ),
      ),
    );
    await tester.pump();

    await _setLifecycle(tester, AppLifecycleState.inactive);
    expect(find.byKey(PrivacyShield.coverKey), findsNothing);
    expect(find.text('tela de desbloqueio'), findsOneWidget);
  });

  testWidgets(
    'web mode ignores inactive (iframe/file picker blur) and still covers on hidden',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      final security = _FakeScreenSecurity();
      addTearDown(() async {
        await _setLifecycle(tester, AppLifecycleState.resumed);
        await tester.runAsync(database.close);
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(database),
            screenSecurityProvider.overrideWithValue(security),
            vaultControllerProvider.overrideWith(_UnlockedVaultController.new),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const PrivacyShield(
              coverOnInactive: false,
              child: Text('conteúdo da nota'),
            ),
          ),
        ),
      );
      await tester.pump();

      await _setLifecycle(tester, AppLifecycleState.inactive);
      expect(find.byKey(PrivacyShield.coverKey), findsNothing);
      expect(find.text('conteúdo da nota'), findsOneWidget);

      await _setLifecycle(tester, AppLifecycleState.hidden);
      expect(find.byKey(PrivacyShield.coverKey), findsOneWidget);

      await _setLifecycle(tester, AppLifecycleState.paused);
      expect(find.byKey(PrivacyShield.coverKey), findsOneWidget);

      await _setLifecycle(tester, AppLifecycleState.hidden);
      expect(find.byKey(PrivacyShield.coverKey), findsOneWidget);

      await _setLifecycle(tester, AppLifecycleState.inactive);
      expect(find.byKey(PrivacyShield.coverKey), findsNothing);

      await _setLifecycle(tester, AppLifecycleState.resumed);
      expect(find.byKey(PrivacyShield.coverKey), findsNothing);
    },
  );
}

class _LockedVaultController extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.locked);
}

class _UnlockedVaultController extends VaultController {
  @override
  VaultState build() => const VaultState(status: VaultStatus.unlocked);
}
