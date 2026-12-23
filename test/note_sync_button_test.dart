import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_models.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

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
          memoryKib: 16 * 1024,
          iterations: 2,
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

class _FakeBackupController extends BackupController {
  _FakeBackupController(this.onSync, {this.connected = true});

  final Future<void> Function() onSync;
  final bool connected;
  int? syncedNoteId;

  @override
  BackupState build() {
    return BackupState(configured: true, connected: connected);
  }

  @override
  Future<bool> syncNote(VaultSession session, int noteId) async {
    syncedNoteId = noteId;
    await onSync();
    state = state.copyWith(message: AppStrings.tr('Sincronização concluída.'));
    return true;
  }
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required AppDatabase database,
  required int noteId,
  required BackupController Function() backupController,
}) async {
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        vaultControllerProvider.overrideWith(_FakeVaultController.new),
        backupControllerProvider.overrideWith(backupController),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        home: NoteEditorPage(noteId: noteId),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 100 && !condition(); attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  await tester.pumpAndSettle();
  expect(condition(), isTrue);
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('sync button in the note saves the current edit before syncing', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = (await tester.runAsync(
      () => database.createNote(
        title: 'Nota local',
        content: _delta('conteúdo inicial'),
      ),
    ))!;
    String? syncedTitle;
    late _FakeBackupController backup;

    backup = _FakeBackupController(() async {
      final note = await database.getNote(noteId);
      syncedTitle = note?.title;
    });
    await _pumpEditor(
      tester,
      database: database,
      noteId: noteId,
      backupController: () => backup,
    );

    expect(find.byKey(const ValueKey('note-sync-button')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('note-title-field')),
      'Título salvo antes do sync',
    );
    // Tap before the 650ms debounce timer fires: the sync action must flush.
    await tester.tap(find.byKey(const ValueKey('note-sync-button')));
    await tester.pump();
    await _waitFor(tester, () => syncedTitle != null);

    expect(syncedTitle, 'Título salvo antes do sync');
    expect(backup.syncedNoteId, noteId);
    expect(find.text('Sincronização concluída.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('sync from the note reloads merged content and shows conflicts', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = (await tester.runAsync(
      () => database.createNote(
        title: 'Nota sincronizada',
        content: _delta('conteúdo local'),
      ),
    ))!;
    var synced = false;

    await _pumpEditor(
      tester,
      database: database,
      noteId: noteId,
      backupController: () => _FakeBackupController(() async {
        await database.updateNoteContent(
          noteId,
          _delta('conteúdo mesclado da nuvem'),
        );
        await database.recordNoteConflict(
          noteId: noteId,
          localTitle: 'Nota sincronizada',
          localContent: _delta('conteúdo local'),
          remoteTitle: 'Nota sincronizada',
          remoteContent: _delta('conteúdo mesclado da nuvem'),
        );
        synced = true;
      }),
    );

    await tester.tap(find.byKey(const ValueKey('note-sync-button')));
    await tester.pump();
    await _waitFor(tester, () => synced);

    expect(find.text('Conflito de sincronização'), findsOneWidget);
    final stored = await tester.runAsync(() => database.getNote(noteId));
    expect(stored?.content, contains('conteúdo mesclado da nuvem'));
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    expect(
      editor.controller.document.toPlainText(),
      contains('conteúdo mesclado da nuvem'),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('sync button explains when Drive is not connected', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = (await tester.runAsync(
      () => database.createNote(
        title: 'Nota sem Drive',
        content: _delta('conteúdo'),
      ),
    ))!;
    var syncCalled = false;

    await _pumpEditor(
      tester,
      database: database,
      noteId: noteId,
      backupController: () => _FakeBackupController(
        () async => syncCalled = true,
        connected: false,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('note-sync-button')));
    await tester.pumpAndSettle();

    expect(syncCalled, isFalse);
    expect(
      find.text(
        'Conecte o Google Drive em Configurações → Backup para sincronizar.',
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
