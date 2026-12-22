@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/features/notes/file_drop_region.dart';
import 'package:web/web.dart' as web;

void main() {
  testWidgets('drops browser files into the region and forwards XFiles', (
    tester,
  ) async {
    final completer = Completer<List<XFile>>();
    await tester.pumpWidget(
      MaterialApp(
        home: FileDropRegion(
          enabled: true,
          onFilesDropped: (files) async => completer.complete(files),
          child: const SizedBox(width: 400, height: 400),
        ),
      ),
    );
    await tester.pump();

    final bytes = Uint8List.fromList([1, 2, 3, 4, 5]);
    final file = web.File(
      <JSAny>[bytes.toJS].toJS,
      'documento.txt',
      web.FilePropertyBag(type: 'text/plain'),
    );
    final transfer = web.DataTransfer();
    transfer.items.add(file);
    web.document.dispatchEvent(
      web.DragEvent(
        'drop',
        web.DragEventInit(
          bubbles: true,
          cancelable: true,
          dataTransfer: transfer,
        ),
      ),
    );

    final dropped = await completer.future.timeout(const Duration(seconds: 5));
    expect(dropped, hasLength(1));
    expect(dropped.single.name, 'documento.txt');
    expect(dropped.single.mimeType, 'text/plain');
    final bytesRead = await tester.runAsync(() => dropped.single.readAsBytes());
    expect(bytesRead, bytes);

    await tester.pump();
  });

  testWidgets('accepts several dropped files at once and highlights the drop', (
    tester,
  ) async {
    final completer = Completer<List<XFile>>();
    await tester.pumpWidget(
      MaterialApp(
        home: FileDropRegion(
          enabled: true,
          onFilesDropped: (files) async => completer.complete(files),
          child: const SizedBox(width: 400, height: 400),
        ),
      ),
    );
    await tester.pump();

    final first = web.File(
      <JSAny>[
        Uint8List.fromList([1, 2]).toJS,
      ].toJS,
      'um.txt',
      web.FilePropertyBag(type: 'text/plain'),
    );
    final second = web.File(
      <JSAny>[
        Uint8List.fromList([3, 4, 5]).toJS,
      ].toJS,
      'dois.pdf',
      web.FilePropertyBag(type: 'application/pdf'),
    );
    final transfer = web.DataTransfer();
    transfer.items.add(first);
    transfer.items.add(second);

    web.document.dispatchEvent(
      web.DragEvent(
        'dragenter',
        web.DragEventInit(
          bubbles: true,
          cancelable: true,
          dataTransfer: transfer,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Drop files to attach to the note'), findsOneWidget);

    web.document.dispatchEvent(
      web.DragEvent(
        'drop',
        web.DragEventInit(
          bubbles: true,
          cancelable: true,
          dataTransfer: transfer,
        ),
      ),
    );
    final dropped = await completer.future.timeout(const Duration(seconds: 5));
    expect(dropped.map((file) => file.name), ['um.txt', 'dois.pdf']);
    expect(dropped.last.mimeType, 'application/pdf');
    await tester.pump();
    expect(find.text('Drop files to attach to the note'), findsNothing);
  });

  testWidgets('clears the drop highlight when dragging leaves the window', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FileDropRegion(
          enabled: true,
          onFilesDropped: (files) async {},
          child: const SizedBox(width: 300, height: 300),
        ),
      ),
    );
    await tester.pump();

    final file = web.File(
      <JSAny>[
        Uint8List.fromList([1]).toJS,
      ].toJS,
      'saiu.txt',
      web.FilePropertyBag(type: 'text/plain'),
    );
    final transfer = web.DataTransfer();
    transfer.items.add(file);
    web.document.dispatchEvent(
      web.DragEvent(
        'dragenter',
        web.DragEventInit(
          bubbles: true,
          cancelable: true,
          dataTransfer: transfer,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Drop files to attach to the note'), findsOneWidget);

    web.document.dispatchEvent(web.DragEvent('dragleave'));
    await tester.pump();
    expect(find.text('Drop files to attach to the note'), findsNothing);
  });

  testWidgets('ignores drops while disabled', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: FileDropRegion(
          enabled: false,
          onFilesDropped: (files) async => calls++,
          child: const SizedBox(width: 200, height: 200),
        ),
      ),
    );
    await tester.pump();

    final file = web.File(
      <JSAny>[
        Uint8List.fromList([1]).toJS,
      ].toJS,
      'ignorado.txt',
      web.FilePropertyBag(type: 'text/plain'),
    );
    final transfer = web.DataTransfer();
    transfer.items.add(file);
    web.document.dispatchEvent(
      web.DragEvent('drop', web.DragEventInit(dataTransfer: transfer)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(calls, 0);
  });
}
