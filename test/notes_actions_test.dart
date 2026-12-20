import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/notes_actions.dart';
import 'package:forevernote/features/notes/notes_providers.dart';
import 'package:forevernote/providers.dart';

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
}
