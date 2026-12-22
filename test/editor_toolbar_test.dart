import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/features/notes/editor_toolbar.dart';

Future<void> _pumpToolbar(
  WidgetTester tester, {
  required QuillController controller,
  double width = 360,
  VoidCallback? onInsertImage,
  VoidCallback? onAttach,
  VoidCallback? onEncryptSelection,
  VoidCallback? onInsertYoutube,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [Locale('pt', 'BR')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        FlutterQuillLocalizations.delegate,
      ],
      home: Scaffold(
        body: Column(
          children: [
            SizedBox(
              width: width,
              child: EditorToolbar(
                controller: controller,
                onInsertImage: onInsertImage ?? () {},
                onAttach: onAttach ?? () {},
                onEncryptSelection: onEncryptSelection ?? () {},
                onInsertYoutube: onInsertYoutube ?? () {},
              ),
            ),
          ],
        ),
      ),
    ),
  );
  await tester.pump();
}

QuillController _controllerWithSelection(String text) {
  final document = Document()..insert(0, text);
  return QuillController(
    document: document,
    selection: TextSelection(baseOffset: 0, extentOffset: text.length),
  );
}

InkWell _buttonInkWell(WidgetTester tester, String key) {
  return tester.widget<InkWell>(
    find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(InkWell),
    ),
  );
}

