import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_list_panel.dart';
import 'package:forevernote/l10n/app_strings.dart';
import 'package:forevernote/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('applies bulk actions and restores a full snapshot for undo', () async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final notebook = await database.createNotebook('Caderno');
    final tag = await database.ensureTag('Tag');
    final noteA = await database.createNote(
      notebookId: notebook,
      title: 'Alpha',
      content: '[{"insert":"a\\n"}]',
    );
    final noteB = await database.createNote(
      title: 'Beta',
      content: '[{"insert":"b\\n"}]',
    );
    await database.setNoteTags(noteA, [tag.id]);
    await database.setPinned(noteB, true);
    final service = NotesBulkActions(database);
    final snapshots = await service.snapshot([noteA, noteB]);

    await service.setPinned([noteA, noteB], true);
    await service.moveToNotebook([noteA, noteB], notebook);
    await service.addTags([noteA, noteB], [tag.id]);
    await service.setTrashed([noteA], true);

    var savedA = await database.getNote(noteA);
    var savedB = await database.getNote(noteB);
    expect(savedA?.isPinned, isTrue);
    expect(savedB?.isPinned, isTrue);
    expect(savedA?.notebookId, notebook);
    expect(savedB?.notebookId, notebook);
    expect(savedA?.isTrashed, isTrue);
    expect(await database.noteTagsFor(noteB), contains(tag.id));

    await service.restore(snapshots);
    savedA = await database.getNote(noteA);
    savedB = await database.getNote(noteB);
    expect(savedA?.isPinned, isFalse);
    expect(savedB?.isPinned, isTrue);
    expect(savedA?.notebookId, notebook);
    expect(savedB?.notebookId, isNull);
    expect(savedA?.isTrashed, isFalse);
    expect(await database.noteTagsFor(noteA), [tag.id]);
    expect(await database.noteTagsFor(noteB), isEmpty);
  });

  testWidgets('selects notes and pins them with aggregated undo', (
    tester,
  ) async {
    AppStrings.updateLocale(const Locale('pt', 'BR'));
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteA = await database.createNote(
      title: 'Alpha',
      content: '[{"insert":"a\\n"}]',
    );
    final noteB = await database.createNote(
      title: 'Beta',
      content: '[{"insert":"b\\n"}]',
    );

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
          home: Scaffold(body: NotesListPanel(onOpenNote: (_) {})),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('1 selecionada(s)'), findsOneWidget);
    await tester.tap(find.text('Beta'));
    await tester.pumpAndSettle();
    expect(find.text('2 selecionada(s)'), findsOneWidget);

    await tester.tap(find.byTooltip('Ações em lote'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixar selecionadas'));
    await tester.pumpAndSettle();

    expect((await database.getNote(noteA))?.isPinned, isTrue);
    expect((await database.getNote(noteB))?.isPinned, isTrue);
    expect(find.text('Notas fixadas.'), findsOneWidget);

    await tester.tap(find.text('Desfazer'));
    await tester.pumpAndSettle();
    expect((await database.getNote(noteA))?.isPinned, isFalse);
    expect((await database.getNote(noteB))?.isPinned, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets(
    'duplicates a single note from its menu and selected notes in bulk',
    (tester) async {
      AppStrings.updateLocale(const Locale('pt', 'BR'));
      addTearDown(() => AppStrings.updateLocale(const Locale('en', 'US')));
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await database.createNote(title: 'Alpha', content: '[{"insert":"a\\n"}]');
      await database.createNote(title: 'Beta', content: '[{"insert":"b\\n"}]');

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
            home: Scaffold(body: NotesListPanel(onOpenNote: (_) {})),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final alphaTile = find
          .ancestor(of: find.text('Alpha'), matching: find.byType(InkWell))
          .first;
      await tester.tap(
        find.descendant(
          of: alphaTile,
          matching: find.byTooltip('Ações da nota'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Duplicar'), findsOneWidget);
      await tester.tap(find.text('Duplicar'));
      await tester.pumpAndSettle();
      expect(find.text('Alpha (cópia)'), findsOneWidget);
      expect(find.text('Nota duplicada.'), findsOneWidget);

      await tester.longPress(find.text('Alpha'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Beta'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Ações em lote'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Duplicar selecionadas'));
      await tester.pumpAndSettle();

      final titles = (await database.allNotes())
          .map((note) => note.title)
          .toList();
      expect(titles, contains('Beta (cópia)'));
      expect(titles.where((title) => title == 'Alpha (cópia)'), hasLength(2));
      expect(find.text('Notas duplicadas.'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    },
  );
}
