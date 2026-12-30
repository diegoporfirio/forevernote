import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/attachment_embed.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';
import 'package:forevernote/services/attachment_service.dart';
import 'package:forevernote/services/docx_service.dart';

import 'support/docx_fixture.dart';

class _OversizedXFile extends XFile {
  _OversizedXFile() : super('grande.bin');

  @override
  Future<int> length() async => AttachmentService.maxAttachmentBytes + 1;

  @override
  Future<Uint8List> readAsBytes() async {
    throw StateError('must not read oversized dropped or picked files');
  }
}

Attachment _attachment({
  required String id,
  required String name,
  required String mimeType,
  required List<int> bytes,
  int noteId = 1,
}) {
  return Attachment(
    id: id,
    noteId: noteId,
    name: name,
    mimeType: mimeType,
    size: bytes.length,
    sha256: 'hash-$id',
    bytes: Uint8List.fromList(bytes),
    cached: true,
    createdAt: DateTime.now(),
  );
}

Widget _localizedApp(Widget home) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('pt', 'BR'),
    supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
    localizationsDelegates: const [
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      FlutterQuillLocalizations.delegate,
    ],
    home: home,
  );
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var attempt = 0; attempt < 150 && !condition(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(condition(), isTrue);
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  final pngBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  );

  testWidgets('attachment embed does not refetch on loader closure change', (
    tester,
  ) async {
    var calls = 0;
    Future<Attachment?> load(String id) async {
      calls++;
      return _attachment(
        id: id,
        name: 'a.txt',
        mimeType: 'text/plain',
        bytes: utf8.encode('abc'),
      );
    }

    Widget app(String id, Future<Attachment?> Function(String) loader) =>
        _localizedApp(
          Scaffold(
            body: AttachmentEmbed(attachmentId: id, loadAttachment: loader),
          ),
        );

    await tester.pumpWidget(app('a1', load));
    await tester.pumpAndSettle();
    expect(calls, 1);

    // A fresh closure instance (as produced by every editor rebuild) must
    // not trigger a refetch of the same attachment.
    await tester.pumpWidget(app('a1', (id) => load(id)));
    await tester.pumpAndSettle();
    expect(calls, 1);

    await tester.pumpWidget(app('a2', (id) => load(id)));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  test('attachment embeds use placeholders and detect both embed formats', () {
    final generic = jsonEncode([
      {'insert': 'Antes '},
      {
        'insert': {attachmentEmbedType: 'file-1'},
      },
      {'insert': '\n'},
    ]);
    expect(plainTextFromDeltaJson(generic), contains('[anexo]'));
    expect(deltaContainsAttachment(generic, 'file-1'), isTrue);
    expect(deltaContainsAttachment(generic, 'file-2'), isFalse);
    expect(deltaContainsPdfAttachment(generic, 'file-1'), isFalse);

    final exported = deltaJsonForExport(generic);
    expect(exported, contains('[anexo]'));
    expect(exported, isNot(contains('file-1')));

    final legacyPdf = jsonEncode([
      {
        'insert': {pdfAttachmentEmbedType: 'pdf-1'},
      },
      {'insert': '\n'},
    ]);
    expect(deltaContainsAttachment(legacyPdf, 'pdf-1'), isTrue);
    expect(deltaContainsPdfAttachment(legacyPdf, 'pdf-1'), isTrue);
  });

  test('insertAttachmentEmbed inserts at the current cursor', () {
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'Texto\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 2),
    );
    addTearDown(controller.dispose);

    insertAttachmentEmbed(controller, 'file-1');

    final content = jsonEncode(controller.document.toDelta().toJson());
    expect(deltaContainsAttachment(content, 'file-1'), isTrue);
    expect(controller.selection.baseOffset, 3);
  });

  testWidgets('renders image, text, file and failed attachment embeds inline', (
    tester,
  ) async {
    final imageAttachment = _attachment(
      id: 'img-1',
      name: 'foto.png',
      mimeType: 'image/png',
      bytes: pngBytes,
    );
    final textAttachment = _attachment(
      id: 'txt-1',
      name: 'nota.txt',
      mimeType: 'text/plain',
      bytes: utf8.encode('conteúdo do anexo'),
    );
    final otherAttachment = _attachment(
      id: 'zip-1',
      name: 'arquivo.zip',
      mimeType: 'application/zip',
      bytes: [1, 2, 3],
    );
    final byId = {
      imageAttachment.id: imageAttachment,
      textAttachment.id: textAttachment,
      otherAttachment.id: otherAttachment,
    };

    await tester.pumpWidget(
      _localizedApp(
        Scaffold(
          body: Column(
            children: [
              Expanded(
                child: QuillEditor.basic(
                  controller: QuillController(
                    document: Document.fromJson([
                      {
                        'insert': {attachmentEmbedType: 'img-1'},
                      },
                      {'insert': '\n'},
                      {
                        'insert': {attachmentEmbedType: 'txt-1'},
                      },
                      {'insert': '\n'},
                      {
                        'insert': {attachmentEmbedType: 'zip-1'},
                      },
                      {'insert': '\n'},
                      {
                        'insert': {attachmentEmbedType: 'missing'},
                      },
                      {'insert': '\n'},
                      {
                        'insert': {attachmentEmbedType: 'broken'},
                      },
                      {'insert': '\n'},
                    ]),
                    selection: const TextSelection.collapsed(offset: 0),
                  ),
                  config: QuillEditorConfig(
                    embedBuilders: [
                      AttachmentEmbedBuilder(
                        loadAttachment: (id) {
                          if (id == 'broken') {
                            return Future<Attachment?>.error(
                              StateError('sem leitura'),
                            );
                          }
                          return Future<Attachment?>.value(byId[id]);
                        },
                      ),
                    ],
                  ),
                ),
              ),
              AttachmentEmbed(
                attachmentId: 'invalid-data',
                loadAttachment: (_) async => _attachment(
                  id: 'invalid-data',
                  name: 'quebrado.png',
                  mimeType: 'image/png',
                  bytes: const [],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('attachment-embed-img-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('attachment-embed-image-img-1')),
      findsOneWidget,
    );
    final images = tester.widgetList<Image>(find.byType(Image));
    expect(
      images.any(
        (image) => (image.image is MemoryImage || image.image is ResizeImage),
      ),
      isTrue,
    );
    expect(find.text('foto.png'), findsOneWidget);

    expect(find.text('nota.txt'), findsOneWidget);
    expect(find.textContaining('conteúdo do anexo'), findsOneWidget);
    expect(find.byKey(const ValueKey('attachment-embed-text')), findsOneWidget);

    expect(find.text('arquivo.zip'), findsOneWidget);
    expect(find.byKey(const ValueKey('attachment-embed-file')), findsOneWidget);
    expect(
      find.text('Pré-visualização indisponível para este formato.'),
      findsOneWidget,
    );

    expect(find.text('Anexo não encontrado.'), findsOneWidget);
    expect(find.text('Não foi possível carregar o anexo.'), findsOneWidget);
    expect(find.text('O anexo está vazio.'), findsOneWidget);
  });

  testWidgets(
    'attaching an image inserts and renders it inline automatically',
    (tester) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Foto',
        content: jsonEncode([
          {'insert': 'Conteúdo\n'},
        ]),
      );
      final tempDir = Directory.systemTemp.createTempSync(
        'forevernote_embed_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final imageFile = File('${tempDir.path}/foto.png')
        ..writeAsBytesSync(pngBytes);
      final image = XFile(imageFile.path, mimeType: 'image/png');

      await tester.pumpWidget(
        ProviderScope(
          overrides: [databaseProvider.overrideWithValue(database)],
          child: _localizedApp(
            Scaffold(
              body: NoteEditor(noteId: noteId, pickFile: () async => image),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('editor-toolbar-attach')));
      await _pumpUntil(
        tester,
        () => find.text('foto.png').evaluate().isNotEmpty,
      );

      final attachments = await database.allAttachments();
      expect(attachments.single.mimeType, 'image/png');
      expect(attachments.single.name, 'foto.png');
      final embedKey = ValueKey(
        'attachment-embed-image-${attachments.single.id}',
      );
      await _pumpUntil(
        tester,
        () => find.byKey(embedKey).evaluate().isNotEmpty,
      );
      expect(find.byKey(embedKey), findsOneWidget);
      expect(
        tester
            .widgetList<Image>(find.byType(Image))
            .any(
              (image) =>
                  (image.image is MemoryImage || image.image is ResizeImage),
            ),
        isTrue,
      );

      final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
      final content = jsonEncode(editor.controller.document.toDelta().toJson());
      expect(deltaContainsAttachment(content, attachments.single.id), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  testWidgets('attaches multiple selected files to the note at once', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Vários anexos',
      content: jsonEncode([
        {'insert': 'Conteúdo\n'},
      ]),
    );
    final files = [
      XFile.fromData(
        Uint8List.fromList(utf8.encode('primeiro')),
        path: 'nota.txt',
        name: 'nota.txt',
        mimeType: 'text/plain',
      ),
      XFile.fromData(
        Uint8List.fromList([1, 2, 3, 4]),
        path: 'dados.bin',
        name: 'dados.bin',
        mimeType: 'application/octet-stream',
      ),
      XFile.fromData(
        Uint8List.fromList([5, 6, 7]),
        path: 'aula.pdf',
        name: 'aula.pdf',
        mimeType: 'application/pdf',
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: _localizedApp(
          Scaffold(
            body: NoteEditor(
              noteId: noteId,
              pickFiles: () async => files,
              pdfViewerBuilder: (attachment) => Text('pdf:${attachment.name}'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-attach')));
    await _pumpUntil(
      tester,
      () =>
          find.text('nota.txt').evaluate().isNotEmpty &&
          find.text('dados.bin').evaluate().isNotEmpty &&
          find.text('pdf:aula.pdf').evaluate().isNotEmpty,
    );

    final attachments = await database.allAttachments();
    expect(attachments, hasLength(3));
    expect(
      attachments.map((attachment) => attachment.name),
      containsAll(['nota.txt', 'dados.bin', 'aula.pdf']),
    );
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    final content = jsonEncode(editor.controller.document.toDelta().toJson());
    for (final attachment in attachments) {
      if (attachment.mimeType == 'application/pdf') {
        expect(deltaContainsPdfAttachment(content, attachment.id), isTrue);
      } else {
        expect(deltaContainsAttachment(content, attachment.id), isTrue);
      }
    }
    expect(find.text('3 anexos adicionados.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('keeps valid attachments when another selected file fails', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Anexo grande',
      content: jsonEncode([
        {'insert': 'Conteúdo\n'},
      ]),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: _localizedApp(
          Scaffold(
            body: NoteEditor(
              noteId: noteId,
              pickFiles: () async => [
                XFile.fromData(
                  Uint8List.fromList(utf8.encode('ok')),
                  path: 'ok.txt',
                  name: 'ok.txt',
                  mimeType: 'text/plain',
                ),
                _OversizedXFile(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-attach')));
    await _pumpUntil(
      tester,
      () =>
          find.textContaining('Não foi possível anexar:').evaluate().isNotEmpty,
    );

    final attachments = await database.allAttachments();
    expect(attachments, hasLength(1));
    expect(attachments.single.name, 'ok.txt');
    expect(
      find.textContaining('grande.bin'),
      findsWidgets,
    ); // error message names the failed file

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('existing image attachment can be inserted from the menu', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Foto',
      content: jsonEncode([
        {'insert': 'Conteúdo\n'},
      ]),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'img-1',
        noteId: noteId,
        name: 'foto.png',
        mimeType: 'image/png',
        size: pngBytes.length,
        sha256: 'hash',
        bytes: Uint8List.fromList(pngBytes),
      ),
      touchNote: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: _localizedApp(Scaffold(body: NoteEditor(noteId: noteId))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ações do anexo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inserir no corpo da nota'));
    await _pumpUntil(
      tester,
      () => find
          .byKey(const ValueKey('attachment-embed-image-img-1'))
          .evaluate()
          .isNotEmpty,
    );

    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    final content = jsonEncode(editor.controller.document.toDelta().toJson());
    expect(deltaContainsAttachment(content, 'img-1'), isTrue);

    await tester.tap(find.byTooltip('Ações do anexo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inserir no corpo da nota'));
    await tester.pump();
    expect(find.text('Este anexo já está no corpo da nota.'), findsOneWidget);
    final after = jsonEncode(
      tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .controller
          .document
          .toDelta()
          .toJson(),
    );
    expect(
      RegExp('"$attachmentEmbedType":"img-1"').allMatches(after).length,
      1,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('renders a Word attachment card and opens the document viewer', (
    tester,
  ) async {
    final word = _attachment(
      id: 'docx-1',
      name: 'contrato.docx',
      mimeType: DocxService.docxMimeType,
      bytes: buildDocx(
        body: '<w:p><w:r><w:t>Conteúdo do contrato</w:t></w:r></w:p>',
      ),
    );
    await tester.pumpWidget(
      _localizedApp(
        Scaffold(
          body: AttachmentEmbed(
            attachmentId: word.id,
            loadAttachment: (id) async => id == word.id ? word : null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('attachment-embed-word')), findsOneWidget);
    expect(
      find.text('Documento do Word — toque para visualizar.'),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('attachment-embed-word-docx-1')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('word-viewer')), findsOneWidget);
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    expect(editor.controller.readOnly, isTrue);
    expect(
      editor.controller.document.toPlainText(),
      contains('Conteúdo do contrato'),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
