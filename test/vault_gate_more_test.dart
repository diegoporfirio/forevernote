import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/features/vault/create_vault_screen.dart';
import 'package:forevernote/features/vault/unlock_screen.dart';
import 'package:forevernote/features/vault/vault_gate.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

class _StateVaultController extends VaultController {
  _StateVaultController(this.initial);

  final VaultState initial;
  int reloads = 0;

  @override
  VaultState build() => initial;

  @override
  Future<void> reload() async {
    reloads++;
  }
}

Future<void> _pumpGate(
  WidgetTester tester, {
  required VaultController controller,
  AsyncValue<void> databaseReady = const AsyncValue<void>.data(null),
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        vaultControllerProvider.overrideWith(() => controller),
        databaseReadyProvider.overrideWithValue(databaseReady),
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
        home: const VaultGate(child: Text('conteúdo protegido')),
      ),
    ),
  );
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('shows the splash while the vault state is loading', (
    tester,
  ) async {
    await _pumpGate(
      tester,
      controller: _StateVaultController(
        const VaultState(status: VaultStatus.loading),
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('ForeverNote'), findsOneWidget);
    expect(find.text('conteúdo protegido'), findsNothing);
  });

  testWidgets('shows vault creation when no vault exists', (tester) async {
    await _pumpGate(
      tester,
      controller: _StateVaultController(
        const VaultState(status: VaultStatus.absent),
      ),
    );
    await tester.pump();

    expect(find.byType(CreateVaultScreen), findsOneWidget);
    expect(find.text('Proteja suas notas'), findsOneWidget);
  });

  testWidgets('shows unlock screen when the vault is locked', (tester) async {
    await _pumpGate(
      tester,
      controller: _StateVaultController(
        const VaultState(status: VaultStatus.locked),
      ),
    );
    await tester.pump();

    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(find.text('Bem-vindo de volta'), findsOneWidget);
    expect(find.text('conteúdo protegido'), findsNothing);
  });

  testWidgets('shows a database failure when local database fails to open', (
    tester,
  ) async {
    await _pumpGate(
      tester,
      controller: _StateVaultController(
        const VaultState(status: VaultStatus.unlocked),
      ),
      databaseReady: AsyncValue<void>.error(
        StateError('banco indisponível'),
        StackTrace.current,
      ),
    );
    await tester.pump();

    expect(find.text('Não foi possível abrir o cofre local'), findsOneWidget);
    expect(find.textContaining('banco indisponível'), findsOneWidget);
    expect(find.text('conteúdo protegido'), findsNothing);
  });

  testWidgets('shows the fallback storage error when message is missing', (
    tester,
  ) async {
    await _pumpGate(
      tester,
      controller: _StateVaultController(
        const VaultState(status: VaultStatus.error),
      ),
    );
    await tester.pump();

    expect(find.text('Não foi possível ler os dados do cofre'), findsOneWidget);
    expect(
      find.text('Não foi possível ler os dados do cofre.'),
      findsOneWidget,
    );
  });
}
