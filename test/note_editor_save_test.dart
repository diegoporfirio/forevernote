import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/note_editor.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

class _FailingDatabase extends AppDatabase {
  _FailingDatabase() : super(NativeDatabase.memory());

  bool failUpdates = false;
  int updateAttempts = 0;

  @override
  Future<void> updateNoteFields(
    int id, {
    String? title,
    String? content,
    DateTime? updatedAt,
    bool recordVersion = true,
  }) async {
    updateAttempts++;
    if (failUpdates) {
      throw StateError('database unavailable');
    }
    return super.updateNoteFields(
      id,
      title: title,
      content: content,
      updatedAt: updatedAt,
      recordVersion: recordVersion,
    );
  }
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required AppDatabase database,
  required int noteId,
}) async {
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
          FlutterQuillLocalizations.delegate,
        ],
        home: NoteEditorPage(noteId: noteId),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _waitFor(WidgetTester tester, bool Function() condition) async {
  await tester.runAsync(() async {
    for (var attempt = 0; attempt < 150 && !condition(); attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  await tester.pump();
  expect(condition(), isTrue);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => AppStrings.updateLocale(const Locale('pt', 'BR')));
  tearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));

  testWidgets(
    'failed autosave stops, preserves text, and offers explicit retry',
    (tester) async {
      final database = _FailingDatabase();
      addTearDown(database.close);
      final noteId = await database.createNote(
        title: 'Original',
        content: _delta('conteúdo original'),
      );
      database
        ..failUpdates = true
        ..updateAttempts = 0;

      await _pumpEditor(tester, database: database, noteId: noteId);

      await tester.enterText(
        find.byKey(const Key('note-title-field')),
        'Título digitado',
      );
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump();

      expect(database.updateAttempts, 1);
      expect(find.text('Não foi possível salvar.'), findsOneWidget);
      expect(find.byKey(const ValueKey('note-save-retry')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-title-field')))
            .controller!
            .text,
        'Título digitado',
      );
      expect((await database.getNote(noteId))?.title, 'Original');

      database.failUpdates = false;
      await tester.tap(find.byKey(const ValueKey('note-save-retry')));
      await tester.pump();
      await _waitFor(tester, () => database.updateAttempts >= 2);
      await tester.runAsync(() async {
        expect((await database.getNote(noteId))?.title, 'Título digitado');
      });
      await tester.pumpAndSettle();
      expect(find.text('Não foi possível salvar.'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );

  testWidgets('resolving a conflict saves pending typing before reloading', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Original',
      content: _delta('conteúdo base'),
    );
    await database.recordNoteConflict(
      noteId: noteId,
      localTitle: 'Original',
      localContent: _delta('conteúdo base'),
      remoteTitle: 'Remota',
      remoteContent: _delta('conteúdo remoto'),
    );

    await _pumpEditor(tester, database: database, noteId: noteId);
    expect(find.text('Manter atual'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('note-title-field')),
      'Digitado antes do conflito',
    );
    final editor = tester.widget<QuillEditor>(find.byType(QuillEditor));
    editor.controller.document.insert(0, 'Texto novo ');
    // Resolve before the 650 ms autosave debounce fires.
    await tester.tap(find.text('Manter atual'));
    await tester.pump();
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 150; attempt++) {
        final note = await database.getNote(noteId);
        if (note?.title == 'Digitado antes do conflito' &&
            await database.unresolvedConflictCount() == 0) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('Pending typing was not saved before resolving the conflict.');
    });
    await tester.pump();
    await tester.runAsync(() async {
      expect(
        (await database.getNote(noteId))?.title,
        'Digitado antes do conflito',
      );
      expect(
        (await database.getNote(noteId))?.plainText,
        contains('Texto novo'),
      );
      expect(await database.unresolvedConflictCount(), 0);
    });
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('note-title-field')))
          .controller!
          .text,
      'Digitado antes do conflito',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('restoring a conflict keeps pending typing in note history', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Original',
      content: _delta('conteúdo base'),
    );
    await database.recordNoteConflict(
      noteId: noteId,
      localTitle: 'Original',
      localContent: _delta('conteúdo base'),
      remoteTitle: 'Remota',
      remoteContent: _delta('conteúdo remoto'),
    );

    await _pumpEditor(tester, database: database, noteId: noteId);
    await tester.enterText(
      find.byKey(const Key('note-title-field')),
      'Digitação pendente',
    );
    await tester.tap(find.text('Comparar versões'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Restaurar nuvem'), findsOneWidget);
    await tester.tap(find.text('Restaurar nuvem'));
    await tester.pump();
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 150; attempt++) {
        if (await database.unresolvedConflictCount() == 0) {
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('Conflict was not resolved.');
    });
    await tester.pump();
    await tester.runAsync(() async {
      final history = await database.allNoteVersions();
      expect(
        history.any((version) => version.title == 'Digitação pendente'),
        isTrue,
      );
      expect(
        (await database.getNote(noteId))?.plainText,
        contains('conteúdo remoto'),
      );
    });
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('shows every pending reminder for the note', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Com dois lembretes',
      content: _delta('conteúdo'),
    );
    await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 1)),
      message: 'Primeiro lembrete',
    );
    await database.createReminder(
      noteId: noteId,
      remindAt: DateTime.now().add(const Duration(hours: 2)),
      message: 'Segundo lembrete',
    );

    await _pumpEditor(tester, database: database, noteId: noteId);

    expect(find.text('Primeiro lembrete'), findsOneWidget);
    expect(find.text('Segundo lembrete'), findsOneWidget);
    expect(find.text('Concluir'), findsNWidgets(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('duplicate note saves pending typing and creates the copy', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Original',
      content: _delta('conteúdo original'),
    );
    await _pumpEditor(tester, database: database, noteId: noteId);

    await tester.enterText(
      find.byKey(const Key('note-title-field')),
      'Editado antes de duplicar',
    );
    await tester.pump();
    await tester.tap(find.byTooltip('Mais ações'));
    await tester.pumpAndSettle();
    expect(find.text('Duplicar nota'), findsOneWidget);
    expect(find.text('Exportar como Word (.docx)'), findsOneWidget);
    await tester.tap(find.text('Duplicar nota'));
    await tester.pump();

    Note? copy;
    await tester.runAsync(() async {
      for (var attempt = 0; attempt < 150 && copy == null; attempt++) {
        final notes = await database.allNotes();
        for (final note in notes) {
          if (note.title == 'Editado antes de duplicar (cópia)') {
            copy = note;
            break;
          }
        }
        if (copy == null) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
    });
    expect(copy, isNotNull);
    expect(copy!.content, contains('conteúdo original'));
    expect(
      (await database.getNote(noteId))?.title,
      'Editado antes de duplicar',
    );
    await tester.pumpAndSettle();
    expect(find.text('Nota duplicada.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });
}
