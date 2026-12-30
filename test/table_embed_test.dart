import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/delta_utils.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/features/notes/table_embed.dart';

NoteTable _sampleTable() {
  return NoteTable.empty(rows: 2, columns: 2)
      .withCell(0, 0, 'Nome')
      .withCell(0, 1, 'Valor')
      .withCell(1, 0, 'A')
      .withCell(1, 1, 'B');
}

String? _tableEmbedData(QuillController controller) {
  for (final raw in controller.document.toDelta().toJson()) {
    final insert = raw['insert'];
    if (insert is Map && insert[tableEmbedType] is String) {
      return insert[tableEmbedType] as String;
    }
  }
  return null;
}

List<NoteTable> _tablesIn(QuillController controller) {
  final tables = <NoteTable>[];
  for (final raw in controller.document.toDelta().toJson()) {
    final insert = raw['insert'];
    if (insert is Map && insert[tableEmbedType] is String) {
      final table = NoteTable.tryDecode(insert[tableEmbedType]);
      if (table != null) {
        tables.add(table);
      }
    }
  }
  return tables;
}

QuillController _noteAroundTable(NoteTable table) {
  return QuillController(
    document: Document.fromJson([
      {'insert': 'Antes da tabela\n'},
      {
        'insert': {tableEmbedType: table.encode()},
      },
      {'insert': '\n'},
      {'insert': 'Depois da tabela\n'},
    ]),
    selection: const TextSelection.collapsed(offset: 0),
  );
}

LogicalKeyboardKey _primaryModifier() {
  return defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.iOS
      ? LogicalKeyboardKey.metaLeft
      : LogicalKeyboardKey.controlLeft;
}

EditableText _cellEditable(WidgetTester tester, int row, int column) {
  return tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(ValueKey('table-cell-$row-$column')),
      matching: find.byType(EditableText),
    ),
  );
}

