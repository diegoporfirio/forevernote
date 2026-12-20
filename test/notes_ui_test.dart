import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_area.dart';
import 'package:forevernote/features/notes/notes_providers.dart';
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
  setUp(() => AppStrings.updateLocale(const Locale('en', 'US')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('shows the welcome note and creates a note', (tester) async {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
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

    expect(find.text('Todas as notas'), findsOneWidget);
    expect(find.text('1 nota'), findsOneWidget);
    expect(find.text('Bem-vindo ao ForeverNote'), findsWidgets);

    await tester.tap(find.byTooltip('Nova nota'));
    await tester.pumpAndSettle();
    expect(find.text('Sem título'), findsWidgets);

    await tester.enterText(
      find.byKey(const Key('note-title-field')),
      'Minha nota salva',
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 20; attempt++) {
        final notes = await database.allNotes();
        if (notes.any((note) => note.title == 'Minha nota salva')) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    expect(
      (await database.allNotes()).any(
        (note) => note.title == 'Minha nota salva',
      ),
      isTrue,
    );

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });

  testWidgets('shows the localized note count in English', (tester) async {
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
          supportedLocales: const [Locale('en', 'US')],
          locale: const Locale('en', 'US'),
          home: const Scaffold(body: NotesArea()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('All notes'), findsOneWidget);
    expect(find.text('1 note'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });

  testWidgets('emptying trash removes trashed notes without overflow', (
    tester,
  ) async {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    final database = AppDatabase(NativeDatabase.memory());
    final ids = await tester.runAsync(() async {
      final activeId = await database.createNote(title: 'Ativa');
      final trashedId = await database.createNote(title: 'Na lixeira');
      await database.setTrashed(trashedId, true);
      return (activeId, trashedId);
    });
    final (activeId, trashedId) = ids!;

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

    final container = ProviderScope.containerOf(
      tester.element(find.byType(NotesArea)),
    );
    container.read(selectedNoteIdProvider.notifier).select(activeId);
    container.read(notesFilterProvider.notifier).showTrash();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Esvaziar').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Esvaziar'));
    await tester.pumpAndSettle();

    expect(container.read(selectedNoteIdProvider), isNull);
    expect(await tester.runAsync(() => database.getNote(trashedId)), isNull);
    expect(await tester.runAsync(() => database.getNote(activeId)), isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });
}
