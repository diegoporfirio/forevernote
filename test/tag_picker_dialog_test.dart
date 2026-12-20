import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forevernote/data/app_database.dart';
import 'package:forevernote/features/notes/tag_picker_dialog.dart';
import 'package:forevernote/providers.dart';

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
}
