import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/encrypted_text_embed.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/security/vault_crypto.dart';
import 'package:forevernote/services/backup/recovery_point_service.dart';
import 'package:forevernote/services/backup/snapshot_document.dart';
import 'package:forevernote/services/backup/snapshot_file.dart';
import 'package:forevernote/services/security/snippet_crypto.dart';
import 'package:forevernote/services/security/snippet_privacy_service.dart';

const _secret = 'segredo-super-secreto';
const _password = 'senha-teste-123';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

class _TestSnippetCrypto extends SnippetCrypto {
  @override
  Future<EncryptedSnippetPayload> encrypt({
    required String text,
    required String password,
    String hint = '',
  }) async {
    final clear = utf8.encode(text);
    return EncryptedSnippetPayload(
      version: EncryptedSnippetPayload.currentVersion,
      hint: hint,
      salt: Uint8List(16),
      memoryKib: 16 * 1024,
      iterations: 2,
      parallelism: 1,
      nonce: Uint8List(12),
      cipherText: Uint8List.fromList(clear.map((byte) => byte ^ 0x5A).toList()),
      mac: Uint8List(16),
    );
  }

  @override
  Future<String> decrypt({
    required EncryptedSnippetPayload payload,
    required String password,
  }) async {
    return utf8.decode(payload.cipherText.map((byte) => byte ^ 0x5A).toList());
  }
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required AppDatabase database,
  required int noteId,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(database),
        snippetCryptoProvider.overrideWithValue(_TestSnippetCrypto()),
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test('sanitizes only affected versions and recovery points', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final service = RecoveryPointService(database);

    final cleanPoint = await service.capture('Ponto sem segredo');
    final noteId = await database.createNote(
      title: 'Nota',
      content: _delta('início $_secret fim'),
    );
    await database.updateNoteContent(noteId, _delta('início $_secret fim 2'));
    final affectedPoint = await service.capture('Ponto com segredo');
    final otherId = await database.createNote(
      title: 'Outra',
      content: _delta('conteúdo público'),
    );
    await database.updateNoteContent(otherId, _delta('conteúdo público 2'));

    final encryptedContent = jsonEncode([
      {'insert': 'início '},
      {
        'insert': {encryptedTextEmbedType: '{"v":1}'},
      },
      {'insert': ' fim 2\n'},
    ]);
    await SnippetPrivacyService(database).persistEncryptedSnippet(
      noteId: noteId,
      title: 'Nota',
      content: encryptedContent,
      encryptedTexts: const [_secret],
    );

    final versions = await database.allNoteVersions();
    expect(
      versions.any(
        (row) =>
            row.content.contains(_secret) || row.plainText.contains(_secret),
      ),
      isFalse,
    );
    expect(versions.any((row) => row.noteId == otherId), isTrue);

    final points = await database.allRecoveryPoints();
    expect(points.any((row) => row.id == affectedPoint.id), isFalse);
    expect(points.any((row) => row.id == cleanPoint.id), isTrue);
    for (final point in points) {
      final decoded = utf8.decode(
        GZipDecoder().decodeBytes(point.data, verify: true),
      );
      expect(decoded, isNot(contains(_secret)));
    }
    final note = await database.getNote(noteId);
    expect(note!.content, encryptedContent);
    expect(note.content, isNot(contains(_secret)));
    expect(note.revision, 3);
  });

  test(
    'scrubs secrets with quotes/backslashes from recovery points and conflicts',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      const secret = 'segredo "aspas" e \\barra\\';
      final pointService = RecoveryPointService(database);
      final cleanPoint = await pointService.capture('Limpo');
      final noteId = await database.createNote(
        title: 'Nota',
        content: _delta('texto $secret fim'),
      );
      final affectedPoint = await pointService.capture('Com segredo');
      final conflictId = await database.recordNoteConflict(
        noteId: noteId,
        localTitle: 'Local',
        localContent: _delta('local $secret fim'),
        remoteTitle: 'Remota',
        remoteContent: _delta('remota'),
      );

      final encryptedContent = jsonEncode([
        {
          'insert': {encryptedTextEmbedType: '{"v":1}'},
        },
        {'insert': '\n'},
      ]);
      await SnippetPrivacyService(database).persistEncryptedSnippet(
        noteId: noteId,
        title: 'Nota',
        content: encryptedContent,
        encryptedTexts: const [secret],
      );

      final points = await database.allRecoveryPoints();
      expect(points.map((point) => point.id), [cleanPoint.id]);
      expect(points.any((point) => point.id == affectedPoint.id), isFalse);
      final conflicts = await database.allNoteConflicts();
      expect(conflicts.any((conflict) => conflict.id == conflictId), isFalse);
      final versions = await database.noteVersionsForNotes([noteId]);
      for (final version in versions) {
        expect(version.content, isNot(contains(secret)));
      }
    },
  );

  testWidgets(
    'real editor encryption keeps the secret out of history and backups',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);

      late int noteId;
      await tester.runAsync(() async {
        noteId = await database.createNote(
          title: 'Nota com segredo',
          content: _delta('início $_secret fim'),
        );
        await database.updateNoteContent(
          noteId,
          _delta('início $_secret fim editado'),
        );
        await RecoveryPointService(database).capture('Antes de criptografar');
      });

      await _pumpEditor(tester, database: database, noteId: noteId);

      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      final controller = editor.controller;
      final plain = controller.document.toPlainText();
      final start = plain.indexOf(_secret);
      expect(start, greaterThanOrEqualTo(0));
      controller.updateSelection(
        TextSelection(baseOffset: start, extentOffset: start + _secret.length),
        ChangeSource.local,
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('editor-toolbar-encrypt')));
      await tester.pumpAndSettle();

      expect(find.text('Criptografar trecho'), findsOneWidget);
      expect(find.textContaining('Backups antigos'), findsOneWidget);
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.at(0), _password);
      await tester.enterText(fields.at(1), _password);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Criptografar'),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        for (var attempt = 0; attempt < 200; attempt++) {
          final note = await database.getNote(noteId);
          if (note != null &&
              !note.content.contains(_secret) &&
              note.content.contains(encryptedTextEmbedType)) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        fail('Encrypted content was not saved.');
      });
      await tester.pumpAndSettle();

      await tester.runAsync(() async {
        final note = await database.getNote(noteId);
        expect(note!.content, isNot(contains(_secret)));
        expect(note.plainText, isNot(contains(_secret)));

        final versions = await database.allNoteVersions();
        for (final version in versions) {
          expect(version.content, isNot(contains(_secret)));
          expect(version.plainText, isNot(contains(_secret)));
        }
        final pointService = RecoveryPointService(database);
        for (final point in await database.allRecoveryPoints()) {
          final snapshot = await pointService.decode(point);
          expect(jsonEncode(snapshot.toJson()), isNot(contains(_secret)));
        }

        final vault = await VaultCrypto(
          memoryKib: 16 * 1024,
          iterations: 2,
          parallelism: 1,
        ).createVault(password: 'senha-cofre-123');
        final snapshot = await SnapshotDocument.capture(database);
        expect(jsonEncode(snapshot.toJson()), isNot(contains(_secret)));
        final bytes = await SnapshotFile.seal(
          document: snapshot,
          metadata: vault.metadata,
          masterKey: vault.masterKey,
        );
        final decrypted = await SnapshotFile.parse(bytes)
            .decrypt(vault.masterKey);
        expect(jsonEncode(decrypted.toJson()), isNot(contains(_secret)));
      });

      await tester.tap(find.byTooltip('Mais ações'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Histórico de versões').last);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining(_secret), findsNothing);
      await tester.tap(find.text('Fechar'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );
}
