import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/core/note_table.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/editor_toolbar.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/features/shell/sidebar.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  Future<int> pumpEditor(
    WidgetTester tester, {
    required AppDatabase database,
    double keyboardHeight = 0,
    String? content,
    int attachments = 0,
  }) async {
    final noteId = await tester.runAsync(() async {
      final id = await database.createNote(
        title: 'Novembro/Dezembro - 26',
        content:
            content ??
            jsonEncode([
              {'insert': 'Conteúdo da nota\n'},
            ]),
      );
      for (var index = 0; index < attachments; index++) {
        await database.insertAttachment(
          AttachmentsCompanion.insert(
            id: 'att-$index',
            noteId: id,
            name: 'Screenshot_20261219_10320$index.jpg',
            mimeType: 'image/jpeg',
            size: 279 * 1024 + index,
            sha256: 'hash-$index',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
          touchNote: false,
        );
      }
      return id;
    });
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboardHeight);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          home: NoteEditorPage(noteId: noteId!),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return noteId;
  }

  testWidgets('compact phone header stays in a single compact row', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await pumpEditor(tester, database: database);

    final header = find.byKey(const ValueKey('note-editor-header'));
    expect(header, findsOneWidget);
    expect(tester.getSize(header).height, lessThanOrEqualTo(48));
    // Compact header controls still offer 44px touch targets.
    expect(
      tester.getSize(find.byKey(const ValueKey('note-sync-button'))).width,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byTooltip('Mais ações')).height,
      greaterThanOrEqualTo(44),
    );

    final title = find.byKey(const Key('note-title-field'));
    final toolbar = find.byType(EditorToolbar);
    final editor = find.byType(QuillEditor);
    expect(title, findsOneWidget);
    expect(toolbar, findsOneWidget);
    expect(editor, findsOneWidget);

    final topUsed = tester.getRect(toolbar).bottom - tester.getRect(header).top;
    expect(topUsed, lessThanOrEqualTo(150));
    expect(tester.getSize(editor).height, greaterThan(450));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('keyboard open collapses the top area to prioritize the note', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await pumpEditor(tester, database: database, keyboardHeight: 300);

    expect(find.byKey(const ValueKey('note-editor-header')), findsNothing);
    final titleFinder = find.byKey(const Key('note-title-field'));
    expect(titleFinder, findsOneWidget);
    expect(tester.getSize(titleFinder).height, lessThanOrEqualTo(36));
    expect(tester.widget<TextField>(titleFinder).style?.fontSize, 19);

    final toolbar = find.byType(EditorToolbar);
    expect(toolbar, findsOneWidget);
    expect(tester.getSize(toolbar).height, lessThanOrEqualTo(44));

    final editorHeight = tester.getSize(find.byType(QuillEditor)).height;
    expect(editorHeight, greaterThan(350));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('attachments stay in a single compact scrollable row', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    await pumpEditor(tester, database: database, attachments: 3);

    final bar = find.byKey(const ValueKey('note-attachments-bar'));
    expect(bar, findsOneWidget);
    expect(tester.getSize(bar).height, lessThanOrEqualTo(64));

    final scroll = tester.widget<SingleChildScrollView>(
      find.byKey(const ValueKey('note-attachments-scroll')),
    );
    expect(scroll.scrollDirection, Axis.horizontal);

    final chips = [
      for (var index = 0; index < 3; index++)
        find.byKey(ValueKey('attachment-chip-att-$index')),
    ];
    for (final chip in chips) {
      expect(chip, findsOneWidget);
    }
    final top = tester.getRect(chips.first).top;
    for (final chip in chips) {
      expect(tester.getRect(chip).top, top);
    }
    final chipMenu = find.descendant(
      of: chips.first,
      matching: find.byType(PopupMenuButton<String>),
    );
    expect(
      tester.getSize(chipMenu).width,
      greaterThanOrEqualTo(44),
      reason: 'attachment actions keep a 44px touch target',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('backspace in a table cell does not clear a checklist line', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final table = NoteTable.empty(
      rows: 2,
      columns: 2,
    ).withCell(0, 0, 'A').withCell(1, 0, 'B');
    final content = jsonEncode([
      {'insert': 'Item'},
      {
        'insert': '\n',
        'attributes': {'list': 'unchecked'},
      },
      {
        'insert': {tableEmbedType: table.encode()},
      },
      {'insert': '\n'},
    ]);

    await pumpEditor(tester, database: database, content: content);
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    final controller = editor.controller;
    controller.updateSelection(
      const TextSelection.collapsed(offset: 0),
      ChangeSource.local,
    );
    final cell = tester.widget<TextField>(
      find.byKey(const ValueKey('table-cell-1-0')),
    );
    cell.focusNode!.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();

    final line = controller.document.queryChild(0).node as Line;
    expect(
      line.style.attributes[Attribute.list.key]?.value,
      Attribute.unchecked.value,
    );
    expect(controller.document.toPlainText().startsWith('Item\n'), isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('tag chips in editor header and sidebar stay compact', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);

    final tag = await tester.runAsync(() => database.ensureTag('trabalho'));
    final noteId = await pumpEditor(tester, database: database);
    await tester.runAsync(() => database.setNoteTags(noteId, [tag!.id]));
    await tester.pumpAndSettle();

    final editorChip = find.byKey(ValueKey('editor-tag-chip-${tag!.id}'));
    final addTagButton = find.byKey(const ValueKey('editor-add-tag-button'));
    final header = find.byKey(const ValueKey('note-editor-header'));
    expect(editorChip, findsOneWidget);
    expect(addTagButton, findsOneWidget);
    expect(tester.getSize(editorChip).height, lessThanOrEqualTo(32));
    expect(tester.getSize(addTagButton).height, lessThanOrEqualTo(32));
    expect(tester.getSize(header).height, lessThanOrEqualTo(48));

    tester.view.physicalSize = const Size(420, 1200);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: const Scaffold(body: SizedBox(width: 400, child: Sidebar())),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sidebarChip = find.byKey(ValueKey('sidebar-tag-chip-${tag.id}'));
    expect(sidebarChip, findsOneWidget);
    expect(tester.getSize(sidebarChip).height, lessThanOrEqualTo(32));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
