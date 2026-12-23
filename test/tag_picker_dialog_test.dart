import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/tag_picker_dialog.dart';
import 'package:forevernote/providers.dart';

class _FailingTagCreateDb extends AppDatabase {
  _FailingTagCreateDb() : super(NativeDatabase.memory());

  @override
  Future<Tag> ensureTag(String name) async {
    throw StateError('tag falhou');
  }
}

class _FailingTagSaveDb extends AppDatabase {
  _FailingTagSaveDb() : super(NativeDatabase.memory());

  @override
  Future<void> setNoteTags(
    int noteId,
    Iterable<int> tagIds, {
    bool touchNote = true,
  }) async {
    throw StateError('salvar falhou');
  }
}

Future<void> _pumpTagDialog(
  WidgetTester tester, {
  required AppDatabase database,
  required Future<void> Function(BuildContext context, WidgetRef ref) onOpen,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [databaseProvider.overrideWithValue(database)],
      child: MaterialApp(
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
              onPressed: () => onOpen(context, ref),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('localizes the apply action and saves tags', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    final noteId = await tester.runAsync(
      () => database.createNote(title: 'Nota com tag'),
    );
    expect(noteId, isNotNull);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: MaterialApp(
          locale: const Locale('en', 'US'),
          supportedLocales: const [Locale('en', 'US'), Locale('pt', 'BR')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, child) => TextButton(
                onPressed: () =>
                    showTagPickerDialog(context, ref, noteId!, const []),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Note tags'), findsOneWidget);
    expect(find.text('Apply'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'trabalho');
    await tester.tap(find.byTooltip('Add tag'));
    await tester.pumpAndSettle();
    expect(find.text('# trabalho'), findsOneWidget);

    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    final tags = await tester.runAsync(
      () => database.watchNoteTags(noteId!).first,
    );
    expect(tags!.map((tag) => tag.name), ['trabalho']);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(database.close);
  });

  testWidgets('toggles existing tags and applies the selected set', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(title: 'Nota');
    final trabalho = await database.ensureTag('trabalho');
    final pessoal = await database.ensureTag('pessoal');
    await _pumpTagDialog(
      tester,
      database: database,
      onOpen: (context, ref) =>
          showTagPickerDialog(context, ref, noteId, const []),
    );

    expect(find.text('# trabalho'), findsOneWidget);
    expect(find.text('# pessoal'), findsOneWidget);
    await tester.tap(find.text('# trabalho'));
    await tester.pump();
    await tester.tap(find.text('# trabalho'));
    await tester.pump();
    await tester.tap(find.text('# pessoal'));
    await tester.pump();
    await tester.tap(find.text('Aplicar'));
    await tester.pumpAndSettle();

    final tags = await tester.runAsync(
      () => database.watchNoteTags(noteId).first,
    );
    expect(tags!.map((tag) => tag.name), ['pessoal']);
    expect(tags.single.id, pessoal.id);
    expect(tags.single.id, isNot(trabalho.id));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('bulk tag picker creates tags and returns the selection', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    Set<int>? result;
    await _pumpTagDialog(
      tester,
      database: database,
      onOpen: (context, ref) async {
        result = await showBulkTagPickerDialog(context, ref);
      },
    );

    expect(
      find.text('Nenhuma tag ainda. Crie a primeira abaixo.'),
      findsOneWidget,
    );
    // Empty input is ignored.
    await tester.tap(find.byTooltip('Adicionar tag'));
    await tester.pump();
    expect(
      find.text('Nenhuma tag ainda. Crie a primeira abaixo.'),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextField), 'nova');
    await tester.tap(find.byTooltip('Adicionar tag'));
    await tester.pumpAndSettle();
    expect(find.text('# nova'), findsOneWidget);
    await tester.tap(find.text('Adicionar'));
    await tester.pumpAndSettle();

    final tag = (await database.allTags()).singleWhere((t) => t.name == 'nova');
    expect(result, {tag.id});

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('reports create and save tag failures without closing', (
    tester,
  ) async {
    final createDb = _FailingTagCreateDb();
    addTearDown(createDb.close);
    final noteId = await createDb.createNote(title: 'Nota');
    await _pumpTagDialog(
      tester,
      database: createDb,
      onOpen: (context, ref) =>
          showTagPickerDialog(context, ref, noteId, const []),
    );
    await tester.enterText(find.byType(TextField), 'falha');
    await tester.tap(find.byTooltip('Adicionar tag'));
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível criar a tag.'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));

    final saveDb = _FailingTagSaveDb();
    addTearDown(saveDb.close);
    final noteId2 = await saveDb.createNote(title: 'Nota 2');
    final tag = await saveDb.ensureTag('existente');
    await _pumpTagDialog(
      tester,
      database: saveDb,
      onOpen: (context, ref) =>
          showTagPickerDialog(context, ref, noteId2, [tag]),
    );
    await tester.tap(find.text('Aplicar'));
    await tester.pumpAndSettle();
    expect(find.text('Não foi possível salvar as tags.'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
