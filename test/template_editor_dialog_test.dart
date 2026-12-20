import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/template_editor_dialog.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

class _FailingTemplateDatabase extends AppDatabase {
  _FailingTemplateDatabase() : super(NativeDatabase.memory());

  bool failUpdates = false;
  int updateAttempts = 0;

  @override
  Future<void> updateTemplate(
    int id, {
    required String name,
    required String title,
    required String content,
  }) async {
    updateAttempts++;
    if (failUpdates) {
      throw StateError('database unavailable');
    }
    return super.updateTemplate(id, name: name, title: title, content: content);
  }
}

Future<NoteTemplate> _createTemplate(
  WidgetTester tester,
  AppDatabase database,
) async {
  final templateId = await tester.runAsync(
    () => database.createTemplate(
      name: 'Modelo',
      title: 'Título',
      content: jsonEncode([
        {'insert': 'conteúdo\n'},
      ]),
    ),
  );
  expect(templateId, isNotNull);
  final templates = await tester.runAsync(() => database.allTemplates());
  expect(templates, isNotNull);
  return templates!.firstWhere((template) => template.id == templateId);
}

Future<void> _pumpTemplateOpener(
  WidgetTester tester, {
  required AppDatabase database,
  required NoteTemplate template,
}) async {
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
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showTemplateEditorDialog(context, template),
              child: const Text('abrir'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _closeDialogTest(WidgetTester tester, AppDatabase database) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
  await tester.runAsync(database.close);
}

void main() {
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets('save failure surfaces an error and keeps the dialog open', (
    tester,
  ) async {
    final database = _FailingTemplateDatabase();
    final template = await _createTemplate(tester, database);
    database.failUpdates = true;

    await _pumpTemplateOpener(tester, database: database, template: template);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Editar modelo'), findsOneWidget);
    expect(find.byKey(const ValueKey('template-editor-name')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('template-editor-name')),
      'Modelo editado',
    );
    await tester.tap(find.byKey(const ValueKey('template-editor-save')));
    await tester.pumpAndSettle();

    expect(database.updateAttempts, 1);
    expect(
      find.textContaining('Não foi possível salvar o modelo'),
      findsOneWidget,
    );
    expect(find.textContaining('database unavailable'), findsOneWidget);
    expect(find.text('Editar modelo'), findsOneWidget);

    final templates = await tester.runAsync(() => database.allTemplates());
    expect(templates, isNotNull);
    // The database seeds default templates on creation, so pick by id.
    expect(
      templates!.firstWhere((item) => item.id == template.id).name,
      'Modelo',
    );

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Editar modelo'), findsNothing);

    await _closeDialogTest(tester, database);
  });

  testWidgets('opens with name and title fields and cancel closes it', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final template = await _createTemplate(tester, database);

    await _pumpTemplateOpener(tester, database: database, template: template);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Editar modelo'), findsOneWidget);
    expect(find.byKey(const ValueKey('template-editor-name')), findsOneWidget);
    expect(find.byKey(const ValueKey('template-editor-title')), findsOneWidget);
    expect(find.byKey(const ValueKey('template-editor-save')), findsOneWidget);
    expect(find.text('Cancelar'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Editar modelo'), findsNothing);

    final templates = await tester.runAsync(() => database.allTemplates());
    expect(templates, isNotNull);
    expect(
      templates!.firstWhere((item) => item.id == template.id).name,
      'Modelo',
    );

    await _closeDialogTest(tester, database);
  });
}
