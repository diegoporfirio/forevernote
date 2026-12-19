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
}