Future<void> _pumpTableEditor(
  WidgetTester tester,
  QuillController controller,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        FlutterQuillLocalizations.delegate,
      ],
      home: Scaffold(
        body: QuillEditor.basic(
          controller: controller,
          focusNode: FocusNode(),
          config: const QuillEditorConfig(embedBuilders: [TableEmbedBuilder()]),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  test('encodes, decodes, and normalizes table data', () {
    final table = NoteTable.empty(
      rows: 2,
      columns: 3,
      headerRow: true,
    ).withCell(0, 0, 'A').withCell(1, 2, 'B');
    final decoded = NoteTable.tryDecode(table.encode());
    expect(decoded, isNotNull);
    expect(decoded!.rowCount, 2);
    expect(decoded.columnCount, 3);
    expect(decoded.headerRow, isTrue);
    expect(decoded.rows[0][0], 'A');
    expect(decoded.rows[1][2], 'B');

    final normalized = NoteTable.tryDecode(
      jsonEncode({
        'headerRow': false,
        'rows': [
          [1, 2],
          ['x'],
        ],
      }),
    );
    expect(normalized, isNotNull);
    expect(normalized!.headerRow, isFalse);
    expect(normalized.rows, [
      ['1', '2'],
      ['x', ''],
    ]);

    expect(NoteTable.tryDecode('not json'), isNull);
    expect(NoteTable.tryDecode('{"rows":[]}'), isNull);
    expect(NoteTable.tryDecode('{"rows":"x"}'), isNull);
    expect(NoteTable.tryDecode('{"rows":[[]]}'), isNull);
    final malformedMeta = NoteTable.tryDecode(
      '{"rows":[["a"]],"truncated":true,"originalRowCount":"x",'
      '"originalColumnCount":null}',
    );
    expect(malformedMeta, isNotNull);
    expect(malformedMeta!.rows.single.single, 'a');
    expect(malformedMeta.truncated, isTrue);
    expect(malformedMeta.originalRowCount, 1);
    expect(malformedMeta.originalColumnCount, 1);
  });

  test('adds and removes rows and columns keeping at least one of each', () {
    final table = NoteTable.empty(rows: 1, columns: 1).withCell(0, 0, 'x');

    expect(table.removeRow(0).rowCount, 1);
    expect(table.removeColumn(0).columnCount, 1);

    final expanded = table.addRow().addColumn();
    expect(expanded.rowCount, 2);
    expect(expanded.columnCount, 2);
    expect(expanded.rows[0][0], 'x');
    expect(expanded.withHeaderRow(false).headerRow, isFalse);
    expect(expanded.withHeaderRow(false).rows, expanded.rows);

    final shrunk = expanded.removeRow(0).removeColumn(0);
    expect(shrunk.rowCount, 1);
    expect(shrunk.columnCount, 1);
    expect(shrunk.rows[0][0], '');
  });

  test('formats table as plain text, Markdown, and HTML', () {
    final table = _sampleTable();
    expect(table.toPlainText(), contains('Nome'));
    expect(table.toPlainText(), contains('B'));

    final markdown = table.toMarkdown();
    expect(markdown, contains('| Nome | Valor |'));
    expect(markdown, contains('| --- | --- |'));
    final escaped = NoteTable(
      rows: [
        ['a|b', 'c\nd'],
      ],
    ).toMarkdown();
    expect(escaped, contains(r'a\|b'));
    expect(escaped, contains('c<br>d'));

    final html = table.toHtml();
    expect(html, contains('<table'));
    expect(html, contains('<th>Nome</th>'));
    expect(html, contains('<td>A</td>'));
    expect(
      NoteTable(
        rows: [
          ['<script>'],
        ],
      ).toHtml(),
      isNot(contains('<script>')),
    );
  });

  test('replaces table placeholders in Delta ops', () {
    final table = _sampleTable();
    final token = tableToken(0);
    final ops = replaceTablePlaceholdersInDelta(
      [
        {'insert': 'antes '},
        {'insert': '$token\n'},
      ],
      {token: table},
    );
    expect(ops, hasLength(3));
    expect(ops[0]['insert'], 'antes \n');
    expect(ops[1]['insert'], contains(tableEmbedType));
    expect(ops[2]['insert'], '\n');

    final inline = replaceTablePlaceholdersInDelta(
      [
        {'insert': 'antes $token depois\n'},
      ],
      {token: table},
    );
    expect(inline, hasLength(4));
    expect(inline[0]['insert'], 'antes \n');
    expect(inline[1]['insert'], contains(tableEmbedType));
    expect(inline[2]['insert'], '\n');
    expect(inline[3]['insert'], ' depois\n');

    final tableOnly = replaceTablePlaceholdersInDelta(
      [
        {'insert': token},
      ],
      {token: table},
    );
    expect(tableOnly, hasLength(2));
    expect(tableOnly[0]['insert'], contains(tableEmbedType));
    expect(tableOnly[1]['insert'], '\n');
  });

  test('persists table truncation metadata across encode/decode', () {
    final truncated = NoteTable(
      rows: List.generate(
        250,
        (row) => List.generate(25, (col) => '$row-$col'),
      ),
    );
    final decoded = NoteTable.tryDecode(truncated.encode());
    expect(decoded, isNotNull);
    expect(decoded!.truncated, isTrue);
    expect(decoded.originalRowCount, 250);
    expect(decoded.originalColumnCount, 25);
    final edited = decoded.withCell(0, 0, 'editado');
    expect(edited.truncated, isTrue);
    final redecoded = NoteTable.tryDecode(edited.encode());
    expect(redecoded!.truncated, isTrue);
  });

  test('old placeholder text is not treated as a table token', () {
    final table = _sampleTable();
    final ops = replaceTablePlaceholdersInDelta(
      [
        {'insert': 'texto FNTABLEPLACEHOLDER0Z fim\n'},
      ],
      {tableToken(0): table},
    );
    expect(ops, hasLength(1));
    expect(ops.single['insert'], 'texto FNTABLEPLACEHOLDER0Z fim\n');
  });

  test('plain text extraction includes table cells', () {
    final table = _sampleTable();
    final delta = jsonEncode([
      {
        'insert': {tableEmbedType: table.encode()},
      },
      {'insert': '\n'},
    ]);
    final text = plainTextFromDeltaJson(delta);
    expect(text, contains('Nome'));
    expect(text, contains('Valor'));
    expect(text, contains('B'));
  });

  test('inserts a table on its own line at the cursor', () {
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'antes\ndepois\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 2),
    );

    insertTableIntoController(controller, _sampleTable());

    final plain = controller.document.toPlainText();
    final embedOffset = plain.indexOf('\uFFFC');
    expect(embedOffset, 3);
    final embedLine = controller.document.queryChild(embedOffset).node as Line;
    expect(embedLine.children.length, 1);
    expect(_tableEmbedData(controller), isNotNull);
    expect(NoteTable.tryDecode(_tableEmbedData(controller))!.rows[1][1], 'B');
  });

  testWidgets('renders an editable table and updates the document', (
    tester,
  ) async {
    final controller = QuillController(
      document: Document.fromJson([
        {
          'insert': {tableEmbedType: _sampleTable().encode()},
        },
        {'insert': '\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 0),
    );

    await _pumpTableEditor(tester, controller);

    expect(find.byType(TableEmbedWidget), findsOneWidget);
    expect(find.byKey(const ValueKey('table-cell-0-0')), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(4));

    await tester.tap(find.byKey(const ValueKey('table-cell-0-0')));
    await tester.pumpAndSettle();
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('table-cell-0-0')),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.focusNode.hasFocus, isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('table-cell-0-0')),
      'Novo',
    );
    await tester.pump();

    expect(
      NoteTable.tryDecode(_tableEmbedData(controller))!.rows[0][0],
      'Novo',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final nextEditable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('table-cell-0-1')),
        matching: find.byType(EditableText),
      ),
    );
    expect(nextEditable.focusNode.hasFocus, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    final previousEditable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('table-cell-0-0')),
        matching: find.byType(EditableText),
      ),
    );
    expect(previousEditable.focusNode.hasFocus, isTrue);

    await tester.tap(find.byKey(const ValueKey('table-add-row')));
    await tester.pump();
    expect(find.byType(TextField), findsNWidgets(6));
    expect(NoteTable.tryDecode(_tableEmbedData(controller))!.rowCount, 3);

    await tester.tap(find.byKey(const ValueKey('table-remove-column-1')));
    await tester.pump();
    expect(find.byType(TextField), findsNWidgets(3));
    expect(NoteTable.tryDecode(_tableEmbedData(controller))!.columnCount, 1);

    await tester.tap(find.byKey(const ValueKey('table-delete')));
    await tester.pump();
    expect(find.byType(TableEmbedWidget), findsNothing);
    expect(_tableEmbedData(controller), isNull);
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets(
    'typing several characters stays in the focused cell and tables fill width',
    (tester) async {
      final controller = _noteAroundTable(_sampleTable());
      await _pumpTableEditor(tester, controller);

      final cell = find.byKey(const ValueKey('table-cell-1-0'));
      final cellWidth = tester.getSize(cell).width;
      // Two columns should use the full editor width instead of leaving a
      // blank strip inside the card (the old 260px cap).
      expect(cellWidth, greaterThan(260));

      await tester.tap(cell);
      await tester.pumpAndSettle();
      for (final text in ['x', 'xy', 'xyz']) {
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          ),
        );
        await tester.pump();
        expect(_cellEditable(tester, 1, 0).focusNode.hasFocus, isTrue);
      }
      expect(_tablesIn(controller).single.rows[1][0], 'xyz');
      expect(
        controller.document.toPlainText(),
        'Antes da tabela\n\uFFFC\nDepois da tabela\n',
      );
    },
  );

  testWidgets('Enter/next advances down and stays inside the table', (
    tester,
  ) async {
    final controller = _noteAroundTable(_sampleTable());
    await _pumpTableEditor(tester, controller);

    await tester.tap(find.byKey(const ValueKey('table-cell-1-0')));
    await tester.pumpAndSettle();
    // Bottom row wraps to the top row in the same column.
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(_cellEditable(tester, 0, 0).focusNode.hasFocus, isTrue);
    expect(
      _cellEditable(tester, 0, 0).controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 4),
    );

    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(_cellEditable(tester, 1, 0).focusNode.hasFocus, isTrue);
    expect(
      controller.document.toPlainText(),
      'Antes da tabela\n\uFFFC\nDepois da tabela\n',
    );
  });

  testWidgets('deleting text in a cell stays inside the cell', (tester) async {
    final controller = _noteAroundTable(_sampleTable());
    await _pumpTableEditor(tester, controller);

    final cell = find.byKey(const ValueKey('table-cell-1-0'));
    await tester.tap(cell);
    await tester.pumpAndSettle();
    await tester.enterText(cell, 'abc');
    await tester.pump();
    expect(_tablesIn(controller).single.rows[1][0], 'abc');

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(_tablesIn(controller).single.rows[1][0], 'ab');
    expect(_cellEditable(tester, 1, 0).controller.text, 'ab');
    expect(
      controller.document.toPlainText(),
      'Antes da tabela\n\uFFFC\nDepois da tabela\n',
    );

    final modifier = _primaryModifier();
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(modifier);
    await tester.pump();
    expect(
      _cellEditable(tester, 1, 0).controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 2),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(_tablesIn(controller).single.rows[1][0], '');
    expect(
      controller.document.toPlainText(),
      'Antes da tabela\n\uFFFC\nDepois da tabela\n',
    );

    // Backspace in an already empty cell must not delete the table or note text.
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(_tablesIn(controller), hasLength(1));
    expect(
      controller.document.toPlainText(),
      'Antes da tabela\n\uFFFC\nDepois da tabela\n',
    );
  });

  testWidgets('editing header cells does not leak note text into the table', (
    tester,
  ) async {
    final controller = _noteAroundTable(_sampleTable());
    await _pumpTableEditor(tester, controller);

    final headerCell = find.byKey(const ValueKey('table-cell-0-0'));
    await tester.tap(headerCell);
    await tester.pumpAndSettle();
    await tester.enterText(headerCell, 'Título');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();

    final table = _tablesIn(controller).single;
    expect(table.headerRow, isTrue);
    expect(table.rows[0][0], 'Títul');
    expect(table.rows[1][0], 'A');
    expect(_cellEditable(tester, 0, 0).controller.text, 'Títul');
    expect(
      controller.document.toPlainText(),
      'Antes da tabela\n\uFFFC\nDepois da tabela\n',
    );
  });

  testWidgets('toggles the header row and updates its styling', (tester) async {
    final controller = _noteAroundTable(_sampleTable());
    await _pumpTableEditor(tester, controller);

    FontWeight? weightAt(int row, int column) {
      return tester
          .widget<TextField>(find.byKey(ValueKey('table-cell-$row-$column')))
          .style
          ?.fontWeight;
    }

    expect(weightAt(0, 0), FontWeight.w600);
    expect(weightAt(1, 0), FontWeight.w400);
    expect(find.byTooltip('Desativar linha de cabeçalho'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('table-toggle-header')));
    await tester.pump();
    expect(_tablesIn(controller).single.headerRow, isFalse);
    expect(weightAt(0, 0), FontWeight.w400);
    expect(weightAt(1, 0), FontWeight.w400);
    expect(find.byTooltip('Ativar linha de cabeçalho'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('table-toggle-header')));
    await tester.pump();
    final table = _tablesIn(controller).single;
    expect(table.headerRow, isTrue);
    expect(weightAt(0, 0), FontWeight.w600);
    expect(table.rows[0][0], 'Nome');
    expect(
      controller.document.toPlainText(),
      'Antes da tabela\n\uFFFC\nDepois da tabela\n',
    );
  });

  testWidgets('cell keyboard shortcuts do not act on the note behind it', (
    tester,
  ) async {
    final controller = _noteAroundTable(_sampleTable());
    await _pumpTableEditor(tester, controller);

    final cell = find.byKey(const ValueKey('table-cell-1-0'));
    await tester.tap(cell);
    await tester.pumpAndSettle();
    await tester.enterText(cell, 'abc');
    await tester.pump();
    final quillSelection = controller.selection;
    final before = jsonEncode(controller.document.toDelta().toJson());

    final modifier = _primaryModifier();
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(modifier);
    await tester.pump();
    expect(jsonEncode(controller.document.toDelta().toJson()), before);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(_cellEditable(tester, 1, 0).controller.selection.baseOffset, 2);
    expect(controller.selection, quillSelection);
  });

  testWidgets('edits the intended table when a note has multiple tables', (
    tester,
  ) async {
    final first = _sampleTable();
    final second = NoteTable.empty(rows: 2, columns: 2)
        .withCell(0, 0, 'C1')
        .withCell(0, 1, 'C2')
        .withCell(1, 0, 'X')
        .withCell(1, 1, 'Y');
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'Início\n'},
        {
          'insert': {tableEmbedType: first.encode()},
        },
        {'insert': '\nMeio\n'},
        {
          'insert': {tableEmbedType: second.encode()},
        },
        {'insert': '\nFim\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 0),
    );
    await _pumpTableEditor(tester, controller);

    final firstCell = find.byKey(const ValueKey('table-cell-1-0')).first;
    await tester.tap(firstCell);
    await tester.pumpAndSettle();
    await tester.enterText(firstCell, 'Novo');
    await tester.pump();

    final secondCell = find.byKey(const ValueKey('table-cell-1-1')).last;
    await tester.tap(secondCell);
    await tester.pumpAndSettle();
    await tester.enterText(secondCell, 'Outro');
    await tester.pump();

    final tables = _tablesIn(controller);
    expect(tables, hasLength(2));
    expect(tables[0].rows[1][0], 'Novo');
    expect(tables[0].rows[1][1], 'B');
    expect(tables[1].rows[1][0], 'X');
    expect(tables[1].rows[1][1], 'Outro');
    expect(
      controller.document.toPlainText(),
      'Início\n\uFFFC\nMeio\n\uFFFC\nFim\n',
    );
  });

  test('marks and surfaces tables truncated to the limits', () {
    final rows = List.generate(205, (row) => List.generate(25, (col) => ''));
    rows[0][0] = 'Mantido';
    final table = NoteTable(rows: rows);
    expect(table.rowCount, maxTableRows);
    expect(table.columnCount, maxTableColumns);
    expect(table.truncated, isTrue);
    expect(table.originalRowCount, 205);
    expect(table.originalColumnCount, 25);
    expect(table.rows.first.first, 'Mantido');

    final within = NoteTable(
      rows: const [
        ['a'],
      ],
    );
    expect(within.truncated, isFalse);
    expect(
      NoteTable.empty(rows: maxTableRows, columns: maxTableColumns).addRow(),
      isNot(same(within)),
    );
    final maxed = NoteTable.empty(rows: maxTableRows, columns: maxTableColumns);
    expect(maxed.addRow().rowCount, maxTableRows);
    expect(maxed.addColumn().columnCount, maxTableColumns);
  });

  testWidgets('renders a table read-only without editable cells', (
    tester,
  ) async {
    final table = _sampleTable();
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'Antes\n'},
        {
          'insert': {tableEmbedType: table.encode()},
        },
        {'insert': '\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 0),
      readOnly: true,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          FlutterQuillLocalizations.delegate,
        ],
        home: Scaffold(
          body: QuillEditor.basic(
            controller: controller,
            focusNode: FocusNode(),
            config: const QuillEditorConfig(
              embedBuilders: [ReadOnlyTableEmbedBuilder()],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ReadOnlyTableView), findsOneWidget);
    expect(find.text('Nome'), findsOneWidget);
    expect(find.text('Valor'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
  });

  testWidgets('shows a warning when a table was truncated at insertion', (
    tester,
  ) async {
    final encoded = jsonEncode({
      'headerRow': true,
      'rows': [List.generate(25, (column) => 'C$column')],
    });
    final controller = QuillController(
      document: Document.fromJson([
        {'insert': 'Antes da tabela\n'},
        {
          'insert': {tableEmbedType: encoded},
        },
        {'insert': '\n'},
        {'insert': 'Depois da tabela\n'},
      ]),
      selection: const TextSelection.collapsed(offset: 0),
    );
    addTearDown(controller.dispose);
    await _pumpTableEditor(tester, controller);

    expect(
      find.byKey(const ValueKey('table-truncated-warning')),
      findsOneWidget,
    );
    expect(find.textContaining('Tabela reduzida'), findsOneWidget);
    final addColumn = tester.widget<TextButton>(
      find.byKey(const ValueKey('table-add-column')),
    );
    expect(addColumn.onPressed, isNull);
  });
}
