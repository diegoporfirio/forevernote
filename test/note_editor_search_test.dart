import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_area.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_controller.dart';
import 'package:forevernote/security/vault_models.dart';

class _FakeVaultController extends VaultController {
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
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('opens the inline note search and highlights matches', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(database),
          vaultControllerProvider.overrideWith(_FakeVaultController.new),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          supportedLocales: const [Locale('pt', 'BR')],
          locale: const Locale('pt', 'BR'),
          home: const Scaffold(body: NotesArea()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bem-vindo ao ForeverNote'), findsWidgets);
    expect(find.byKey(const ValueKey('note-search-field')), findsNothing);

    await tester.tap(find.byTooltip('Pesquisar na nota'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-search-field')), findsOneWidget);
    expect(find.text('Pesquisar nesta nota'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('note-search-field')),
      'ideias',
    );
    await tester.pump();
    expect(find.text('1/1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('note-search-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-search-field')), findsNothing);

    await tester.tap(find.byType(QuillEditor).first);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('note-search-field')), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });
}
