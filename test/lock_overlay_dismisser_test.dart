import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/features/vault/lock_overlay_dismisser.dart';
import 'package:forevernote/security/vault_controller.dart';

class _FakeVaultController extends VaultController {
  _FakeVaultController(this.initial);

  final VaultState initial;

  @override
  VaultState build() => initial;

  void setState(VaultState next) => state = next;
}

void main() {
  testWidgets('dismisses root dialogs when the vault locks', (tester) async {
    final controller = _FakeVaultController(
      const VaultState(status: VaultStatus.unlocked),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultControllerProvider.overrideWith(() => controller)],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          builder: (context, child) => LockOverlayDismisser(
            navigatorKey: navigatorKey,
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(title: Text('segredo')),
                ),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('segredo'), findsOneWidget);

    controller.setState(const VaultState(status: VaultStatus.locked));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('segredo'), findsNothing);
  });

  testWidgets('keeps dialogs open while the vault is unlocked', (tester) async {
    final controller = _FakeVaultController(
      const VaultState(status: VaultStatus.loading),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultControllerProvider.overrideWith(() => controller)],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          builder: (context, child) => LockOverlayDismisser(
            navigatorKey: navigatorKey,
            child: child ?? const SizedBox.shrink(),
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const AlertDialog(title: Text('segredo')),
                ),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    controller.setState(const VaultState(status: VaultStatus.unlocked));
    await tester.pump();
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(find.text('segredo'), findsOneWidget);
  });
}
