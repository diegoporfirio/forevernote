import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/attachment_viewer.dart';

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
