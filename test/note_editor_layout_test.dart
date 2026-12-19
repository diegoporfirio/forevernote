import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/editor_toolbar.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  Future<int> pumpEditor(
    WidgetTester tester, {
    required AppDatabase database,
    double keyboardHeight = 0,
  }) async {
    final noteId = await tester.runAsync(() async {
      return database.createNote(
        title: 'Novembro/Dezembro - 26',
        content: jsonEncode([
          {'insert': 'Conteúdo da nota\n'},
        ]),
      );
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
}
