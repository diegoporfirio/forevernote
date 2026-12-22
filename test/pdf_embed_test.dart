import 'dart:convert';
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
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/features/notes/pdf_embed.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

Attachment _pdfAttachment({
  String id = 'pdf-1',
  String name = 'aula.pdf',
  Uint8List? bytes,
}) {
  final content = bytes ?? Uint8List.fromList([1, 2, 3]);
  return Attachment(
    id: id,
    noteId: 1,
    name: name,
    mimeType: 'application/pdf',
    size: content.length,
    sha256: 'hash',
    bytes: content,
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

  test('PDF embeds use readable placeholders in text and exports', () {
    final delta = jsonEncode([
      {'insert': 'Antes '},
      {
        'insert': {pdfAttachmentEmbedType: 'pdf-1'},
      },
      {'insert': '\n'},
    ]);
    expect(plainTextFromDeltaJson(delta), contains('[PDF anexado]'));
    expect(deltaContainsPdfAttachment(delta, 'pdf-1'), isTrue);
    expect(deltaContainsPdfAttachment(delta, 'pdf-2'), isFalse);

    final exported = deltaJsonForExport(delta);
    expect(exported, contains('[PDF anexado]'));
    expect(exported, isNot(contains('pdf-1')));
  });

  test('insertPdfAttachmentEmbed inserts at the current cursor', () {
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'Texto\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 2),
    );
    addTearDown(controller.dispose);

    insertPdfAttachmentEmbed(controller, 'pdf-1');

    final content = jsonEncode(controller.document.toDelta().toJson());
    expect(deltaContainsPdfAttachment(content, 'pdf-1'), isTrue);
    expect(controller.selection.baseOffset, 3);
  });

  testWidgets('renders an embedded PDF inline and reports load failures', (
    tester,
  ) async {
    final attachment = _pdfAttachment();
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
                        'insert': {pdfAttachmentEmbedType: 'pdf-1'},
                      },
                      {'insert': '\n'},
                    ]),
                    selection: const TextSelection.collapsed(offset: 0),
                  ),
                  config: QuillEditorConfig(
                    embedBuilders: [
                      PdfAttachmentEmbedBuilder(
                        loadAttachment: (id) async =>
                            id == 'pdf-1' ? attachment : null,
                        viewerBuilder: (value) => Text('viewer:${value.name}'),
                      ),
                    ],
                  ),
                ),
              ),
              const PdfAttachmentEmbed(
                attachmentId: 'missing',
                loadAttachment: _missingAttachment,
              ),
              PdfAttachmentEmbed(
                attachmentId: 'broken',
                loadAttachment: (id) =>
                    Future<Attachment?>.error(StateError('sem leitura')),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('aula.pdf'), findsOneWidget);
    expect(find.text('viewer:aula.pdf'), findsOneWidget);
    expect(find.byKey(const ValueKey('pdf-embed-open')), findsOneWidget);
    expect(find.text('PDF anexado não encontrado.'), findsOneWidget);
    expect(
      find.text('Não foi possível carregar o PDF anexado.'),
      findsOneWidget,
    );
  });

  testWidgets('existing PDF attachment can be inserted into the note body', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Aula',
      content: jsonEncode([
        {'insert': 'Conteúdo\n'},
      ]),
    );
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'pdf-1',
        noteId: noteId,
        name: 'aula.pdf',
        mimeType: 'application/pdf',
        size: 3,
        sha256: 'hash',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
      touchNote: false,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: _localizedApp(
          Scaffold(
            body: NoteEditor(
              noteId: noteId,
              pdfViewerBuilder: (attachment) =>
                  Text('viewer:${attachment.name}'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ações do anexo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inserir no corpo da nota'));
    await _pumpUntil(
      tester,
      () => find.text('viewer:aula.pdf').evaluate().isNotEmpty,
    );

    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    final content = jsonEncode(editor.controller.document.toDelta().toJson());
    expect(deltaContainsPdfAttachment(content, 'pdf-1'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('attaching a PDF inserts it inline automatically', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Aula',
      content: jsonEncode([
        {'insert': 'Conteúdo\n'},
      ]),
    );
    final pdf = XFile.fromData(
      Uint8List.fromList([1, 2, 3]),
      mimeType: 'application/pdf',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: _localizedApp(
          Scaffold(
            body: NoteEditor(
              noteId: noteId,
              pickFile: () async => pdf,
              pdfViewerBuilder: (attachment) =>
                  Text('viewer:${attachment.name}'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-attach')));
    await _pumpUntil(
      tester,
      () => find.text('viewer:anexo').evaluate().isNotEmpty,
    );

    final attachments = await database.allAttachments();
    expect(attachments.single.mimeType, 'application/pdf');
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    final content = jsonEncode(editor.controller.document.toDelta().toJson());
    expect(deltaContainsPdfAttachment(content, attachments.single.id), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}

Future<Attachment?> _missingAttachment(String attachmentId) async => null;
