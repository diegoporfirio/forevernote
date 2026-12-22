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
}