void main() {
  testWidgets('uses a compact scrollable row on narrow screens', (
    tester,
  ) async {
    final controller = _controllerWithSelection('texto');

    await _pumpToolbar(tester, controller: controller, width: 360);

    final toolbar = find.byType(EditorToolbar);
    expect(
      find.descendant(
        of: toolbar,
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: toolbar, matching: find.byType(Wrap)),
      findsNothing,
    );
    expect(tester.getSize(toolbar).height, lessThanOrEqualTo(70));
  });

  testWidgets('keeps primary actions visible on narrow screens', (
    tester,
  ) async {
    final controller = _controllerWithSelection('texto');
    await _pumpToolbar(tester, controller: controller, width: 360);

    final toolbarRect = tester.getRect(find.byType(EditorToolbar));
    for (final key in const [
      'editor-toolbar-undo',
      'editor-toolbar-style',
      'editor-toolbar-bold',
      'editor-toolbar-attach',
      'editor-toolbar-checklist',
    ]) {
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(rect.left, greaterThanOrEqualTo(toolbarRect.left));
      expect(rect.right, lessThanOrEqualTo(toolbarRect.right));
    }
  });

  testWidgets('uses grouped wrapping on wide screens', (tester) async {
    final controller = _controllerWithSelection('texto');

    await _pumpToolbar(tester, controller: controller, width: 820);

    final toolbar = find.byType(EditorToolbar);
    expect(
      find.descendant(of: toolbar, matching: find.byType(Wrap)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: toolbar,
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
  });

  testWidgets('toggles inline formatting and list styles', (tester) async {
    final controller = _controllerWithSelection('texto');
    await _pumpToolbar(tester, controller: controller, width: 820);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-bold')));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes.containsKey('bold'),
      isTrue,
    );

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-bold')));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes.containsKey('bold'),
      isFalse,
    );

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-italic')));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes.containsKey('italic'),
      isTrue,
    );

    await tester.tap(
      find.byKey(const ValueKey('editor-toolbar-numbered-list')),
    );
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes['list']?.value,
      Attribute.ol.value,
    );

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-checklist')));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes['list']?.value,
      Attribute.unchecked.value,
    );

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-checklist')));
    await tester.pump();
    expect(
      controller.getSelectionStyle().attributes.containsKey('list'),
      isFalse,
    );
  });

  testWidgets('removes checklist formatting with a collapsed selection', (
    tester,
  ) async {
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'Item'},
        {
          'insert': '\n',
          'attributes': {'list': 'unchecked'},
        },
      ]),
      selection: const TextSelection.collapsed(offset: 4),
    );
    await _pumpToolbar(tester, controller: controller, width: 820);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-checklist')));
    await tester.pump();

    expect(
      controller.getSelectionStyle().attributes.containsKey('list'),
      isFalse,
    );
    expect(controller.document.toPlainText(), 'Item\n');
  });

  testWidgets('inserts a table through the toolbar dialog', (tester) async {
    final controller = _controllerWithSelection('texto');
    await _pumpToolbar(tester, controller: controller, width: 820);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-table')));
    await tester.pumpAndSettle();
    expect(find.text('Inserir tabela'), findsOneWidget);
    expect(find.text('Linhas'), findsOneWidget);
    expect(find.text('Colunas'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('table-rows-plus')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('table-dialog-confirm')));
    await tester.pumpAndSettle();

    final ops = controller.document.toDelta().toJson();
    final embedOp = ops.cast<Map>().firstWhere(
      (op) =>
          op['insert'] is Map &&
          (op['insert'] as Map).containsKey(tableEmbedType),
    );
    final table = NoteTable.tryDecode(
      (embedOp['insert'] as Map)[tableEmbedType],
    );
    expect(table, isNotNull);
    expect(table!.rowCount, 4);
    expect(table.columnCount, 3);
    expect(table.headerRow, isTrue);
    final plain = controller.document.toPlainText();
    final embedOffset = plain.indexOf('\uFFFC');
    final line = controller.document.queryChild(embedOffset).node as Line;
    expect(line.children.length, 1);
  });

  testWidgets('inserts a table without a header row when disabled', (
    tester,
  ) async {
    final controller = _controllerWithSelection('texto');
    await _pumpToolbar(tester, controller: controller, width: 820);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-table')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('table-header-switch')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('table-dialog-confirm')));
    await tester.pumpAndSettle();

    final ops = controller.document.toDelta().toJson();
    final embedOp = ops.cast<Map>().firstWhere(
      (op) =>
          op['insert'] is Map &&
          (op['insert'] as Map).containsKey(tableEmbedType),
    );
    final table = NoteTable.tryDecode(
      (embedOp['insert'] as Map)[tableEmbedType],
    );
    expect(table, isNotNull);
    expect(table!.headerRow, isFalse);
    expect(table.rowCount, 3);
    expect(table.columnCount, 3);
  });

  testWidgets('selects heading styles and resets to normal', (tester) async {
    final controller = _controllerWithSelection('texto');
    await _pumpToolbar(tester, controller: controller, width: 820);

    expect(find.text('Normal'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-style')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Título 1').last);
    await tester.pumpAndSettle();

    expect(controller.getSelectionStyle().attributes['header']?.value, 1);
    expect(find.text('Título 1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-style')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Normal').last);
    await tester.pumpAndSettle();

    expect(controller.getSelectionStyle().attributes['header']?.value, isNull);
    expect(find.text('Normal'), findsOneWidget);
  });

  testWidgets('enables undo and redo only when history is available', (
    tester,
  ) async {
    final controller = QuillController(
      document: Document(),
      selection: const TextSelection.collapsed(offset: 0),
    );
    await _pumpToolbar(tester, controller: controller, width: 820);

    expect(_buttonInkWell(tester, 'editor-toolbar-undo').onTap, isNull);
    expect(_buttonInkWell(tester, 'editor-toolbar-redo').onTap, isNull);

    controller.replaceText(
      0,
      0,
      'abc',
      const TextSelection.collapsed(offset: 3),
    );
    await tester.pump();

    expect(_buttonInkWell(tester, 'editor-toolbar-undo').onTap, isNotNull);
    await tester.tap(find.byKey(const ValueKey('editor-toolbar-undo')));
    await tester.pump();
    expect(controller.document.toPlainText(), '\n');
    expect(_buttonInkWell(tester, 'editor-toolbar-redo').onTap, isNotNull);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-redo')));
    await tester.pump();
    expect(controller.document.toPlainText(), 'abc\n');
  });

  testWidgets('inserts a link and validates the URL', (tester) async {
    final controller = _controllerWithSelection('texto');
    await _pumpToolbar(tester, controller: controller, width: 820);

    await tester.tap(find.byKey(const ValueKey('editor-toolbar-link')));
    await tester.pumpAndSettle();
    expect(find.text('Inserir URL'), findsOneWidget);
    expect(find.text('texto'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(1), 'exemplo');
    await tester.pump();
    expect(
      find.text('Informe um link válido (ex.: https://...).'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Inserir'))
          .onPressed,
      isNull,
    );

    await tester.enterText(find.byType(TextField).at(1), 'tel:+5511999999999');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Inserir'))
          .onPressed,
      isNull,
      reason: 'schemes blocked by the shared URL policy must not be inserted',
    );

    await tester.enterText(find.byType(TextField).at(1), 'https://exemplo.com');
    await tester.pump();
    expect(
      find.text('Informe um link válido (ex.: https://...).'),
      findsNothing,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Inserir'));
    await tester.pumpAndSettle();

    expect(
      controller.getSelectionStyle().attributes['link']?.value,
      'https://exemplo.com',
    );
  });

  testWidgets('lays out without overflow across screen widths', (tester) async {
    for (final width in [320.0, 360.0, 600.0, 760.0, 820.0]) {
      final controller = _controllerWithSelection('texto');
      await _pumpToolbar(tester, controller: controller, width: width);
      expect(tester.takeException(), isNull, reason: 'width=$width');
      controller.dispose();
    }
  });

  testWidgets('invokes media and encryption actions on compact screens', (
    tester,
  ) async {
    final controller = _controllerWithSelection('texto');
    var images = 0;
    var attachments = 0;
    var youtube = 0;
    var encrypted = 0;

    await _pumpToolbar(
      tester,
      controller: controller,
      width: 360,
      onInsertImage: () => images++,
      onAttach: () => attachments++,
      onInsertYoutube: () => youtube++,
      onEncryptSelection: () => encrypted++,
    );

    for (final entry in {
      'editor-toolbar-image': () => expect(images, 1),
      'editor-toolbar-attach': () => expect(attachments, 1),
      'editor-toolbar-youtube': () => expect(youtube, 1),
      'editor-toolbar-encrypt': () => expect(encrypted, 1),
    }.entries) {
      final finder = find.byKey(ValueKey(entry.key));
      await tester.ensureVisible(finder);
      await tester.pump();
      await tester.tap(finder);
      await tester.pump();
      entry.value();
    }
  });
}
