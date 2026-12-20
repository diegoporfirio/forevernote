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
    // Real failure injection: drop the templates table while the dialog
    // is open so the save throws. (updateTemplate lives in an AppDatabase
    // extension now, so it cannot be faked by subclass override, and
    // closing the database mid-dialog deadlocks on its watch streams.)
    final database = AppDatabase(NativeDatabase.memory());
    final template = await _createTemplate(tester, database);

    await _pumpTemplateOpener(tester, database: database, template: template);
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Editar modelo'), findsOneWidget);
    expect(find.byKey(const ValueKey('template-editor-name')), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('template-editor-name')),
      'Modelo editado',
    );
    await tester.runAsync(
      () => database.customStatement('DROP TABLE note_templates'),
    );
    await tester.tap(find.byKey(const ValueKey('template-editor-save')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Não foi possível salvar o modelo'),
      findsOneWidget,
    );
    expect(find.text('Editar modelo'), findsOneWidget);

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
