import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/attachment_viewer.dart';
import 'package:forevernote/features/notes/table_embed.dart';
import 'package:forevernote/services/docx_service.dart';

import 'support/docx_fixture.dart';

Attachment _attachment({
  required String name,
  required String mime,
  required Uint8List bytes,
}) {
  return Attachment(
    id: 'a1',
    noteId: 1,
    name: name,
    mimeType: mime,
    size: bytes.length,
    sha256: 'x',
    bytes: bytes,
    cached: true,
    createdAt: DateTime.now(),
  );
}

void main() {
  test('detects the viewer for each attachment type', () {
    expect(
      attachmentViewerKind(
        _attachment(
          name: 'doc.pdf',
          mime: 'application/pdf',
          bytes: Uint8List(0),
        ),
      ),
      AttachmentViewerKind.pdf,
    );
    expect(
      attachmentViewerKind(
        _attachment(name: 'foto.png', mime: 'image/png', bytes: Uint8List(0)),
      ),
      AttachmentViewerKind.image,
    );
    expect(
      attachmentViewerKind(
        _attachment(name: 'nota.txt', mime: 'text/plain', bytes: Uint8List(0)),
      ),
      AttachmentViewerKind.text,
    );
    expect(
      attachmentViewerKind(
        _attachment(
          name: 'arquivo.zip',
          mime: 'application/zip',
          bytes: Uint8List(0),
        ),
      ),
      AttachmentViewerKind.other,
    );
    expect(
      attachmentViewerKind(
        _attachment(
          name: 'contrato.docx',
          mime: DocxService.docxMimeType,
          bytes: Uint8List(0),
        ),
      ),
      AttachmentViewerKind.word,
    );
    expect(
      attachmentViewerKind(
        _attachment(
          name: 'CONTRATO.DOCX',
          mime: 'application/octet-stream',
          bytes: Uint8List(0),
        ),
      ),
      AttachmentViewerKind.word,
    );
    expect(
      attachmentViewerKind(
        _attachment(
          name: 'antigo.doc',
          mime: 'application/msword',
          bytes: Uint8List(0),
        ),
      ),
      AttachmentViewerKind.other,
    );
  });

  testWidgets('opens an image attachment inside the note', (tester) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
      '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final attachment = _attachment(
      name: 'foto.png',
      mime: 'image/png',
      bytes: bytes,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAttachmentViewer(context, attachment),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('foto.png'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsOneWidget);
  });

  testWidgets('opens a text attachment inside the note', (tester) async {
    final attachment = _attachment(
      name: 'nota.txt',
      mime: 'text/plain',
      bytes: Uint8List.fromList(utf8.encode('conteúdo do anexo')),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAttachmentViewer(context, attachment),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('conteúdo do anexo'), findsOneWidget);
  });

  testWidgets('opens a Word attachment in the read-only document viewer', (
    tester,
  ) async {
    final table = NoteTable(
      rows: [
        ['Coluna A', 'Coluna B'],
        ['1', '2'],
      ],
    );
    final attachment = _attachment(
      name: 'contrato.docx',
      mime: DocxService.docxMimeType,
      bytes: buildDocx(
        body:
            '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Contrato</w:t></w:r></w:p>'
            '<w:p><w:r><w:t>Olá do Word</w:t></w:r></w:p>'
            '<w:tbl><w:tr><w:tc><w:p><w:r><w:t>${table.rows[0][0]}</w:t></w:r></w:p></w:tc>'
            '<w:tc><w:p><w:r><w:t>${table.rows[0][1]}</w:t></w:r></w:p></w:tc></w:tr>'
            '<w:tr><w:tc><w:p><w:r><w:t>1</w:t></w:r></w:p></w:tc>'
            '<w:tc><w:p><w:r><w:t>2</w:t></w:r></w:p></w:tc></w:tr></w:tbl>',
        stylesXml:
            '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style>'
            '</w:styles>',
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAttachmentViewer(context, attachment),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('word-viewer')), findsOneWidget);
    expect(find.byType(ReadOnlyTableView), findsOneWidget);
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    expect(editor.controller.readOnly, isTrue);
    expect(editor.controller.document.toPlainText(), contains('Olá do Word'));
    expect(editor.controller.document.toPlainText(), contains('Contrato'));
  });

  testWidgets('shows an error for a corrupted Word attachment', (tester) async {
    final attachment = _attachment(
      name: 'quebrado.docx',
      mime: DocxService.docxMimeType,
      bytes: Uint8List.fromList([1, 2, 3, 4]),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAttachmentViewer(context, attachment),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('word-viewer-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('word-viewer')), findsNothing);
  });

  testWidgets('opens inline image bytes in the zoomable viewer', (
    tester,
  ) async {
    final bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
      '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showImageBytesViewer(context, bytes, title: 'imagem.png'),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();

    expect(find.byKey(const ValueKey('image-viewer-dialog')), findsOneWidget);
    expect(find.text('imagem.png'), findsOneWidget);
    expect(find.byKey(const ValueKey('image-viewer')), findsOneWidget);
  });
}
