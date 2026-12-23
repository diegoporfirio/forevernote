import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/note_history_dialog.dart';
import 'package:forevernote/providers.dart';

String _delta(String text) => '[{"insert":"$text\\n"}]';

void main() {
  testWidgets('shows named checkpoints and a diff before restoring', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota',
      content: _delta('linha original'),
    );
    await database.createNoteCheckpoint(noteId: noteId, label: 'Marco inicial');
    await database.updateNoteContent(noteId, _delta('linha atual'));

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
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showNoteHistoryDialog(context, ref, noteId),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Checkpoint: Marco inicial'), findsOneWidget);
    await tester.tap(find.text('Restaurar').first);
    await tester.pumpAndSettle();

    expect(find.text('Restaurar esta versão?'), findsOneWidget);
    expect(find.textContaining('linha atual'), findsWidgets);
    expect(find.textContaining('linha original'), findsWidgets);
    expect(find.text('Versão atual'), findsOneWidget);
    expect(find.text('Versão selecionada'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(find.text('Restaurar esta versão?'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('shows empty history and creates and deletes a checkpoint', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota vazia',
      content: _delta('conteúdo'),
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
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showNoteHistoryDialog(context, ref, noteId),
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Ainda não há versões anteriores'),
      findsOneWidget,
    );

    await tester.tap(find.text('Salvar checkpoint'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Marco teste');
    await tester.tap(find.widgetWithText(FilledButton, 'Salvar'));
    await tester.pumpAndSettle();
    expect(find.text('Checkpoint salvo.'), findsOneWidget);
    expect(find.text('Checkpoint: Marco teste'), findsOneWidget);

    await tester.tap(find.byTooltip('Excluir checkpoint'));
    await tester.pumpAndSettle();
    expect(find.text('Checkpoint excluído.'), findsOneWidget);
    expect(
      find.textContaining('Ainda não há versões anteriores'),
      findsOneWidget,
    );

    await tester.tap(find.text('Fechar'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('restores a version after confirming the diff', (tester) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Título antigo',
      content: _delta('linha original'),
    );
    await database.createNoteCheckpoint(noteId: noteId, label: 'Versao 1');
    await database.updateNoteFields(
      noteId,
      title: 'Título atual',
      content: _delta('linha atual'),
    );

    bool? result;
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
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () async {
                  result = await showNoteHistoryDialog(context, ref, noteId);
                },
                child: const Text('abrir'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restaurar').first);
    await tester.pumpAndSettle();
    expect(find.text('Título'), findsOneWidget);
    expect(find.text('- Título atual'), findsOneWidget);
    expect(find.text('+ Título antigo'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Restaurar'));
    await tester.pumpAndSettle();
    expect(result, isTrue);

    final restored = await database.getNote(noteId);
    expect(restored?.title, 'Título antigo');
    expect(restored?.plainText, contains('linha original'));
    expect(restored?.plainText, isNot(contains('linha atual')));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 10));
  });
}
