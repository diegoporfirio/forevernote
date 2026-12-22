import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_filter_dialog.dart';
import 'package:forevernote/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('filter state round-trips JSON and reports structural activity', () {
    const filter = NotesFilterState(
      notebookId: 2,
      tagId: 3,
      noNotebook: true,
      noTag: true,
      hasAttachments: true,
      overdueReminder: true,
      updatedWithinDays: 30,
      sort: NoteSortOrder.titleAsc,
      query: 'termo',
    );
    final decoded = NotesFilterState.fromJson(
      jsonDecode(jsonEncode(filter.toJson())) as Map<String, dynamic>,
    );
    expect(decoded.notebookId, 2);
    expect(decoded.tagId, 3);
    expect(decoded.noNotebook, isTrue);
    expect(decoded.noTag, isTrue);
    expect(decoded.hasAttachments, isTrue);
    expect(decoded.overdueReminder, isTrue);
    expect(decoded.updatedWithinDays, 30);
    expect(decoded.sort, NoteSortOrder.titleAsc);
    expect(decoded.query, 'termo');
    expect(decoded.hasStructuralFilters, isTrue);
    expect(const NotesFilterState().hasStructuralFilters, isFalse);
  });

  test('database applies structural filters and sorting', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final notebook = await database.createNotebook('Livro');
    final tag = await database.ensureTag('Tag');
    final noteA = await database.createNote(
      notebookId: notebook,
      title: 'Beta',
      content: '[{"insert":"a\\n"}]',
    );
    await database.setNoteTags(noteA, [tag.id]);
    await database.insertAttachment(
      AttachmentsCompanion.insert(
        id: 'att-1',
        noteId: noteA,
        name: 'arquivo.txt',
        mimeType: 'text/plain',
        size: 1,
        sha256: 'abc',
        bytes: Uint8List.fromList([1]),
      ),
      touchNote: false,
    );
    await database.createReminder(
      noteId: noteA,
      remindAt: DateTime.now().subtract(const Duration(hours: 1)),
      message: 'Vencido',
    );
    final noteB = await database.createNote(
      title: 'Alfa',
      content: '[{"insert":"b\\n"}]',
    );
    await database.updateNoteFields(
      noteA,
      updatedAt: DateTime.now(),
      recordVersion: false,
    );
    await database.updateNoteFields(
      noteB,
      updatedAt: DateTime.now().add(const Duration(days: 1)),
      recordVersion: false,
    );

    final noTag = await database.watchNotes(noTag: true).first;
    expect(noTag.map((note) => note.id), isNot(contains(noteA)));
    expect(noTag.map((note) => note.id), contains(noteB));
    final noNotebook = await database.watchNotes(noNotebook: true).first;
    expect(noNotebook.map((note) => note.id), isNot(contains(noteA)));
    expect(noNotebook.map((note) => note.id), contains(noteB));
    final withAttachment = await database
        .watchNotes(hasAttachments: true)
        .first;
    expect(withAttachment.map((note) => note.id), [noteA]);
    final overdue = await database.watchNotes(overdueReminder: true).first;
    expect(overdue.map((note) => note.id), [noteA]);
    final recent = await database.watchNotes(updatedWithinDays: 1).first;
    expect(recent.map((note) => note.id), containsAll([noteA, noteB]));
    final sorted = await database
        .watchNotes(notebookId: notebook, sort: NoteSortOrder.titleAsc)
        .first;
    expect(sorted.map((note) => note.id), [noteA]);
  });

  test('saved searches persist and can be removed', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    await container.read(savedSearchesProvider.future);

    final saved = await container
        .read(savedSearchesProvider.notifier)
        .save(
          name: 'Com anexos',
          filter: const NotesFilterState(hasAttachments: true),
        );
    expect(
      container.read(savedSearchesProvider).value!.single.name,
      'Com anexos',
    );

    final second = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(second.dispose);
    final loaded = await second.read(savedSearchesProvider.future);
    expect(loaded, hasLength(1));
    expect(loaded.single.filter.hasAttachments, isTrue);

    await second.read(savedSearchesProvider.notifier).remove(saved.id);
    expect(second.read(savedSearchesProvider).value, isEmpty);
  });

  test('saved searches tolerate malformed setting rows', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    await database.setSetting(
      SavedSearchesController.settingsKey,
      '[{"id":1,"name":2,"filter":{"notebookId":"x","query":3}},'
      '{"id":"ok","name":"Válida","filter":{"hasAttachments":true}},'
      '{"id":"ok2","name":"Fallback",'
      '"filter":{"notebookId":"x","query":3,"hasAttachments":true}}]',
    );
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    final loaded = await container.read(savedSearchesProvider.future);
    expect(loaded, hasLength(2));
    expect(loaded.first.id, 'ok');
    expect(loaded.first.filter.hasAttachments, isTrue);
    final fallback = loaded.last;
    expect(fallback.filter.notebookId, isNull);
    expect(fallback.filter.query, '');
    expect(fallback.filter.hasAttachments, isTrue);
  });

  test(
    'save waits for the initial load instead of dropping stored rows',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await database.setSetting(
        SavedSearchesController.settingsKey,
        '[{"id":"old","name":"Antiga","filter":{}}]',
      );
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(database)],
      );
      addTearDown(container.dispose);
      await container
          .read(savedSearchesProvider.notifier)
          .save(name: 'Nova', filter: const NotesFilterState(noTag: true));
      final loaded = await container.read(savedSearchesProvider.future);
      expect(loaded.map((item) => item.name), containsAll(['Antiga', 'Nova']));
    },
  );

  testWidgets('filter dialog applies structural filters and saves a search', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final container = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(database)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en', 'US')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showNotesFilterDialog(context, ref),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Com anexos'));
    await tester.pump();
    await tester.tap(find.text('Salvar busca atual'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Anexos');
    await tester.tap(find.text('Salvar'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aplicar'));
    await tester.pumpAndSettle();

    expect(container.read(notesFilterProvider).hasAttachments, isTrue);
    final searches = container.read(savedSearchesProvider).value!;
    expect(searches.single.name, 'Anexos');
    expect(searches.single.filter.hasAttachments, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
