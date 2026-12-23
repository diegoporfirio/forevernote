import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/vault/create_vault_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_models.dart';
import 'package:forevernote/services/backup/google_auth.dart';
import 'package:forevernote/services/backup/google_drive_service.dart';
import 'package:http/http.dart' as http;

class _FakeAuth implements GoogleAuthService {
  @override
  String? get accountEmail => null;

  @override
  bool get isConfigured => false;

  @override
  bool get requiresWebButton => false;

  @override
  Future<http.Client> client({bool interactive = false}) =>
      throw UnimplementedError();

  @override
  Future<bool> hasSavedSession() async => false;

  @override
  Future<void> restoreSession() async {}

  @override
  Future<void> signOut() async {}
}

VaultMetadata _metadata() {
  final wrapped = WrappedKey(
    nonce: Uint8List(12),
    cipherText: Uint8List(32),
    mac: Uint8List(16),
  );
  return VaultMetadata(
    version: 1,
    vaultId: 'novo-cofre',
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

class _FakeVaultController extends VaultController {
  _FakeVaultController({this.error, this.creation});

  final Object? error;
  final VaultCreation? creation;
  int createCalls = 0;
  int adoptCalls = 0;
  String? adoptedVaultId;

  @override
  VaultState build() => const VaultState(status: VaultStatus.absent);

  @override
  Future<VaultCreation> createVault({required String password}) async {
    createCalls++;
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return creation!;
  }

  @override
  Future<void> adoptVault({
    required VaultMetadata metadata,
    required Uint8List masterKey,
  }) async {
    adoptCalls++;
    adoptedVaultId = metadata.vaultId;
  }
}

Future<void> _pump(
  WidgetTester tester,
  _FakeVaultController controller, {
  AppDatabase? database,
}) async {
  tester.view.physicalSize = const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final db = database ?? AppDatabase(NativeDatabase.memory());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        googleDriveServiceProvider.overrideWithValue(
          GoogleDriveService(_FakeAuth()),
        ),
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
        home: const CreateVaultScreen(),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('validates password length, confirmation and acknowledgement', (
    tester,
  ) async {
    final controller = _FakeVaultController(
      creation: VaultCreation(
        metadata: _metadata(),
        masterKey: Uint8List(32),
        recoveryKey: 'AAAA-BBBB-CCCC-DDDD',
      ),
    );
    await _pump(tester, controller);

    await tester.enterText(find.byType(TextFormField).at(0), 'curta');
    await tester.tap(find.text('Criar meu cofre'));
    await tester.pump();
    expect(find.text('Use pelo menos 12 caracteres.'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'senha-forte-12345',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'diferente');
    await tester.tap(find.text('Criar meu cofre'));
    await tester.pump();
    expect(find.text('As senhas não coincidem.'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField).at(1),
      'senha-forte-12345',
    );
    await tester.tap(find.text('Criar meu cofre'));
    await tester.pump();
    expect(
      find.text('Confirme que entendeu como funciona a recuperação.'),
      findsOneWidget,
    );
    expect(controller.createCalls, 0);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('toggles password visibility and shows strength', (tester) async {
    final controller = _FakeVaultController();
    await _pump(tester, controller);

    expect(find.byTooltip('Mostrar senha'), findsOneWidget);
    await tester.tap(find.byTooltip('Mostrar senha'));
    await tester.pump();
    expect(find.byTooltip('Ocultar senha'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'SenhaForte12345!',
    );
    await tester.pump();
    // No validation error while typing a strong password.
    expect(find.text('Use pelo menos 12 caracteres.'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('shows VaultUnlockException and generic creation errors', (
    tester,
  ) async {
    final unlockError = _FakeVaultController(
      error: const VaultUnlockException('Falha específica do cofre'),
    );
    await _pump(tester, unlockError);
    await tester.enterText(
      find.byType(TextFormField).at(0),
      'senha-forte-12345',
    );
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'senha-forte-12345',
    );
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.text('Criar meu cofre'));
    await tester.pumpAndSettle();
    expect(find.text('Falha específica do cofre'), findsOneWidget);
    expect(unlockError.createCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());

    final genericError = _FakeVaultController(error: StateError('sem espaço'));
    await _pump(tester, genericError);
    await tester.enterText(
      find.byType(TextFormField).at(0),
      'senha-forte-12345',
    );
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'senha-forte-12345',
    );
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.text('Criar meu cofre'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível criar o cofre:'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('creates the vault, confirms recovery key and adopts it', (
    tester,
  ) async {
    final controller = _FakeVaultController(
      creation: VaultCreation(
        metadata: _metadata(),
        masterKey: Uint8List(32),
        recoveryKey: 'AAAA-BBBB-CCCC-DDDD',
      ),
    );
    await _pump(tester, controller);
    await tester.enterText(
      find.byType(TextFormField).at(0),
      'senha-forte-12345',
    );
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'senha-forte-12345',
    );
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    await tester.tap(find.text('Criar meu cofre'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Guarde sua chave de recuperação'), findsOneWidget);
    expect(find.text('AAAA-BBBB-CCCC-DDDD'), findsOneWidget);
    expect(controller.adoptCalls, 0);

    final continueButton = find.widgetWithText(FilledButton, 'Continuar');
    expect(tester.widget<FilledButton>(continueButton).onPressed, isNull);
    await tester.tap(
      find.widgetWithText(
        CheckboxListTile,
        'Guardei a chave em um lugar seguro.',
      ),
    );
    await tester.pump();
    await tester.tap(continueButton);
    await tester.pumpAndSettle();

    expect(controller.createCalls, 1);
    expect(controller.adoptCalls, 1);
    expect(controller.adoptedVaultId, 'novo-cofre');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('opens the restore onboarding from the backup link', (
    tester,
  ) async {
    final controller = _FakeVaultController();
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await _pump(tester, controller, database: database);
    await tester.tap(find.text('Já tenho um backup'));
    await tester.pumpAndSettle();
    expect(find.text('Restaurar backup'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
