import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_actions.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:go_router/go_router.dart';

const _tinyPng =
    'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

class _FailingDuplicateDb extends AppDatabase {
  _FailingDuplicateDb() : super(NativeDatabase.memory());

  @override
  Future<int?> duplicateNote(int noteId, {String? title}) async {
    throw StateError('falha ao duplicar');
  }
}

Future<void> _pumpDuplicateAction(
  WidgetTester tester, {
  required AppDatabase database,
  required Note note,
  required Future<int?> Function(BuildContext context, WidgetRef ref) onTap,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(database)],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => onTap(context, ref),
              child: const Text('duplicar'),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  test(
    'duplicates note content, tags, attachments, extracted text and OCR rows',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final notebook = await database.createNotebook('Caderno');
      final tag = await database.ensureTag('Tag');
      final attachmentBytes = Uint8List.fromList(
        utf8.encode('conteúdo do anexo'),
      );
      final attachmentSha = sha256.convert(attachmentBytes).toString();
      final content = jsonEncode([
        {'insert': 'Texto '},
        {
          'insert': {attachmentEmbedType: 'att-original'},
        },
        {'insert': '\n'},
        {
          'insert': {pdfAttachmentEmbedType: 'att-original'},
        },
        {'insert': '\n'},
        {
          'insert': {'image': _tinyPng},
        },
        {'insert': '\n'},
      ]);
      final noteId = await database.createNote(
        notebookId: notebook,
        title: 'Original',
        content: content,
      );
      await database.setNoteTags(noteId, [tag.id]);
      await database.setPinned(noteId, true);
      await database.insertAttachment(
        AttachmentsCompanion.insert(
          id: 'att-original',
          noteId: noteId,
          name: 'documento.pdf',
          mimeType: 'application/pdf',
          size: attachmentBytes.length,
          sha256: attachmentSha,
          bytes: attachmentBytes,
        ),
      );
      await database.upsertAttachmentText(
        attachmentId: 'att-original',
        noteId: noteId,
        text: 'texto extraído do PDF',
        status: 'done',
        source: 'pdf',
        pageStarts: '[1, 2]',
      );
      final imageHash = inlineImageHash(_tinyPng);
      await database.upsertNoteImageText(
        noteId: noteId,
        imageHash: imageHash,
        content: 'texto OCR da imagem',
        status: 'done',
      );
      await database.updateNoteContent(noteId, content);
      await database.createNoteCheckpoint(noteId: noteId, label: 'Marco');
      await database.createReminder(
        noteId: noteId,
        remindAt: DateTime.now().add(const Duration(hours: 1)),
        message: 'Não copiar',
      );

      final copyId = await database.duplicateNote(
        noteId,
        title: 'Original (cópia)',
      );
      expect(copyId, isNotNull);
      expect(copyId, isNot(noteId));

      final copy = (await database.getNote(copyId!))!;
      expect(copy.title, 'Original (cópia)');
      expect(copy.notebookId, notebook);
      expect(copy.isPinned, isTrue);
      expect(copy.isTrashed, isFalse);
      expect(copy.revision, 1);
      expect(copy.plainText, contains('Texto'));
      expect(await database.noteTagsFor(copyId), [tag.id]);

      final copiedAttachments = await database.attachmentsForNotes([copyId]);
      expect(copiedAttachments, hasLength(1));
      final copiedAttachment = copiedAttachments.single;
      expect(copiedAttachment.id, isNot('att-original'));
      expect(copiedAttachment.name, 'documento.pdf');
      expect(copiedAttachment.mimeType, 'application/pdf');
      expect(copiedAttachment.size, attachmentBytes.length);
      expect(copiedAttachment.sha256, attachmentSha);
      expect(copiedAttachment.bytes, attachmentBytes);
      expect(copiedAttachment.cached, isTrue);

      final extracted = await database.getAttachmentText(copiedAttachment.id);
      expect(extracted?.content, 'texto extraído do PDF');
      expect(extracted?.status, 'done');
      expect(extracted?.source, 'pdf');
      expect(extracted?.pageStarts, '[1, 2]');

      final decodedContent = jsonDecode(copy.content) as List;
      final embedIds = <String>[];
      for (final raw in decodedContent) {
        if (raw is Map && raw['insert'] is Map) {
          final insert = raw['insert'] as Map;
          if (insert[attachmentEmbedType] is String) {
            embedIds.add(insert[attachmentEmbedType] as String);
          }
          if (insert[pdfAttachmentEmbedType] is String) {
            embedIds.add(insert[pdfAttachmentEmbedType] as String);
          }
        }
      }
      expect(embedIds, [copiedAttachment.id, copiedAttachment.id]);
      expect(copy.content, isNot(contains('att-original')));

      final copyImageTexts = await (database.select(
        database.noteImageTexts,
      )..where((row) => row.noteId.equals(copyId))).get();
      expect(copyImageTexts, hasLength(1));
      expect(copyImageTexts.single.imageHash, imageHash);
      expect(copyImageTexts.single.content, 'texto OCR da imagem');
      expect(copyImageTexts.single.status, 'done');

      // Reminders and version history are not copied.
      expect(await database.remindersForNotes([copyId]), isEmpty);
      expect(await database.noteVersionsForNotes([copyId]), isEmpty);
      expect(await database.remindersForNotes([noteId]), hasLength(1));
      expect(await database.noteVersionsForNotes([noteId]), isNotEmpty);

      // Deleting the original must not affect the copy's attachment.
      await database.deleteNotePermanently(noteId);
      expect(await database.getNote(noteId), isNull);
      expect(await database.getAttachment(copiedAttachment.id), isNotNull);
      expect(await database.getAttachmentText(copiedAttachment.id), isNotNull);
    },
  );

  test('duplicate fallback title, trashed source and missing source', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final emptyTitleId = await database.createNote(title: '   ', content: 'x');
    final untitledCopy = await database.duplicateNote(emptyTitleId);
    expect((await database.getNote(untitledCopy!))?.title, 'Cópia');

    final trashedId = await database.createNote(
      title: 'Na lixeira',
      content: '[{"insert":"texto\\n"}]',
    );
    await database.setTrashed(trashedId, true);
    final copyId = await database.duplicateNote(trashedId, title: 'Ativa');
    final copy = (await database.getNote(copyId!))!;
    expect(copy.isTrashed, isFalse);

    expect(await database.duplicateNote(99999, title: 'Nada'), isNull);
  });

  test('remaps only matching attachment embeds and keeps malformed input', () {
    final content = jsonEncode([
      {
        'insert': {'attachment': ' a ', 'link': 'https://example.com'},
      },
      {
        'insert': {pdfAttachmentEmbedType: 'b'},
      },
      {
        'insert': {pdfAttachmentEmbedType: 'other'},
      },
    ]);
    final mapped = remapAttachmentEmbedIds(content, const {
      'a': 'a2',
      'b': 'b2',
    });
    final decoded = jsonDecode(mapped) as List;
    expect((decoded[0]['insert'] as Map)['attachment'], 'a2');
    expect((decoded[1]['insert'] as Map)[pdfAttachmentEmbedType], 'b2');
    expect((decoded[2]['insert'] as Map)[pdfAttachmentEmbedType], 'other');
    expect(remapAttachmentEmbedIds(content, const {}), content);
    expect(remapAttachmentEmbedIds('not json', const {'a': 'b'}), 'not json');
  });

  testWidgets(
    'duplicate action selects the copy, navigates narrowly and reports errors',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Original',
        content: '[{"insert":"conteúdo\\n"}]',
      );
      final note = (await database.getNote(noteId))!;
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: Consumer(
                builder: (context, ref, _) => TextButton(
                  onPressed: () => duplicateNote(ref, context, note),
                  child: const Text('duplicar'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/note/:id',
            builder: (context, state) =>
                Scaffold(body: Text('nota ${state.pathParameters['id']}')),
          ),
        ],
      );
      addTearDown(router.dispose);
      late ProviderContainer container;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(database)],
          child: Consumer(
            builder: (context, ref, child) {
              container = ProviderScope.containerOf(context);
              return MaterialApp.router(
                theme: AppTheme.light(),
                locale: const Locale('pt', 'BR'),
                supportedLocales: const [
                  Locale('pt', 'BR'),
                  Locale('en', 'US'),
                ],
                localizationsDelegates: const [
                  GlobalMaterialLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                ],
                routerConfig: router,
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('duplicar'));
      await tester.pumpAndSettle();

      final notes = await database.allNotes();
      final copy = notes.singleWhere((row) => row.title == 'Original (cópia)');
      expect(copy.title, 'Original (cópia)');
      expect(container.read(selectedNoteIdProvider), copy.id);
      expect(find.text('nota ${copy.id}'), findsOneWidget);
      expect(find.text('Nota duplicada.'), findsOneWidget);

      // Failure path keeps the original selection and shows an error snack.
      final failingDb = _FailingDuplicateDb();
      addTearDown(failingDb.close);
      final failingNoteId = await failingDb.createNote(title: 'Falha');
      final failingNote = (await failingDb.getNote(failingNoteId))!;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
      await _pumpDuplicateAction(
        tester,
        database: failingDb,
        note: failingNote,
        onTap: (context, ref) => duplicateNote(ref, context, failingNote),
      );
      await tester.tap(find.text('duplicar'));
      await tester.pumpAndSettle();
      expect(find.text('Não foi possível duplicar a nota.'), findsOneWidget);
    },
  );
}
