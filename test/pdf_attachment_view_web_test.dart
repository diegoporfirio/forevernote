@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/attachment_viewer.dart';
import 'package:forevernote/features/notes/pdf_attachment_view.dart';
import 'package:forevernote/features/notes/pdf_attachment_view_web.dart'
    show buildPdfViewerFrame, createPdfBlobUrl;
import 'package:web/web.dart' as web;

Uint8List _pdfBytes() => Uint8List.fromList('%PDF-1.4\n%%EOF'.codeUnits);

void main() {
  test('builds a browser PDF frame from a blob URL', () async {
    final bytes = _pdfBytes();
    final url = createPdfBlobUrl(bytes);
    addTearDown(() => web.URL.revokeObjectURL(url));
    expect(url, startsWith('blob:'));

    final frame = buildPdfViewerFrame(
      frameUrl: '$url#page=2',
      title: 'aula.pdf',
    );
    expect(frame.src, '$url#page=2');
    expect(frame.title, 'aula.pdf');
    expect(frame.getAttribute('style'), contains('border:0'));
    expect(frame.getAttribute('allowfullscreen'), 'true');
  });

  testWidgets('renders a PDF attachment through the web platform view', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: PdfAttachmentView(
              bytes: Uint8List(0),
              sourceName: 'pdf-1',
              title: 'aula.pdf',
              initialPage: 2,
              backgroundColor: Colors.white,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final htmlView = tester.widget<HtmlElementView>(
      find.byType(HtmlElementView),
    );
    expect(htmlView.viewType, startsWith('forevernote-pdf-'));
  });

  testWidgets('rebuilds the platform view when the PDF page changes', (
    tester,
  ) async {
    Widget build(int page) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 300,
          child: PdfAttachmentView(
            bytes: Uint8List(0),
            sourceName: 'pdf-1',
            title: 'aula.pdf',
            initialPage: page,
          ),
        ),
      ),
    );
    await tester.pumpWidget(build(1));
    await tester.pump();
    final first = tester
        .widget<HtmlElementView>(find.byType(HtmlElementView))
        .viewType;

    await tester.pumpWidget(build(2));
    await tester.pump();
    final second = tester
        .widget<HtmlElementView>(find.byType(HtmlElementView))
        .viewType;
    expect(second, isNot(first));
  });

  testWidgets('opens a PDF attachment viewer with the browser viewer', (
    tester,
  ) async {
    final bytes = _pdfBytes();
    final attachment = Attachment(
      id: 'pdf-1',
      noteId: 1,
      name: 'documento.pdf',
      mimeType: 'application/pdf',
      size: bytes.length,
      sha256: 'hash',
      bytes: bytes,
      cached: true,
      createdAt: DateTime.now(),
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
    await tester.pump();

    expect(find.text('documento.pdf'), findsWidgets);
    expect(find.byType(HtmlElementView), findsOneWidget);
  });
}
