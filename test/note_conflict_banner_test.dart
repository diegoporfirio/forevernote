import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/core/app_theme.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/note_conflict_banner.dart';
import 'package:forevernote/providers.dart';

String _delta(String text) => jsonEncode([
  {'insert': '$text\n'},
]);

void main() {
  testWidgets('shows the conflict banner and a colored comparison', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    final noteId = await database.createNote(
      title: 'Nota',
      content: _delta('conteúdo atual'),
    );
    await database.recordNoteConflict(
      noteId: noteId,
      localTitle: 'Versão local',
      localContent: _delta('texto local'),
      remoteTitle: 'Versão nuvem',
      remoteContent: _delta('texto remoto'),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(database)],
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: const Locale('pt', 'BR'),
          supportedLocales: const [Locale('pt', 'BR'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: Scaffold(
            body: NoteConflictBanner(noteId: noteId, onReload: () async {}),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Conflito de sincronização'), findsOneWidget);
    expect(find.text('Comparar versões'), findsOneWidget);
    expect(find.text('Manter atual'), findsOneWidget);

    await tester.tap(find.text('Comparar versões'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Versão local'), findsWidgets);
    expect(find.text('Versão da nuvem'), findsWidgets);
    expect(find.text('texto local'), findsOneWidget);
    expect(find.text('texto remoto'), findsOneWidget);
    expect(find.text('Restaurar local'), findsOneWidget);
    expect(find.text('Restaurar nuvem'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
