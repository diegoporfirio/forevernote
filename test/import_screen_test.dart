import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/import/import_screen.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

import 'support/docx_fixture.dart';

class _FakeFileSelector extends FileSelectorPlatform {
  XFile? next;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => next;
}

class _ThrowingXFile extends XFile {
  _ThrowingXFile(this.error, String name) : super(name, name: name);

  final Object error;

  @override
  Future<int> length() async => throw error;

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => throw error;
}

late _FakeFileSelector _fileSelector;

void _setOpenFileResult(XFile? result) {
  _fileSelector.next = result;
}

XFile _file(String name, String contents) =>
    XFile.fromData(Uint8List.fromList(utf8.encode(contents)), path: name);

XFile _bytesFile(String name, List<int> bytes) =>
    XFile.fromData(Uint8List.fromList(bytes), path: name, name: name);

Future<void> _pumpImport(WidgetTester tester, AppDatabase database) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(database)],
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('pt', 'BR'),
        supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
        ],
        home: const ImportScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    _fileSelector = _FakeFileSelector();
    FileSelectorPlatform.instance = _fileSelector;
  });

  tearDown(() {
    AppStrings.updateLocale(const Locale('en', 'US'));
  });

  testWidgets('imports Markdown and HTML files as new notes', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    await _pumpImport(tester, database);
    _setOpenFileResult(_file('minha-nota.md', '# Título\n\nCorpo do markdown'));
    await tester.ensureVisible(find.text('Escolher .md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escolher .md'));
    await tester.pumpAndSettle();

    var notes = await database.allNotes();
    final md = notes.singleWhere((note) => note.title == 'minha-nota');
    expect(md.plainText, contains('Corpo do markdown'));

    await tester.ensureVisible(find.text('Escolher .html'));
    _setOpenFileResult(
      _file(
        'pagina.html',
        '<html><head><title>Página</title></head><body><h1>Oi</h1><p>Texto HTML</p></body></html>',
      ),
    );
    await tester.tap(find.text('Escolher .html'));
    await tester.pumpAndSettle();
    notes = await database.allNotes();
    final html = notes.singleWhere((note) => note.title == 'pagina');
    expect(html.plainText, contains('Texto HTML'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });

  testWidgets('imports a Word document as a rich note and reports errors', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await _pumpImport(tester, database);

    _setOpenFileResult(
      _bytesFile(
        'contrato.docx',
        buildDocx(
          body:
              '<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Cláusula</w:t></w:r></w:p>'
              '<w:p><w:r><w:t>Texto importado do Word</w:t></w:r></w:p>',
        ),
      ),
    );
    await tester.ensureVisible(find.text('Escolher .docx'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escolher .docx'));
    await tester.pumpAndSettle();

    final notes = await database.allNotes();
    final word = notes.singleWhere((note) => note.title == 'contrato');
    expect(word.plainText, contains('Cláusula'));
    expect(word.plainText, contains('Texto importado do Word'));
    expect(word.content, contains('"bold":true'));
    expect(find.text('Word importado.'), findsOneWidget);
    final countAfterValid = notes.length;

    _setOpenFileResult(_bytesFile('quebrado.docx', [1, 2, 3, 4]));
    await tester.ensureVisible(find.text('Escolher .docx'));
    await tester.tap(find.text('Escolher .docx'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível importar o Word:'),
      findsOneWidget,
    );
    expect((await database.allNotes()).length, countAfterValid);

    // Cancelling the picker leaves the screen unchanged.
    _setOpenFileResult(null);
    await tester.tap(find.text('Escolher .docx'));
    await tester.pumpAndSettle();
    expect((await database.allNotes()).length, countAfterValid);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });

  testWidgets('imports ENEX into the chosen notebook with summary', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());

    await _pumpImport(tester, database);
    final notebookField = find.widgetWithText(TextField, 'Importadas');
    await tester.enterText(notebookField, 'Meu Enex');
    _setOpenFileResult(
      _file(
        'notas.enex',
        '<?xml version="1.0" encoding="UTF-8"?><en-export export-date="20260101T000000Z"><note><title>Nota Enex</title><content><![CDATA[<?xml version="1.0"?><!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd"><en-note><div>Olá do Evernote</div></en-note>]]></content></note></en-export>',
      ),
    );
    await tester.ensureVisible(find.text('Escolher .enex'));
    await tester.tap(find.text('Escolher .enex'));
    await tester.pumpAndSettle();

    final notebooks = await database.allNotebooks();
    expect(notebooks.any((row) => row.name == 'Meu Enex'), isTrue);
    final notes = await database.allNotes();
    expect(
      notes.any(
        (note) =>
            note.title == 'Nota Enex' && note.plainText.contains('Evernote'),
      ),
      isTrue,
    );
    expect(find.textContaining('importados para "Meu Enex"'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });

  testWidgets('validates empty ENEX notebook and reports file errors', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    await _pumpImport(tester, database);

    await tester.enterText(find.widgetWithText(TextField, 'Importadas'), '   ');
    _setOpenFileResult(
      _file(
        'notas.enex',
        '<?xml version="1.0" encoding="UTF-8"?><en-export export-date="20260101T000000Z"><note><title>Nota Enex</title><content><![CDATA[<?xml version="1.0"?><!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd"><en-note><div>Olá do Evernote</div></en-note>]]></content></note></en-export>',
      ),
    );
    await tester.ensureVisible(find.text('Escolher .enex'));
    await tester.tap(find.text('Escolher .enex'));
    await tester.pumpAndSettle();
    expect(find.text('Informe o nome do caderno de destino.'), findsOneWidget);

    // Cancel file picker leaves the screen unchanged.
    _setOpenFileResult(null);
    await tester.tap(find.text('Escolher .md'));
    await tester.pumpAndSettle();

    // Missing file reports Markdown import error.
    _setOpenFileResult(_ThrowingXFile(StateError('sem arquivo'), 'falha.md'));
    await tester.ensureVisible(find.text('Escolher .md'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Escolher .md'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível importar o Markdown:'),
      findsOneWidget,
    );

    _setOpenFileResult(_ThrowingXFile(StateError('sem arquivo'), 'falha.html'));
    await tester.ensureVisible(find.text('Escolher .html'));
    await tester.tap(find.text('Escolher .html'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Não foi possível importar o HTML:'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });
}
