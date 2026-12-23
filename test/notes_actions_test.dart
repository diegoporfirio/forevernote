import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_actions.dart';
import 'package:forevernote/providers.dart';

class _FailingTrashDatabase extends AppDatabase {
  _FailingTrashDatabase() : super(NativeDatabase.memory());

  @override
  Future<void> setTrashed(int id, bool trashed) async {
    throw StateError('falha ao mover');
  }
}

class _FailingActionsDatabase extends AppDatabase {
  _FailingActionsDatabase() : super(NativeDatabase.memory());

  bool failCreate = false;
  bool failNotebook = false;
  bool failDelete = false;

  @override
  Future<int> createNote({
    int? notebookId,
    String title = '',
    String content = '[{"insert":"\\n"}]',
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    if (failCreate) {
      throw StateError('criar falhou');
    }
    return super.createNote(
      notebookId: notebookId,
      title: title,
      content: content,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  @override
  Future<void> setNoteNotebook(int id, int? notebookId) {
    if (failNotebook) {
      throw StateError('mover falhou');
    }
    return super.setNoteNotebook(id, notebookId);
  }

  @override
  Future<void> deleteNotePermanently(int id) {
    if (failDelete) {
      throw StateError('excluir falhou');
    }
    return super.deleteNotePermanently(id);
  }
}

Future<void> _pumpAction(
  WidgetTester tester, {
  required AppDatabase database,
  required Future<void> Function(BuildContext context, WidgetRef ref) onTap,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(database)],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => onTap(context, ref),
              child: const Text('ação'),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('moving a note to trash offers undo', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    final note = await tester.runAsync(() async {
      final id = await database.createNote(title: 'Nota com desfazer');
      return (await database.getNote(id))!;
    });
    late ProviderContainer container;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: Consumer(
          builder: (context, ref, child) {
            container = ProviderScope.containerOf(context);
            return MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => toggleNoteTrash(ref, context, note!),
                    child: const Text('trash'),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    container.read(selectedNoteIdProvider.notifier).select(note!.id);
    await tester.tap(find.text('trash'));
    await tester.pumpAndSettle();

    expect(find.text('Note moved to trash.'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(container.read(selectedNoteIdProvider), isNull);
    expect(
      await tester.runAsync(() => database.getNote(note.id)),
      isA<Note>().having((row) => row.isTrashed, 'isTrashed', isTrue),
    );

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(container.read(selectedNoteIdProvider), note.id);
    expect(
      await tester.runAsync(() => database.getNote(note.id)),
      isA<Note>().having((row) => row.isTrashed, 'isTrashed', isFalse),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });

  testWidgets('toggleNoteTrash reports failure instead of pretending success', (
    tester,
  ) async {
    final database = _FailingTrashDatabase();
    final note = await tester.runAsync(() async {
      final id = await database.createNote(title: 'Falha na lixeira');
      return (await database.getNote(id))!;
    });
    bool? result;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, child) => TextButton(
                onPressed: () async {
                  result = await toggleNoteTrash(ref, context, note!);
                },
                child: const Text('trash'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('trash'));
    await tester.pumpAndSettle();
    expect(result, isFalse);
    expect(find.text('Note moved to trash.'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });

  testWidgets('creating a note clears hiding filters and honors noNotebook', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: Consumer(
          builder: (context, ref, child) {
            container = ProviderScope.containerOf(context);
            return MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => createNewNote(ref, context),
                    child: const Text('criar'),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    container
        .read(notesFilterProvider.notifier)
        .setFilter(
          const NotesFilterState(noNotebook: true, hasAttachments: true),
        );
    await tester.runAsync(() async {
      await tester.tap(find.text('criar'));
    });
    await tester.pumpAndSettle();

    final state = container.read(notesFilterProvider);
    expect(state.noNotebook, isFalse);
    expect(state.hasAttachments, isFalse);
    final notes = await tester.runAsync(() => database.allNotes());
    final created = notes!.where((note) => !note.isTrashed).toList().last;
    expect(created.notebookId, isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(database.close);
  });

  testWidgets(
    'moves a note between notebooks, removes notebook and reports errors',
    (tester) async {
      final database = _FailingActionsDatabase();
      addTearDown(database.close);
      final noteId = (await tester.runAsync(() async {
        final notebookA = await database.createNotebook('A');
        await database.createNotebook('B');
        return (await database.createNote(
          notebookId: notebookA,
          title: 'Móvel',
        ));
      }))!;
      final note = (await tester.runAsync(() => database.getNote(noteId)))!;
      await _pumpAction(
        tester,
        database: database,
        onTap: (context, ref) => moveNoteToNotebook(ref, context, note),
      );

      // Cancel keeps the current notebook.
      await tester.tap(find.text('ação'));
      await tester.pumpAndSettle();
      expect(find.text('Move to notebook'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect((await database.getNote(noteId))?.notebookId, note.notebookId);

      // Move to notebook B.
      final notebookB = (await database.allNotebooks()).firstWhere(
        (row) => row.name == 'B',
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('ação'));
      });
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(RadioListTile<int>, 'B'));
      await tester.pump();
      await tester.tap(find.text('Move'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
      expect((await database.getNote(noteId))?.notebookId, notebookB.id);

      // Move to no notebook using the updated note.
      final moved = (await database.getNote(noteId))!;
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpAction(
        tester,
        database: database,
        onTap: (context, ref) => moveNoteToNotebook(ref, context, moved),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('ação'));
      });
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(RadioListTile<int>, 'No notebook'));
      await tester.pump();
      await tester.tap(find.text('Move'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
      expect((await database.getNote(noteId))?.notebookId, isNull);

      // Failure surfaces a snack.
      database.failNotebook = true;
      final unsaved = (await database.getNote(noteId))!;
      await tester.pumpWidget(const SizedBox.shrink());
      await _pumpAction(
        tester,
        database: database,
        onTap: (context, ref) => moveNoteToNotebook(ref, context, unsaved),
      );
      await tester.runAsync(() async {
        await tester.tap(find.text('ação'));
      });
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(RadioListTile<int>, 'B'));
      await tester.pump();
      await tester.tap(find.text('Move'));
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Could not move the note.'), findsOneWidget);
      expect((await database.getNote(noteId))?.notebookId, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 20));
    },
  );

  testWidgets('deletes permanently after confirmation and reports failure', (
    tester,
  ) async {
    final database = _FailingActionsDatabase();
    addTearDown(database.close);
    final noteId = (await tester.runAsync(
      () => database.createNote(title: 'Apagar'),
    ))!;
    final note = (await tester.runAsync(() => database.getNote(noteId)))!;
    late ProviderContainer container;
    bool? lastResult;
    await _pumpAction(
      tester,
      database: database,
      onTap: (context, ref) async {
        container = ProviderScope.containerOf(context);
        container.read(selectedNoteIdProvider.notifier).select(noteId);
        lastResult = await deleteNotePermanently(ref, context, note);
      },
    );

    await tester.tap(find.text('ação'));
    await tester.pumpAndSettle();
    expect(find.text('Delete forever?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(lastResult, isFalse);
    expect(await database.getNote(noteId), isNotNull);

    await tester.tap(find.text('ação'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Delete'),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastResult, isTrue);
    expect(await database.getNote(noteId), isNull);
    expect(container.read(selectedNoteIdProvider), isNull);

    database.failDelete = true;
    final secondId = (await tester.runAsync(
      () => database.createNote(title: 'Erro'),
    ))!;
    final second = (await tester.runAsync(() => database.getNote(secondId)))!;
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpAction(
      tester,
      database: database,
      onTap: (context, ref) async {
        lastResult = await deleteNotePermanently(ref, context, second);
      },
    );
    await tester.tap(find.text('ação'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Delete'),
      ),
    );
    await tester.pumpAndSettle();
    expect(lastResult, isFalse);
    expect(find.text('Could not delete the note.'), findsOneWidget);
    expect(await database.getNote(secondId), isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets('creates a note from a template and reports creation errors', (
    tester,
  ) async {
    final database = _FailingActionsDatabase();
    addTearDown(database.close);
    late ProviderContainer container;
    int? createdId;
    await tester.runAsync(() async {
      await database.createNotebook('Prioritário');
      await database.createTemplate(
        name: 'Reunião',
        title: 'Pauta',
        content: '[{"insert":"pauta da reunião\\n"}]',
      );
    });
    final template = (await database.allTemplates()).singleWhere(
      (row) => row.name == 'Reunião',
    );
    await _pumpAction(
      tester,
      database: database,
      onTap: (context, ref) async {
        container = ProviderScope.containerOf(context);
        container
            .read(notesFilterProvider.notifier)
            .setFilter(
              const NotesFilterState(
                view: NotesView.pinned,
                hasAttachments: true,
              ),
            );
        createdId = await createNoteFromTemplate(ref, context, template);
      },
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('ação'));
    });
    await tester.pumpAndSettle();

    final created = (await database.getNote(createdId!))!;
    expect(created.title, 'Pauta');
    expect(created.notebookId, isNotNull);
    expect(created.plainText, contains('pauta da reunião'));
    expect(container.read(notesFilterProvider).view, NotesView.all);
    expect(container.read(notesFilterProvider).hasAttachments, isFalse);
    expect(container.read(selectedNoteIdProvider), created.id);

    database.failCreate = true;
    int? failedId;
    await tester.pumpWidget(const SizedBox.shrink());
    await _pumpAction(
      tester,
      database: database,
      onTap: (context, ref) async {
        failedId = await createNewNote(ref, context);
      },
    );
    await tester.tap(find.text('ação'));
    await tester.pumpAndSettle();
    expect(failedId, isNull);
    expect(find.text('Could not create the note.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });
}
